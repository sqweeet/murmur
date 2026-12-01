import AVFoundation
import Accelerate
import AudioToolbox
import CoreAudio
import ObjCSupport

enum RecorderError: LocalizedError {
    case noInput
    var errorDescription: String? { "Не найден микрофон" }
}

// MARK: - Input devices (Core Audio)

struct AudioInputDevice: Equatable {
    let id: AudioDeviceID
    let uid: String
    let name: String
}

enum AudioDevices {
    static func inputs() -> [AudioInputDevice] {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
        let system = AudioObjectID(kAudioObjectSystemObject)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr else { return [] }
        var ids = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(system, &address, 0, nil, &size, &ids) == noErr else { return [] }

        return ids.compactMap { id in
            guard hasInput(id),
                  let uid = string(id, kAudioDevicePropertyDeviceUID),
                  let name = string(id, kAudioObjectPropertyName),
                  !uid.hasPrefix("CADefaultDeviceAggregate")
            else { return nil }
            return AudioInputDevice(id: id, uid: uid, name: name)
        }
    }

    static func defaultInputID() -> AudioDeviceID? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultInputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
        var id = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        let status = AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &id)
        return status == noErr && id != 0 ? id : nil
    }

    /// AirPods and other Bluetooth headsets drop to low-quality "call" audio while their
    /// microphone is open, so those are only opened for the duration of a recording.
    static func isBluetooth(_ id: AudioDeviceID) -> Bool {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyTransportType,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
        var transport: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, &transport) == noErr else { return false }
        return transport == kAudioDeviceTransportTypeBluetooth || transport == kAudioDeviceTransportTypeBluetoothLE
    }

    /// Calls `handler` on `queue` whenever the device list or the default input changes.
    static func observeChanges(on queue: DispatchQueue, _ handler: @escaping () -> Void) {
        for selector in [kAudioHardwarePropertyDevices, kAudioHardwarePropertyDefaultInputDevice] {
            var address = AudioObjectPropertyAddress(
                mSelector: selector,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain)
            AudioObjectAddPropertyListenerBlock(
                AudioObjectID(kAudioObjectSystemObject), &address, queue) { _, _ in handler() }
        }
    }

    private static func hasInput(_ id: AudioDeviceID) -> Bool {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreams,
            mScope: kAudioObjectPropertyScopeInput,
            mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        return AudioObjectGetPropertyDataSize(id, &address, 0, nil, &size) == noErr && size > 0
    }

    private static func string(_ id: AudioDeviceID, _ selector: AudioObjectPropertySelector) -> String? {
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, &value) == noErr,
              let string = value?.takeRetainedValue()
        else { return nil }
        return string as String
    }
}

// MARK: - Level meter shared with the UI

/// Latest loudness (0...1), written by the audio thread and read by the waveform each frame.
final class LevelMeter: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Float = 0

    var level: Float {
        get { lock.withLock { value } }
        set { lock.withLock { value = newValue } }
    }
}

// MARK: - Recorder

/// Captures the chosen microphone into 16 kHz mono Float32 with AVCaptureSession.
/// Unlike AVAudioEngine, a capture session opens only that input device: it never touches
/// the output (so AirPods playing music are left alone when the Mac's own mic is chosen),
/// and AVFoundation converts the audio to 16 kHz itself, whatever the device runs at.
/// The session is configured ahead of time and only started/stopped per recording, on its
/// own queue, so pressing the hotkey never blocks the UI or the keyboard.
final class AudioRecorder: NSObject, AVCaptureAudioDataOutputSampleBufferDelegate, @unchecked Sendable {
    let meter = LevelMeter()

    private let queue = DispatchQueue(label: "dev.murmur.audio", qos: .userInteractive)
    private let sampleQueue = DispatchQueue(label: "dev.murmur.audio.samples", qos: .userInteractive)
    private let lock = NSLock()
    private var samples: [Float] = []
    private var capturing = false
    private var converter: AVAudioConverter? // lock

