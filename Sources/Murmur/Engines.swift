import AVFoundation
import FluidAudio
import Foundation
import Speech
import WhisperKit

/// A local speech-to-text backend. All of them take 16 kHz mono Float32 samples.
protocol SpeechEngine: AnyObject {
    var info: ModelInfo { get }
    /// Downloads the model if needed and loads it into memory.
    func prepare(progress: @escaping @Sendable (Double) -> Void) async throws
    func transcribe(_ samples: [Float], language: String?, vocabulary: [String]) async throws -> String
}

enum EngineError: LocalizedError {
    case notLoaded
    case unsupported(String)

    var errorDescription: String? {
        switch self {
        case .notLoaded: return "Модель ещё не загружена"
        case .unsupported(let s): return s
        }
    }
}

enum EngineFactory {
    static func make(_ info: ModelInfo) -> SpeechEngine {
        switch info.engine {
        case .whisper: return WhisperEngine(info: info)
        case .parakeet: return ParakeetEngine(info: info)
        case .apple:
            if #available(macOS 26.0, *) { return AppleDictationEngine(info: info) }
            return UnavailableEngine(info: info)
        }
    }

    /// Folder on disk that holds this model (nil for the built-in Apple model).
    static func storage(for info: ModelInfo) -> URL? {
        switch info.engine {
        case .whisper: return WhisperEngine.modelFolder(for: info)
        case .parakeet: return ParakeetEngine.modelFolder(for: info)
        case .apple: return nil
        }
    }

    static func isDownloaded(_ info: ModelInfo) -> Bool {
        switch info.engine {
        case .whisper: return WhisperEngine.isDownloaded(info)
        case .parakeet: return ParakeetEngine.isDownloaded(info)
        case .apple:
            if #available(macOS 26.0, *) { return AppleDictationEngine.cachedInstalled }
            return false
        }
    }

    static func delete(_ info: ModelInfo) throws {
        guard let url = storage(for: info), FileManager.default.fileExists(atPath: url.path) else { return }
        try FileManager.default.removeItem(at: url)
    }
}

// MARK: - Whisper (WhisperKit, CoreML)

final class WhisperEngine: SpeechEngine {
    let info: ModelInfo
    private var kit: WhisperKit?

    init(info: ModelInfo) { self.info = info }

    static var downloadBase: URL { Settings.modelsDirectory.appendingPathComponent("whisper", isDirectory: true) }

    static func modelFolder(for info: ModelInfo) -> URL {
        downloadBase
            .appendingPathComponent("models/argmaxinc/whisperkit-coreml", isDirectory: true)
            .appendingPathComponent(info.whisperVariant ?? "", isDirectory: true)
    }

    static func isDownloaded(_ info: ModelInfo) -> Bool {
        let folder = modelFolder(for: info)
        let fm = FileManager.default
        return ["AudioEncoder", "TextDecoder", "MelSpectrogram"].allSatisfy {
            fm.fileExists(atPath: folder.appendingPathComponent("\($0).mlmodelc/coremldata.bin").path)
        }
    }

    func prepare(progress: @escaping @Sendable (Double) -> Void) async throws {
        guard let variant = info.whisperVariant else { throw EngineError.notLoaded }
        let base = Self.downloadBase
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)

        var folder = Self.modelFolder(for: info)
        if !Self.isDownloaded(info) {
            folder = try await WhisperKit.download(variant: variant, downloadBase: base) { p in
                progress(p.fractionCompleted)
            }
        }
        progress(1)

        let config = WhisperKitConfig(
            model: variant,
            downloadBase: base,
            modelFolder: folder.path,
            tokenizerFolder: base,
            verbose: false,
            logLevel: .error,
            prewarm: false,
            load: true,
            download: false
        )
        kit = try await WhisperKit(config)
    }

    func transcribe(_ samples: [Float], language: String?, vocabulary: [String]) async throws -> String {
        guard let kit else { throw EngineError.notLoaded }
        var options = DecodingOptions(
            verbose: false,
            task: .transcribe,
            language: language,
            temperature: 0,
            temperatureFallbackCount: 3,
            usePrefillPrompt: true,
            detectLanguage: language == nil,
            skipSpecialTokens: true,
            withoutTimestamps: true,
            suppressBlank: true,
            chunkingStrategy: .vad
        )
        if !vocabulary.isEmpty, let tokenizer = kit.tokenizer {
            let prompt = " " + vocabulary.joined(separator: ", ") + "."
            options.promptTokens = tokenizer.encode(text: prompt)
                .filter { $0 < tokenizer.specialTokens.specialTokenBegin }
        }
        let results = try await kit.transcribe(audioArray: samples, decodeOptions: options)
        return results.map(\.text).joined(separator: " ")
    }
}

