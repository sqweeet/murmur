import AppKit
import CoreGraphics
import Foundation

// MARK: - Model catalog

enum EngineKind: String {
    case whisper, parakeet, apple
}

struct ModelInfo: Identifiable, Equatable {
    let id: String
    let engine: EngineKind
    let title: String
    let size: String
    let note: String
    /// WhisperKit variant folder name on Hugging Face (argmaxinc/whisperkit-coreml).
    var whisperVariant: String? = nil
    /// FluidAudio Parakeet version key.
    var parakeetVersion: String? = nil
    var minimumOS: Int = 14

    var isSupportedOnThisMac: Bool {
        ProcessInfo.processInfo.isOperatingSystemAtLeast(
            OperatingSystemVersion(majorVersion: minimumOS, minorVersion: 0, patchVersion: 0))
    }

    static let catalog: [ModelInfo] = [
        ModelInfo(
            id: "parakeet-ultra", engine: .parakeet, title: "Parakeet Ultra", size: "630 МБ",
            note: "самая быстрая и точная, рекомендую", parakeetVersion: "ultra"),
        ModelInfo(
            id: "parakeet-redux", engine: .parakeet, title: "Parakeet Redux", size: "220 МБ",
            note: "маленькая, чуть менее точная", parakeetVersion: "redux", minimumOS: 15),
        ModelInfo(
            id: "whisper-turbo", engine: .whisper, title: "Whisper Large v3 Turbo", size: "630 МБ",
            note: "точная, учитывает словарь, но медленнее (~1 с)",
            whisperVariant: "openai_whisper-large-v3-v20240930_turbo_632MB"),
        ModelInfo(
            id: "whisper-small", engine: .whisper, title: "Whisper Small", size: "220 МБ",
            note: "маленькая, точность пониже", whisperVariant: "openai_whisper-small_216MB"),
        ModelInfo(
            id: "apple", engine: .apple, title: "Apple Dictation", size: "встроенная",
            note: "без скачивания, но в русском без пунктуации", minimumOS: 26),
    ]

    static let defaultID = "parakeet-ultra"

    static func find(_ id: String) -> ModelInfo {
        catalog.first { $0.id == id } ?? catalog.first { $0.id == defaultID }!
    }
}

// MARK: - Language

enum DictationLanguage: String, CaseIterable {
    case auto, ru, en

    var title: String {
        switch self {
        case .auto: return "Авто"
        case .ru: return "Русский"
        case .en: return "English"
        }
    }

    /// ISO code passed to the engines, nil means "detect".
    var code: String? { self == .auto ? nil : rawValue }
}

// MARK: - Hotkey

enum HotkeyPreset: String, CaseIterable {
    case fnOption, fn, rightOption, rightCommand

    var title: String {
        switch self {
        case .fnOption: return "Fn + ⌥ Option"
        case .fn: return "Fn (🌐)"
        case .rightOption: return "Правый ⌥ Option"
        case .rightCommand: return "Правый ⌘ Command"
        }
    }

    var short: String {
        switch self {
        case .fnOption: return "Fn+⌥"
        case .fn: return "Fn"
        case .rightOption: return "правый ⌥"
        case .rightCommand: return "правый ⌘"
        }
    }

    // Device-dependent modifier bits from IOKit's NX_DEVICE* masks.
    private static let rightOptionBit: UInt64 = 0x40
    private static let rightCommandBit: UInt64 = 0x10

    /// True when exactly this hotkey is being pressed (used to start).
    func matchesStart(_ f: CGEventFlags) -> Bool {
        let fn = f.contains(.maskSecondaryFn)
        let opt = f.contains(.maskAlternate)
        let cmd = f.contains(.maskCommand)
        let ctrl = f.contains(.maskControl)
        let shift = f.contains(.maskShift)
        switch self {
        case .fnOption: return fn && opt && !cmd && !ctrl
        case .fn: return fn && !opt && !cmd && !ctrl && !shift
        case .rightOption: return f.rawValue & Self.rightOptionBit != 0 && !cmd && !ctrl
        case .rightCommand: return f.rawValue & Self.rightCommandBit != 0 && !opt && !ctrl
        }
    }

    /// True while the required keys are still down (extra modifiers are ignored).
    func stillHeld(_ f: CGEventFlags) -> Bool {
        switch self {
        case .fnOption: return f.contains(.maskSecondaryFn) && f.contains(.maskAlternate)
        case .fn: return f.contains(.maskSecondaryFn)
        case .rightOption: return f.rawValue & Self.rightOptionBit != 0
        case .rightCommand: return f.rawValue & Self.rightCommandBit != 0
        }
    }
}

// MARK: - Persisted settings

final class Settings {
    static let shared = Settings()
    private let d = UserDefaults.standard

    private init() {
        d.register(defaults: [
            "modelID": ModelInfo.defaultID,
            "language": DictationLanguage.auto.rawValue,
            "hotkey": HotkeyPreset.fnOption.rawValue,
            "sounds": true,
            "trailingSpace": true,
            "vocabulary": "",
            "showPill": true,
            "pillEdge": "bottom",
            "pillAlong": 0.5,
            "visualStyle": "bars",
        ])
    }

    var modelID: String {
        get { d.string(forKey: "modelID") ?? ModelInfo.defaultID }
        set { d.set(newValue, forKey: "modelID") }
    }

    var language: DictationLanguage {
        get { DictationLanguage(rawValue: d.string(forKey: "language") ?? "") ?? .auto }
        set { d.set(newValue.rawValue, forKey: "language") }
    }

    var hotkey: HotkeyPreset {
        get { HotkeyPreset(rawValue: d.string(forKey: "hotkey") ?? "") ?? .fnOption }
        set { d.set(newValue.rawValue, forKey: "hotkey") }
    }

    var sounds: Bool {
        get { d.bool(forKey: "sounds") }
        set { d.set(newValue, forKey: "sounds") }
    }

    var trailingSpace: Bool {
        get { d.bool(forKey: "trailingSpace") }
        set { d.set(newValue, forKey: "trailingSpace") }
    }

    var vocabulary: String {
        get { d.string(forKey: "vocabulary") ?? "" }
        set { d.set(newValue, forKey: "vocabulary") }
    }

    var vocabularyWords: [String] {
        vocabulary
            .components(separatedBy: CharacterSet(charactersIn: ",\n;"))
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }

    /// Core Audio UID of the chosen microphone, nil = follow the system default.
    var micUID: String? {
        get { d.string(forKey: "micUID") }
        set { d.set(newValue, forKey: "micUID") }
    }

    var micName: String? {
        get { d.string(forKey: "micName") }
        set { d.set(newValue, forKey: "micName") }
    }

    var visualStyle: String {
        get { d.string(forKey: "visualStyle") ?? "bars" }
        set { d.set(newValue, forKey: "visualStyle") }
    }

    var showPill: Bool {
        get { d.bool(forKey: "showPill") }
        set { d.set(newValue, forKey: "showPill") }
    }

    var pillEdge: String {
        get { d.string(forKey: "pillEdge") ?? "bottom" }
        set { d.set(newValue, forKey: "pillEdge") }
    }

    /// Position along the docked edge, 0...1.
    var pillAlong: Double {
        get { d.double(forKey: "pillAlong") }
        set { d.set(newValue, forKey: "pillAlong") }
    }

    var pillScreen: UInt32? {
        get { (d.object(forKey: "pillScreen") as? NSNumber)?.uint32Value }
        set { d.set(newValue.map { NSNumber(value: $0) }, forKey: "pillScreen") }
    }

    static var modelsDirectory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("Murmur/Models", isDirectory: true)
    }
}
