import AVFoundation
import AppKit
import ObjCSupport

/// Developer helpers, e.g.:
///   Murmur --transcribe speech.wav --model whisper-turbo --lang ru
///   Murmur --render-overlay overlay.png
enum CLI {
    static func value(after flag: String, in args: [String]) -> String? {
        guard let i = args.firstIndex(of: flag), i + 1 < args.count else { return nil }
        return args[i + 1]
    }

    @MainActor
    static func transcribe(_ args: [String]) async -> Int32 {
        guard let path = value(after: "--transcribe", in: args) else { return 2 }
        let info = ModelInfo.find(value(after: "--model", in: args) ?? ModelInfo.defaultID)
        let language = value(after: "--lang", in: args)
        let repeats = Int(value(after: "--repeat", in: args) ?? "") ?? 1
        do {
            let samples = try AudioConversion.load(url: URL(fileURLWithPath: path))
            print("model: \(info.title) · audio: \(String(format: "%.1f", Double(samples.count) / 16_000)) s")
            let engine = EngineFactory.make(info)
            var t = Date()
            try await engine.prepare { p in
                let pct = Int(p * 100)
                if pct % 10 == 0 { print("  progress \(pct)%") }
            }
            print("load: \(String(format: "%.2f", Date().timeIntervalSince(t))) s")
            for _ in 0..<repeats {
                t = Date()
                let raw = try await engine.transcribe(samples, language: language, vocabulary: Settings.shared.vocabularyWords)
                print("transcribe: \(String(format: "%.3f", Date().timeIntervalSince(t))) s")
                print("text: \(TextCleanup.clean(raw))")
            }
            return 0
        } catch {
            print("error: \(error)")
            return 1
        }
    }
}

let arguments = CommandLine.arguments

if arguments.contains("--transcribe") {
    Task { @MainActor in exit(await CLI.transcribe(arguments)) }
    RunLoop.main.run()
} else if arguments.contains("--showcase") {
    MainActor.assumeIsolated { Showcase.run() }
} else if arguments.contains("--mic-test") {
    MicTest.run(seconds: Double(CLI.value(after: "--mic-test", in: arguments) ?? "") ?? 2,
                out: CLI.value(after: "--out", in: arguments))
} else if let out = CLI.value(after: "--render-overlay", in: arguments) {
    MainActor.assumeIsolated {
        do {
            try OverlaySnapshot.render(to: URL(fileURLWithPath: out))
            exit(0)
        } catch {
            print("error: \(error)")
            exit(1)
        }
    }
} else {
    let app = NSApplication.shared
    let controller = MainActor.assumeIsolated { AppController() }
    app.delegate = controller
    app.setActivationPolicy(.accessory)
    app.run()
}
