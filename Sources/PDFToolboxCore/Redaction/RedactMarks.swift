import Foundation
import CoreGraphics
import PDFKit

/// Redaction marks as Redact annotations (T-A7.1, T-A7.40): until applied, a mark is a comment of type Redact that
/// other PDF apps also read. Its outline (/C) is how the mark looks before applying; /IC, /OverlayText, /Repeat, /Q
/// and /DA are how the area looks after applying.
public extension Annotation {
    static func redactionMark(page: Int, rect: CGRect? = nil, quads: [[CGPoint]] = [], look: RedactionLook, author: String,
                              outline: AnnotColor = .red, contents: String = "") -> Annotation {
        var a = Annotation(kind: .redact, page: page, rect: rect ?? .zero)
        a.quads = quads
        a.color = outline
        a.author = author
        a.subject = "Redact"
        a.contents = contents
        a.created = Date(); a.modified = a.created
        a.redactionLook = look
        a.updateRect()
        if let rect, quads.isEmpty { a.rect = rect.standardized; a.frame = a.rect }
        return a
    }

    /// The look the area gets when the mark is applied.
    var redactionLook: RedactionLook {
        get {
            var look = RedactionLook()
            look.fill = interior.map(\.hex).map { $0.replacingOccurrences(of: "#", with: "").uppercased() }
            look.overlayText = raw["OverlayText"]?.textValue ?? ""
            look.repeatText = raw["Repeat"]?.boolValue ?? false
            look.alignment = RedactionLook.Alignment(rawValue: raw.int("Q") ?? 0) ?? .left
            look.effect = raw.name(RedactionLook.effectKey).flatMap(RedactionLook.Effect.init(rawValue:))
            if let da = raw["DA"]?.textValue {
                let parts = da.split(separator: " ")
                for (k, p) in parts.enumerated() {
                    if p == "Tf", k > 0, let v = Double(parts[k - 1]), v > 0 { look.fontSize = v }
                    if p == "rg", k >= 3, let r = Double(parts[k - 3]), let g = Double(parts[k - 2]), let b = Double(parts[k - 1]) {
                        look.textColour = String(format: "%02X%02X%02X", Int((r * 255).rounded()), Int((g * 255).rounded()), Int((b * 255).rounded()))
                    }
                }
            }
            return look
        }
        set {
            interior = newValue.fill.flatMap(AnnotColor.init(hex:))
            raw["OverlayText"] = newValue.overlayText.isEmpty ? nil : .text(newValue.overlayText)
            raw["Repeat"] = newValue.repeatText ? .bool(true) : nil
            raw["Q"] = .int(newValue.alignment.rawValue)
            raw[RedactionLook.effectKey] = newValue.effect.map { .name($0.rawValue) }
            let c = AnnotColor(hex: newValue.textColour) ?? .white
            let n = { (v: Double) in PDFSerializer.number(v) }
            raw["DA"] = .text("/Helv \(n(newValue.fontSize ?? 0)) Tf \(n(c.r)) \(n(c.g)) \(n(c.b)) rg")
            needsAppearance = true
        }
    }

    /// The areas of a mark, in page coordinates.
    var redactionAreas: [CGRect] { quads.isEmpty ? [rect] : quads.map(Annotation.quadBounds) }
}

public enum RedactionMarks {
    /// Unapplied marks in the file (T-A7.5).
    public static func count(_ f: PDFFile) -> Int {
        (0..<f.pageCount).reduce(0) { n, i in
            n + (f.array(f.pages[i].dict["Annots"]) ?? []).filter { f.dict($0)?.name("Subtype") == "Redact" }.count
        }
    }

    /// The same mark on other pages (T-A7.38): `pages` are page indexes; the mark keeps its place on each page.
    public static func repeated(_ a: Annotation, on pages: [Int], author: String) -> [Annotation] {
        pages.filter { $0 != a.page }.map { p in
            var b = a
            b.id = Annotation.newID(); b.ref = nil; b.page = p
            b.raw["P"] = nil; b.raw["Popup"] = nil; b.raw["NM"] = nil
            b.author = author; b.created = Date(); b.modified = b.created
            b.needsAppearance = true
            return b
        }
    }

