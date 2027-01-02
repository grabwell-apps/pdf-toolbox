import Foundation
import CoreGraphics
import CoreText
import CoreImage
import CoreImage.CIFilterBuiltins
import ImageIO
import PDFKit

/// How an applied redaction looks (T-A7.13–T-A7.15).
public struct RedactionLook: Codable, Equatable, Sendable {
    public enum Alignment: Int, Codable, CaseIterable, Sendable { case left, center, right }
    /// Fill colour as RRGGBB, or nil for no fill (the area is left blank).
    public var fill: String? = "000000"
    public var overlayText = ""
    public var textColour = "FFFFFF"
    /// nil = fit the text to the area.
    public var fontSize: Double?
    public var alignment: Alignment = .center
    public var repeatText = false
    /// A picture of what was there, made unreadable, instead of the fill (T-A7.14). The content itself is removed
    /// either way; only this picture, made from it, is drawn over the area.
    public enum Effect: String, Codable, CaseIterable, Sendable { case blur, extraBlur, pixelate, extraPixelate }
    public var effect: Effect?
    public init() {}

    enum CodingKeys: String, CodingKey { case fill, overlayText, textColour, fontSize, alignment, repeatText, effect }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        fill = try c.decodeIfPresent(String.self, forKey: .fill)
        overlayText = (try? c.decodeIfPresent(String.self, forKey: .overlayText)) ?? ""
        textColour = (try? c.decodeIfPresent(String.self, forKey: .textColour)) ?? "FFFFFF"
        fontSize = try? c.decodeIfPresent(Double.self, forKey: .fontSize)
        alignment = (try? c.decodeIfPresent(Alignment.self, forKey: .alignment)) ?? .center
        repeatText = (try? c.decodeIfPresent(Bool.self, forKey: .repeatText)) ?? false
        effect = try? c.decodeIfPresent(Effect.self, forKey: .effect)
    }

    /// The effect's strength in points: the blur radius, or the side of one pixelated block. Strong on purpose, so
    /// that the picture left behind gives no clue to what it was made from.
    /// Our own key in a Redact annotation for the effect; other apps don't know it and use the fill colour.
    public static let effectKey = "GPDFEffect"

    /// It grows with the area's height (a line of large text needs more than a line of small text).
    public static func strength(_ e: Effect, height h: Double) -> Double {
        switch e {
        case .blur: return max(6, h * 0.4)
        case .extraBlur: return max(10, h * 0.7)
        case .pixelate: return max(8, h * 0.45)
        case .extraPixelate: return max(16, h * 0.9)
        }
    }
}

/// One area to redact, in the page's own coordinates (unrotated, origin at the bottom left of the media box).
public struct RedactionMark: Equatable, Sendable {
    public var page: Int
    /// Four corners of a convex shape (a rectangle, or the four-corner shape of a slanted line of text).
    public var quad: [CGPoint]
    public var look: RedactionLook
    /// The Redact annotation this mark comes from (its object number), which applying removes.
    public var annotation: Int?
    public init(page: Int, rect: CGRect, look: RedactionLook = RedactionLook(), annotation: Int? = nil) {
        self.page = page; quad = RedactGeometry.rect(rect.standardized); self.look = look; self.annotation = annotation
    }
    public init(page: Int, quad: [CGPoint], look: RedactionLook = RedactionLook(), annotation: Int? = nil) {
        self.page = page; self.look = look; self.annotation = annotation
        // Corners in any order: sort them around their centre.
        let cx = quad.map(\.x).reduce(0, +) / Double(max(1, quad.count)), cy = quad.map(\.y).reduce(0, +) / Double(max(1, quad.count))
        self.quad = quad.sorted { atan2($0.y - cy, $0.x - cx) < atan2($1.y - cy, $1.x - cx) }
    }
    public var bounds: CGRect { RedactGeometry.bounds(quad) }
}

public struct RedactionOptions: Sendable {
    /// What is removed under a mark (T-A7.48, T-A7.49).
    public var text = true, images = true, drawings = true
    /// Comments, form fields and links that overlap a mark are removed whole (T-A7.19).
    public var comments = true, formFields = true, links = true
    /// Pages wiped completely: nothing is kept but the redaction look (T-A7.2).
    public var wholePages: [Int: RedactionLook] = [:]
    /// Resolution of a page that can't be cleaned object by object and becomes a picture.
    public var fallbackDPI = 300.0
    public init() {}
}

public struct RedactionReport: Equatable, Sendable {
    public var glyphs = 0
    public var imagesRemoved = 0, imagesCut = 0
    public var drawingsRemoved = 0, drawingsCut = 0
    public var annotations = 0
    /// Pages that became pictures, with the reason (only a page that can't be cleaned safely).
    public var rasterised: [Int: String] = [:]
    public var pages: [Int] = []
    public var nothingFound: Bool { glyphs + imagesRemoved + imagesCut + drawingsRemoved + drawingsCut + annotations == 0 && rasterised.isEmpty }
}

public enum Redactor {
    public enum Failure: Error, CustomStringConvertible, Equatable {
        case noMarks
        case xfa
        case verificationFailed([Int])
        public var description: String {
            switch self {
            case .noMarks: return L("There is nothing to redact.")
            case .xfa: return L("This is a dynamic XFA form, which can’t be redacted. Flatten it or print it to a new PDF first.")
            case .verificationFailed(let p): return String(format: L("Redaction couldn’t be verified on pages %@; the document wasn’t changed."), p.map { String($0 + 1) }.joined(separator: ", "))
            }
        }
    }

    public struct Result { public var data: Data; public var report: RedactionReport }

    /// Removes everything under the marks for good and rewrites the whole file (never an incremental update, so no
    /// earlier version stays inside). Each changed page is checked afterwards; a page that still shows anything under
    /// a mark, or that holds content this engine can't cut, becomes a picture instead, and only that page.
    public static func apply(_ f: PDFFile, marks: [RedactionMark], options o: RedactionOptions = RedactionOptions(), producer: String) throws -> Result {
        try PageJob.check(f, name: "", modify: true)
        if f.dict(f.catalog["AcroForm"])?["XFA"] != nil, f.catalog["NeedsRendering"]?.boolValue == true { throw Failure.xfa }
        let valid = marks.filter { $0.page >= 0 && $0.page < f.pageCount && $0.quad.count >= 3 }
        guard !valid.isEmpty || !o.wholePages.isEmpty else { throw Failure.noMarks }
        var byPage: [Int: [RedactionMark]] = [:]
        for m in valid { byPage[m.page, default: []].append(m) }
        var forced: [Int: String] = [:]
        for attempt in 0..<2 {
            let (c, report) = build(f, byPage: byPage, options: o, forced: forced, producer: producer)
            // Check every changed page in an unprotected copy.
            let keep = c.encryption, keepID = c.encryptionID
            c.encryption = nil; c.encryptionID = nil
            let plain = try c.write()
            c.encryption = keep; c.encryptionID = keepID
            let g = try PDFFile(data: plain)
            var failed: [Int: String] = [:]
            for (i, ms) in byPage where report.rasterised[i] == nil && o.wholePages[i] == nil {
                let w = PageRewrite(file: g, composer: nil, marks: ms.map { RedactGeometry.ccw($0.quad) }, options: o, dryRun: true)
                _ = w.page(i)
                if w.changed || w.fallback != nil { failed[i] = L("content under a mark was still found after removing it") }
            }
            if failed.isEmpty {
                return Result(data: keep == nil ? plain : try c.write(), report: report)
            }
            if attempt == 1 { throw Failure.verificationFailed(failed.keys.sorted()) }
            forced.merge(failed) { a, _ in a }
        }
        throw Failure.verificationFailed(forced.keys.sorted())
    }

