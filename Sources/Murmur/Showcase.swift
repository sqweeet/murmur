import AppKit
import SwiftUI

/// `Murmur --showcase`: every pill state on real Liquid Glass over a white page and a
/// colourful one, animated by a fake voice. The "цикл" cells loop through
/// idle → hold → hands-free → transcribing; run with `MURMUR_SLOWMO=6` to watch
/// the transitions in slow motion.
@MainActor
enum Showcase {
    static func run() {
        let app = NSApplication.shared
        app.setActivationPolicy(.regular)

        // Keep animating while the window is in the background (no App Nap throttling).
        let activity = ProcessInfo.processInfo.beginActivity(
            options: [.userInitiated, .latencyCritical], reason: "Murmur showcase animation")
        _ = activity

        let meter = LevelMeter()
        let start = Date()
        let continuous = ProcessInfo.processInfo.environment["MURMUR_HERO"] != nil
        Timer.scheduledTimer(withTimeInterval: 1.0 / 60, repeats: true) { _ in
            let t = Date().timeIntervalSince(start) / Motion.factor
            // Syllable-like bursts with pauses between phrases.
            let syllables = max(0, sin(t * 9.5)) * (0.55 + 0.45 * sin(t * 2.3))
            let phrase = continuous || sin(t * 0.9) > -0.6 ? 1.0 : 0.05
            meter.level = Float(min(1, max(0, syllables * phrase + 0.05 * sin(t * 37))))
        }

        let cycling = [OverlayModel(), OverlayModel()]
        let phases: [(OverlayModel.Mode, Bool, Double)] = [
            (.idle, false, 1.4), (.recording, false, 1.8), (.recording, true, 1.8), (.transcribing, true, 1.2),
        ]
        var step = 0
        func advance() {
            let (mode, buttons, duration) = phases[step % phases.count]
            withAnimation(Motion.spring) {
                for m in cycling {
                    m.mode = mode
                    m.showButtons = mode == .idle ? false : buttons
                }
            }
            step += 1
            // In slow motion, switch before the spring settles so captures land mid-transition.
            let hold = Motion.factor > 1 ? 2.2 : duration
            DispatchQueue.main.asyncAfter(deadline: .now() + hold) { advance() }
        }
        advance()

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 980, height: 560),
            styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.title = "Murmur — витрина"
        if ProcessInfo.processInfo.environment["MURMUR_HERO"] != nil {
            // README cover: a notes window with freshly dictated text and the pill recording.
            let pill = OverlayModel()
            pill.mode = .recording
            pill.showButtons = true
            pill.style = .bars
            window.setContentSize(NSSize(width: 800, height: 400))
            window.contentView = NSHostingView(rootView: HeroView(meter: meter, model: pill))
        } else if ProcessInfo.processInfo.environment["MURMUR_FILMSTRIP"] != nil {
            // Eight copies of one cycle, each started 0.35 s later: one capture shows
            // consecutive moments of the same transition.
            let frames = (0..<8).map { _ in OverlayModel() }
            let film: [(OverlayModel.Mode, Bool)] = [(.idle, false), (.recording, false), (.recording, true), (.idle, false)]
            for (i, m) in frames.enumerated() {
                var k = 0
                func next() {
                    let (mode, buttons) = film[k % film.count]
                    withAnimation(Motion.spring) {
                        m.mode = mode
                        m.showButtons = buttons
                    }
                    k += 1
                    DispatchQueue.main.asyncAfter(deadline: .now() + 4.0) { next() }
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.0 + Double(i) * 0.35) { next() }
            }
            window.contentView = NSHostingView(rootView: FilmstripView(meter: meter, frames: frames))
        } else {
            window.contentView = NSHostingView(rootView: ShowcaseView(meter: meter, cycling: cycling))
        }
        window.center()
        window.makeKeyAndOrderFront(nil)
        app.activate(ignoringOtherApps: true)

        NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification, object: window, queue: .main
        ) { _ in exit(0) }
        app.run()
    }
}

private struct HeroView: View {
    let meter: LevelMeter
    let model: OverlayModel

    private let ink = Color(white: 0.13)
    private let dictated = Color(red: 0.2, green: 0.42, blue: 0.98)

