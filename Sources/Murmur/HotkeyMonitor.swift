import AppKit
import CoreGraphics

/// Watches modifier keys system-wide through a CGEvent tap (needs Accessibility access).
/// The tap lives on its own high-priority thread: an active tap on the main thread would
/// delay every keystroke on the Mac whenever the UI is busy.
final class HotkeyMonitor: @unchecked Sendable {
    /// Callbacks are delivered on the main thread.
    var onPress: (() -> Void)?
    var onRelease: (() -> Void)?
    /// Any non-modifier key pressed while the hotkey is held.
    var onOtherKey: (() -> Void)?
    /// Escape pressed while `swallowEscape` is on (the key is not passed to the app).
    var onEscape: (() -> Void)?

    private let lock = NSLock()
    private var _preset: HotkeyPreset = .fnOption
    private var _swallowEscape = false
    private var isDown = false // tap thread + lock

    private var tap: CFMachPort?
    private(set) var isRunning = false

    var preset: HotkeyPreset {
        get { lock.withLock { _preset } }
        set { lock.withLock { _preset = newValue; isDown = false } }
    }

    var swallowEscape: Bool {
        get { lock.withLock { _swallowEscape } }
        set { lock.withLock { _swallowEscape = newValue } }
    }

    @discardableResult
    func start() -> Bool {
        guard !isRunning else { return true }
        let mask = (1 << CGEventType.flagsChanged.rawValue) | (1 << CGEventType.keyDown.rawValue)
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: CGEventMask(mask),
            callback: hotkeyTapCallback,
            userInfo: Unmanaged.passUnretained(self).toOpaque()
        ) else { return false }
        self.tap = tap

        let thread = Thread {
            let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
            CFRunLoopAddSource(CFRunLoopGetCurrent(), source, .commonModes)
            CGEvent.tapEnable(tap: tap, enable: true)
            CFRunLoopRun()
        }
        thread.name = "dev.murmur.hotkey"
        thread.qualityOfService = .userInteractive
        thread.start()
        isRunning = true
        return true
    }

    fileprivate func handle(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        switch type {
        case .tapDisabledByTimeout, .tapDisabledByUserInput:
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }

        case .flagsChanged:
            let flags = event.flags
            let transition: Bool? = lock.withLock {
                if !isDown, _preset.matchesStart(flags) {
                    isDown = true
                    return true
                }
                if isDown, !_preset.stillHeld(flags) {
                    isDown = false
                    return false
                }
                return nil
            }
            if let pressed = transition {
                DispatchQueue.main.async { pressed ? self.onPress?() : self.onRelease?() }
            }

        case .keyDown:
            let keyCode = event.getIntegerValueField(.keyboardEventKeycode)
            let (swallow, held) = lock.withLock { (_swallowEscape, isDown) }
            if keyCode == 53, swallow {
                DispatchQueue.main.async { self.onEscape?() }
                return nil
            }
            if held {
                DispatchQueue.main.async { self.onOtherKey?() }
            }

        default:
            break
        }
        return Unmanaged.passUnretained(event)
    }
}

private func hotkeyTapCallback(
    proxy: CGEventTapProxy, type: CGEventType, event: CGEvent, refcon: UnsafeMutableRawPointer?
) -> Unmanaged<CGEvent>? {
    guard let refcon else { return Unmanaged.passUnretained(event) }
    let monitor = Unmanaged<HotkeyMonitor>.fromOpaque(refcon).takeUnretainedValue()
    return monitor.handle(type: type, event: event)
}
