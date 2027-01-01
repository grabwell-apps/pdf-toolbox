import Foundation
import CoreGraphics
import CoreText
import ImageIO

/// Draws the look of a comment (its normal appearance stream, ISO 32000-2 §12.5.5) with Core Graphics, so every PDF
/// reader shows it the same way. The drawing is made as a one-page PDF and then copied into the file as a form.
public enum AppearanceBuilder {
    public struct Result {
        /// A one-page PDF whose page is the appearance (media box = BBox).
        public var pdf: Data
        public var bbox: CGRect
        /// Maps the BBox into page space (rotation of boxed comments).
        public var matrix: CGAffineTransform
    }

    /// The appearance of `a`, or nil for kinds the app doesn't draw.
    public static func build(_ a: Annotation) -> Result? {
        guard let kind = a.kind else { return nil }
        let rotated = kind.isBoxed && a.rotation != 0 && a.callout.isEmpty
        let box = rotated ? a.frame : a.rect
        guard box.width > 0.01, box.height > 0.01 else { return nil }
        let bbox = CGRect(origin: .zero, size: box.size)
        let matrix: CGAffineTransform
        if rotated {
            matrix = CGAffineTransform(translationX: box.midX, y: box.midY).rotated(by: a.rotation * .pi / 180)
                .translatedBy(x: -box.width / 2, y: -box.height / 2)
        } else {
            matrix = CGAffineTransform(translationX: box.minX, y: box.minY)
        }
        let data = NSMutableData()
        var media = bbox
        guard let consumer = CGDataConsumer(data: data as CFMutableData),
              let ctx = CGContext(consumer: consumer, mediaBox: &media, nil) else { return nil }
        ctx.beginPDFPage(nil)
        // Page space → local space, so drawing code can use page coordinates.
        if !rotated { ctx.translateBy(x: -box.minX, y: -box.minY) }
        let local = rotated ? bbox : box
        if a.opacity < 1 { ctx.setAlpha(a.opacity); ctx.beginTransparencyLayer(auxiliaryInfo: nil) }
        if let bm = a.blendMode { ctx.setBlendMode(blend(bm)) }
        draw(a, kind: kind, in: ctx, frame: rotated ? bbox : (kind.isBoxed ? a.frame : local))
        if a.opacity < 1 { ctx.endTransparencyLayer() }
        ctx.endPDFPage()
        ctx.closePDF()
        return Result(pdf: data as Data, bbox: bbox, matrix: matrix)
    }

    static func blend(_ n: String) -> CGBlendMode {
        switch n {
        case "Multiply": return .multiply
        case "Screen": return .screen
        case "Overlay": return .overlay
        case "Darken": return .darken
        case "Lighten": return .lighten
        case "ColorDodge": return .colorDodge
        case "ColorBurn": return .colorBurn
        case "HardLight": return .hardLight
        case "SoftLight": return .softLight
        case "Difference": return .difference
        case "Exclusion": return .exclusion
        case "Hue": return .hue
        case "Saturation": return .saturation
        case "Color": return .color
        case "Luminosity": return .luminosity
        default: return .normal
        }
    }

    public static let blendModes = ["Normal", "Multiply", "Screen", "Overlay", "Darken", "Lighten", "ColorDodge",
                                    "ColorBurn", "HardLight", "SoftLight", "Difference", "Exclusion", "Hue",
                                    "Saturation", "Color", "Luminosity"]

    static func stroke(_ ctx: CGContext, _ a: Annotation) {
        ctx.setLineWidth(a.borderWidth)
        ctx.setLineDash(phase: 0, lengths: a.dash.map { CGFloat($0) })
        ctx.setStrokeColor((a.color ?? .black).cg)
    }