// MARK: - Parakeet (FluidAudio, Neural Engine)

final class ParakeetEngine: SpeechEngine {
    let info: ModelInfo
    private var manager: AsrManager?
    private var version: AsrModelVersion

    init(info: ModelInfo) {
        self.info = info
        self.version = Self.version(for: info)
    }

    static func version(for info: ModelInfo) -> AsrModelVersion {
        switch info.parakeetVersion {
        case "redux": return .redux
        case "v3": return .v3
        default: return .ultra
        }
    }

    static func modelFolder(for info: ModelInfo) -> URL {
        let v = version(for: info)
        return Settings.modelsDirectory
            .appendingPathComponent("parakeet", isDirectory: true)
            .appendingPathComponent(AsrModels.defaultCacheDirectory(for: v).lastPathComponent, isDirectory: true)
    }

    static func isDownloaded(_ info: ModelInfo) -> Bool {
        AsrModels.modelsExist(at: modelFolder(for: info), version: version(for: info))
    }

    func prepare(progress: @escaping @Sendable (Double) -> Void) async throws {
        let dir = Self.modelFolder(for: info)
        try FileManager.default.createDirectory(
            at: dir.deletingLastPathComponent(), withIntermediateDirectories: true)
        let models = try await AsrModels.downloadAndLoad(to: dir, version: version) { p in
            progress(p.fractionCompleted)
        }
        let manager = AsrManager(config: .default)
        try await manager.loadModels(models)
        self.manager = manager
    }

    func transcribe(_ samples: [Float], language: String?, vocabulary: [String]) async throws -> String {
        guard let manager else { throw EngineError.notLoaded }
        // Parakeet wants at least ~1 s of audio.
        var audio = samples
        if audio.count < 16_000 { audio += [Float](repeating: 0, count: 16_000 - audio.count) }
        var state = TdtDecoderState.make(decoderLayers: version.decoderLayers)
        // The language hint filters tokens by script: "ru" would force English terms into
        // Cyrillic ("тайп скрипт"), so Russian relies on auto-detection. "en" keeps output Latin.
        let hint: Language? = language == "en" ? .english : nil
        let result = try await manager.transcribe(audio, decoderState: &state, language: hint)
        return result.text
    }
}

// MARK: - Apple on-device dictation (Speech framework, macOS 26+)

@available(macOS 26.0, *)
final class AppleDictationEngine: SpeechEngine {
    let info: ModelInfo
    nonisolated(unsafe) static var cachedInstalled = false

    init(info: ModelInfo) { self.info = info }

    static func locale(for language: String?) -> Locale {
        if let language { return Locale(identifier: language == "ru" ? "ru_RU" : "en_US") }
        let prefersRussian = Locale.preferredLanguages.contains { $0.hasPrefix("ru") }
        return Locale(identifier: prefersRussian ? "ru_RU" : "en_US")
    }

    private func makeTranscriber(_ locale: Locale) -> DictationTranscriber {
        DictationTranscriber(
            locale: locale, contentHints: [], transcriptionOptions: [.punctuation],
            reportingOptions: [], attributeOptions: [])
    }