    // Touched only on `queue`.
    private var session: AVCaptureSession?
    private var sessionDeviceUID: String?
    private var sessionIsBluetooth = false
    private var needsRebuild = true
    private var deviceUID: String?
    private var observing = false

    /// nil = system default input.
    func setDevice(uid: String?) {
        queue.async {
            self.deviceUID = uid
            self.needsRebuild = true
            self.teardown()
            self.prewarmIfSafe()
        }
    }

    /// Prepares the session ahead of time so the first press is instant
    /// (built-in and USB mics only; Bluetooth ones are opened on demand).
    func prewarm() {
        queue.async {
            if !self.observing {
                self.observing = true
                AudioDevices.observeChanges(on: self.queue) { [weak self] in self?.devicesChanged() }
            }
            self.prewarmIfSafe()
        }
    }

    func start(completion: @escaping @Sendable (Error?) -> Void) {
        queue.async {
            self.lock.withLock {
                self.samples.removeAll(keepingCapacity: true)
                self.capturing = true
            }
            do {
                do {
                    try self.ensureSession()
                    try self.startSession()
                } catch {
                    // The device may have changed since prewarm: one retry on a fresh session.
                    NSLog("Murmur audio: start failed (%@), rebuilding", error.localizedDescription)
                    self.needsRebuild = true
                    try self.ensureSession()
                    try self.startSession()
                }
                completion(nil)
            } catch {
                self.lock.withLock { self.capturing = false }
                self.needsRebuild = true
                completion(error)
            }
        }
    }

    /// Keeps listening for `tail` seconds so the last word isn't clipped, then returns the audio.
    func stop(tail: TimeInterval = 0.15, completion: @escaping @Sendable ([Float]) -> Void) {
        queue.asyncAfter(deadline: .now() + tail) {
            self.session?.stopRunning()
            // Let samples already queued for delivery land before reading them.
            self.sampleQueue.sync {}
            let recorded = self.lock.withLock { () -> [Float] in
                self.capturing = false
                return self.samples
            }
            self.meter.level = 0
            self.releaseBluetooth()
            completion(recorded)
        }
    }

    func cancel() {
        queue.async {
            self.session?.stopRunning()
            self.lock.withLock {
                self.capturing = false
                self.samples.removeAll(keepingCapacity: true)
            }
            self.meter.level = 0
            self.releaseBluetooth()
        }
    }

    // MARK: Session setup (queue only)

    private func resolveDevice() -> AVCaptureDevice? {
        if let uid = deviceUID, let device = AVCaptureDevice(uniqueID: uid) { return device }
        return AVCaptureDevice.default(for: .audio)
    }

    private static func isBluetooth(uid: String) -> Bool {
        guard let id = AudioDevices.inputs().first(where: { $0.uid == uid })?.id else { return false }
        return AudioDevices.isBluetooth(id)
    }

    private func prewarmIfSafe() {
        guard !lock.withLock({ capturing }) else { return }
        if let device = resolveDevice(), Self.isBluetooth(uid: device.uniqueID) {
            teardown() // don't hold AirPods while idle
            return
        }
        do { try ensureSession() } catch { NSLog("Murmur audio: %@", error.localizedDescription) }
    }

    /// Closes a Bluetooth mic right after recording so the headphones go back to full quality.
    private func releaseBluetooth() {
        if sessionIsBluetooth { teardown() }
    }

    /// A mic was plugged in/out or the system default changed.
    private func devicesChanged() {
        guard !lock.withLock({ capturing }) else { return }
        needsRebuild = true
        teardown()
        prewarmIfSafe()
    }