    static func draw(_ a: Annotation, kind: AnnotKind, in ctx: CGContext, frame: CGRect) {
        switch kind {
        case .square, .circle:
            let r = frame.insetBy(dx: a.borderWidth / 2 + (a.cloudy > 0 ? 4 * a.cloudy : 0), dy: a.borderWidth / 2 + (a.cloudy > 0 ? 4 * a.cloudy : 0))
            guard r.width > 0, r.height > 0 else { return }
            let path = CGMutablePath()
            if a.cloudy > 0 {
                let pts = kind == .circle ? ellipsePoints(r, count: max(12, Int((r.width + r.height) / 10))) :
                    [CGPoint(x: r.minX, y: r.minY), CGPoint(x: r.maxX, y: r.minY), CGPoint(x: r.maxX, y: r.maxY), CGPoint(x: r.minX, y: r.maxY)]
                path.addPath(cloud(pts, intensity: a.cloudy))
            } else if kind == .circle { path.addEllipse(in: r) }
            else {
                let radius = (a.raw["GPDFRadius"]?.numberValue).map { CGFloat($0) } ?? 0
                path.addRoundedRect(in: r, cornerWidth: min(radius, r.width / 2), cornerHeight: min(radius, r.height / 2))
            }
            fillAndStroke(ctx, path, a)
            // A radius or diameter measurement shows its value in the middle of the circle.
            if kind == .circle, let p = a.takeoff, p.kind == .radius || p.kind == .diameter, p.showCaption, !a.contents.isEmpty {
                drawLabel(a.contents, at: CGPoint(x: r.midX, y: r.midY), a: a, in: ctx)
            }
        case .polygon, .polyLine:
            guard a.points.count >= 2 else { return }
            let path = CGMutablePath()
            if kind == .polygon && a.cloudy > 0 { path.addPath(cloud(a.points, intensity: a.cloudy)) }
            else {
                path.addLines(between: a.points)
                if kind == .polygon { path.closeSubpath() }
            }
            if kind == .polygon { fillAndStroke(ctx, path, a) } else {
                stroke(ctx, a); ctx.addPath(path); ctx.strokePath()
                endings(ctx, a, a.points)
            }
            if kind == .polygon, a.intent == "PolygonDimension" || kind == .polyLine && a.intent == "PolyLineDimension", !a.contents.isEmpty {
                let c = centroid(a.points)
                drawLabel(a.contents, at: c, a: a, in: ctx)
            } else if kind == .polyLine, a.intent == "PolyLineAngle", a.points.count >= 3, !a.contents.isEmpty {
                // An angle's value sits just inside the angle, on the line halfway between its two arms.
                let b = a.points[1]
                func unit(_ p: CGPoint) -> CGPoint { let d = hypot(p.x - b.x, p.y - b.y); return d > 0 ? CGPoint(x: (p.x - b.x) / d, y: (p.y - b.y) / d) : .zero }
                let u = unit(a.points[0]), v = unit(a.points[2])
                var m = CGPoint(x: u.x + v.x, y: u.y + v.y)
                let ml = hypot(m.x, m.y)
                m = ml > 0.01 ? CGPoint(x: m.x / ml, y: m.y / ml) : CGPoint(x: -u.y, y: u.x)
                let off = max(a.fontSize, 9) * 2.8
                drawLabel(a.contents, at: CGPoint(x: b.x + m.x * off, y: b.y + m.y * off), a: a, in: ctx)
            }
        case .line:
            guard a.points.count == 2 else { return }
            drawLine(a, in: ctx)
        case .ink:
            ctx.setLineCap(.round); ctx.setLineJoin(.round)
            ctx.setStrokeColor((a.color ?? .black).cg)
            for (si, s) in a.ink.enumerated() {
                let pr = si < a.pressure.count ? a.pressure[si] : []
                if s.count == 1 {
                    ctx.setFillColor((a.color ?? .black).cg)
                    ctx.fillEllipse(in: CGRect(x: s[0].x - a.borderWidth / 2, y: s[0].y - a.borderWidth / 2, width: a.borderWidth, height: a.borderWidth))
                } else if pr.count == s.count {
                    for i in 1..<s.count {
                        ctx.setLineWidth(a.borderWidth * (0.35 + 0.9 * (pr[i - 1] + pr[i]) / 2))
                        ctx.move(to: s[i - 1]); ctx.addLine(to: s[i]); ctx.strokePath()
                    }
                } else {
                    ctx.setLineWidth(a.borderWidth)
                    ctx.setLineDash(phase: 0, lengths: a.dash.map { CGFloat($0) })
                    ctx.addPath(smooth(s)); ctx.strokePath()
                }
            }
        case .highlight, .underline, .squiggly, .strikeOut:
            let c = (a.color ?? (kind == .highlight ? .yellow : .red)).cg
            for q in a.quads where q.count == 4 {
                let ul = q[0], ur = q[1], ll = q[2], lr = q[3]
                let h = hypot(ul.x - ll.x, ul.y - ll.y)
                switch kind {
                case .highlight:
                    if a.blendMode == nil { ctx.setBlendMode(.multiply) }
                    ctx.setFillColor(c)
                    let p = CGMutablePath()
                    let bulge = h * 0.12
                    p.move(to: ll); p.addLine(to: lr)
                    p.addCurve(to: ur, control1: CGPoint(x: lr.x + bulge, y: lr.y), control2: CGPoint(x: ur.x + bulge, y: ur.y))
                    p.addLine(to: ul)
                    p.addCurve(to: ll, control1: CGPoint(x: ul.x - bulge, y: ul.y), control2: CGPoint(x: ll.x - bulge, y: ll.y))
                    ctx.addPath(p); ctx.fillPath()
                case .underline, .strikeOut:
                    let t = kind == .underline ? 0.08 : 0.5
                    let w = max(0.5, h / 14)
                    let a1 = CGPoint(x: ll.x + (ul.x - ll.x) * t, y: ll.y + (ul.y - ll.y) * t)
                    let b1 = CGPoint(x: lr.x + (ur.x - lr.x) * t, y: lr.y + (ur.y - lr.y) * t)
                    ctx.setStrokeColor(c); ctx.setLineWidth(w)
                    ctx.move(to: a1); ctx.addLine(to: b1); ctx.strokePath()
                default:
                    // Squiggly: a zigzag along the bottom.
                    let w = max(0.5, h / 18), amp = max(1, h / 10), step = max(2, h / 6)
                    let len = hypot(lr.x - ll.x, lr.y - ll.y)
                    guard len > 0 else { continue }
                    let ux = (lr.x - ll.x) / len, uy = (lr.y - ll.y) / len
                    let base = CGPoint(x: ll.x + (ul.x - ll.x) * 0.08, y: ll.y + (ul.y - ll.y) * 0.08)
                    ctx.setStrokeColor(c); ctx.setLineWidth(w)
                    var d: CGFloat = 0, up = true
                    ctx.move(to: base)
                    while d < len {
                        d = min(len, d + step)
                        let off = up ? amp : 0
                        ctx.addLine(to: CGPoint(x: base.x + ux * d - uy * off, y: base.y + uy * d + ux * off))
                        up.toggle()
                    }
                    ctx.strokePath()
                }
            }
        case .caret:
            let r = frame
            ctx.setFillColor((a.color ?? .blue).cg)
            let p = CGMutablePath()
            p.move(to: CGPoint(x: r.minX, y: r.minY))
            p.addQuadCurve(to: CGPoint(x: r.midX, y: r.maxY), control: CGPoint(x: r.midX - r.width * 0.08, y: r.midY))
            p.addQuadCurve(to: CGPoint(x: r.maxX, y: r.minY), control: CGPoint(x: r.midX + r.width * 0.08, y: r.midY))
            p.addQuadCurve(to: CGPoint(x: r.minX, y: r.minY), control: CGPoint(x: r.midX, y: r.minY + r.height * 0.3))
            ctx.addPath(p); ctx.fillPath()
        case .note:
            NoteIcons.draw(a.icon ?? "Note", in: frame, color: (a.color ?? .yellow).cg, ctx: ctx)
        case .fileAttachment:
            NoteIcons.draw(a.icon ?? "PushPin", in: frame, color: (a.color ?? .blue).cg, ctx: ctx)
        case .sound:
            NoteIcons.draw(a.icon ?? "Speaker", in: frame, color: (a.color ?? .blue).cg, ctx: ctx)
        case .freeText:
            drawFreeText(a, frame: frame, in: ctx)
        case .stamp:
            drawStamp(a, frame: frame, in: ctx)
        case .redact:
            ctx.setStrokeColor((a.color ?? .red).cg); ctx.setLineWidth(1)
            for q in a.quads where q.count == 4 { ctx.stroke(Annotation.quadBounds(q)) }
            if a.quads.isEmpty { ctx.stroke(frame.insetBy(dx: 0.5, dy: 0.5)) }
        }
    }

