import AppKit
import SwiftUI

// MARK: - State

enum DockEdge: String {
    case bottom, top, left, right

    var isHorizontal: Bool { self == .bottom || self == .top }

    var alignment: Alignment {
        switch self {
        case .bottom: return .bottom
        case .top: return .top
        case .left: return .leading
        case .right: return .trailing
        }
    }
}

/// Shared animation curves. `MURMUR_SLOWMO=6` slows everything down for inspection.
enum Motion {
    static let factor: Double = max(1, Double(ProcessInfo.processInfo.environment["MURMUR_SLOWMO"] ?? "") ?? 1)
    static var spring: Animation { .spring(response: 0.3 * factor, dampingFraction: 0.84) }
    /// A touch of bounce for the glass drops splitting off the capsule.
    static var drops: Animation { .spring(response: 0.34 * factor, dampingFraction: 0.66) }
    static func ease(_ duration: Double) -> Animation { .easeOut(duration: duration * factor) }
}

final class OverlayModel: ObservableObject {
    enum Mode: Equatable { case idle, recording, transcribing }

    @Published var mode: Mode = .idle
    /// Hands-free mode splits ✕ and ✓ off the capsule as glass drops; hold mode is just the waveform.
    @Published var showButtons = false
    @Published var edge: DockEdge = .bottom
    @Published var hovering = false
    @Published var dragging = false
    /// Model download progress, shown as a fill inside the idle pill.
    @Published var progress: Double?
    @Published var shakes: CGFloat = 0
    @Published var style: VisualStyle = .bars

    var onCancel: () -> Void = {}
    var onConfirm: () -> Void = {}
    var onDragChanged: () -> Void = {}
    var onDragEnded: () -> Void = {}

    static let button: CGFloat = 30
    static let gap: CGFloat = 7
    static let activeBody = CGSize(width: 92, height: 30)
    static let wave = CGSize(width: 64, height: 16)
    /// Glass tint, identical in every state: changing it re-creates the glass mid-morph.
    static let glassTint = Color.black.opacity(0.3)
    /// Dark layer inside the glass. The overlay window is never key, so the glass itself
    /// renders in its pale "inactive" look; this keeps the pill dark on any background.
    static let shade = Color.black.opacity(0.68)
    /// Hairline rim, brighter on top like light catching the edge of the glass.
    static let rim = LinearGradient(
        colors: [Color.white.opacity(0.26), Color.white.opacity(0.07)],
        startPoint: .top, endPoint: .bottom)
    /// Largest footprint (body + both buttons), measured along × across the docked edge.
    static let expanded = CGSize(width: activeBody.width + 2 * (button + gap), height: activeBody.height)

    private func oriented(_ long: CGFloat, _ short: CGFloat) -> CGSize {
        edge.isHorizontal ? CGSize(width: long, height: short) : CGSize(width: short, height: long)
    }

    func bodyLengths(hovered: Bool) -> (CGFloat, CGFloat) {
        switch mode {
        case .idle:
            // Hover and drag don't resize the idle pill; they only lift and light it.
            var (long, short): (CGFloat, CGFloat) = (40, 10)
            if progress != nil { (long, short) = (max(long, 60), max(short, 12)) }
            return (long, short)
        case .recording, .transcribing:
            return (Self.activeBody.width, Self.activeBody.height)
        }
    }

    /// The glass capsule that holds the waveform.
    var bodySize: CGSize {
        let (long, short) = bodyLengths(hovered: hovering || dragging)
        return oriented(long, short)
    }

    /// Whole cluster (capsule plus buttons) for the current state.
    var pillSize: CGSize { size(hovered: hovering || dragging) }

    func size(hovered: Bool) -> CGSize {
        var (long, short) = bodyLengths(hovered: hovered)
        if mode != .idle && showButtons { long += 2 * (Self.button + Self.gap) }
        return oriented(long, short)
    }
}

// MARK: - Views

struct PillRoot: View {
    @ObservedObject var model: OverlayModel
    let meter: LevelMeter
    let margin: CGFloat

    var body: some View {
        PillView(model: model, meter: meter)
            .padding(margin)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: model.edge.alignment)
            .environment(\.colorScheme, .dark)
    }
}

