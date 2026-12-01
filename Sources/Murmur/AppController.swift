import AVFoundation
import AppKit
import ApplicationServices
import ServiceManagement
import SwiftUI

@MainActor
final class AppController: NSObject, NSApplicationDelegate, NSMenuDelegate {
    /// Hotkey gestures:
    /// - hold: records while held, transcribes on release;
    /// - double tap: hands-free, a single tap (or ✓) finishes, Esc (or ✕) cancels.
    enum Phase: Equatable {
        case idle
        case holding            // first press, still down
        case awaitingSecondTap  // short first press released, waiting for the second tap
        case arming             // second press is down
        case handsFree
        case transcribing

        var isRecording: Bool {
            switch self {
            case .holding, .awaitingSecondTap, .arming, .handsFree: return true
            case .idle, .transcribing: return false
            }
        }
    }

    enum EngineState: Equatable {
        case idle
        case downloading(Double)
        case loading
        case ready
        case failed(String)
    }

    private let holdThreshold: TimeInterval = 0.3
    private let doubleTapWindow: TimeInterval = 0.35

    private let settings = Settings.shared
    private let recorder = AudioRecorder()
    private let hotkey = HotkeyMonitor()
    private var overlay: OverlayController!

    private var statusItem: NSStatusItem!
    private weak var statusLine: NSMenuItem?

    private var phase: Phase = .idle {
        didSet {
            hotkey.swallowEscape = phase != .idle
            refreshIcon()
        }
    }
    private var engineState: EngineState = .idle {
        didSet {
            refreshIcon()
            refreshStatusLine()
            if case .downloading(let p) = engineState { overlay?.setProgress(p) } else { overlay?.setProgress(nil) }
        }
    }
    private var engine: SpeechEngine?
    private var loadTask: Task<Void, Never>?
    private var loadingModelID: String?

    private var pressStart = Date()
    private var session = UUID()
    private var tapTimer: Timer?
    private var maxDurationTimer: Timer?
    private var accessibilityTimer: Timer?
    private var recent: [String] = []
    private var lastError: String?
    private var vocabularyWindow: NSWindow?

    // MARK: Lifecycle

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.button?.imagePosition = .imageLeading
        statusItem.menu = makeMenu()

        overlay = OverlayController(meter: recorder.meter, alwaysVisible: settings.showPill)
        overlay.model.style = VisualStyle(rawValue: settings.visualStyle) ?? .bars
        overlay.model.onCancel = { [weak self] in self?.cancel() }
        overlay.model.onConfirm = { [weak self] in self?.finishRecording() }
        overlay.onClick = { [weak self] in self?.pillClicked() }
        overlay.menuProvider = { [weak self] in self?.makeMenu() }

        hotkey.preset = settings.hotkey
        hotkey.onPress = { [weak self] in self?.hotkeyPressed() }
        hotkey.onRelease = { [weak self] in self?.hotkeyReleased() }
        hotkey.onOtherKey = { [weak self] in self?.otherKeyWhileHeld() }
        hotkey.onEscape = { [weak self] in self?.cancel() }