    static func fillAndStroke(_ ctx: CGContext, _ path: CGPath, _ a: Annotation) {
        if let f = a.interior { ctx.setFillColor(f.cg); ctx.addPath(path); ctx.fillPath() }
        if a.color != nil, a.borderWidth > 0 { stroke(ctx, a); ctx.addPath(path); ctx.strokePath() }
    }

    static func ellipsePoints(_ r: CGRect, count: Int) -> [CGPoint] {
        (0..<count).map { i in
            let t = Double(i) / Double(count) * 2 * .pi
            return CGPoint(x: r.midX + r.width / 2 * cos(t), y: r.midY + r.height / 2 * sin(t))
        }
    }

    /// A closed polygon with a scalloped ("cloudy") border, arcs bulging outwards.
    static func cloud(_ pts: [CGPoint], intensity: Double) -> CGPath {
        let path = CGMutablePath()
        guard pts.count >= 2 else { return path }
        let radius = 4 + 4 * intensity
        // Orientation: positive area = counter-clockwise; arcs bulge to the outside.
        var area = 0.0
        for i in 0..<pts.count { let a = pts[i], b = pts[(i + 1) % pts.count]; area += a.x * b.y - b.x * a.y }
        let ccw = area > 0
        var first = true
        for i in 0..<pts.count {
            let a = pts[i], b = pts[(i + 1) % pts.count]
            let len = hypot(b.x - a.x, b.y - a.y)
            let n = max(1, Int((len / (radius * 1.6)).rounded()))
            for k in 0..<n {
                let p0 = CGPoint(x: a.x + (b.x - a.x) * Double(k) / Double(n), y: a.y + (b.y - a.y) * Double(k) / Double(n))
                let p1 = CGPoint(x: a.x + (b.x - a.x) * Double(k + 1) / Double(n), y: a.y + (b.y - a.y) * Double(k + 1) / Double(n))
                let mid = CGPoint(x: (p0.x + p1.x) / 2, y: (p0.y + p1.y) / 2)
                let dx = p1.x - p0.x, dy = p1.y - p0.y, l = max(hypot(dx, dy), 0.001)
                let nx = ccw ? dy / l : -dy / l, ny = ccw ? -dx / l : dx / l
                let bulge = l * 0.55
                if first { path.move(to: p0); first = false }
                path.addQuadCurve(to: p1, control: CGPoint(x: mid.x + nx * bulge, y: mid.y + ny * bulge))
            }
        }
        path.closeSubpath()
        return path
    }