/// Liquid Glass capsule. ✕ and ✓ are glass drops that always live inside the same
/// GlassEffectContainer: tucked into the capsule they merge with it, and in hands-free
/// mode they slide out and split off with a liquid morph.
struct PillView: View {
    @ObservedObject var model: OverlayModel
    let meter: LevelMeter
    var preview: CGFloat? = nil
    @Namespace private var glass

    private var active: Bool { model.mode != .idle }
    private var horizontal: Bool { model.edge.isHorizontal }
    private var buttonsOut: Bool { active && model.showButtons }
    /// Idle pill under the pointer or being dragged.
    private var lit: Bool { !active && (model.hovering || model.dragging) }

    var body: some View {
        let cluster = model.pillSize
        GlassGroup {
            ZStack {
                drop(.cancel)
                drop(.confirm)
                capsule
            }
            .frame(width: cluster.width, height: cluster.height)
        }
        .environment(\.colorScheme, .dark)
        .scaleEffect(model.dragging ? 1.1 : (lit ? 1.06 : 1))
        .modifier(ShakeEffect(animatableData: model.shakes))
        .gesture(
            DragGesture(minimumDistance: 0, coordinateSpace: .global)
                .onChanged { _ in model.onDragChanged() }
                .onEnded { _ in model.onDragEnded() }
        )
    }

    private func drop(_ kind: GlassButton.Kind) -> some View {
        let (bodyLong, _) = model.bodyLengths(hovered: model.hovering || model.dragging)
        let scale: CGFloat = buttonsOut ? 1 : (active ? 0.6 : 0.2)
        let out = bodyLong / 2 + OverlayModel.gap + OverlayModel.button / 2
        let tucked = max(0, bodyLong / 2 - OverlayModel.button * scale / 2 - 3)
        let distance = (buttonsOut ? out : tucked) * (kind == .cancel ? -1 : 1)
        return GlassButton(kind: kind, shown: buttonsOut, dimmed: kind == .confirm && model.mode == .transcribing,
                           namespace: glass) {
            kind == .cancel ? model.onCancel() : model.onConfirm()
        }
        .scaleEffect(scale)
        .offset(x: horizontal ? distance : 0, y: horizontal ? 0 : distance)
        .animation(Motion.drops, value: buttonsOut)
    }

    private var capsule: some View {
        let size = model.bodySize
        return ZStack {
            Capsule(style: .continuous).fill(OverlayModel.shade)
            if !active, let progress = model.progress {
                ProgressFill(progress: progress, horizontal: horizontal)
                    .transition(.opacity)
            }
            if active {
                // The capsule grows first; the waveform then unfolds from its centre.
                Waveform(mode: model.mode, style: model.style, horizontal: horizontal, meter: meter, preview: preview)
                    .frame(width: horizontal ? OverlayModel.wave.width : OverlayModel.wave.height,
                           height: horizontal ? OverlayModel.wave.height : OverlayModel.wave.width)
                    .allowsHitTesting(false)
                    .transition(.asymmetric(
                        insertion: .opacity.animation(Motion.ease(0.16).delay(0.04 * Motion.factor)),
                        removal: .opacity.animation(Motion.ease(0.08))))
            }
            Capsule(style: .continuous)
                .strokeBorder(OverlayModel.rim, lineWidth: 0.6)
            Capsule(style: .continuous)
                .strokeBorder(Color.white.opacity(0.22), lineWidth: 0.6)
                .opacity(lit ? 1 : 0)
        }
        .frame(width: size.width, height: size.height)
        .clipShape(Capsule(style: .continuous))
        .contentShape(Capsule(style: .continuous))
        .liquidGlass(tint: OverlayModel.glassTint, in: Capsule(style: .continuous),
                     id: "body", namespace: glass)
    }
}

private struct GlassGroup<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        if #available(macOS 26.0, *) {
            // Just under the resting gap: drops stretch a liquid bridge while splitting off,
            // then sit as separate circles.
            GlassEffectContainer(spacing: 6) { content }
        } else {
            content
        }
    }
}