    var body: some View {
        ZStack {
            // Wallpaper: deep night blue into a warm sunset, with two soft glows.
            LinearGradient(colors: [Color(red: 0.06, green: 0.07, blue: 0.17),
                                    Color(red: 0.24, green: 0.14, blue: 0.43),
                                    Color(red: 0.9, green: 0.47, blue: 0.38)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
            Circle()
                .fill(Color(red: 0.32, green: 0.45, blue: 1).opacity(0.5))
                .frame(width: 420, height: 420)
                .blur(radius: 90)
                .offset(x: -270, y: -130)
            Circle()
                .fill(Color(red: 1, green: 0.58, blue: 0.42).opacity(0.55))
                .frame(width: 380, height: 380)
                .blur(radius: 100)
                .offset(x: 290, y: 170)

            VStack(spacing: 0) {
                notes
                    .frame(width: 500, height: 206)
                    .padding(.top, 40)
                Spacer(minLength: 0)
                PillView(model: model, meter: meter)
                    .scaleEffect(1.5)
                    .padding(.bottom, 44)
            }
        }
        .frame(width: 800, height: 400)
        .clipped()
    }

    private var notes: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 7) {
                Circle().fill(Color(red: 1, green: 0.37, blue: 0.34)).frame(width: 11, height: 11)
                Circle().fill(Color(red: 1, green: 0.74, blue: 0.18)).frame(width: 11, height: 11)
                Circle().fill(Color(red: 0.16, green: 0.79, blue: 0.25)).frame(width: 11, height: 11)
                Spacer()
            }
            .padding(.horizontal, 14)
            .frame(height: 36)

            VStack(alignment: .leading, spacing: 12) {
                Text("Release notes")
                    .font(.system(size: 21, weight: .bold))
                    .foregroundColor(ink)
                VStack(alignment: .leading, spacing: 5) {
                    Text("•  Models load twice as fast")
                    Text("•  New Liquid Glass pill")
                }
                .font(.system(size: 15.5))
                .foregroundColor(ink.opacity(0.75))
                (Text("The new build is green and the docs are ready, ").foregroundColor(ink)
                    + Text("so let’s ship it on Friday and tell the team tomorrow.").foregroundColor(dictated)
                    + Text(" |").foregroundColor(dictated).fontWeight(.light))
                    .font(.system(size: 15.5))
                    .lineSpacing(5)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 26)
            .padding(.top, 4)
            Spacer(minLength: 0)
        }
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.white.opacity(0.95)))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous)
            .strokeBorder(Color.white.opacity(0.5), lineWidth: 0.5))
        .shadow(color: .black.opacity(0.35), radius: 30, y: 16)
    }
}

private struct FilmstripView: View {
    let meter: LevelMeter
    let frames: [OverlayModel]

    var body: some View {
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                ForEach(frames.indices, id: \.self) { i in
                    HStack {
                        Text("+\(String(format: "%.2f", Double(i) * 0.35)) с")
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(.black.opacity(0.5))
                            .frame(width: 60, alignment: .leading)
                        PillRoot(model: frames[i], meter: meter, margin: 8)
                            .frame(width: 200, height: 60)
                    }
                    .frame(height: 64)
                }
            }
            .padding(.horizontal, 20)
            .frame(maxHeight: .infinity)
            .background(Color(white: 0.98))
            Spacer(minLength: 0)
        }
        .frame(width: 980, height: 560)
        .background(Color(white: 0.98))
    }
}

private struct ShowcaseView: View {
    let meter: LevelMeter
    let cycling: [OverlayModel]

    private func model(_ style: VisualStyle, _ edge: DockEdge = .bottom, _ mode: OverlayModel.Mode,
                       buttons: Bool = false, hover: Bool = false) -> OverlayModel {
        let m = OverlayModel()
        m.style = style
        m.edge = edge
        m.mode = mode
        m.showButtons = buttons
        m.hovering = hover
        return m
    }

    private func cell(_ title: String, _ m: OverlayModel, light: Bool) -> some View {
        VStack(spacing: 8) {
            PillView(model: m, meter: meter)
                .frame(width: m.edge.isHorizontal ? 180 : 60, height: m.edge.isHorizontal ? 50 : 200)
            Text(title)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(light ? Color.black.opacity(0.55) : Color.white.opacity(0.9))
        }
    }

    private func column(light: Bool, cycle: OverlayModel) -> some View {
        VStack(spacing: 18) {
            HStack(spacing: 10) {
                cell("покой", model(.bars, .bottom, .idle), light: light)
                cell("наведение", model(.bars, .bottom, .idle, hover: true), light: light)
            }
            HStack(spacing: 10) {
                cell("удержание", model(.bars, .bottom, .recording), light: light)
                cell("без рук", model(.bars, .bottom, .recording, buttons: true), light: light)
            }
            HStack(spacing: 10) {
                cell("волна", model(.wave, .bottom, .recording), light: light)
                cell("точки", model(.dots, .bottom, .recording), light: light)
            }
            cell("цикл", cycle, light: light)
        }
    }

    private var page: some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(0..<14, id: \.self) { i in
                RoundedRectangle(cornerRadius: 3)
                    .fill(Color.black.opacity(i % 4 == 0 ? 0.22 : 0.1))
                    .frame(width: CGFloat(180 + (i * 83) % 260), height: 8)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding(24)
    }

    var body: some View {
        HStack(spacing: 0) {
            ZStack {
                Color(white: 0.98)
                page
                column(light: true, cycle: cycling[0])
            }
            ZStack {
                LinearGradient(colors: [Color(red: 0.98, green: 0.62, blue: 0.45),
                                        Color(red: 0.62, green: 0.4, blue: 0.95),
                                        Color(red: 0.2, green: 0.55, blue: 0.95)],
                               startPoint: .topLeading, endPoint: .bottomTrailing)
                HStack(spacing: 10) {
                    column(light: false, cycle: cycling[1])
                    cell("сбоку", model(.bars, .right, .recording, buttons: true), light: false)
                }
            }
        }
        .frame(width: 980, height: 560)
    }
}