    /// A smooth path through the points of a freehand stroke (midpoint quadratic curves).
    static func smooth(_ s: [CGPoint]) -> CGPath {
        let p = CGMutablePath()
        guard s.count > 1 else { return p }
        p.move(to: s[0])
        if s.count == 2 { p.addLine(to: s[1]); return p }
        for i in 1..<s.count - 1 {
            let mid = CGPoint(x: (s[i].x + s[i + 1].x) / 2, y: (s[i].y + s[i + 1].y) / 2)
            p.addQuadCurve(to: mid, control: s[i])
        }
        p.addLine(to: s[s.count - 1])
        return p
    }

    static func centroid(_ pts: [CGPoint]) -> CGPoint {
        guard !pts.isEmpty else { return .zero }
        return CGPoint(x: pts.map(\.x).reduce(0, +) / Double(pts.count), y: pts.map(\.y).reduce(0, +) / Double(pts.count))
    }

    // MARK: lines

    static func drawLine(_ a: Annotation, in ctx: CGContext) {
        var p1 = a.points[0], p2 = a.points[1]
        let dx = p2.x - p1.x, dy = p2.y - p1.y, len = max(hypot(dx, dy), 0.001)
        let nx = -dy / len, ny = dx / len
        stroke(ctx, a)
        if a.leaderLength != 0 {
            // Dimension line: offset from the measured points by the leader length, with leader lines.
            let off = a.leaderLength, ext = a.leaderExtension * (off < 0 ? -1 : 1), o = a.leaderOffset * (off < 0 ? -1 : 1)
            let q1 = CGPoint(x: p1.x + nx * off, y: p1.y + ny * off), q2 = CGPoint(x: p2.x + nx * off, y: p2.y + ny * off)
            ctx.setLineDash(phase: 0, lengths: [])
            for (p, q) in [(p1, q1), (p2, q2)] {
                ctx.move(to: CGPoint(x: p.x + nx * o, y: p.y + ny * o))
                ctx.addLine(to: CGPoint(x: q.x + nx * ext, y: q.y + ny * ext))
            }
            ctx.strokePath()
            stroke(ctx, a)
            p1 = q1; p2 = q2
        }
        let label = a.showCaption && !a.contents.isEmpty ? a.contents : nil
        if let text = label, !a.captionTop {
            // Inline caption: the line breaks around the text.
            let w = textWidth(text, a) + 4
            let mid = CGPoint(x: (p1.x + p2.x) / 2, y: (p1.y + p2.y) / 2)
            let ux = dx / len, uy = dy / len
            let gap = min(w / 2, len / 2)
            ctx.move(to: p1); ctx.addLine(to: CGPoint(x: mid.x - ux * gap, y: mid.y - uy * gap))
            ctx.move(to: CGPoint(x: mid.x + ux * gap, y: mid.y + uy * gap)); ctx.addLine(to: p2)
            ctx.strokePath()
            drawLabel(text, at: mid, a: a, in: ctx, angle: atan2(dy, dx))
        } else {
            ctx.move(to: p1); ctx.addLine(to: p2); ctx.strokePath()
            if let text = label {
                let mid = CGPoint(x: (p1.x + p2.x) / 2 + nx * (a.fontSize * 0.8), y: (p1.y + p2.y) / 2 + ny * (a.fontSize * 0.8))
                drawLabel(text, at: mid, a: a, in: ctx, angle: atan2(dy, dx))
            }
        }
        endings(ctx, a, [p1, p2])
    }