    static func build(_ f: PDFFile, byPage: [Int: [RedactionMark]], options o: RedactionOptions, forced: [Int: String], producer: String)
        -> (PDFComposer, RedactionReport) {
        let c = PDFComposer.wholeDocument(f, producer: producer)
        var report = RedactionReport()
        var removedMCIDs: [Int: Set<Int>] = [:]       // page object number → marked-content ids that lost content
        var rasterPages = Set<Int>()                    // page object numbers
        var drawable: PDFDocument?
        let pages = Set(byPage.keys).union(o.wholePages.keys).sorted()
        report.pages = pages
        for i in pages {
            let ms = byPage[i] ?? []
            let polys = ms.map { RedactGeometry.ccw($0.quad) }
            let pageNum = f.pages[i].ref?.num ?? -1
            var overlay = Data()
            var extra = c.pages[i].extraResources ?? PDFDict()
            if let whole = o.wholePages[i] {
                // Nothing of the page is kept but its boxes.
                let box = f.cropBox(i)
                let all = RedactionMark(page: i, rect: CGRect(x: box[0], y: box[1], width: box[2] - box[0], height: box[3] - box[1]), look: whole)
                c.pages[i].replacementContent = Self.overlay([all], fontName: "GRdF")
                c.pages[i].dropAnnotations = true
                var drop: [String: Set<String>] = [:]
                if let res = f.dict(f.pages[i].dict["Resources"]) {
                    for (k, v) in res.pairs { if let sub = f.dict(v) { drop[k] = Set(sub.pairs.map(\.0)) } }
                }
                c.pages[i].dropResourceNames = drop
                extra["Font"] = .dict(PDFDict([("GRdF", Self.overlayFont)]))
                c.pages[i].extraResources = extra
                c.pages[i].extraKeys["Thumb"] = .null
                c.pages[i].extraKeys["StructParents"] = .null
                rasterPages.insert(pageNum)
                report.annotations += (f.array(f.pages[i].dict["Annots"]) ?? []).count
                continue
            }
            // Blur and pixelate: pictures made from the page as it was, with the other marks already filled in.
            var effectNames: [Int: String] = [:]
            if ms.contains(where: { $0.look.effect != nil }) {
                if drawable == nil { drawable = try? PagePicture.drawable(f, producer: producer) }
                let box = f.cropBox(i)
                if let doc = drawable, let img = PagePicture.render(doc, page: i, box: box, dpi: 100, colour: .colour, annotations: false),
                   let base = Self.paint(img, marks: ms.filter { $0.look.effect == nil }, box: box) {
                    var xo = extra["XObject"]?.dictValue ?? PDFDict()
                    for (k, m) in ms.enumerated() {
                        guard let e = m.look.effect, let pic = Self.effectPicture(base, box: box, area: m.bounds, effect: e),
                              let x = PagePicture.xobject(pic, colour: .colour, compression: .jpeg, quality: 0.85) else { continue }
                        let name = "GRdFx\(k)"
                        xo[name] = .ref(c.add(x))
                        effectNames[k] = name
                    }
                    if !effectNames.isEmpty { extra["XObject"] = .dict(xo) }
                }
            }
            overlay = Self.overlay(ms, fontName: "GRdF", images: effectNames)
            var reason = forced[i]
            var w: PageRewrite?
            if reason == nil {
                let rw = PageRewrite(file: f, composer: c, marks: polys, options: o, dryRun: false)
                let content = rw.page(i)
                if let why = rw.fallback { reason = why } else {
                    w = rw
                    var out = Data("q\n".utf8); out.append(content); out.append(Data("\nQ\n".utf8)); out.append(overlay)
                    c.pages[i].replacementContent = out
                    for (cat, names) in rw.newResources {
                        var sub = extra[cat]?.dictValue ?? PDFDict()
                        for (n, v) in names { sub[n] = v }
                        extra[cat] = .dict(sub)
                    }
                    c.pages[i].dropResourceNames = rw.dropNames
                    if !rw.removedMCIDs.isEmpty { removedMCIDs[pageNum, default: []].formUnion(rw.removedMCIDs) }
                    report.glyphs += rw.glyphs; report.imagesRemoved += rw.imagesRemoved; report.imagesCut += rw.imagesCut
                    report.drawingsRemoved += rw.pathsRemoved; report.drawingsCut += rw.pathsCut
                }
            }
            if let reason {
                // This page becomes a picture with the marks painted in.
                if drawable == nil { drawable = try? PagePicture.drawable(f, producer: producer) }
                let box = f.cropBox(i)
                if let doc = drawable, let img = PagePicture.render(doc, page: i, box: box, dpi: o.fallbackDPI, colour: .colour, annotations: false),
                   let painted = Self.paint(img, marks: ms, box: box),
                   let x = PagePicture.xobject(painted, colour: .colour, compression: .jpeg, quality: 0.9) {
                    c.pages[i] = PDFComposer.Page(file: f, index: i)
                    PagePicture.replace(c, f, page: i, image: x)
                    extra = c.pages[i].extraResources ?? PDFDict()
                    var out = c.pages[i].replacementContent ?? Data()
                    // The effects are painted into the page picture already.
                    out.append(Data("\n".utf8)); out.append(Self.overlay(ms, fontName: "GRdF", painted: true))
                    c.pages[i].replacementContent = out
                } else {
                    // Can't even draw the page: nothing of it is kept.
                    c.pages[i].replacementContent = overlay
                    var drop: [String: Set<String>] = [:]
                    if let res = f.dict(f.pages[i].dict["Resources"]) { for (k, v) in res.pairs { if let sub = f.dict(v) { drop[k] = Set(sub.pairs.map(\.0)) } } }
                    c.pages[i].dropResourceNames = drop
                }
                report.rasterised[i] = reason
                rasterPages.insert(pageNum)
            }
            _ = w
            extra["Font"] = .dict((extra["Font"]?.dictValue ?? PDFDict()).merging([("GRdF", Self.overlayFont)]))
            c.pages[i].extraResources = extra
            c.pages[i].extraKeys["Thumb"] = .null
            // Annotations: the applied Redact marks, and whatever overlaps a mark.
            let used = Set(ms.compactMap(\.annotation))
            var drop = Set<Int>()
            var dropSubtypes = Set<String>()
            var dropped = Set<Int>()
            let annots = f.array(f.pages[i].dict["Annots"]) ?? []
            for a in annots {
                guard let d = f.dict(a) else { continue }
                let t = d.name("Subtype") ?? ""
                let num = a.refValue?.num
                var remove = false
                if t == "Redact" { remove = num.map { used.contains($0) } ?? false }
                else if t != "Popup", let r = f.array(d["Rect"])?.compactMap({ f.resolve($0).numberValue }), r.count == 4 {
                    let q = RedactGeometry.rect(CGRect(x: min(r[0], r[2]), y: min(r[1], r[3]), width: abs(r[2] - r[0]), height: abs(r[3] - r[1])))
                    if polys.contains(where: { RedactGeometry.overlaps(q, $0) }) {
                        remove = t == "Widget" ? o.formFields : t == "Link" ? o.links : o.comments
                    }
                }
                guard remove else { continue }
                report.annotations += t == "Redact" ? 0 : 1
                if let num { drop.insert(num); dropped.insert(num) } else { dropSubtypes.insert(t) }
            }
            // Pop-ups go with their comment.
            for a in annots {
                guard let d = f.dict(a), d.name("Subtype") == "Popup", let num = a.refValue?.num, let p = d["Parent"]?.refValue?.num, dropped.contains(p) else { continue }
                drop.insert(num)
            }
            c.pages[i].dropAnnotationRefs = drop
            c.pages[i].dropAnnotationSubtypes.formUnion(dropSubtypes)
        }
        // Tags: alternate and actual text of tagged content that was removed goes too (it would repeat it).
        if !removedMCIDs.isEmpty || !rasterPages.isEmpty {
            c.objectTransform = { file, _, obj in
                guard case .dict(var d) = obj, d["S"] != nil, d["ActualText"] != nil || d["Alt"] != nil || d["E"] != nil,
                      let pg = d["Pg"]?.refValue?.num else { return obj }
                var hit = rasterPages.contains(pg)
                if !hit, let ids = removedMCIDs[pg] {
                    func touches(_ k: PDFObject?) -> Bool {
                        switch file.resolve(k) {
                        case .int(let n): return ids.contains(n)
                        case .array(let a): return a.contains { touches($0) }
                        case .dict(let m): if let n = m.int("MCID") { return (m["Pg"]?.refValue?.num ?? pg) == pg && ids.contains(n) }; return false
                        default: return false
                        }
                    }
                    hit = touches(d["K"])
                }
                guard hit else { return obj }
                d["ActualText"] = nil; d["Alt"] = nil; d["E"] = nil
                return .dict(d)
            }
        }
        return (c, report)
    }