private extension View {
    /// Liquid Glass on macOS 26+, a dark material capsule before that.
    @ViewBuilder
    func liquidGlass<S: Shape>(tint: Color, in shape: S, id: String, namespace: Namespace.ID) -> some View {
        if #available(macOS 26.0, *) {
            self.glassEffect(.regular.tint(tint), in: shape)
                .glassEffectID(id, in: namespace)
        } else {
            self.background {
                ZStack {
                    shape.fill(.ultraThinMaterial)
                    shape.fill(tint)
                    shape.stroke(Color.white.opacity(0.18), lineWidth: 0.5)
                }
            }
        }
    }
}

private struct GlassButton: View {
    enum Kind { case cancel, confirm }
    let kind: Kind
    let shown: Bool
    let dimmed: Bool
    let namespace: Namespace.ID
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            ZStack {
                // ✕: dark glass drop. ✓: a white "jewel" inside the glass rim (primary action).
                Circle()
                    .fill(kind == .confirm ? Color.white : OverlayModel.shade)
                    .padding(kind == .confirm ? 3 : 0)
                Circle()
                    .strokeBorder(OverlayModel.rim, lineWidth: 0.6)
                Image(systemName: kind == .cancel ? "xmark" : "checkmark")
                    .font(.system(size: 10.5, weight: .bold))
                    .foregroundStyle(kind == .cancel ? Color.white : Color.black)
            }
            .opacity(shown ? (dimmed ? 0.45 : 1) : 0)
            .frame(width: OverlayModel.button, height: OverlayModel.button)
            .contentShape(Circle())
        }
        .buttonStyle(PressableStyle())
        .allowsHitTesting(shown && !dimmed)
        .liquidGlass(tint: OverlayModel.glassTint, in: Circle(),
                     id: kind == .cancel ? "cancel" : "confirm", namespace: namespace)
    }
}

private struct PressableStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.9 : 1)
            .animation(.spring(response: 0.22, dampingFraction: 0.6), value: configuration.isPressed)
    }
}

private struct ProgressFill: View {
    let progress: Double
    let horizontal: Bool

    var body: some View {
        GeometryReader { geo in
            let fraction = CGFloat(min(max(progress, 0.03), 1))
            Rectangle()
                .fill(Color.white.opacity(0.7))
                .frame(
                    width: horizontal ? geo.size.width * fraction : geo.size.width,
                    height: horizontal ? geo.size.height : geo.size.height * fraction)
                .frame(maxWidth: .infinity, maxHeight: .infinity,
                       alignment: horizontal ? .leading : .bottom)
                .animation(.easeOut(duration: 0.25), value: progress)
        }
    }
}

private struct ShakeEffect: GeometryEffect {
    var animatableData: CGFloat
    func effectValue(size: CGSize) -> ProjectionTransform {
        ProjectionTransform(CGAffineTransform(translationX: 5 * sin(animatableData * .pi * 6), y: 0))
    }
}

enum VisualStyle: String, CaseIterable {
    case bars, wave, dots, spindle

    var title: String {
        switch self {
        case .bars: return "Столбики"
        case .wave: return "Волна"
        case .dots: return "Точки"
        case .spindle: return "Веретено"
        }
    }
}

/// Smoothed loudness, history and motion phase, advanced once per display frame.
private final class WaveState {
    static let historyCount = 18
    var history = [CGFloat](repeating: 0, count: historyCount) // oldest first
    var smoothed: CGFloat = 0
    var scroll: CGFloat = 0
    var phase: Double = 0
    var busyMix: CGFloat = 0
    private var lastTime: TimeInterval = 0
    private var lastPush: TimeInterval = 0
    private var born: TimeInterval?
    private var revealProgress: CGFloat = 0
    private var seed: UInt64 = 0x9E37_79B9_7F4A_7C15
    private let pushInterval = 1.0 / 16

    private func random() -> CGFloat {
        seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        return CGFloat(seed >> 33) / CGFloat(UInt64(1) << 31)
    }

    /// 0...1 visibility of a point at `u` (0...1 across the waveform): it unfolds from
    /// the centre outwards right after the capsule has grown.
    func reveal(_ u: CGFloat) -> CGFloat {
        let distance = abs(u - 0.5) * 2
        let x = min(max(revealProgress * 1.6 - distance * 0.6, 0), 1)
        return x * x * (3 - 2 * x) // smoothstep
    }