    private func ensureSession() throws {
        guard let device = resolveDevice() else { throw RecorderError.noInput }
        if session != nil, !needsRebuild, device.uniqueID == sessionDeviceUID { return }
        teardown()

        let session = AVCaptureSession()
        session.beginConfiguration()
        let input = try AVCaptureDeviceInput(device: device)
        guard session.canAddInput(input) else { throw RecorderError.noInput }
        session.addInput(input)

        let output = AVCaptureAudioDataOutput()
        output.audioSettings = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: 16_000,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsNonInterleaved: false,
            AVLinearPCMIsBigEndianKey: false,
        ]
        output.setSampleBufferDelegate(self, queue: sampleQueue)
        guard session.canAddOutput(output) else { throw RecorderError.noInput }
        session.addOutput(output)
        session.commitConfiguration()

        self.session = session
        sessionDeviceUID = device.uniqueID
        sessionIsBluetooth = Self.isBluetooth(uid: device.uniqueID)
        needsRebuild = false
        NSLog("Murmur audio: capture session on %@", device.localizedName)
    }

    private func startSession() throws {
        guard let session else { throw RecorderError.noInput }
        try MRObjC.catching { session.startRunning() }
        guard session.isRunning else { throw RecorderError.noInput }
    }

    private func teardown() {
        if let session {
            _ = try? MRObjC.catching { session.stopRunning() }
        }
        session = nil
        sessionDeviceUID = nil
        sessionIsBluetooth = false
        lock.withLock { converter = nil }
    }

    // MARK: Sample delivery

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer,
                       from connection: AVCaptureConnection) {
        guard lock.withLock({ capturing }),
              let description = CMSampleBufferGetFormatDescription(sampleBuffer),
              let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(description),
              let format = AVAudioFormat(streamDescription: asbd)
        else { return }
        let frames = CMSampleBufferGetNumSamples(sampleBuffer)
        guard frames > 0, let pcm = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames))
        else { return }
        pcm.frameLength = AVAudioFrameCount(frames)
        let status = CMSampleBufferCopyPCMDataIntoAudioBufferList(
            sampleBuffer, at: 0, frameCount: Int32(frames), into: pcm.mutableAudioBufferList)
        guard status == noErr else { return }
        handle(pcm)
    }

    private func handle(_ buffer: AVAudioPCMBuffer) {
        let target = AudioConversion.whisperFormat
        let ratio = target.sampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 64
        guard let out = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: capacity) else { return }

        let converted: Bool = lock.withLock {
            guard capturing else { return false }
            // Normally already 16 kHz mono float; the converter covers anything else.
            if converter?.inputFormat != buffer.format {
                converter = AVAudioConverter(from: buffer.format, to: target)
                converter?.downmix = true
            }
            guard let converter else { return false }
            var fed = false
            var error: NSError?
            converter.convert(to: out, error: &error) { _, status in
                if fed {
                    status.pointee = .noDataNow
                    return nil
                }
                fed = true
                status.pointee = .haveData
                return buffer
            }
            guard error == nil, out.frameLength > 0, let ptr = out.floatChannelData?[0] else { return false }
            samples.append(contentsOf: UnsafeBufferPointer(start: ptr, count: Int(out.frameLength)))
            return true
        }
        guard converted, let ptr = out.floatChannelData?[0] else { return }

        var rms: Float = 0
        vDSP_rmsqv(ptr, 1, &rms, vDSP_Length(out.frameLength))
        let db = 20 * log10(max(rms, 1e-7))
        meter.level = min(max((db + 55) / 40, 0), 1)
    }
}

enum SpeechCheck {
    /// Rough voice-activity check: true if a few 30 ms frames are louder than the noise floor.
    static func containsSpeech(_ samples: [Float]) -> Bool {
        let frame = 480
        var i = 0
        var loudFrames = 0
        while i + frame <= samples.count {
            var rms: Float = 0
            samples.withUnsafeBufferPointer { p in
                vDSP_rmsqv(p.baseAddress! + i, 1, &rms, vDSP_Length(frame))
            }
            if rms > 0.006 { loudFrames += 1 }
            if loudFrames >= 4 { return true }
            i += frame
        }
        return false
    }
}
