// Draws the app icon (our own design: a white page with a folded corner on a deep red tile, with text lines, a
// blue highlight band and a small pen writing on it) into an .iconset folder. Usage: swift scripts/make-icon.swift <out.iconset>
import AppKit

let out = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "AppIcon.iconset"
try? FileManager.default.createDirectory(atPath: out, withIntermediateDirectories: true)

func draw(_ px: Int) -> Data {
    let s = CGFloat(px)
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8, samplesPerPixel: 4,
                               hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)

    // Tile.
    let tile = NSBezierPath(roundedRect: NSRect(x: s * 0.1, y: s * 0.1, width: s * 0.8, height: s * 0.8), xRadius: s * 0.18, yRadius: s * 0.18)
    NSGradient(colors: [NSColor(red: 0.90, green: 0.27, blue: 0.22, alpha: 1), NSColor(red: 0.62, green: 0.10, blue: 0.12, alpha: 1)])!
        .draw(in: tile, angle: -90)

    // Page with a folded top-right corner, and a soft shadow.
    let l = s * 0.28, r = s * 0.70, b = s * 0.20, t = s * 0.80, fold = s * 0.12
    let page = NSBezierPath()
    page.move(to: NSPoint(x: l, y: b))
    page.line(to: NSPoint(x: r, y: b))
    page.line(to: NSPoint(x: r, y: t - fold))
    page.line(to: NSPoint(x: r - fold, y: t))
    page.line(to: NSPoint(x: l, y: t))
    page.close()
    NSGraphicsContext.saveGraphicsState()
    let shadow = NSShadow()
    shadow.shadowColor = NSColor(white: 0, alpha: 0.35)
    shadow.shadowBlurRadius = s * 0.03
    shadow.shadowOffset = NSSize(width: 0, height: -s * 0.012)
    shadow.set()
    NSColor(white: 0.98, alpha: 1).setFill()
    page.fill()
    NSGraphicsContext.restoreGraphicsState()
    let corner = NSBezierPath()
    corner.move(to: NSPoint(x: r - fold, y: t))
    corner.line(to: NSPoint(x: r - fold, y: t - fold))
    corner.line(to: NSPoint(x: r, y: t - fold))
    corner.close()
    NSColor(white: 0.80, alpha: 1).setFill()
    corner.fill()

    // Text lines, one of them highlighted.
    for (i, w) in [0.30, 0.34, 0.26, 0.34, 0.20].enumerated() {
        let y = s * (0.62 - Double(i) * 0.075)
        if i == 2 {
            NSColor(red: 0.35, green: 0.62, blue: 0.98, alpha: 0.55).setFill()
            NSRect(x: l + s * 0.05, y: y - s * 0.018, width: s * (w + 0.02), height: s * 0.05).fill()
        }
        NSColor(white: 0.45, alpha: 1).setFill()
        NSBezierPath(roundedRect: NSRect(x: l + s * 0.06, y: y, width: s * w, height: s * 0.016), xRadius: s * 0.008, yRadius: s * 0.008).fill()
    }

    // A pen across the lower right corner.
    NSGraphicsContext.saveGraphicsState()
    let xf = NSAffineTransform()
    xf.translateX(by: s * 0.57, yBy: s * 0.50)
    xf.rotate(byDegrees: -40)
    xf.concat()
    let body = NSBezierPath(roundedRect: NSRect(x: -s * 0.035, y: -s * 0.02, width: s * 0.07, height: s * 0.30), xRadius: s * 0.02, yRadius: s * 0.02)
    NSGradient(colors: [NSColor(red: 0.20, green: 0.24, blue: 0.32, alpha: 1), NSColor(red: 0.08, green: 0.10, blue: 0.16, alpha: 1)])!
        .draw(in: body, angle: 0)
    let tip = NSBezierPath()
    tip.move(to: NSPoint(x: -s * 0.035, y: -s * 0.02))
    tip.line(to: NSPoint(x: s * 0.035, y: -s * 0.02))
    tip.line(to: NSPoint(x: 0, y: -s * 0.09))
    tip.close()
    NSColor(red: 0.95, green: 0.80, blue: 0.45, alpha: 1).setFill()
    tip.fill()
    NSColor(white: 0.85, alpha: 1).setFill()
    NSRect(x: -s * 0.035, y: s * 0.20, width: s * 0.07, height: s * 0.02).fill()
    NSGraphicsContext.restoreGraphicsState()

    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

for (name, px) in [("16x16", 16), ("16x16@2x", 32), ("32x32", 32), ("32x32@2x", 64), ("128x128", 128), ("128x128@2x", 256),
                   ("256x256", 256), ("256x256@2x", 512), ("512x512", 512), ("512x512@2x", 1024)] {
    try! draw(px).write(to: URL(fileURLWithPath: "\(out)/icon_\(name).png"))
}