    func advance(to t: TimeInterval, level: CGFloat, busy: Bool) {
        let dt = lastTime == 0 ? 1.0 / 60 : min(t - lastTime, 0.1)
        lastTime = t
        if born == nil { born = t }
        revealProgress = CGFloat(min(1, (t - (born ?? t)) / (0.3 * Motion.factor)))
        let rate: CGFloat = level > smoothed ? 26 : 8 // fast attack, soft release
        smoothed += (level - smoothed) * (1 - exp(-rate * CGFloat(dt)))
        busyMix += ((busy ? 1 : 0) - busyMix) * (1 - exp(-8 * CGFloat(dt)))
        phase += dt * (2 + 6 * Double(smoothed) + 5 * Double(busyMix))

        if lastPush == 0 { lastPush = t }
        if t - lastPush >= pushInterval {
            history.removeFirst()
            // A little per-bar variation makes the tape read as speech rather than a meter.
            history.append(smoothed * (0.6 + 0.4 * random()))
            lastPush = t - (t - lastPush).truncatingRemainder(dividingBy: pushInterval)
        }
        scroll = CGFloat((t - lastPush) / pushInterval)
    }

    /// A fixed frame for `--render-overlay` snapshots.
    func prime(level: CGFloat, busy: Bool) {
        let pattern: [CGFloat] = [0.15, 0.3, 0.55, 0.4, 0.7, 0.95, 0.6, 0.8, 0.45,
                                  0.9, 0.65, 0.35, 0.75, 0.5, 0.85, 0.6, 0.3, 0.7]
        history = pattern.map { $0 * level }
        smoothed = level
        scroll = 0.4
        phase = 1.3
        busyMix = busy ? 1 : 0
        revealProgress = 1
    }
}

private struct Waveform: View {
    let mode: OverlayModel.Mode
    let style: VisualStyle
    let horizontal: Bool
    let meter: LevelMeter
    var preview: CGFloat?

    @State private var state = WaveState()

    var body: some View {
        TimelineView(.animation(minimumInterval: nil, paused: mode == .idle || preview != nil)) { context in
            Canvas { gc, size in
                let t = context.date.timeIntervalSinceReferenceDate
                if let preview {
                    state.prime(level: preview, busy: mode == .transcribing)
                } else {
                    state.advance(to: t, level: CGFloat(meter.level), busy: mode == .transcribing)
                }
                // Everything is drawn left-to-right; the vertical pill just rotates the canvas.
                var size = size
                if !horizontal {
                    gc.translateBy(x: size.width, y: 0)
                    gc.rotate(by: .degrees(90))
                    size = CGSize(width: size.height, height: size.width)
                }
                switch style {
                case .bars: drawBars(&gc, size, t)
                case .wave: drawWave(&gc, size)
                case .dots: drawDots(&gc, size, t)
                case .spindle: drawSpindle(&gc, size, t)
                }
            }
        }
    }

    /// Scrolling tape of bars, newest on the right, fading at both ends.
    private func drawBars(_ gc: inout GraphicsContext, _ size: CGSize, _ t: TimeInterval) {
        let count = 13
        let step = size.width / CGFloat(count)
        let width: CGFloat = 2.2
        let history = state.history
        let sweep = CGFloat((t * 0.8).truncatingRemainder(dividingBy: 1.4)) - 0.2
        for j in 0...count {
            let value = history[history.count - 1 - count + j]
            let center = (CGFloat(j) + 0.5 - state.scroll) * step
            let fade = min(1, max(0, min(center, size.width - center) / (step * 2.2)))
            guard fade > 0 else { continue }
            let u = center / size.width
            let busy = 0.12 + 0.45 * exp(-pow((u - sweep) / 0.13, 2))
            let v = value * (1 - state.busyMix) + busy * state.busyMix
            let r = state.reveal(u)
            let length = max(width, (2.4 + (size.height - 2.4) * v) * (0.3 + 0.7 * r))
            let rect = CGRect(x: center - width / 2, y: (size.height - length) / 2, width: width, height: length)
            gc.fill(Path(roundedRect: rect, cornerRadius: width / 2), with: .color(.white.opacity(Double(fade * r))))
        }
    }