    static func endings(_ ctx: CGContext, _ a: Annotation, _ pts: [CGPoint]) {
        guard pts.count >= 2 else { return }
        ctx.setLineDash(phase: 0, lengths: [])
        ending(ctx, a, a.startEnding, at: pts[0], from: pts[1])
        ending(ctx, a, a.endEnding, at: pts[pts.count - 1], from: pts[pts.count - 2])
    }

    /// One line ending at `p`, the line coming from `from`.
    static func ending(_ ctx: CGContext, _ a: Annotation, _ e: LineEnding, at p: CGPoint, from: CGPoint) {
        guard e != .none else { return }
        let s = max(3, a.borderWidth * 3) * (a.raw["GPDFEndScale"]?.numberValue ?? 1)
        let ang = atan2(p.y - from.y, p.x - from.x)
        ctx.saveGState()
        ctx.translateBy(x: p.x, y: p.y); ctx.rotate(by: ang)
        let fill = a.interior?.cg
        let path = CGMutablePath()
        var closed = false
        switch e {
        case .square: path.addRect(CGRect(x: -s / 2, y: -s / 2, width: s, height: s)); closed = true
        case .circle: path.addEllipse(in: CGRect(x: -s / 2, y: -s / 2, width: s, height: s)); closed = true
        case .diamond: path.addLines(between: [CGPoint(x: s / 2, y: 0), CGPoint(x: 0, y: s / 2), CGPoint(x: -s / 2, y: 0), CGPoint(x: 0, y: -s / 2)]); path.closeSubpath(); closed = true
        case .openArrow: path.addLines(between: [CGPoint(x: -s * 1.6, y: s * 0.8), .zero, CGPoint(x: -s * 1.6, y: -s * 0.8)])
        case .closedArrow: path.addLines(between: [CGPoint(x: -s * 1.6, y: s * 0.8), .zero, CGPoint(x: -s * 1.6, y: -s * 0.8)]); path.closeSubpath(); closed = true
        case .rOpenArrow: path.addLines(between: [CGPoint(x: s * 1.6, y: s * 0.8), .zero, CGPoint(x: s * 1.6, y: -s * 0.8)])
        case .rClosedArrow: path.addLines(between: [CGPoint(x: s * 1.6, y: s * 0.8), .zero, CGPoint(x: s * 1.6, y: -s * 0.8)]); path.closeSubpath(); closed = true
        case .butt: path.addLines(between: [CGPoint(x: 0, y: s / 2), CGPoint(x: 0, y: -s / 2)])
        case .slash: path.addLines(between: [CGPoint(x: s * 0.3, y: s / 2), CGPoint(x: -s * 0.3, y: -s / 2)])
        case .none: break
        }
        if closed, let f = fill { ctx.setFillColor(f); ctx.addPath(path); ctx.fillPath() }
        ctx.setStrokeColor((a.color ?? .black).cg); ctx.setLineWidth(a.borderWidth)
        ctx.addPath(path); ctx.strokePath()
        ctx.restoreGState()
    }