    // MARK: look

    static let overlayFont: PDFObject = .dict(PDFDict([("Type", .name("Font")), ("Subtype", .name("Type1")), ("BaseFont", .name("Helvetica")),
                                                       ("Encoding", .name("WinAnsiEncoding"))]))

    static func rgb(_ hex: String) -> (Double, Double, Double) {
        let v = Int(hex.trimmingCharacters(in: CharacterSet(charactersIn: "#")), radix: 16) ?? 0
        return (Double((v >> 16) & 255) / 255, Double((v >> 8) & 255) / 255, Double(v & 255) / 255)
    }

    /// The boxes and overlay text drawn over the redacted areas, tagged so the check after applying skips them.
    /// `images` are effect pictures (by mark index) drawn instead of the fill; with `painted` the effects are in the
    /// page picture underneath, so those marks get no fill.
    static func overlay(_ marks: [RedactionMark], fontName: String, images: [Int: String] = [:], painted: Bool = false) -> Data {
        guard !marks.isEmpty else { return Data() }
        var s = "/GPDFRedaction BMC\nq\n"
        func n(_ v: Double) -> String { String(format: "%.3f", v) }
        let helvetica = CTFontCreateWithName("Helvetica" as CFString, 1000, nil)
        func width(_ text: String) -> Double {
            let a = NSAttributedString(string: text, attributes: [kCTFontAttributeName as NSAttributedString.Key: helvetica])
            return Double(CTLineGetTypographicBounds(CTLineCreateWithAttributedString(a), nil, nil, nil)) / 1000
        }
        for (k, m) in marks.enumerated() {
            let q = m.quad
            if let name = images[k] {
                let b = m.bounds
                s += "q \(n(q[0].x)) \(n(q[0].y)) m\n"
                for p in q.dropFirst() { s += "\(n(p.x)) \(n(p.y)) l\n" }
                s += "h W n \(n(b.width)) 0 0 \(n(b.height)) \(n(b.minX)) \(n(b.minY)) cm /\(name) Do Q\n"
            } else if painted && m.look.effect != nil {
            } else if let fill = m.look.fill {
                let (r, g, b) = rgb(fill)
                s += "\(n(r)) \(n(g)) \(n(b)) rg\n\(n(q[0].x)) \(n(q[0].y)) m\n"
                for p in q.dropFirst() { s += "\(n(p.x)) \(n(p.y)) l\n" }
                s += "h f\n"
            }
            let text = m.look.overlayText.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { continue }
            let box = m.bounds.insetBy(dx: 1, dy: 0.5)
            guard box.width > 2, box.height > 2 else { continue }
            let w1 = max(width(text), 0.01)
            let size = m.look.fontSize ?? max(3, min(box.height * 0.75, (box.width - 2) / w1))
            let (r, g, b) = rgb(m.look.textColour)
            let bytes = text.data(using: .windowsCP1252, allowLossyConversion: true) ?? Data()
            var lit = "("
            for c in bytes { lit += c == 40 || c == 41 || c == 92 ? "\\" + String(UnicodeScalar(c)) : c < 32 || c > 126 ? String(format: "\\%03o", c) : String(UnicodeScalar(c)) }
            lit += ")"
            s += "q \(n(box.minX)) \(n(box.minY)) \(n(box.width)) \(n(box.height)) re W n\nBT /\(fontName) \(n(size)) Tf \(n(r)) \(n(g)) \(n(b)) rg\n"
            let tw = w1 * size
            var lines: [Double] = []
            if m.look.repeatText {
                var y = box.maxY - size * 0.85
                while y > box.minY - size * 0.2 { lines.append(y); y -= size * 1.15 }
            } else { lines = [box.midY - size * 0.35] }
            for y in lines {
                if m.look.repeatText {
                    var x = box.minX
                    while x < box.maxX { s += "1 0 0 1 \(n(x)) \(n(y)) Tm \(lit) Tj\n"; x += tw + size * 0.5 }
                } else {
                    let x = m.look.alignment == .left ? box.minX + 1 : m.look.alignment == .right ? box.maxX - tw - 1 : box.midX - tw / 2
                    s += "1 0 0 1 \(n(x)) \(n(y)) Tm \(lit) Tj\n"
                }
            }
            s += "ET Q\n"
        }
        s += "Q\nEMC\n"
        return Data(s.utf8)
    }