    /// Three soft sine waves whose height follows the voice.
    private func drawWave(_ gc: inout GraphicsContext, _ size: CGSize) {
        let level = state.smoothed * (1 - state.busyMix) + 0.22 * state.busyMix
        let mid = size.height / 2
        let layers: [(freq: Double, speed: Double, amp: CGFloat, alpha: Double, width: CGFloat)] = [
            (1.5, 1.0, 1.0, 1.0, 1.6),
            (2.4, -1.35, 0.7, 0.5, 1.2),
            (0.9, 0.6, 0.55, 0.3, 1.0),
        ]
        for (k, layer) in layers.enumerated() {
            let amplitude = (mid - 1.5) * (0.07 + 0.93 * level) * layer.amp
            var path = Path()
            var started = false
            var x: CGFloat = 0
            while x <= size.width {
                let u = Double(x / size.width)
                let r = state.reveal(CGFloat(u))
                if r > 0.02 {
                    let taper = CGFloat(pow(sin(.pi * u), 1.5)) * r
                    let y = mid + amplitude * taper
                        * CGFloat(sin(2 * .pi * layer.freq * u + state.phase * layer.speed + Double(k)))
                    if started { path.addLine(to: CGPoint(x: x, y: y)) } else { path.move(to: CGPoint(x: x, y: y)) }
                    started = true
                }
                x += 1
            }
            gc.stroke(path, with: .color(.white.opacity(layer.alpha)),
                      style: StrokeStyle(lineWidth: layer.width, lineCap: .round, lineJoin: .round))
        }
    }

    /// Five dots that stretch with the voice and hop in turn while transcribing.
    private func drawDots(_ gc: inout GraphicsContext, _ size: CGSize, _ t: TimeInterval) {
        let weights: [CGFloat] = [0.55, 0.85, 1, 0.85, 0.55]
        let d: CGFloat = 4
        let gap: CGFloat = 4.5
        let total = CGFloat(weights.count) * d + CGFloat(weights.count - 1) * gap
        let x0 = (size.width - total) / 2
        for (i, weight) in weights.enumerated() {
            let wobble = 0.7 + 0.3 * CGFloat(sin(state.phase * 2.1 + Double(i) * 1.4))
            let speaking = state.smoothed * weight * wobble * (1 - state.busyMix)
            let hop = CGFloat(max(0, sin(t * 7 - Double(i) * 0.8))) * 4 * state.busyMix
            let x = x0 + CGFloat(i) * (d + gap)
            let r = state.reveal((x + d / 2) / size.width)
            let length = (d + (size.height - d) * speaking) * (0.4 + 0.6 * r)
            let rect = CGRect(x: x + d * (1 - r) * 0.3, y: (size.height - length) / 2 - hop,
                              width: d * (0.4 + 0.6 * r), height: length)
            gc.fill(Path(roundedRect: rect, cornerRadius: d / 2), with: .color(.white.opacity(Double(r))))
        }
    }

    /// The original look: bars mirrored around the centre, new sound rippling outwards.
    private func drawSpindle(_ gc: inout GraphicsContext, _ size: CGSize, _ t: TimeInterval) {
        let bars = 11
        let half = bars / 2
        let thickness: CGFloat = 2
        let step = size.width / CGFloat(bars)
        let history = state.history
        for i in 0..<bars {
            let distance = abs(i - half)
            let envelope = CGFloat(cos(Double(distance) / Double(half + 1) * .pi / 2))
            let shimmer = 0.3 + 0.25 * CGFloat(sin(t * 7 - Double(i) * 0.75))
            let value = history[history.count - 1 - distance] * (1 - state.busyMix) + shimmer * state.busyMix
            let r = state.reveal((CGFloat(i) + 0.5) / CGFloat(bars))
            let rest = 3 + 6 * envelope
            let length = (rest + (size.height - rest) * value * envelope) * (0.3 + 0.7 * r)
            let rect = CGRect(x: step * (CGFloat(i) + 0.5) - thickness / 2, y: (size.height - length) / 2,
                              width: thickness, height: length)
            gc.fill(Path(roundedRect: rect, cornerRadius: thickness / 2), with: .color(.white.opacity(Double(r))))
        }
    }
}