    // MARK: text

    static func font(_ a: Annotation, size: Double? = nil) -> CTFont {
        var f = CTFontCreateWithName(a.fontName as CFString, size ?? a.fontSize, nil)
        var traits: CTFontSymbolicTraits = []
        if a.bold { traits.insert(.traitBold) }
        if a.italic { traits.insert(.traitItalic) }
        if !traits.isEmpty, let g = CTFontCreateCopyWithSymbolicTraits(f, size ?? a.fontSize, nil, traits, traits) { f = g }
        return f
    }

    public static func attributed(_ text: String, _ a: Annotation, size: Double? = nil) -> NSAttributedString {
        var align: CTTextAlignment = a.alignment == 1 ? .center : a.alignment == 2 ? .right : .natural
        let setting = withUnsafeMutablePointer(to: &align) { ptr in
            CTParagraphStyleSetting(spec: .alignment, valueSize: MemoryLayout<CTTextAlignment>.size, value: ptr)
        }
        let para = [setting].withUnsafeBufferPointer { CTParagraphStyleCreate($0.baseAddress, 1) }
        var attrs: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): font(a, size: size),
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): a.textColor.cg,
            NSAttributedString.Key(kCTParagraphStyleAttributeName as String): para,
        ]
        if a.underlineText { attrs[NSAttributedString.Key(kCTUnderlineStyleAttributeName as String)] = CTUnderlineStyle.single.rawValue }
        return NSAttributedString(string: text, attributes: attrs)
    }

    static func textWidth(_ text: String, _ a: Annotation) -> Double {
        let line = CTLineCreateWithAttributedString(attributed(text, a))
        return CTLineGetTypographicBounds(line, nil, nil, nil)
    }

    /// The size a text comment needs for its text (Fit Box by Text Content): width capped at `maxWidth`.
    public static func fittingSize(_ text: String, _ a: Annotation, maxWidth: Double) -> CGSize {
        let pad = textPadding(a) * 2
        let fs = CTFramesetterCreateWithAttributedString(attributed(text.isEmpty ? " " : text, a))
        let s = CTFramesetterSuggestFrameSizeWithConstraints(fs, CFRange(location: 0, length: 0), nil,
                                                              CGSize(width: max(10, maxWidth - pad), height: .greatestFiniteMagnitude), nil)
        return CGSize(width: ceil(s.width) + pad + 1, height: ceil(s.height) + pad + 1)
    }

    static func textPadding(_ a: Annotation) -> Double { (a.borderColor != nil ? a.borderWidth : 0) + 2 }

    static func drawLabel(_ text: String, at p: CGPoint, a: Annotation, in ctx: CGContext, angle: Double = 0) {
        var la = a; la.alignment = 0; la.textColor = a.color ?? .black
        let line = CTLineCreateWithAttributedString(attributed(text, la))
        var asc: CGFloat = 0, desc: CGFloat = 0
        let w = CTLineGetTypographicBounds(line, &asc, &desc, nil)
        ctx.saveGState()
        ctx.translateBy(x: p.x, y: p.y)
        var ang = angle
        if ang > .pi / 2 || ang < -.pi / 2 { ang += .pi }   // never upside down
        ctx.rotate(by: ang)
        ctx.textPosition = CGPoint(x: -w / 2, y: -(asc - desc) / 2)
        CTLineDraw(line, ctx)
        ctx.restoreGState()
    }

    static func drawFreeText(_ a: Annotation, frame: CGRect, in ctx: CGContext) {
        var box = frame
        if !a.callout.isEmpty, a.callout.count >= 2 {
            // Callout arm: from the arrow point to the knee (and on to the box).
            stroke(ctx, a); ctx.setStrokeColor((a.borderColor ?? a.textColor).cg)
            ctx.setLineDash(phase: 0, lengths: [])
            ctx.addLines(between: a.callout); ctx.strokePath()
            var arm = a; arm.color = a.borderColor ?? a.textColor
            ending(ctx, arm, a.startEnding == .none ? .openArrow : a.startEnding, at: a.callout[0], from: a.callout[1])
            box = a.frame
        }
        let path = CGPath(rect: box.insetBy(dx: (a.borderColor != nil ? a.borderWidth / 2 : 0), dy: (a.borderColor != nil ? a.borderWidth / 2 : 0)), transform: nil)
        if let bg = a.color { ctx.setFillColor(bg.cg); ctx.addPath(path); ctx.fillPath() }
        if let bc = a.borderColor, a.borderWidth > 0 {
            ctx.setStrokeColor(bc.cg); ctx.setLineWidth(a.borderWidth)
            ctx.setLineDash(phase: 0, lengths: a.dash.map { CGFloat($0) })
            if a.cloudy > 0 {
                let r = box.insetBy(dx: 4 * a.cloudy, dy: 4 * a.cloudy)
                ctx.addPath(cloud([CGPoint(x: r.minX, y: r.minY), CGPoint(x: r.maxX, y: r.minY), CGPoint(x: r.maxX, y: r.maxY), CGPoint(x: r.minX, y: r.maxY)], intensity: a.cloudy))
            } else { ctx.addPath(path) }
            ctx.strokePath()
        }
        let pad = textPadding(a)
        let textBox = box.insetBy(dx: pad, dy: pad)
        guard textBox.width > 1, textBox.height > 1, !a.contents.isEmpty else { return }
        // Comb text (T-A5.60): one character centred in each of n equal cells across the box.
        if let n = a.raw["GPDFComb"]?.intValue, n > 0 {
            let cell = box.width / CGFloat(n)
            ctx.saveGState(); ctx.clip(to: box)
            for (i, ch) in a.contents.prefix(n).enumerated() {
                let line = CTLineCreateWithAttributedString(attributed(String(ch), a))
                var asc: CGFloat = 0, desc: CGFloat = 0
                let w = CTLineGetTypographicBounds(line, &asc, &desc, nil)
                ctx.textPosition = CGPoint(x: box.minX + cell * (CGFloat(i) + 0.5) - w / 2, y: box.midY - (asc - desc) / 2)
                CTLineDraw(line, ctx)
            }
            ctx.restoreGState()
            return
        }
        let fs = CTFramesetterCreateWithAttributedString(attributed(a.contents, a))
        // Top-aligned: a frame as tall as the text needs, placed at the top of the box.
        let need = CTFramesetterSuggestFrameSizeWithConstraints(fs, CFRange(location: 0, length: 0), nil, CGSize(width: textBox.width, height: .greatestFiniteMagnitude), nil)
        let h = min(textBox.height, ceil(need.height) + 1)
        let r = CGRect(x: textBox.minX, y: textBox.maxY - h, width: textBox.width, height: h)
        ctx.saveGState(); ctx.clip(to: box)
        CTFrameDraw(CTFramesetterCreateFrame(fs, CFRange(location: 0, length: 0), CGPath(rect: r, transform: nil), nil), ctx)
        ctx.restoreGState()
    }

    // MARK: stamps

    /// Colour family of a standard stamp: green for approvals, red for refusals and warnings, blue for the rest.
    public static func stampColor(_ name: String) -> AnnotColor {
        let n = name.lowercased().replacingOccurrences(of: " ", with: "")
        let red = ["notapproved", "rejected", "void", "confidential", "topsecret", "expired", "emergency", "notforpublicrelease", "asis"]
        let green = ["approved", "accepted", "completed", "final", "paid", "received", "reviewed", "revised", "sold", "forpublicrelease", "witness"]
        if red.contains(n) { return AnnotColor(0.78, 0.1, 0.1) }
        if green.contains(n) { return AnnotColor(0.13, 0.5, 0.17) }
        return AnnotColor(0.12, 0.25, 0.65)
    }

    static func drawStamp(_ a: Annotation, frame r: CGRect, in ctx: CGContext) {
        if let d = a.stampPDF {
            drawStampContent(d, in: r, ctx: ctx)
            return
        }
        let label = Stamps.title(for: a.icon ?? "Draft").uppercased()
        let col = a.color ?? stampColor(a.icon ?? "Draft")
        let lw = max(1.5, min(r.width, r.height) * 0.05)
        let box = r.insetBy(dx: lw, dy: lw)
        ctx.setStrokeColor(col.cg); ctx.setLineWidth(lw)
        ctx.addPath(CGPath(roundedRect: box, cornerWidth: min(box.height * 0.25, 10), cornerHeight: min(box.height * 0.25, 10), transform: nil))
        ctx.strokePath()
        var t = a
        t.fontName = "Helvetica"; t.bold = true; t.italic = false; t.underlineText = false; t.textColor = col; t.alignment = 1
        let detail = a.stampDetail ?? ""
        let mainH = detail.isEmpty ? box.height * 0.62 : box.height * 0.48
        var size = mainH
        let w = textWidth(label, Annotation.with(t, size: size))
        if w > box.width * 0.9 { size *= box.width * 0.9 / w }
        t.fontSize = size
        let line = CTLineCreateWithAttributedString(attributed(label, t))
        var asc: CGFloat = 0, desc: CGFloat = 0
        let lwid = CTLineGetTypographicBounds(line, &asc, &desc, nil)
        let mainY = detail.isEmpty ? box.midY - (asc - desc) / 2 : box.midY + box.height * 0.04
        ctx.textPosition = CGPoint(x: box.midX - lwid / 2, y: mainY)
        CTLineDraw(line, ctx)
        if !detail.isEmpty {
            var dt = t; dt.bold = false; dt.fontSize = max(4, box.height * 0.2)
            let dw = textWidth(detail, dt)
            if dw > box.width * 0.92 { dt.fontSize *= box.width * 0.92 / dw }
            let dl = CTLineCreateWithAttributedString(attributed(detail, dt))
            let dwid = CTLineGetTypographicBounds(dl, nil, nil, nil)
            ctx.textPosition = CGPoint(x: box.midX - dwid / 2, y: box.minY + box.height * 0.14)
            CTLineDraw(dl, ctx)
        }
    }

    /// Draws a custom stamp: the first page of a PDF (kept as drawing) or an image, fitted into the box.
    static func drawStampContent(_ d: Data, in r: CGRect, ctx: CGContext) {
        if let doc = CGPDFDocument(CGDataProvider(data: d as CFData)!), let page = doc.page(at: 1) {
            let b = page.getBoxRect(.cropBox)
            let s = min(r.width / b.width, r.height / b.height)
            ctx.saveGState()
            ctx.translateBy(x: r.midX - b.width * s / 2, y: r.midY - b.height * s / 2)
            ctx.scaleBy(x: s, y: s); ctx.translateBy(x: -b.minX, y: -b.minY)
            ctx.drawPDFPage(page)
            ctx.restoreGState()
        } else if let src = CGImageSourceCreateWithData(d as CFData, nil), let img = CGImageSourceCreateImageAtIndex(src, 0, nil) {
            let iw = Double(img.width), ih = Double(img.height)
            let s = min(r.width / iw, r.height / ih)
            ctx.draw(img, in: CGRect(x: r.midX - iw * s / 2, y: r.midY - ih * s / 2, width: iw * s, height: ih * s))
        }
    }
}

extension Annotation {
    static func with(_ a: Annotation, size: Double) -> Annotation { var b = a; b.fontSize = size; return b }
}