    /// The page picture with the marked areas painted over (or blanked white when there is no fill).
    static func paint(_ img: CGImage, marks: [RedactionMark], box: [Double]) -> CGImage? {
        let w = img.width, h = img.height
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
        let sx = Double(w) / (box[2] - box[0]), sy = Double(h) / (box[3] - box[1])
        for m in marks where m.look.effect == nil {
            let (r, g, b) = rgb(m.look.fill ?? "FFFFFF")
            ctx.setFillColor(CGColor(srgbRed: r, green: g, blue: b, alpha: 1))
            let pts = m.quad.map { CGPoint(x: ($0.x - box[0]) * sx, y: ($0.y - box[1]) * sy) }
            ctx.beginPath(); ctx.addLines(between: pts); ctx.closePath()
            // A pixel's worth more all round, so no partly covered pixel keeps a trace.
            ctx.setStrokeColor(CGColor(srgbRed: r, green: g, blue: b, alpha: 1)); ctx.setLineWidth(2)
            ctx.drawPath(using: .fillStroke)
        }
        // Effects last, made from the picture with the solid marks filled in.
        let effects = marks.filter { $0.look.effect != nil }
        if !effects.isEmpty, let base = ctx.makeImage() {
            for m in effects {
                let pts = m.quad.map { CGPoint(x: ($0.x - box[0]) * sx, y: ($0.y - box[1]) * sy) }
                let b = m.bounds
                let r = CGRect(x: (b.minX - box[0]) * sx, y: (b.minY - box[1]) * sy, width: b.width * sx, height: b.height * sy)
                ctx.saveGState()
                ctx.beginPath(); ctx.addLines(between: pts); ctx.closePath()
                ctx.setLineWidth(2); ctx.replacePathWithStrokedPath()
                ctx.addLines(between: pts); ctx.closePath()
                ctx.clip()
                if let pic = effectPicture(base, box: box, area: b.insetBy(dx: -2 / sx, dy: -2 / sy), effect: m.look.effect!) {
                    ctx.draw(pic, in: r.insetBy(dx: -2, dy: -2))
                } else {
                    ctx.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)); ctx.fill(r.insetBy(dx: -2, dy: -2))
                }
                ctx.restoreGState()
            }
        }
        return ctx.makeImage()
    }

    /// The area of a page picture (the crop box drawn at some resolution) blurred or pixelated (T-A7.14).
    static func effectPicture(_ page: CGImage, box: [Double], area: CGRect, effect: RedactionLook.Effect) -> CGImage? {
        let s = Double(page.width) / max(1, box[2] - box[0])
        let px = CGRect(x: (area.minX - box[0]) * s, y: (area.minY - box[1]) * s, width: area.width * s, height: area.height * s).integral
        guard px.width >= 1, px.height >= 1 else { return nil }
        let amount = RedactionLook.strength(effect, height: min(area.width, area.height)) * s
        var ci = CIImage(cgImage: page).clampedToExtent()
        switch effect {
        case .blur, .extraBlur:
            ci = ci.applyingGaussianBlur(sigma: amount)
        case .pixelate, .extraPixelate:
            // Softened first, so each block is an average of a wide neighbourhood, not of its own pixels only.
            ci = ci.applyingGaussianBlur(sigma: amount / 3)
            let f = CIFilter.pixellate()
            f.inputImage = ci; f.scale = Float(amount); f.center = CGPoint(x: px.minX, y: px.minY)
            guard let out = f.outputImage else { return nil }
            ci = out
        }
        let space = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        return CIContext(options: [.workingColorSpace: space]).createCGImage(ci, from: px, format: .RGBA8, colorSpace: space)
    }

    // MARK: marks from Redact annotations (T-A7.40)

    /// The Redact annotations of a document as marks, with the look each one asks for.
    public static func marks(in f: PDFFile, pages: [Int]? = nil) -> [RedactionMark] {
        var out: [RedactionMark] = []
        for i in pages ?? Array(0..<f.pageCount) where i >= 0 && i < f.pageCount {
            for a in f.array(f.pages[i].dict["Annots"]) ?? [] {
                guard let d = f.dict(a), d.name("Subtype") == "Redact" else { continue }
                var look = RedactionLook()
                if let ic = f.array(d["IC"])?.compactMap({ f.resolve($0).numberValue }), ic.count == 3 {
                    look.fill = String(format: "%02X%02X%02X", Int(ic[0] * 255), Int(ic[1] * 255), Int(ic[2] * 255))
                } else { look.fill = nil }
                look.overlayText = f.resolve(d["OverlayText"]).textValue ?? ""
                look.repeatText = d["Repeat"]?.boolValue ?? false
                look.alignment = RedactionLook.Alignment(rawValue: d.int("Q") ?? 0) ?? .left
                look.effect = d.name(RedactionLook.effectKey).flatMap(RedactionLook.Effect.init(rawValue:))
                if let da = f.resolve(d["DA"]).textValue {
                    let parts = da.split(separator: " ")
                    for (k, p) in parts.enumerated() {
                        if p == "Tf", k > 0, let v = Double(parts[k - 1]), v > 0 { look.fontSize = v }
                        if p == "rg", k >= 3, let r = Double(parts[k - 3]), let g = Double(parts[k - 2]), let b = Double(parts[k - 1]) {
                            look.textColour = String(format: "%02X%02X%02X", Int(r * 255), Int(g * 255), Int(b * 255))
                        }
                    }
                }
                let num = a.refValue?.num
                let qp = (f.array(d["QuadPoints"]) ?? []).compactMap { f.resolve($0).numberValue }
                if qp.count >= 8, qp.count % 8 == 0 {
                    for k in stride(from: 0, to: qp.count, by: 8) {
                        let pts = (0..<4).map { CGPoint(x: qp[k + $0 * 2], y: qp[k + $0 * 2 + 1]) }
                        out.append(RedactionMark(page: i, quad: pts, look: look, annotation: num))
                    }
                } else if let r = f.array(d["Rect"])?.compactMap({ f.resolve($0).numberValue }), r.count == 4 {
                    out.append(RedactionMark(page: i, rect: CGRect(x: min(r[0], r[2]), y: min(r[1], r[3]), width: abs(r[2] - r[0]), height: abs(r[3] - r[1])), look: look, annotation: num))
                }
            }
        }
        return out
    }
}

extension PDFDict {
    func merging(_ pairs: [(String, PDFObject)]) -> PDFDict { var d = self; for (k, v) in pairs { d[k] = v }; return d }
}

// MARK: - The content rewriter

/// Rewrites one page's content without what lies under the marks: glyphs are taken out of their strings (the text
/// around keeps its place), pictures are cut (their pixels under a mark blanked, masks too), drawings are cut along
/// the mark, and forms are rewritten as copies. With `dryRun` it only reports whether anything would change.
final class PageRewrite {
    let f: PDFFile
    let c: PDFComposer?
    let marks: [[CGPoint]]
    let o: RedactionOptions
    let dryRun: Bool
    var changed = false
    var fallback: String?
    var glyphs = 0, imagesRemoved = 0, imagesCut = 0, pathsRemoved = 0, pathsCut = 0
    var newResources: [String: [String: PDFObject]] = [:]
    var dropNames: [String: Set<String>] = [:]
    var removedMCIDs = Set<Int>()
    private var fonts: [Int: RedactFont] = [:]
    private var counter = 0

    init(file: PDFFile, composer: PDFComposer?, marks: [[CGPoint]], options: RedactionOptions, dryRun: Bool) {
        f = file; c = composer; self.marks = marks; o = options; self.dryRun = dryRun
    }

    func fresh() -> String { counter += 1; return "GPDFRdx\(counter)" }