    /// Page indexes from "all", "odd", "even" within a range (1-based from/to).
    public enum Subset: String, CaseIterable, Sendable { case all, odd, even }
    public static func pages(from: Int, to: Int, subset: Subset, count: Int) -> [Int] {
        let a = max(1, min(from, to)), b = min(count, max(from, to))
        guard a <= b else { return [] }
        return (a...b).filter { subset == .all || (subset == .odd ? $0 % 2 == 1 : $0 % 2 == 0) }.map { $0 - 1 }
    }

    /// Highlight-style comments that look like redaction but hide nothing (T-A7.24): an opaque dark box drawn over
    /// the page.
    public static func looksLikeRedaction(_ a: Annotation) -> Bool {
        guard a.kind == .square || a.kind == .highlight || a.kind == .ink || a.kind == .polygon else { return false }
        let fill = a.kind == .square || a.kind == .polygon ? a.interior : a.color
        guard let c = fill, a.opacity >= 0.99, a.blendMode == nil || a.blendMode == "Normal" else { return false }
        return 0.299 * c.r + 0.587 * c.g + 0.114 * c.b < 0.2
    }
}

public extension RedactionMarks {
    /// Where pictures are drawn on a page (page coordinates), smallest first, for marking a whole picture with one
    /// click (T-A7.37).
    static func imageBounds(_ f: PDFFile, page i: Int) -> [CGRect] {
        PageImages.placements(f, page: i).map(\.rect).sorted { $0.width * $0.height < $1.width * $1.height }
    }
}

public extension RedactionMarks {
    /// The background colour around an area (T-A7.61, whiteout): the commonest colour of a thin ring just outside
    /// it on the page as drawn (without comments), as RRGGBB. White when the page can't be drawn.
    static func backgroundColour(_ doc: PDFDocument, page i: Int, box: [Double], areas: [CGRect]) -> String {
        guard let img = PagePicture.render(doc, page: i, box: box, dpi: 72, colour: .colour, annotations: false),
              let data = img.dataProvider?.data as Data?, img.bitsPerPixel == 32 else { return "FFFFFF" }
        let s = Double(img.width) / max(1, box[2] - box[0])
        var buckets: [Int: Int] = [:], exact: [Int: Int] = [:]
        data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            let p = raw.bindMemory(to: UInt8.self)
            func sample(_ x: Int, _ y: Int) {
                guard x >= 0, y >= 0, x < img.width, y < img.height else { return }
                let o = y * img.bytesPerRow + x * 4
                let r = Int(p[o]), g = Int(p[o + 1]), b = Int(p[o + 2])
                buckets[(r >> 4) << 8 | (g >> 4) << 4 | (b >> 4), default: 0] += 1
                exact[r << 16 | g << 8 | b, default: 0] += 1
            }
            for a in areas {
                // Pixel rows run from the top.
                let x0 = Int(((a.minX - box[0]) * s).rounded(.down)) - 3, x1 = Int(((a.maxX - box[0]) * s).rounded(.up)) + 3
                let y0 = Int(((box[3] - a.maxY) * s).rounded(.down)) - 3, y1 = Int(((box[3] - a.minY) * s).rounded(.up)) + 3
                for x in x0...max(x0, x1) { for d in 0..<2 { sample(x, y0 + d); sample(x, y1 - d) } }
                for y in y0...max(y0, y1) { for d in 0..<2 { sample(x0 + d, y); sample(x1 - d, y) } }
            }
        }
        // The commonest band of colours wins; within it the commonest exact colour (an average would let the
        // soft edges of nearby text tint a white page grey).
        guard let band = buckets.max(by: { $0.value < $1.value })?.key,
              let c = exact.filter({ ($0.key >> 20) << 8 | (($0.key >> 12) & 0xF) << 4 | (($0.key >> 4) & 0xF) == band })
                .max(by: { $0.value < $1.value })?.key else { return "FFFFFF" }
        return String(format: "%02X%02X%02X", c >> 16, (c >> 8) & 0xFF, c & 0xFF)
    }
}