    private func ensureAssets(for locale: Locale, progress: (@Sendable (Double) -> Void)?) async throws {
        let transcriber = makeTranscriber(locale)
        if let request = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
            let poll = Task {
                while !Task.isCancelled {
                    progress?(request.progress.fractionCompleted)
                    try? await Task.sleep(for: .milliseconds(250))
                }
            }
            defer { poll.cancel() }
            try await request.downloadAndInstall()
        }
    }

    func prepare(progress: @escaping @Sendable (Double) -> Void) async throws {
        try await ensureAssets(for: Self.locale(for: Settings.shared.language.code), progress: progress)
        Self.cachedInstalled = true
        progress(1)
    }

    func transcribe(_ samples: [Float], language: String?, vocabulary: [String]) async throws -> String {
        let locale = Self.locale(for: language)
        try await ensureAssets(for: locale, progress: nil)

        let transcriber = makeTranscriber(locale)
        let analyzer = SpeechAnalyzer(modules: [transcriber])
        guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber]),
              let buffer = AudioConversion.buffer(from: samples, to: format)
        else { throw EngineError.unsupported("Не удалось подготовить звук для Apple Speech") }

        let collector = Task { () throws -> String in
            var parts: [String] = []
            for try await result in transcriber.results where result.isFinal {
                parts.append(String(result.text.characters))
            }
            return parts.joined(separator: " ")
        }

        let (stream, continuation) = AsyncStream<AnalyzerInput>.makeStream()
        try await analyzer.start(inputSequence: stream)
        continuation.yield(AnalyzerInput(buffer: buffer))
        continuation.finish()
        try await analyzer.finalizeAndFinishThroughEndOfInput()
        return try await collector.value
    }
}

final class UnavailableEngine: SpeechEngine {
    let info: ModelInfo
    init(info: ModelInfo) { self.info = info }
    func prepare(progress: @escaping @Sendable (Double) -> Void) async throws {
        throw EngineError.unsupported("Эта модель требует более новую macOS")
    }
    func transcribe(_ samples: [Float], language: String?, vocabulary: [String]) async throws -> String {
        throw EngineError.notLoaded
    }
}

// MARK: - Audio helpers

enum AudioConversion {
    static let whisperFormat = AVAudioFormat(
        commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false)!

    /// Converts 16 kHz mono float samples into a buffer of the requested format.
    static func buffer(from samples: [Float], to format: AVAudioFormat) -> AVAudioPCMBuffer? {
        guard let src = AVAudioPCMBuffer(pcmFormat: whisperFormat, frameCapacity: AVAudioFrameCount(samples.count))
        else { return nil }
        src.frameLength = AVAudioFrameCount(samples.count)
        samples.withUnsafeBufferPointer { ptr in
            src.floatChannelData![0].update(from: ptr.baseAddress!, count: samples.count)
        }
        if format == whisperFormat { return src }
        guard let converter = AVAudioConverter(from: whisperFormat, to: format) else { return nil }
        let ratio = format.sampleRate / whisperFormat.sampleRate
        let capacity = AVAudioFrameCount(Double(samples.count) * ratio) + 1024
        guard let out = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity) else { return nil }
        var fed = false
        var error: NSError?
        converter.convert(to: out, error: &error) { _, status in
            if fed {
                status.pointee = .endOfStream
                return nil
            }
            fed = true
            status.pointee = .haveData
            return src
        }
        return error == nil ? out : nil
    }

    /// Reads any audio file and returns 16 kHz mono float samples.
    static func load(url: URL) throws -> [Float] {
        let file = try AVAudioFile(forReading: url)
        let inFormat = file.processingFormat
        guard let inBuffer = AVAudioPCMBuffer(pcmFormat: inFormat, frameCapacity: AVAudioFrameCount(file.length))
        else { return [] }
        try file.read(into: inBuffer)
        guard let converter = AVAudioConverter(from: inFormat, to: whisperFormat) else { return [] }
        converter.downmix = true
        let capacity = AVAudioFrameCount(Double(inBuffer.frameLength) * 16_000 / inFormat.sampleRate) + 1024
        guard let out = AVAudioPCMBuffer(pcmFormat: whisperFormat, frameCapacity: capacity) else { return [] }
        var fed = false
        var error: NSError?
        converter.convert(to: out, error: &error) { _, status in
            if fed {
                status.pointee = .endOfStream
                return nil
            }
            fed = true
            status.pointee = .haveData
            return inBuffer
        }
        if let error { throw error }
        return Array(UnsafeBufferPointer(start: out.floatChannelData![0], count: Int(out.frameLength)))
    }
}