    /// The page's new content (all its content streams as one).
    func page(_ i: Int) -> Data {
        let res = f.dict(f.pages[i].dict["Resources"])
        let contents = f.resolve(f.pages[i].dict["Contents"])
        var data = Data()
        for part in contents.arrayValue ?? [f.pages[i].dict["Contents"] ?? .null] {
            if let d = try? f.streamData(part) { data.append(d); data.append(10) }
        }
        var local: [String: [String: PDFObject]] = [:]
        let r = run(PDFContent.tokenize(data), resources: res, ctm: PDFContent.identity, depth: 0, visiting: [], newRes: &local, page: true)
        newResources = local
        // Resources no longer drawn are dropped, so the old pictures and forms don't stay in the file.
        let used = Self.usedNames(r.ops)
        let toDrop = r.replaced.mapValues { $0.subtracting(used) }.filter { !$0.value.isEmpty }
        // Forms that borrow the page's resources (an old style) could still draw a dropped picture.
        let borrowing = (f.dict(res?["XObject"])?.pairs ?? []).contains { _, v in
            if case .stream(let d, _) = f.resolve(v), d.name("Subtype") == "Form", d["Resources"] == nil { return true }; return false
        }
        if borrowing, !toDrop.isEmpty { fallback = fallback ?? L("its drawings share resources in an old style") }
        dropNames = toDrop
        return PDFContent.serialize(r.ops)
    }

    static func usedNames(_ ops: [PDFContent.Op]) -> Set<String> {
        Set(ops.filter { $0.name == "Do" }.compactMap { $0.operands.first?.nameValue })
    }

    struct Ran { var ops: [PDFContent.Op]; var changed: Bool; var replaced: [String: Set<String>] }

    struct GState {
        var ctm: PDFContent.Matrix
        var font: RedactFont?
        var size = 0.0, tc = 0.0, tw = 0.0, th = 1.0, tl = 0.0, rise = 0.0
        var clip: CGRect?
    }

    func overlapsAny(_ q: [CGPoint]) -> Bool { marks.contains { RedactGeometry.overlaps(q, $0) } }
    func quad(_ m: PDFContent.Matrix, _ r: CGRect) -> [CGPoint] { RedactGeometry.rect(r).map { RedactGeometry.apply(m, $0) } }

