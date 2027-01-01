import Foundation
import CoreGraphics
import CoreText

/// Icons of notes, file attachments and sound comments, drawn as shapes (our own drawings).
public enum NoteIcons {
    /// Note icons: the standard names (ISO 32000-2 §12.5.6.4) and the extra ones other editors offer.
    public static let noteIcons = ["Comment", "Key", "Note", "Help", "NewParagraph", "Paragraph", "Insert", "Check",
                                   "Circle", "Cross", "CrossHairs", "RightArrow", "RightPointer", "Star", "UpArrow", "UpLeftArrow"]
    public static let attachmentIcons = ["PushPin", "Paperclip", "Graph", "Tag"]
    public static let soundIcons = ["Speaker", "Mic", "Ear"]

    public static func title(_ name: String) -> String {
        switch name {
        case "NewParagraph": return "New Paragraph"
        case "CrossHairs": return "Cross Hairs"
        case "RightArrow": return "Right Arrow"
        case "RightPointer": return "Right Pointer"
        case "UpArrow": return "Up Arrow"
        case "UpLeftArrow": return "Up Left Arrow"
        case "PushPin": return "Push Pin"
        case "Mic": return "Microphone"
        default: return name
        }
    }

    public static func draw(_ name: String, in r: CGRect, color: CGColor, ctx: CGContext) {
        let s = min(r.width, r.height)
        let b = CGRect(x: r.midX - s / 2, y: r.midY - s / 2, width: s, height: s).insetBy(dx: s * 0.06, dy: s * 0.06)
        let line = max(0.6, s * 0.05)
        ctx.saveGState()
        ctx.setLineWidth(line); ctx.setLineJoin(.round); ctx.setLineCap(.round)
        ctx.setStrokeColor(CGColor(gray: 0.15, alpha: 1)); ctx.setFillColor(color)
        func fs(_ p: CGPath) { ctx.addPath(p); ctx.fillPath(); ctx.addPath(p); ctx.strokePath() }
        func glyph(_ t: String, _ scale: Double = 0.75) {
            let f = CTFontCreateWithName("Helvetica-Bold" as CFString, b.height * scale, nil)
            let str = NSAttributedString(string: t, attributes: [NSAttributedString.Key(kCTFontAttributeName as String): f,
                                                                 NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(gray: 0.15, alpha: 1)])
            let l = CTLineCreateWithAttributedString(str)
            var asc: CGFloat = 0, desc: CGFloat = 0
            let w = CTLineGetTypographicBounds(l, &asc, &desc, nil)
            ctx.textPosition = CGPoint(x: b.midX - w / 2, y: b.midY - (asc - desc) / 2)
            CTLineDraw(l, ctx)
        }
        let rect = CGPath(roundedRect: b, cornerWidth: s * 0.12, cornerHeight: s * 0.12, transform: nil)
        switch name {
        case "Comment":
            let p = CGMutablePath()
            let body = CGRect(x: b.minX, y: b.minY + b.height * 0.25, width: b.width, height: b.height * 0.75)
            p.addRoundedRect(in: body, cornerWidth: s * 0.12, cornerHeight: s * 0.12)
            p.move(to: CGPoint(x: b.minX + b.width * 0.25, y: body.minY))
            p.addLine(to: CGPoint(x: b.minX + b.width * 0.2, y: b.minY))
            p.addLine(to: CGPoint(x: b.minX + b.width * 0.45, y: body.minY))
            fs(p)
            for k in 0..<3 {
                let y = body.minY + body.height * (0.28 + 0.22 * Double(k))
                ctx.move(to: CGPoint(x: body.minX + body.width * 0.18, y: y)); ctx.addLine(to: CGPoint(x: body.maxX - body.width * 0.18, y: y))
            }
            ctx.strokePath()
        case "Note", "Paragraph", "NewParagraph":
            let p = CGMutablePath()
            let fold = b.width * 0.28
            p.move(to: CGPoint(x: b.minX + b.width * 0.1, y: b.minY))
            p.addLine(to: CGPoint(x: b.maxX - b.width * 0.1, y: b.minY))
            p.addLine(to: CGPoint(x: b.maxX - b.width * 0.1, y: b.maxY - fold))
            p.addLine(to: CGPoint(x: b.maxX - b.width * 0.1 - fold, y: b.maxY))
            p.addLine(to: CGPoint(x: b.minX + b.width * 0.1, y: b.maxY))
            p.closeSubpath()
            fs(p)
            if name == "Note" {
                for k in 0..<4 {
                    let y = b.minY + b.height * (0.2 + 0.17 * Double(k))
                    ctx.move(to: CGPoint(x: b.minX + b.width * 0.25, y: y)); ctx.addLine(to: CGPoint(x: b.maxX - b.width * 0.3, y: y))
                }
                ctx.strokePath()
            } else { glyph(name == "Paragraph" ? "¶" : "NP", name == "Paragraph" ? 0.7 : 0.42) }
        case "Key":
            fs(rect)
            ctx.strokeEllipse(in: CGRect(x: b.minX + b.width * 0.15, y: b.midY - b.height * 0.15, width: b.width * 0.3, height: b.height * 0.3))
            ctx.move(to: CGPoint(x: b.minX + b.width * 0.45, y: b.midY)); ctx.addLine(to: CGPoint(x: b.maxX - b.width * 0.12, y: b.midY))
            ctx.move(to: CGPoint(x: b.maxX - b.width * 0.22, y: b.midY)); ctx.addLine(to: CGPoint(x: b.maxX - b.width * 0.22, y: b.midY - b.height * 0.16))
            ctx.strokePath()
        case "Help":
            fs(CGPath(ellipseIn: b, transform: nil)); glyph("?")
        case "Insert":
            let p = CGMutablePath()
            p.move(to: CGPoint(x: b.minX, y: b.minY)); p.addLine(to: CGPoint(x: b.midX, y: b.maxY)); p.addLine(to: CGPoint(x: b.maxX, y: b.minY)); p.closeSubpath()
            fs(p)
        case "Check":
            let p = CGMutablePath()
            p.move(to: CGPoint(x: b.minX, y: b.midY)); p.addLine(to: CGPoint(x: b.minX + b.width * 0.38, y: b.minY + b.height * 0.1))
            p.addLine(to: CGPoint(x: b.maxX, y: b.maxY - b.height * 0.1))
            ctx.setStrokeColor(color); ctx.setLineWidth(s * 0.18); ctx.addPath(p); ctx.strokePath()
        case "Circle":
            fs(CGPath(ellipseIn: b, transform: nil))
        case "Cross":
            ctx.setStrokeColor(color); ctx.setLineWidth(s * 0.18)
            ctx.move(to: CGPoint(x: b.minX, y: b.minY)); ctx.addLine(to: CGPoint(x: b.maxX, y: b.maxY))
            ctx.move(to: CGPoint(x: b.minX, y: b.maxY)); ctx.addLine(to: CGPoint(x: b.maxX, y: b.minY)); ctx.strokePath()
        case "CrossHairs":
            fs(CGPath(ellipseIn: b.insetBy(dx: b.width * 0.12, dy: b.height * 0.12), transform: nil))
            ctx.move(to: CGPoint(x: b.midX, y: b.minY)); ctx.addLine(to: CGPoint(x: b.midX, y: b.maxY))
            ctx.move(to: CGPoint(x: b.minX, y: b.midY)); ctx.addLine(to: CGPoint(x: b.maxX, y: b.midY)); ctx.strokePath()
        case "RightArrow", "UpArrow", "UpLeftArrow":
            let p = CGMutablePath()
            p.addLines(between: [CGPoint(x: -0.5, y: -0.15), CGPoint(x: 0.1, y: -0.15), CGPoint(x: 0.1, y: -0.4), CGPoint(x: 0.5, y: 0),
                                 CGPoint(x: 0.1, y: 0.4), CGPoint(x: 0.1, y: 0.15), CGPoint(x: -0.5, y: 0.15)])
            p.closeSubpath()
            let ang = name == "RightArrow" ? 0 : name == "UpArrow" ? Double.pi / 2 : Double.pi * 3 / 4
            var t = CGAffineTransform(translationX: b.midX, y: b.midY).rotated(by: ang).scaledBy(x: b.width, y: b.height)
            fs(p.copy(using: &t) ?? p)
        case "RightPointer":
            let p = CGMutablePath()
            p.move(to: CGPoint(x: b.minX, y: b.minY)); p.addLine(to: CGPoint(x: b.maxX, y: b.midY)); p.addLine(to: CGPoint(x: b.minX, y: b.maxY)); p.closeSubpath()
            fs(p)
        case "Star":
            let p = CGMutablePath()
            for i in 0..<10 {
                let rad = i % 2 == 0 ? b.width / 2 : b.width / 5
                let t = Double.pi / 2 + Double(i) * .pi / 5
                let pt = CGPoint(x: b.midX + rad * cos(t), y: b.midY + rad * sin(t))
                if i == 0 { p.move(to: pt) } else { p.addLine(to: pt) }
            }
            p.closeSubpath(); fs(p)
        case "PushPin":
            fs(CGPath(ellipseIn: CGRect(x: b.minX + b.width * 0.2, y: b.midY, width: b.width * 0.6, height: b.height * 0.45), transform: nil))
            ctx.move(to: CGPoint(x: b.midX, y: b.midY)); ctx.addLine(to: CGPoint(x: b.minX + b.width * 0.15, y: b.minY)); ctx.strokePath()
        case "Paperclip":
            ctx.setLineWidth(max(1, s * 0.08))
            let p = CGMutablePath()
            p.move(to: CGPoint(x: b.minX + b.width * 0.35, y: b.minY + b.height * 0.75))
            p.addLine(to: CGPoint(x: b.minX + b.width * 0.35, y: b.minY + b.height * 0.2))
            p.addArc(center: CGPoint(x: b.midX, y: b.minY + b.height * 0.2), radius: b.width * 0.15, startAngle: .pi, endAngle: 0, clockwise: false)
            p.addLine(to: CGPoint(x: b.minX + b.width * 0.65, y: b.maxY - b.height * 0.1))
            p.addArc(center: CGPoint(x: b.minX + b.width * 0.5, y: b.maxY - b.height * 0.1), radius: b.width * 0.15, startAngle: 0, endAngle: .pi, clockwise: false)
            p.addLine(to: CGPoint(x: b.minX + b.width * 0.35, y: b.minY + b.height * 0.75))
            ctx.setStrokeColor(color); ctx.addPath(p); ctx.strokePath()
        case "Graph":
            fs(rect)
            for (k, h) in [0.35, 0.6, 0.45, 0.8].enumerated() {
                let x = b.minX + b.width * (0.15 + 0.19 * Double(k))
                ctx.setFillColor(CGColor(gray: 0.15, alpha: 1))
                ctx.fill(CGRect(x: x, y: b.minY + b.height * 0.12, width: b.width * 0.12, height: b.height * 0.76 * h))
            }
        case "Tag":
            let p = CGMutablePath()
            p.addLines(between: [CGPoint(x: b.minX, y: b.midY), CGPoint(x: b.minX + b.width * 0.35, y: b.maxY - b.height * 0.15),
                                 CGPoint(x: b.maxX, y: b.maxY - b.height * 0.15), CGPoint(x: b.maxX, y: b.minY + b.height * 0.15),
                                 CGPoint(x: b.minX + b.width * 0.35, y: b.minY + b.height * 0.15)])
            p.closeSubpath(); fs(p)
            ctx.strokeEllipse(in: CGRect(x: b.minX + b.width * 0.25, y: b.midY - b.height * 0.07, width: b.width * 0.14, height: b.height * 0.14))
        case "Speaker":
            let p = CGMutablePath()
            p.addLines(between: [CGPoint(x: b.minX, y: b.midY - b.height * 0.15), CGPoint(x: b.minX + b.width * 0.25, y: b.midY - b.height * 0.15),
                                 CGPoint(x: b.minX + b.width * 0.55, y: b.minY + b.height * 0.1), CGPoint(x: b.minX + b.width * 0.55, y: b.maxY - b.height * 0.1),
                                 CGPoint(x: b.minX + b.width * 0.25, y: b.midY + b.height * 0.15), CGPoint(x: b.minX, y: b.midY + b.height * 0.15)])
            p.closeSubpath(); fs(p)
            for k in 1...2 {
                ctx.addArc(center: CGPoint(x: b.minX + b.width * 0.55, y: b.midY), radius: b.width * 0.18 * Double(k), startAngle: -.pi / 4, endAngle: .pi / 4, clockwise: false)
                ctx.strokePath()
            }
        case "Mic":
            fs(CGPath(roundedRect: CGRect(x: b.midX - b.width * 0.18, y: b.midY - b.height * 0.05, width: b.width * 0.36, height: b.height * 0.55),
                      cornerWidth: b.width * 0.18, cornerHeight: b.width * 0.18, transform: nil))
            ctx.addArc(center: CGPoint(x: b.midX, y: b.midY + b.height * 0.1), radius: b.width * 0.3, startAngle: .pi, endAngle: 0, clockwise: false)
            ctx.move(to: CGPoint(x: b.midX, y: b.midY - b.height * 0.2)); ctx.addLine(to: CGPoint(x: b.midX, y: b.minY)); ctx.strokePath()
        case "Ear":
            let p = CGMutablePath()
            p.addArc(center: CGPoint(x: b.midX, y: b.midY + b.height * 0.1), radius: b.width * 0.35, startAngle: .pi, endAngle: -.pi / 3, clockwise: true)
            p.addLine(to: CGPoint(x: b.midX - b.width * 0.1, y: b.minY))
            ctx.setStrokeColor(color); ctx.setLineWidth(max(1, s * 0.1)); ctx.addPath(p); ctx.strokePath()
        default:
            fs(rect)
        }
        ctx.restoreGState()
    }
}