// MARK: - Panel

private final class OverlayPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

private final class PillHostingView<Content: View>: NSHostingView<Content> {
    var onMouseMove: () -> Void = {}
    var onRightClick: (NSEvent) -> Void = { _ in }
    private var tracking: NSTrackingArea?

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(
            rect: bounds, options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect],
            owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseMoved(with event: NSEvent) { super.mouseMoved(with: event); onMouseMove() }
    override func mouseExited(with event: NSEvent) { super.mouseExited(with: event); onMouseMove() }
    override func rightMouseDown(with event: NSEvent) { onRightClick(event) }
}

extension NSScreen {
    var displayID: UInt32? {
        (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
    }
}

/// The always-on-screen pill. It never takes focus from the app you're typing in,
/// lets clicks through everywhere except the pill itself, can be dragged to any
/// screen edge and lies horizontally at the top/bottom, vertically at the sides.
@MainActor
final class OverlayController {
    let model = OverlayModel()
    let meter: LevelMeter
    var onClick: () -> Void = {}
    var menuProvider: () -> NSMenu? = { nil }
    var alwaysVisible: Bool { didSet { refreshVisibility() } }

    private var panel: NSPanel!
    private let margin: CGFloat = 28 // room for the glass shadow and the drag lift
    private let gap: CGFloat = 8
    private var along: CGFloat
    private var screenID: UInt32?
    private var dragStart: NSPoint?
    private var grabOffset = CGVector.zero
    private var monitors: [Any] = []
    private var hideWork: DispatchWorkItem?

    static var spring: Animation { Motion.spring }