        recorder.setDevice(uid: settings.micUID)
        startHotkeyWhenTrusted(prompt: true)
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .audio) { [recorder] granted in
                if granted { recorder.prewarm() }
            }
        case .authorized:
            recorder.prewarm()
        default:
            break
        }
        loadSelectedModel()
        refreshIcon()
    }

    // MARK: Permissions

    private func startHotkeyWhenTrusted(prompt: Bool) {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: prompt] as CFDictionary
        if AXIsProcessTrustedWithOptions(options), hotkey.start() {
            accessibilityTimer?.invalidate()
            accessibilityTimer = nil
            refreshIcon()
            return
        }
        guard accessibilityTimer == nil else { return }
        accessibilityTimer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, AXIsProcessTrusted(), self.hotkey.start() else { return }
                self.accessibilityTimer?.invalidate()
                self.accessibilityTimer = nil
                self.refreshIcon()
                self.refreshStatusLine()
            }
        }
    }

    // MARK: Hotkey gestures

    private func hotkeyPressed() {
        switch phase {
        case .idle:
            beginRecording(as: .holding)
        case .awaitingSecondTap:
            tapTimer?.invalidate()
            pressStart = Date()
            phase = .arming
            overlay.set(mode: .recording, buttons: true)
        case .handsFree:
            finishRecording()
        case .holding, .arming, .transcribing:
            break
        }
    }

    private func hotkeyReleased() {
        let held = Date().timeIntervalSince(pressStart)
        switch phase {
        case .holding:
            if held >= holdThreshold {
                finishRecording()
            } else {
                // Short tap: hands-free only if a second tap follows quickly.
                phase = .awaitingSecondTap
                tapTimer?.invalidate()
                tapTimer = Timer.scheduledTimer(withTimeInterval: doubleTapWindow, repeats: false) { [weak self] _ in
                    MainActor.assumeIsolated {
                        if self?.phase == .awaitingSecondTap { self?.cancel() }
                    }
                }
            }
        case .arming:
            // Second press held down long: treat it as a normal hold.
            if held >= holdThreshold { finishRecording() } else { phase = .handsFree }
        default:
            break
        }
    }

    private func otherKeyWhileHeld() {
        // Fn+⌥+something right after pressing is a keyboard shortcut, not dictation.
        if phase == .holding, Date().timeIntervalSince(pressStart) < 1.0 {
            cancel()
        }
    }

    private func pillClicked() {
        switch phase {
        case .idle: beginRecording(as: .handsFree)
        case .handsFree, .arming: finishRecording()
        default: break
        }
    }

    // MARK: Recording

    private func beginRecording(as initial: Phase) {
        switch engineState {
        case .failed(let message):
            lastError = message
            overlay.shake()
            NSSound.beep()
            return
        case .downloading:
            overlay.shake() // progress is visible inside the pill and next to the menu bar icon
            return
        default:
            break
        }
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: break
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .audio) { _ in }
            return
        default:
            showMicrophoneAlert()
            return
        }

        let current = UUID()
        session = current
        pressStart = Date()
        phase = initial
        overlay.set(mode: .recording, buttons: initial == .handsFree)
        play("Tink")

        recorder.start { [weak self] error in
            guard let error else { return }
            DispatchQueue.main.async {
                guard let self, self.session == current else { return }
                self.lastError = error.localizedDescription
                self.cancel()
                self.overlay.shake()
            }
        }

        maxDurationTimer?.invalidate()
        maxDurationTimer = Timer.scheduledTimer(withTimeInterval: 600, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.finishRecording() }
        }
    }

    private func finishRecording() {
        guard phase.isRecording else { return }
        tapTimer?.invalidate()
        maxDurationTimer?.invalidate()
        phase = .transcribing
        overlay.set(mode: .transcribing)
        play("Pop")

        let current = session
        let language = settings.language.code
        let vocabulary = settings.vocabularyWords
        recorder.stop { [weak self] samples in
            Task { @MainActor in
                await self?.transcribe(samples, session: current, language: language, vocabulary: vocabulary)
            }
        }
    }

    private func transcribe(_ samples: [Float], session current: UUID, language: String?, vocabulary: [String]) async {
        defer {
            if session == current {
                phase = .idle
                overlay.set(mode: .idle)
            }
        }
        guard session == current, samples.count > 16_000 / 4, SpeechCheck.containsSpeech(samples) else { return }
        do {
            let engine = try await readyEngine()
            let started = Date()
            let raw = try await engine.transcribe(samples, language: language, vocabulary: vocabulary)
            guard session == current else { return } // cancelled meanwhile
            NSLog("Murmur: %.1fs audio → %.2fs (%@)", Double(samples.count) / 16_000,
                  Date().timeIntervalSince(started), engine.info.title)
            let text = TextCleanup.clean(raw)
            guard !text.isEmpty else { return }
            remember(text)
            insert(settings.trailingSpace ? text + " " : text)
        } catch {
            guard session == current else { return }
            lastError = error.localizedDescription
            overlay.shake()
        }
    }

    private func cancel() {
        guard phase != .idle else { return }
        session = UUID()
        tapTimer?.invalidate()
        maxDurationTimer?.invalidate()
        if phase.isRecording { recorder.cancel() }
        phase = .idle
        overlay.set(mode: .idle)
    }

    private func insert(_ text: String) {
        if AXIsProcessTrusted() {
            Paster.paste(text)
        } else {
            Paster.copy(text)
            lastError = "Нет доступа к Универсальному доступу — текст скопирован, вставь ⌘V"
            NSSound.beep()
        }
    }

    private func remember(_ text: String) {
        recent.removeAll { $0 == text }
        recent.insert(text, at: 0)
        if recent.count > 8 { recent.removeLast() }
        lastError = nil
    }

    private func play(_ name: String) {
        guard settings.sounds, let sound = NSSound(named: NSSound.Name(name)) else { return }
        sound.volume = 0.25
        sound.play()
    }

    // MARK: Models

    private func loadSelectedModel() {
        loadTask?.cancel()
        let info = ModelInfo.find(settings.modelID)
        engine = nil // free the previous model's memory
        loadingModelID = info.id
        let wasDownloaded = EngineFactory.isDownloaded(info)
        engineState = wasDownloaded ? .loading : .downloading(0)

        let candidate = EngineFactory.make(info)
        loadTask = Task { @MainActor [weak self] in
            do {
                try await candidate.prepare { fraction in
                    Task { @MainActor in
                        guard let self, self.loadingModelID == info.id, !wasDownloaded else { return }
                        self.engineState = fraction < 1 ? .downloading(fraction) : .loading
                    }
                }
                // Warm-up pass: the first inference on the Neural Engine is several times slower.
                if info.engine != .apple {
                    _ = try? await candidate.transcribe(
                        [Float](repeating: 0, count: 16_000), language: nil, vocabulary: [])
                }
                guard let self, self.loadingModelID == info.id else { return }
                self.engine = candidate
                self.engineState = .ready
            } catch {
                guard let self, self.loadingModelID == info.id, !Task.isCancelled else { return }
                NSLog("Murmur: failed to load %@: %@", info.id, String(describing: error))
                self.engineState = .failed(error.localizedDescription)
            }
        }
    }

    /// Waits for the current model to finish loading.
    private func readyEngine() async throws -> SpeechEngine {
        while true {
            if let engine, engineState == .ready { return engine }
            if case .failed(let message) = engineState { throw EngineError.unsupported(message) }
            try await Task.sleep(for: .milliseconds(50))
        }
    }

    // MARK: Menu bar

    private func refreshIcon() {
        guard let button = statusItem?.button else { return }
        let symbol: String
        var title = ""
        if !hotkey.isRunning {
            symbol = "exclamationmark.triangle"
        } else if phase.isRecording {
            symbol = "waveform.circle.fill"
        } else if phase == .transcribing {
            symbol = "ellipsis.circle"
        } else {
            switch engineState {
            case .downloading(let p):
                symbol = "arrow.down.circle"
                title = " \(Int(p * 100))%"
            case .loading: symbol = "hourglass"
            case .failed: symbol = "exclamationmark.triangle"
            default: symbol = "waveform"
            }
        }
        let image = NSImage(systemSymbolName: symbol, accessibilityDescription: "Murmur")
        image?.isTemplate = true
        button.image = image
        button.title = title
    }

    private var statusText: String {
        if !hotkey.isRunning { return "⚠︎ Нужен доступ: Универсальный доступ" }
        let name = ModelInfo.find(settings.modelID).title
        switch engineState {
        case .idle: return name
        case .downloading(let p): return "Скачиваю \(name)… \(Int(p * 100))%"
        case .loading: return "Загружаю \(name)…"
        case .ready: return "Готово · \(name)"
        case .failed(let message): return "Ошибка: \(message)"
        }
    }

    private func refreshStatusLine() {
        statusLine?.title = statusText
    }

    private func makeMenu() -> NSMenu {
        let menu = NSMenu()
        menu.delegate = self
        return menu
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()

        let status = NSMenuItem(title: statusText, action: nil, keyEquivalent: "")
        status.isEnabled = false
        menu.addItem(status)
        statusLine = status

        let key = settings.hotkey.short
        for line in ["Держи \(key) — говори, отпусти — вставка", "Дважды \(key) — без рук · Esc — отмена"] {
            let hint = NSMenuItem(title: line, action: nil, keyEquivalent: "")
            hint.isEnabled = false
            menu.addItem(hint)
        }

        if let lastError {
            let item = NSMenuItem(title: "⚠︎ \(lastError)", action: nil, keyEquivalent: "")
            item.isEnabled = false
            menu.addItem(item)
        }

        if !hotkey.isRunning {
            menu.addItem(.separator())
            menu.addItem(item("Открыть настройки Универсального доступа…", #selector(openAccessibility)))
        }

        if !recent.isEmpty {
            menu.addItem(.separator())
            let header = NSMenuItem(title: "Недавнее (клик — скопировать)", action: nil, keyEquivalent: "")
            header.isEnabled = false
            menu.addItem(header)
            for text in recent.prefix(5) {
                let short = text.count > 60 ? String(text.prefix(60)) + "…" : text
                let entry = item(short, #selector(copyRecent(_:)))
                entry.representedObject = text
                menu.addItem(entry)
            }
        }

        menu.addItem(.separator())
        menu.addItem(submenu("Модель", modelMenu()))
        menu.addItem(submenu("Микрофон", microphoneMenu()))
        menu.addItem(submenu("Язык", choiceMenu(
            DictationLanguage.allCases, current: settings.language, title: \.title,
            action: #selector(selectLanguage(_:)))))
        menu.addItem(submenu("Горячая клавиша", choiceMenu(
            HotkeyPreset.allCases, current: settings.hotkey, title: \.title,
            action: #selector(selectHotkey(_:)))))
        menu.addItem(item("Словарь…", #selector(openVocabulary)))

        menu.addItem(.separator())
        menu.addItem(submenu("Визуализация", choiceMenu(
            VisualStyle.allCases, current: overlay.model.style, title: \.title,
            action: #selector(selectVisualStyle(_:)))))
        menu.addItem(toggle("Показывать плашку", settings.showPill, #selector(toggleShowPill)))
        menu.addItem(toggle("Звуки", settings.sounds, #selector(toggleSounds)))
        menu.addItem(toggle("Пробел после вставки", settings.trailingSpace, #selector(toggleTrailingSpace)))
        menu.addItem(toggle("Запускать при входе", SMAppService.mainApp.status == .enabled,
                            #selector(toggleLaunchAtLogin)))

        menu.addItem(.separator())
        menu.addItem(item("Выйти", #selector(quit), key: "q"))
    }

    private func microphoneMenu() -> NSMenu {
        let menu = NSMenu()
        let devices = AudioDevices.inputs()
        let defaultID = AudioDevices.defaultInputID()
        let defaultName = devices.first { $0.id == defaultID }?.name

        let system = item(
            "Как в системе" + (defaultName.map { " (\($0))" } ?? ""), #selector(selectMicrophone(_:)))
        system.representedObject = ""
        system.state = settings.micUID == nil ? .on : .off
        menu.addItem(system)
        menu.addItem(.separator())

        for device in devices {
            let entry = item(device.name, #selector(selectMicrophone(_:)))
            entry.representedObject = device.uid
            entry.state = device.uid == settings.micUID ? .on : .off
            menu.addItem(entry)
        }
        if let uid = settings.micUID, !devices.contains(where: { $0.uid == uid }) {
            let missing = NSMenuItem(
                title: "\(settings.micName ?? "Выбранный микрофон") — не подключён, пишу с системного",
                action: nil, keyEquivalent: "")
            missing.state = .mixed
            missing.isEnabled = false
            menu.addItem(missing)
        }
        return menu
    }

    private func modelMenu() -> NSMenu {
        let menu = NSMenu()
        for info in ModelInfo.catalog {
            let downloaded = EngineFactory.isDownloaded(info)
            let entry = item(info.title, #selector(selectModel(_:)))
            entry.representedObject = info.id
            entry.state = info.id == settings.modelID ? .on : .off
            entry.isEnabled = info.isSupportedOnThisMac
            var details = "\(info.size) · \(info.note)"
            if info.engine != .apple { details += downloaded ? " · ✓ скачана" : " · скачается при выборе" }
            if !info.isSupportedOnThisMac { details = "нужна macOS \(info.minimumOS)+" }
            entry.toolTip = details
            if #available(macOS 14.4, *) { entry.subtitle = details }
            menu.addItem(entry)
        }

        let removable = ModelInfo.catalog.filter {
            $0.engine != .apple && $0.id != settings.modelID && EngineFactory.isDownloaded($0)
        }
        menu.addItem(.separator())
        if !removable.isEmpty {
            let delete = NSMenu()
            for info in removable {
                let entry = item("\(info.title) (\(info.size))", #selector(deleteModel(_:)))
                entry.representedObject = info.id
                delete.addItem(entry)
            }
            menu.addItem(submenu("Удалить скачанную", delete))
        }
        menu.addItem(item("Показать папку с моделями", #selector(revealModels)))
        return menu
    }

    private func choiceMenu<T: Equatable & RawRepresentable>(
        _ options: [T], current: T, title: KeyPath<T, String>, action: Selector
    ) -> NSMenu where T.RawValue == String {
        let menu = NSMenu()
        for option in options {
            let entry = item(option[keyPath: title], action)
            entry.representedObject = option.rawValue
            entry.state = option == current ? .on : .off
            menu.addItem(entry)
        }
        return menu
    }

    private func item(_ title: String, _ action: Selector, key: String = "") -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.target = self
        return item
    }

    private func toggle(_ title: String, _ on: Bool, _ action: Selector) -> NSMenuItem {
        let entry = item(title, action)
        entry.state = on ? .on : .off
        return entry
    }

    private func submenu(_ title: String, _ menu: NSMenu) -> NSMenuItem {
        let entry = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        entry.submenu = menu
        return entry
    }

    // MARK: Menu actions

    @objc private func selectModel(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        if id == settings.modelID, engineState == .ready { return }
        settings.modelID = id
        lastError = nil
        loadSelectedModel()
    }

    @objc private func selectMicrophone(_ sender: NSMenuItem) {
        guard let uid = sender.representedObject as? String else { return }
        if uid.isEmpty {
            settings.micUID = nil
            settings.micName = nil
        } else {
            settings.micUID = uid
            settings.micName = sender.title
        }
        recorder.setDevice(uid: settings.micUID)
    }

    @objc private func deleteModel(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        let info = ModelInfo.find(id)
        let alert = NSAlert()
        alert.messageText = "Удалить \(info.title)?"
        alert.informativeText = "Освободится около \(info.size). Её можно будет скачать заново."
        alert.addButton(withTitle: "Удалить")
        alert.addButton(withTitle: "Отмена")
        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        do { try EngineFactory.delete(info) } catch { lastError = error.localizedDescription }
    }

    @objc private func revealModels() {
        let url = Settings.modelsDirectory
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    @objc private func selectLanguage(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let lang = DictationLanguage(rawValue: raw) else { return }
        settings.language = lang
        if ModelInfo.find(settings.modelID).engine == .apple { loadSelectedModel() }
    }

    @objc private func selectHotkey(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let preset = HotkeyPreset(rawValue: raw) else { return }
        settings.hotkey = preset
        hotkey.preset = preset
    }

    @objc private func copyRecent(_ sender: NSMenuItem) {
        guard let text = sender.representedObject as? String else { return }
        Paster.copy(text)
    }

    @objc private func selectVisualStyle(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let style = VisualStyle(rawValue: raw) else { return }
        settings.visualStyle = raw
        withAnimation(.easeInOut(duration: 0.2)) { overlay.model.style = style }
    }

    @objc private func toggleShowPill() {
        settings.showPill.toggle()
        overlay.alwaysVisible = settings.showPill
    }

    @objc private func toggleSounds() { settings.sounds.toggle() }
    @objc private func toggleTrailingSpace() { settings.trailingSpace.toggle() }

    @objc private func toggleLaunchAtLogin() {
        do {
            if SMAppService.mainApp.status == .enabled {
                try SMAppService.mainApp.unregister()
            } else {
                try SMAppService.mainApp.register()
            }
        } catch {
            lastError = "Автозапуск: \(error.localizedDescription)"
        }
    }

    @objc private func openAccessibility() {
        startHotkeyWhenTrusted(prompt: true)
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
    }

    @objc private func openVocabulary() {
        if vocabularyWindow == nil {
            let window = NSWindow(contentViewController: NSHostingController(rootView: VocabularyView()))
            window.title = "Словарь"
            window.styleMask = [.titled, .closable]
            window.isReleasedWhenClosed = false
            window.center()
            vocabularyWindow = window
        }
        NSApp.activate(ignoringOtherApps: true)
        vocabularyWindow?.makeKeyAndOrderFront(nil)
    }

    @objc private func quit() { NSApp.terminate(nil) }

    private func showMicrophoneAlert() {
        let alert = NSAlert()
        alert.messageText = "Нет доступа к микрофону"
        alert.informativeText = "Разреши Murmur доступ к микрофону в Системных настройках → Конфиденциальность → Микрофон."
        alert.addButton(withTitle: "Открыть настройки")
        alert.addButton(withTitle: "Отмена")
        NSApp.activate(ignoringOtherApps: true)
        if alert.runModal() == .alertFirstButtonReturn {
            NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone")!)
        }
    }
}

private struct VocabularyView: View {
    @State private var text = Settings.shared.vocabulary

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Имена, термины, бренды — через запятую или с новой строки. Whisper будет писать их так, как здесь. На Parakeet и Apple словарь не влияет.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            TextEditor(text: $text)
                .font(.body)
                .scrollContentBackground(.hidden)
                .padding(6)
                .background(RoundedRectangle(cornerRadius: 6).fill(Color(nsColor: .textBackgroundColor)))
                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color.secondary.opacity(0.25)))
        }
        .padding(16)
        .frame(width: 420, height: 280)
        .onChange(of: text) { _, newValue in Settings.shared.vocabulary = newValue }
    }
}
