import AVFoundation
import Accelerate
import CoreAudio

/// `Murmur --mic-test 2 --out report.txt`: records a couple of seconds from the chosen
/// microphone and reports numbers only (no audio is kept): how much was captured, how loud,
/// and whether the headphones were knocked into Bluetooth call mode (their output sample
/// rate drops from 48 kHz while that happens).
enum MicTest {
    static func run(seconds: Double, out: String?) {
        var lines: [String] = []
        func log(_ s: String) { lines.append(s); print(s) }

        let settings = Settings.shared
        log("mic setting: \(settings.micName ?? "system default") [\(settings.micUID ?? "-")]")
        log("default input: \(describe(AudioDevices.defaultInputID()))")
        log("output before: \(describe(defaultOutputID()))")

        let recorder = AudioRecorder()
        recorder.setDevice(uid: settings.micUID)
        let started = Date()
        recorder.start { error in
            log(String(format: "started after %.0f ms%@", Date().timeIntervalSince(started) * 1000,
                       error.map { " ERROR \($0.localizedDescription)" } ?? ""))
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds / 2) {
            log("output during: \(describe(defaultOutputID()))")
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) {
            recorder.stop(tail: 0) { samples in
                var rms: Float = 0
                if !samples.isEmpty { vDSP_rmsqv(samples, 1, &rms, vDSP_Length(samples.count)) }
                var peak: Float = 0
                if !samples.isEmpty { vDSP_maxmgv(samples, 1, &peak, vDSP_Length(samples.count)) }
                log(String(format: "captured %.2f s of 16 kHz audio (expected ~%.2f), rms %.4f, peak %.3f",
                           Double(samples.count) / 16_000, seconds, rms, peak))
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                    log("output after: \(describe(defaultOutputID()))")
                    if let out { try? lines.joined(separator: "\n").write(toFile: out, atomically: true, encoding: .utf8) }
                    exit(0)
                }
            }
        }
        RunLoop.main.run()
    }

    static func defaultOutputID() -> AudioDeviceID? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
        var id = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        let status = AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &id)
        return status == noErr && id != 0 ? id : nil
    }

    static func describe(_ id: AudioDeviceID?) -> String {
        guard let id else { return "none" }
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioObjectPropertyName,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
        var name: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        AudioObjectGetPropertyData(id, &address, 0, nil, &size, &name)
        address.mSelector = kAudioDevicePropertyNominalSampleRate
        var rate: Float64 = 0
        size = UInt32(MemoryLayout<Float64>.size)
        AudioObjectGetPropertyData(id, &address, 0, nil, &size, &rate)
        let bt = AudioDevices.isBluetooth(id) ? ", bluetooth" : ""
        return "\(name?.takeRetainedValue() as String? ?? "?") @ \(Int(rate)) Hz\(bt)"
    }
}