    func run(_ ops: [PDFContent.Op], resources: PDFDict?, ctm: PDFContent.Matrix, depth: Int, visiting: Set<Int>,
             newRes: inout [String: [String: PDFObject]], page: Bool) -> Ran {
        var out: [PDFContent.Op] = []
        out.reserveCapacity(ops.count)
        var gs = GState(ctm: ctm)
        var stack: [GState] = []
        var tm = PDFContent.identity, tlm = PDFContent.identity
        var touched = false
        var replaced: [String: Set<String>] = [:]
        // Marked content: (index in out, MCID, removed something inside).
        var marked: [(at: Int, mcid: Int?, hit: Bool, ours: Bool)] = []
        var skipping = 0
        // Path under construction.
        var pathOps: [PDFContent.Op] = []
        var subs: [(pts: [CGPoint], closed: Bool)] = []
        var cur = CGPoint.zero, start = CGPoint.zero
        var clipOp: String?

        func font() -> RedactFont? { gs.font }
        func noteRemoval() {
            touched = true; changed = true
            for k in marked.indices.reversed() { marked[k].hit = true; if let id = marked[k].mcid, page { removedMCIDs.insert(id); break } }
        }
        func num(_ v: Double) -> PDFObject { abs(v - v.rounded()) < 1e-9 && abs(v) < 1e9 ? .int(Int(v.rounded())) : .real((v * 10000).rounded() / 10000) }

        /// Shows a string or TJ array; returns a replacement TJ array when glyphs were removed.
        func show(_ items: [PDFObject]) -> [PDFObject]? {
            guard o.text, skipping == 0 else { advance(items); return nil }
            guard let ft = font(), ft.usable else {
                // A font that can't be measured: if its text could reach a mark, the page can't be cleaned safely.
                let n = items.reduce(0) { $0 + ($1.stringData?.count ?? 0) }
                let trm = PDFContent.concat(PDFContent.concat([gs.size * gs.th, 0, 0, gs.size, 0, gs.rise], tm), gs.ctm)
                let reach = CGRect(x: -Double(n) - 1, y: -Double(n) - 1, width: 2 * Double(n) + 2, height: 2 * Double(n) + 2)
                if n > 0, overlapsAny(quad(trm, reach)) { fallback = fallback ?? L("its text uses a font that can’t be measured") }
                advance(items)
                return nil
            }
            var outItems: [PDFObject] = []
            var pending = Data(), hex = false, pendingNum = 0.0
            var removedAny = false
            func addBytes(_ b: Data) { if pendingNum != 0 { outItems.append(num(pendingNum)); pendingNum = 0 }; pending.append(b) }
            func addNum(_ x: Double) { if !pending.isEmpty { outItems.append(.string(pending, hex: hex)); pending = Data() }; pendingNum += x }
            for it in items {
                if let s = it.stringData {
                    if case .string(_, let h) = it { hex = h }
                    for g in ft.codes(s) {
                        let w0 = ft.width(g.code) * ft.scale
                        let space = g.single && g.code == 32 ? gs.tw : 0
                        let trm = PDFContent.concat(PDFContent.concat([gs.size * gs.th, 0, 0, gs.size, 0, gs.rise], tm), gs.ctm)
                        let box = CGRect(x: min(0, -0.05), y: ft.descent, width: max(w0, 0.1) + 0.05, height: ft.ascent - ft.descent)
                        let advanceX = (w0 * gs.size + gs.tc + space) * gs.th
                        if overlapsAny(quad(trm, box)) {
                            removedAny = true
                            glyphs += 1
                            noteRemoval()
                            guard abs(gs.size) > 1e-9 else { fallback = fallback ?? L("its text has a zero font size"); return nil }
                            addNum(-(w0 * gs.size + gs.tc + space) * 1000 / gs.size)
                        } else {
                            addBytes(g.bytes)
                        }
                        tm = PDFContent.concat([1, 0, 0, 1, advanceX, 0], tm)
                    }
                } else if let n = it.numberValue {
                    tm = PDFContent.concat([1, 0, 0, 1, -n / 1000 * gs.size * gs.th, 0], tm)
                    addNum(n)
                }
            }
            if !pending.isEmpty { outItems.append(.string(pending, hex: hex)) }
            if pendingNum != 0 { outItems.append(num(pendingNum)) }
            return removedAny ? outItems : nil
        }
        func advance(_ items: [PDFObject]) {
            guard let ft = font(), ft.usable else { return }
            for it in items {
                if let s = it.stringData {
                    for g in ft.codes(s) {
                        let space = g.single && g.code == 32 ? gs.tw : 0
                        tm = PDFContent.concat([1, 0, 0, 1, (ft.width(g.code) * ft.scale * gs.size + gs.tc + space) * gs.th, 0], tm)
                    }
                } else if let n = it.numberValue { tm = PDFContent.concat([1, 0, 0, 1, -n / 1000 * gs.size * gs.th, 0], tm) }
            }
        }
        func nextLine() { tlm = PDFContent.concat([1, 0, 0, 1, 0, -gs.tl], tlm); tm = tlm }

        func emitPath(_ paint: PDFContent.Op) {
            defer { pathOps = []; subs = []; clipOp = nil }
            let all = subs.flatMap(\.pts)
            let userBox = RedactGeometry.bounds(all.map { RedactGeometry.apply(gs.ctm, $0) })
            if let k = clipOp {
                // The clip narrows what later painting can reach.
                gs.clip = gs.clip.map { $0.intersection(userBox) } ?? userBox
                _ = k
            }
            let hit = !all.isEmpty && paint.name != "n" && o.drawings && skipping == 0 && overlapsAny(RedactGeometry.rect(userBox))
            guard hit else { out += pathOps; if let k = clipOp { out.append(PDFContent.Op(k, [])) }; out.append(paint); return }
            guard let inv = RedactGeometry.invert(gs.ctm) else { fallback = fallback ?? L("a drawing on it can’t be measured"); out += pathOps; out.append(paint); return }
            let local = marks.filter { RedactGeometry.overlaps(RedactGeometry.rect(userBox), $0) }.map { RedactGeometry.ccw($0.map { RedactGeometry.apply(inv, $0) }) }
            let p = paint.name
            let fills = ["f", "F", "f*", "B", "B*", "b", "b*"].contains(p)
            let strokes = ["S", "s", "B", "B*", "b", "b*"].contains(p)
            let closeStroke = ["s", "b", "b*"].contains(p)
            // Unchanged when no stroke segment enters a mark's inside.
            let lines = subs.map { s -> [CGPoint] in (s.closed || closeStroke || fills) && s.pts.count > 2 ? s.pts + [s.pts[0]] : s.pts }
            var cutLines = lines
            for m in local { cutLines = cutLines.flatMap { RedactGeometry.cutStroke($0, mark: m) } }
            let same = cutLines.count == lines.count && zip(cutLines, lines).allSatisfy { $0.count == $1.count }
            if same { out += pathOps; if let k = clipOp { out.append(PDFContent.Op(k, [])) }; out.append(paint); return }
            touched = true; changed = true
            noteRemoval()
            if let k = clipOp { out += pathOps; out.append(PDFContent.Op(k, [])); out.append(PDFContent.Op("n", [])) }
            var drew = false
            if fills {
                var polys = subs.map(\.pts).filter { $0.count >= 3 }
                for m in local { let regions = RedactGeometry.outsideRegions(m); polys = polys.flatMap { RedactGeometry.cutFill($0, outside: regions) } }
                if !polys.isEmpty {
                    for poly in polys {
                        out.append(PDFContent.Op("m", [num(poly[0].x), num(poly[0].y)]))
                        for q in poly.dropFirst() { out.append(PDFContent.Op("l", [num(q.x), num(q.y)])) }
                        out.append(PDFContent.Op("h", []))
                    }
                    out.append(PDFContent.Op(["f*", "B*", "b*"].contains(p) ? "f*" : "f", []))
                    drew = true
                }
            }
            if strokes {
                var strokeLines = subs.map { s -> [CGPoint] in (s.closed || closeStroke) && s.pts.count > 2 ? s.pts + [s.pts[0]] : s.pts }
                for m in local { strokeLines = strokeLines.flatMap { RedactGeometry.cutStroke($0, mark: m) } }
                if !strokeLines.isEmpty {
                    for line in strokeLines {
                        out.append(PDFContent.Op("m", [num(line[0].x), num(line[0].y)]))
                        for q in line.dropFirst() { out.append(PDFContent.Op("l", [num(q.x), num(q.y)])) }
                    }
                    out.append(PDFContent.Op("S", []))
                    drew = true
                }
            }
            if drew { pathsCut += 1 } else { pathsRemoved += 1 }
        }

        for op in ops {
            let a = op.operands
            func n(_ k: Int) -> Double { k < a.count ? (a[k].numberValue ?? 0) : 0 }
            switch op.name {
            case "q": stack.append(gs); out.append(op)
            case "Q": if let s = stack.popLast() { gs = s }; out.append(op)
            case "cm": if let m = PDFContent.matrix(a) { gs.ctm = PDFContent.concat(m, gs.ctm) }; out.append(op)
            case "BT": tm = PDFContent.identity; tlm = tm; out.append(op)
            case "ET": out.append(op)
            case "Tf":
                if let name = a.first?.nameValue {
                    let fo = f.dict(resources?["Font"])?[name]
                    if let r = fo?.refValue {
                        if let cached = fonts[r.num] { gs.font = cached } else { let ft = RedactFont(f, fo); fonts[r.num] = ft; gs.font = ft }
                    } else { gs.font = RedactFont(f, fo) }
                }
                gs.size = n(1); out.append(op)
            case "Tc": gs.tc = n(0); out.append(op)
            case "Tw": gs.tw = n(0); out.append(op)
            case "Tz": gs.th = n(0) / 100; out.append(op)
            case "TL": gs.tl = n(0); out.append(op)
            case "Ts": gs.rise = n(0); out.append(op)
            case "Td": tlm = PDFContent.concat([1, 0, 0, 1, n(0), n(1)], tlm); tm = tlm; out.append(op)
            case "TD": gs.tl = -n(1); tlm = PDFContent.concat([1, 0, 0, 1, n(0), n(1)], tlm); tm = tlm; out.append(op)
            case "Tm": if let m = PDFContent.matrix(a) { tm = m; tlm = m }; out.append(op)
            case "T*": nextLine(); out.append(op)
            case "Tj":
                if let r = show(a) { out.append(PDFContent.Op("TJ", [.array(r)])) } else { out.append(op) }
            case "TJ":
                if let r = show(a.first?.arrayValue ?? []) { out.append(PDFContent.Op("TJ", [.array(r)])) } else { out.append(op) }
            case "'":
                nextLine()
                if let r = show(a) { out.append(PDFContent.Op("T*", [])); out.append(PDFContent.Op("TJ", [.array(r)])) } else { out.append(op) }
            case "\"":
                gs.tw = n(0); gs.tc = n(1); nextLine()
                if let r = show(Array(a.dropFirst(2))) {
                    out += [PDFContent.Op("Tw", [a[0]]), PDFContent.Op("Tc", [a[1]]), PDFContent.Op("T*", []), PDFContent.Op("TJ", [.array(r)])]
                } else { out.append(op) }
            case "BMC", "BDC":
                var mcid: Int?
                if op.name == "BDC", a.count > 1 {
                    let props = a[1].dictValue ?? (a[1].nameValue.flatMap { f.dict(f.dict(resources?["Properties"])?[$0]) })
                    mcid = props?.int("MCID")
                }
                let ours = a.first?.nameValue == "GPDFRedaction"
                if ours { skipping += 1 }
                marked.append((out.count, mcid, false, ours))
                out.append(op)
            case "EMC":
                if let m = marked.popLast() {
                    if m.ours { skipping = max(0, skipping - 1) }
                    // Alternate text written into the content for removed content goes too.
                    if m.hit, m.at < out.count, out[m.at].name == "BDC", out[m.at].operands.count > 1, var d = out[m.at].operands[1].dictValue,
                       case .dict = out[m.at].operands[1] {
                        d["ActualText"] = nil; d["Alt"] = nil; d["E"] = nil
                        out[m.at].operands[1] = .dict(d)
                    }
                }
                out.append(op)
            case "m":
                let p = CGPoint(x: n(0), y: n(1)); subs.append(([p], false)); cur = p; start = p; pathOps.append(op)
            case "l":
                let p = CGPoint(x: n(0), y: n(1)); if subs.isEmpty { subs.append(([cur], false)) }; subs[subs.count - 1].pts.append(p); cur = p; pathOps.append(op)
            case "c", "v", "y":
                var p1 = CGPoint(x: n(0), y: n(1)), p2 = CGPoint(x: n(2), y: n(3)), p3 = CGPoint(x: n(4), y: n(5))
                // v: the first control point is the current point; y: the second is the end point.
                if op.name == "v" { p3 = p2; p2 = p1; p1 = cur }
                if op.name == "y" { p3 = p2; p2 = p3 }
                if subs.isEmpty { subs.append(([cur], false)) }
                subs[subs.count - 1].pts += RedactGeometry.flatten(cur, p1, p2, p3)
                cur = p3; pathOps.append(op)
            case "h":
                if !subs.isEmpty { subs[subs.count - 1].closed = true }; cur = start; pathOps.append(op)
            case "re":
                let r = CGRect(x: n(0), y: n(1), width: n(2), height: n(3)).standardized
                subs.append((RedactGeometry.rect(r), true)); cur = CGPoint(x: n(0), y: n(1)); start = cur; pathOps.append(op)
            case "W", "W*": clipOp = op.name
            case "S", "s", "f", "F", "f*", "B", "B*", "b", "b*", "n": emitPath(op)
            case "sh":
                // A shading fills the clip: without a clip clear of every mark it can't be cut.
                if skipping == 0, o.drawings {
                    if let clip = gs.clip, !overlapsAny(RedactGeometry.rect(clip)) { out.append(op) }
                    else { fallback = fallback ?? L("it has a colour blend under a mark") ; out.append(op) }
                } else { out.append(op) }
            case "Do":
                guard let name = a.first?.nameValue, let xo = f.dict(resources?["XObject"])?[name], case .stream(let d, _) = f.resolve(xo), skipping == 0 else { out.append(op); continue }
                if d.name("Subtype") == "Image" {
                    guard o.images else { out.append(op); continue }
                    let q = quad(gs.ctm, CGRect(x: 0, y: 0, width: 1, height: 1))
                    guard overlapsAny(q) else { out.append(op); continue }
                    if marks.contains(where: { m in q.allSatisfy { RedactGeometry.inside($0, m, margin: -0.01) } }) {
                        imagesRemoved += 1; noteRemoval(); replaced["XObject", default: []].insert(name); continue
                    }
                    switch erase(f.resolve(xo), ctm: gs.ctm, inline: false) {
                    case .unchanged: out.append(op)
                    case .failed(let why): fallback = fallback ?? why; out.append(op)
                    case .changed(let obj):
                        imagesCut += 1; noteRemoval()
                        replaced["XObject", default: []].insert(name)
                        if let c {
                            let nn = fresh()
                            newRes["XObject", default: [:]][nn] = .ref(c.add(obj, file: f))
                            out.append(PDFContent.Op("Do", [.name(nn)]))
                        } else { out.append(op) }
                    }
                } else if d.name("Subtype") == "Form" {
                    let fm = PDFContent.matrix((f.array(d["Matrix"]) ?? []).map { f.resolve($0) }) ?? PDFContent.identity
                    let m2 = PDFContent.concat(fm, gs.ctm)
                    let bb = (f.array(d["BBox"]) ?? []).compactMap { f.resolve($0).numberValue }
                    let bq = bb.count == 4 ? quad(m2, CGRect(x: min(bb[0], bb[2]), y: min(bb[1], bb[3]), width: abs(bb[2] - bb[0]), height: abs(bb[3] - bb[1]))) : nil
                    guard bq.map(overlapsAny) ?? true, let r = xo.refValue, !visiting.contains(r.num), depth < 12, let data = try? f.streamData(xo) else { out.append(op); continue }
                    let formRes = f.dict(d["Resources"]) ?? resources
                    var sub: [String: [String: PDFObject]] = [:]
                    let ran = run(PDFContent.tokenize(data), resources: formRes, ctm: m2, depth: depth + 1, visiting: visiting.union([r.num]), newRes: &sub, page: false)
                    guard ran.changed else { out.append(op); continue }
                    touched = true
                    replaced["XObject", default: []].insert(name)
                    guard let c else { out.append(op); continue }
                    var nd = d
                    nd["Length"] = nil; nd["DecodeParms"] = nil; nd["Filter"] = .name("FlateDecode")
                    var rd = formRes ?? PDFDict()
                    let used = Self.usedNames(ran.ops)
                    for (cat, names) in ran.replaced {
                        var s = f.dict(rd[cat]) ?? PDFDict()
                        for nm in names where !used.contains(nm) { s[nm] = nil }
                        rd[cat] = .dict(s)
                    }
                    for (cat, names) in sub {
                        var s = f.dict(rd[cat]) ?? PDFDict()
                        for (nm, v) in names { s[nm] = v }
                        rd[cat] = .dict(s)
                    }
                    nd["Resources"] = .dict(rd)
                    let nn = fresh()
                    newRes["XObject", default: [:]][nn] = .ref(c.add(.stream(nd, PDFFilters.deflate(PDFContent.serialize(ran.ops))), file: f))
                    out.append(PDFContent.Op("Do", [.name(nn)]))
                } else { out.append(op) }
            case "BI":
                guard o.images, skipping == 0, a.count == 2 else { out.append(op); continue }
                let q = quad(gs.ctm, CGRect(x: 0, y: 0, width: 1, height: 1))
                guard overlapsAny(q) else { out.append(op); continue }
                if marks.contains(where: { m in q.allSatisfy { RedactGeometry.inside($0, m, margin: -0.01) } }) { imagesRemoved += 1; noteRemoval(); continue }
                let full = PDFLayoutInline.expand(a[0].dictValue ?? PDFDict())
                switch erase(.stream(full, a[1].stringData ?? Data()), ctm: gs.ctm, inline: true, resources: resources) {
                case .unchanged: out.append(op)
                case .failed(let why): fallback = fallback ?? why; out.append(op)
                case .changed(let obj):
                    imagesCut += 1; noteRemoval()
                    if case .stream(let nd, let bytes) = obj {
                        var short = PDFDict()
                        for (k, v) in nd.pairs {
                            let map = ["Width": "W", "Height": "H", "ColorSpace": "CS", "BitsPerComponent": "BPC", "ImageMask": "IM", "Decode": "D", "Interpolate": "I"]
                            guard let s = map[k] else { continue }
                            var vv = v
                            if case .name(let nm) = v { vv = .name(["DeviceGray": "G", "DeviceRGB": "RGB", "DeviceCMYK": "CMYK"][nm] ?? nm) }
                            short[s] = vv
                        }
                        out.append(PDFContent.Op("BI", [.dict(short), .string(bytes, hex: false)]))
                    }
                }
            default: out.append(op)
            }
        }
        return Ran(ops: out, changed: touched, replaced: replaced)
    }

