// Renders the app icon: a black squircle with the white "spindle" waveform.
// Usage: swift scripts/make-icon.swift <out.iconset>
import AppKit

let out = URL(fileURLWithPath: CommandLine.arguments[1])
try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)

func render(_ px: Int) -> Data {
    let s = CGFloat(px)
    let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8, samplesPerPixel: 4,
        hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)

    // macOS icon grid: 824/1024 body with ~185/1024 corner radius.
    let inset = s * 100 / 1024
    let body = NSRect(x: inset, y: inset, width: s - inset * 2, height: s - inset * 2)
    let radius = body.width * 0.225
    let squircle = NSBezierPath(roundedRect: body, xRadius: radius, yRadius: radius)
    NSGradient(colors: [NSColor(white: 0.16, alpha: 1), NSColor(white: 0.02, alpha: 1)])!
        .draw(in: squircle, angle: -90)

    let rows = 9
    let half = rows / 2
    let thickness = body.height * 0.042
    let step = body.height * 0.62 / CGFloat(rows)
    let maxWidth = body.width * 0.5
    let top = body.midY + step * CGFloat(half)
    NSColor.white.setFill()
    for i in 0..<rows {
        let d = abs(i - half)
        let env = cos(Double(d) / Double(half + 1) * .pi / 2)
        let jitter: [CGFloat] = [1, 0.78, 0.92, 0.66, 0.84]
        let w = maxWidth * (0.22 + 0.78 * CGFloat(env) * jitter[d])
        let y = top - step * CGFloat(i) - thickness / 2
        let r = NSRect(x: body.midX - w / 2, y: y, width: w, height: thickness)
        NSBezierPath(roundedRect: r, xRadius: thickness / 2, yRadius: thickness / 2).fill()
    }
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

for base in [16, 32, 128, 256, 512] {
    try render(base).write(to: out.appendingPathComponent("icon_\(base)x\(base).png"))
    try render(base * 2).write(to: out.appendingPathComponent("icon_\(base)x\(base)@2x.png"))
}
