// Draws Support/AppIcon.icns: a sea-teal squircle with a white arrow settling into a tray.
// Run from mac/: swift scripts/make-icon.swift
import AppKit

let out = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "Support/AppIcon.icns")
let iconset = FileManager.default.temporaryDirectory.appendingPathComponent("Downlink-\(UUID().uuidString).iconset")
try FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)

func draw(_ size: Int) -> Data {
    let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size, bitsPerSample: 8, samplesPerPixel: 4,
        hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let ctx = NSGraphicsContext.current!.cgContext
    let s = CGFloat(size) / 1024
    ctx.scaleBy(x: s, y: s)

    // macOS icon grid: an 824 pt body centred on the 1024 canvas, with a soft drop shadow.
    let body = CGRect(x: 100, y: 100, width: 824, height: 824)
    let squircle = CGPath(roundedRect: body, cornerWidth: 186, cornerHeight: 186, transform: nil)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -10), blur: 28, color: NSColor.black.withAlphaComponent(0.28).cgColor)
    ctx.addPath(squircle)
    ctx.setFillColor(NSColor(srgbRed: 0.05, green: 0.45, blue: 0.43, alpha: 1).cgColor)
    ctx.fillPath()
    ctx.restoreGState()

    ctx.saveGState()
    ctx.addPath(squircle)
    ctx.clip()
    let gradient = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: [
        NSColor(srgbRed: 0.16, green: 0.70, blue: 0.64, alpha: 1).cgColor,
        NSColor(srgbRed: 0.03, green: 0.38, blue: 0.37, alpha: 1).cgColor,
    ] as CFArray, locations: [0, 1])!
    ctx.drawLinearGradient(gradient, start: CGPoint(x: 512, y: 924), end: CGPoint(x: 512, y: 100), options: [])
    ctx.restoreGState()

    // The glyph: a downward arrow above an open tray.
    ctx.setStrokeColor(NSColor.white.cgColor)
    ctx.setLineCap(.round)
    ctx.setLineJoin(.round)
    ctx.setLineWidth(72)
    ctx.move(to: CGPoint(x: 512, y: 760))
    ctx.addLine(to: CGPoint(x: 512, y: 430))
    ctx.move(to: CGPoint(x: 372, y: 560))
    ctx.addLine(to: CGPoint(x: 512, y: 420))
    ctx.addLine(to: CGPoint(x: 652, y: 560))
    ctx.strokePath()

    ctx.setLineWidth(60)
    ctx.move(to: CGPoint(x: 300, y: 420))
    ctx.addLine(to: CGPoint(x: 300, y: 300))
    ctx.addLine(to: CGPoint(x: 724, y: 300))
    ctx.addLine(to: CGPoint(x: 724, y: 420))
    ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.82).cgColor)
    ctx.strokePath()

    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

for points in [16, 32, 128, 256, 512] {
    try draw(points).write(to: iconset.appendingPathComponent("icon_\(points)x\(points).png"))
    try draw(points * 2).write(to: iconset.appendingPathComponent("icon_\(points)x\(points)@2x.png"))
}
let iconutil = Process()
iconutil.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
iconutil.arguments = ["-c", "icns", iconset.path, "-o", out.path]
try iconutil.run()
iconutil.waitUntilExit()
try? FileManager.default.removeItem(at: iconset)
print(iconutil.terminationStatus == 0 ? "wrote \(out.path)" : "iconutil failed")