    // MARK: pictures

    enum Erase { case unchanged, failed(String), changed(PDFObject) }

    /// Blanks the pixels of a picture (and of its masks) that lie under a mark.
    func erase(_ obj: PDFObject, ctm: PDFContent.Matrix, inline: Bool, resources: PDFDict? = nil) -> Erase {
        guard case .stream(var d, let raw) = obj, let w = d.int("Width").map({ $0 }) ?? f.resolve(d["Width"]).intValue,
              let h = d.int("Height") ?? f.resolve(d["Height"]).intValue, w > 0, h > 0, w * h < 400_000_000 else { return .failed(L("a picture on it can’t be read")) }
        guard let inv = RedactGeometry.invert(ctm) else { return .failed(L("a picture on it can’t be measured")) }
        // Marks in pixel space (row 0 at the top).
        let px: [[CGPoint]] = marks.map { m in
            RedactGeometry.ccw(m.map { p -> CGPoint in let u = RedactGeometry.apply(inv, p); return CGPoint(x: u.x * Double(w), y: (1 - u.y) * Double(h)) })
        }
        func covered(_ x: Int, _ y: Int) -> Bool {
            let p = CGPoint(x: Double(x) + 0.5, y: Double(y) + 0.5)
            return px.contains { RedactGeometry.inside(p, $0, margin: -0.71) }
        }
        let boxes = px.map { RedactGeometry.bounds($0).insetBy(dx: -1, dy: -1).intersection(CGRect(x: 0, y: 0, width: w, height: h)) }.filter { !$0.isNull && !$0.isEmpty }
        guard !boxes.isEmpty else { return .unchanged }
        let isMask = d["ImageMask"]?.boolValue == true
        let filterParams = inline ? d : f.resolveFilterParams(d)
        guard let decoded = try? PDFFilters.decode(raw, dict: filterParams) else { return .failed(L("a picture on it can’t be read")) }
        var samples: [UInt8]
        var bpc = isMask ? 1 : (d.int("BitsPerComponent") ?? f.resolve(d["BitsPerComponent"]).intValue ?? 8)
        var comps: Int
        var blank: [Int]
        if decoded.remaining.isEmpty {
            samples = [UInt8](decoded.data)
            if isMask {
                comps = 1
                let dec = (f.array(d["Decode"]) ?? []).compactMap { f.resolve($0).numberValue }
                blank = [dec.first == 1 ? 0 : 1]
            } else {
                guard let (n, white) = colourComponents(d["ColorSpace"], resources: resources) else { return .failed(L("a picture on it uses colours that can’t be read")) }
                comps = n
                let maxV = (1 << bpc) - 1
                blank = white.map { $0 ? maxV : 0 }
            }
        } else if decoded.remaining.count == 1, ["DCTDecode", "JPXDecode"].contains(decoded.remaining[0].0), !isMask,
                  let src = CGImageSourceCreateWithData(decoded.data as CFData, nil), let img = CGImageSourceCreateImageAtIndex(src, 0, nil) {
            // Compressed photos are unpacked to plain pixels.
            let grey = img.colorSpace?.model == .monochrome
            comps = grey ? 1 : 3
            let space = grey ? CGColorSpaceCreateDeviceGray() : CGColorSpaceCreateDeviceRGB()
            var buf = [UInt8](repeating: 0, count: w * h * (grey ? 1 : 4))
            guard let ctx = CGContext(data: &buf, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * (grey ? 1 : 4), space: space,
                                      bitmapInfo: grey ? CGImageAlphaInfo.none.rawValue : CGImageAlphaInfo.noneSkipLast.rawValue) else { return .failed(L("a picture on it can’t be read")) }
            ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
            if grey { samples = buf } else {
                samples = [UInt8](repeating: 0, count: w * h * 3)
                for k in 0..<(w * h) { samples[k * 3] = buf[k * 4]; samples[k * 3 + 1] = buf[k * 4 + 1]; samples[k * 3 + 2] = buf[k * 4 + 2] }
            }
            bpc = 8
            blank = Array(repeating: 255, count: comps)
            d["ColorSpace"] = .name(grey ? "DeviceGray" : "DeviceRGB"); d["Decode"] = nil; d["SMaskInData"] = nil
            d["BitsPerComponent"] = .int(8)
        } else {
            return .failed(L("a picture on it is stored in a way that can’t be cut"))
        }
        let rowBits = w * comps * bpc
        let rowBytes = (rowBits + 7) / 8
        guard samples.count >= rowBytes * h else { return .failed(L("a picture on it is damaged")) }
        var any = false
        for b in boxes {
            for y in Int(b.minY)..<min(h, Int(ceil(b.maxY))) {
                for x in Int(b.minX)..<min(w, Int(ceil(b.maxX))) where covered(x, y) {
                    for k in 0..<comps {
                        let bit = (x * comps + k) * bpc
                        let at = y * rowBytes + bit / 8
                        switch bpc {
                        case 8: if samples[at] != UInt8(blank[k]) { samples[at] = UInt8(blank[k]); any = true }
                        case 16: if samples[at] != UInt8(blank[k] >> 8) || samples[at + 1] != UInt8(blank[k] & 255) { samples[at] = UInt8(blank[k] >> 8); samples[at + 1] = UInt8(blank[k] & 255); any = true }
                        default:
                            let shift = 8 - bpc - bit % 8
                            let mask = UInt8(((1 << bpc) - 1) << shift)
                            let v = UInt8((blank[k] << shift) & Int(mask))
                            if samples[at] & mask != v { samples[at] = (samples[at] & ~mask) | v; any = true }
                        }
                    }
                }
            }
        }
        // Masks are cut the same way (a soft mask's hidden part would still hold the shape).
        var maskChanged: [(String, PDFObject)] = []
        if !inline {
            for key in ["SMask", "Mask"] {
                guard let mref = d[key], case .stream = f.resolve(mref) else { continue }
                switch erase(f.resolve(mref), ctm: ctm, inline: false) {
                case .changed(let m):
                    if let c { maskChanged.append((key, .ref(c.add(m, file: f)))) } else { maskChanged.append((key, .null)) }
                case .failed(let why): return .failed(why)
                case .unchanged: break
                }
            }
        }
        guard any || !maskChanged.isEmpty else { return .unchanged }
        d["Length"] = nil; d["DecodeParms"] = nil
        for (k, v) in maskChanged where v != .null { d[k] = v }
        if inline {
            d["Filter"] = nil
            return .changed(.stream(d, Data(samples)))
        }
        d["Filter"] = .name("FlateDecode")
        return .changed(.stream(d, PDFFilters.deflate(Data(samples))))
    }

    /// Number of colour components and, per component, whether its blank value is the maximum (white).
    func colourComponents(_ cs: PDFObject?, resources: PDFDict?) -> (Int, [Bool])? {
        let fam = ContentWalk.family(f, cs, resources: resources)
        switch fam {
        case "rgb", "iccrgb", "lab": return (3, [true, true, true])
        case "gray", "iccgray": return (1, [true])
        case "cmyk", "icccmyk": return (4, [false, false, false, false])
        default:
            if fam.hasPrefix("indexed:") { return (1, [false]) }
            if fam.hasPrefix("sep:") {
                let names = fam.dropFirst(4).split(separator: "+")
                return (max(1, names.count), Array(repeating: false, count: max(1, names.count)))
            }
            return nil
        }
    }
}