    init(meter: LevelMeter, alwaysVisible: Bool) {
        self.meter = meter
        self.alwaysVisible = alwaysVisible
        let settings = Settings.shared
        along = CGFloat(min(max(settings.pillAlong, 0), 1))
        screenID = settings.pillScreen
        model.edge = DockEdge(rawValue: settings.pillEdge) ?? .bottom

        model.onDragChanged = { [weak self] in self?.dragChanged() }
        model.onDragEnded = { [weak self] in self?.dragEnded() }

        makePanel()
        place(animated: false)
        installMonitors()
        NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.place(animated: false) }
        }
        refreshVisibility()
    }

    // MARK: State changes

    func set(mode: OverlayModel.Mode, buttons: Bool? = nil) {
        if mode != .idle { showPanel() }
        withAnimation(Self.spring) {
            model.mode = mode
            if let buttons { model.showButtons = buttons }
            if mode == .idle { model.showButtons = false }
        }
        updateHover()
        refreshVisibility()
    }

    func setProgress(_ progress: Double?) {
        withAnimation(.easeOut(duration: 0.25)) { model.progress = progress }
    }

    /// "No" gesture, e.g. when the model isn't ready yet.
    func shake() {
        showPanel()
        withAnimation(.linear(duration: 0.45)) { model.shakes += 1 }
        refreshVisibility(delay: 0.8)
    }

    // MARK: Visibility

    private func showPanel() {
        hideWork?.cancel()
        if !panel.isVisible {
            panel.alphaValue = 0
            panel.orderFrontRegardless()
        }
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.15
            panel.animator().alphaValue = 1
        }
    }

    private func refreshVisibility(delay: TimeInterval = 0.4) {
        if alwaysVisible || model.mode != .idle {
            showPanel()
            return
        }
        hideWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, !self.alwaysVisible, self.model.mode == .idle else { return }
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = 0.2
                self.panel.animator().alphaValue = 0
            }, completionHandler: {
                MainActor.assumeIsolated {
                    if !self.alwaysVisible, self.model.mode == .idle { self.panel.orderOut(nil) }
                }
            })
        }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    // MARK: Geometry

    private func panelSize(_ edge: DockEdge) -> CGSize {
        let e = OverlayModel.expanded
        return edge.isHorizontal
            ? CGSize(width: e.width + margin * 2, height: e.height + margin * 2)
            : CGSize(width: e.height + margin * 2, height: e.width + margin * 2)
    }

    private func pillCenterInPanel(_ edge: DockEdge, pill: CGSize) -> CGPoint {
        let s = panelSize(edge)
        switch edge {
        case .bottom: return CGPoint(x: s.width / 2, y: margin + pill.height / 2)
        case .top: return CGPoint(x: s.width / 2, y: s.height - margin - pill.height / 2)
        case .left: return CGPoint(x: margin + pill.width / 2, y: s.height / 2)
        case .right: return CGPoint(x: s.width - margin - pill.width / 2, y: s.height / 2)
        }
    }

    private func pillRectOnScreen(size: CGSize) -> CGRect {
        let c = pillCenterInPanel(model.edge, pill: size)
        let o = panel.frame.origin
        return CGRect(x: o.x + c.x - size.width / 2, y: o.y + c.y - size.height / 2,
                      width: size.width, height: size.height)
    }

    private var currentScreen: NSScreen {
        NSScreen.screens.first { $0.displayID == screenID } ?? NSScreen.main ?? NSScreen.screens[0]
    }

    private func dockedFrame(edge: DockEdge, along: CGFloat, screen: NSScreen) -> CGRect {
        let v = screen.visibleFrame
        let s = panelSize(edge)
        let halfLong = OverlayModel.expanded.width / 2 + gap + 4
        switch edge {
        case .bottom, .top:
            let x = min(max(v.minX + along * v.width, v.minX + halfLong), v.maxX - halfLong)
            let y = edge == .bottom ? v.minY + gap - margin : v.maxY - gap + margin - s.height
            return CGRect(x: x - s.width / 2, y: y, width: s.width, height: s.height)
        case .left, .right:
            let y = min(max(v.minY + along * v.height, v.minY + halfLong), v.maxY - halfLong)
            let x = edge == .left ? v.minX + gap - margin : v.maxX - gap + margin - s.width
            return CGRect(x: x, y: y - s.height / 2, width: s.width, height: s.height)
        }
    }

    private func place(animated: Bool) {
        let frame = dockedFrame(edge: model.edge, along: along, screen: currentScreen)
        if animated {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.32
                ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 1.0, 0.3, 1.0)
                panel.animator().setFrame(frame, display: true)
            }
        } else {
            panel.setFrame(frame, display: true)
        }
    }

    private func nearestEdge(_ p: CGPoint, in v: CGRect) -> DockEdge {
        let distances: [(DockEdge, CGFloat)] = [
            (.bottom, p.y - v.minY), (.top, v.maxY - p.y),
            (.left, p.x - v.minX), (.right, v.maxX - p.x),
        ]
        return distances.min { $0.1 < $1.1 }!.0
    }

    // MARK: Dragging

    private func dragChanged() {
        let mouse = NSEvent.mouseLocation
        guard let start = dragStart else {
            dragStart = mouse
            let r = pillRectOnScreen(size: model.pillSize)
            grabOffset = CGVector(dx: r.midX - mouse.x, dy: r.midY - mouse.y)
            return
        }
        if !model.dragging {
            guard hypot(mouse.x - start.x, mouse.y - start.y) > 4 else { return }
            withAnimation(Self.spring) { model.dragging = true }
        }
        let center = CGPoint(x: mouse.x + grabOffset.dx, y: mouse.y + grabOffset.dy)
        let screen = NSScreen.screens.first { $0.frame.contains(center) } ?? currentScreen
        let edge = nearestEdge(center, in: screen.visibleFrame)
        if edge != model.edge {
            withAnimation(Self.spring) { model.edge = edge }
        }
        let size = panelSize(edge)
        let c = pillCenterInPanel(edge, pill: model.pillSize)
        panel.setFrame(CGRect(x: center.x - c.x, y: center.y - c.y, width: size.width, height: size.height),
                       display: true)
    }

    private func dragEnded() {
        defer { dragStart = nil }
        guard model.dragging else {
            onClick()
            return
        }
        let r = pillRectOnScreen(size: model.pillSize)
        let center = CGPoint(x: r.midX, y: r.midY)
        let screen = NSScreen.screens.first { $0.frame.contains(center) } ?? currentScreen
        let v = screen.visibleFrame
        along = model.edge.isHorizontal ? (center.x - v.minX) / v.width : (center.y - v.minY) / v.height
        along = min(max(along, 0), 1)
        screenID = screen.displayID

        withAnimation(Self.spring) { model.dragging = false }
        place(animated: true)

        let settings = Settings.shared
        settings.pillEdge = model.edge.rawValue
        settings.pillAlong = Double(along)
        settings.pillScreen = screenID
    }

    // MARK: Hover and click-through

    private func installMonitors() {
        if let global = NSEvent.addGlobalMonitorForEvents(matching: [.mouseMoved, .leftMouseUp], handler: { [weak self] _ in
            MainActor.assumeIsolated { self?.updateHover() }
        }) {
            monitors.append(global)
        }
    }

    /// Lets clicks pass through the transparent part of the panel and tracks hover on the pill.
    private func updateHover() {
        guard panel.isVisible else { return }
        if model.dragging || dragStart != nil {
            panel.ignoresMouseEvents = false
            return
        }
        let size = model.mode == .idle ? model.size(hovered: true) : model.pillSize
        let inside = pillRectOnScreen(size: size).insetBy(dx: -6, dy: -6).contains(NSEvent.mouseLocation)
        panel.ignoresMouseEvents = !inside
        let hover = inside && model.mode == .idle
        if hover != model.hovering {
            withAnimation(.easeOut(duration: 0.18)) { model.hovering = hover }
        }
    }

    private func makePanel() {
        let size = panelSize(model.edge)
        let panel = OverlayPanel(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered, defer: false)
        panel.level = .statusBar
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.becomesKeyOnlyIfNeeded = true
        panel.ignoresMouseEvents = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.appearance = NSAppearance(named: .darkAqua)

        let host = PillHostingView(rootView: PillRoot(model: model, meter: meter, margin: margin))
        host.sizingOptions = []
        host.frame = NSRect(origin: .zero, size: size)
        host.autoresizingMask = [.width, .height]
        host.onMouseMove = { [weak self] in
            MainActor.assumeIsolated { self?.updateHover() }
        }
        host.onRightClick = { [weak self, weak host] event in
            MainActor.assumeIsolated {
                guard let self, let host, let menu = self.menuProvider() else { return }
                NSMenu.popUpContextMenu(menu, with: event, for: host)
            }
        }
        panel.contentView = host
        self.panel = panel
    }
}

// MARK: - Snapshot for testing (`--render-overlay out.png`)

@MainActor
enum OverlaySnapshot {
    static func render(to url: URL) throws {
        let meter = LevelMeter()

        func pill(_ style: VisualStyle, _ edge: DockEdge, _ mode: OverlayModel.Mode,
                  buttons: Bool = false, hover: Bool = false) -> some View {
            let m = OverlayModel()
            m.style = style
            m.edge = edge
            m.mode = mode
            m.showButtons = buttons
            m.hovering = hover
            return PillView(model: m, meter: meter, preview: 0.85)
                .environment(\.colorScheme, .dark)
        }

        func board(_ background: some View) -> some View {
            VStack(alignment: .leading, spacing: 26) {
                HStack(spacing: 26) {
                    pill(.bars, .bottom, .idle)
                    pill(.bars, .bottom, .idle, hover: true)
                    pill(.bars, .bottom, .recording)
                    pill(.bars, .bottom, .recording, buttons: true)
                }
                HStack(spacing: 26) {
                    pill(.wave, .bottom, .recording)
                    pill(.dots, .bottom, .recording)
                    pill(.bars, .bottom, .transcribing, buttons: true)
                    pill(.bars, .right, .recording, buttons: true)
                }
            }
            .padding(32)
            .background(background)
        }

        let view = VStack(spacing: 0) {
            board(Color(white: 0.13))
            board(LinearGradient(colors: [Color(red: 0.98, green: 0.78, blue: 0.62),
                                          Color(red: 0.55, green: 0.7, blue: 0.98)],
                                 startPoint: .topLeading, endPoint: .bottomTrailing))
        }

        let renderer = ImageRenderer(content: view)
        renderer.scale = 2
        guard let image = renderer.cgImage else { throw CocoaError(.fileWriteUnknown) }
        try NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])?.write(to: url)
    }
}
