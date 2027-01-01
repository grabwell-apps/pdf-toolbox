import Foundation
import CoreGraphics
import CoreText
import ImageIO

/// Saved hand signatures and initials (T-A6.1–T-A6.8): drawn, typed or from a picture, each kept as a one-page PDF so
/// it stays sharp at any size. They are placed on pages like a stamp, and can be used as the picture in a certificate
/// signature's box.
public final class HandSignatureLibrary {
    public enum Kind: String, Codable, CaseIterable, Sendable { case signature, initials, stamp }
    public enum Source: String, Codable, Sendable { case drawn, typed, picture }
    public struct Entry: Codable, Equatable, Identifiable, Sendable {
        public var id: String
        public var title: String
        public var kind: Kind
        public var source: Source
        public var file: String
        public var width: Double
        public var height: Double
        public var created: Date
        /// Used once and then forgotten (T-A6.10).
        public var oneTime: Bool? = nil
    }
    public let folder: URL
    public private(set) var entries: [Entry] = []

    public init(folder: URL) {
        self.folder = folder
        if let d = try? Data(contentsOf: folder.appendingPathComponent("signatures.json")),
           let e = try? JSONDecoder().decode([Entry].self, from: d) { entries = e }
        // One-time signatures never outlive the session that made them.
        for e in entries where e.oneTime == true { try? remove(e.id) }
    }

    func save() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try JSONEncoder().encode(entries).write(to: folder.appendingPathComponent("signatures.json"), options: .atomic)
    }

    public var signatures: [Entry] { entries.filter { $0.kind == .signature } }
    public var initials: [Entry] { entries.filter { $0.kind == .initials } }
    public var stamps: [Entry] { entries.filter { $0.kind == .stamp } }
    public func of(_ k: Kind) -> [Entry] { entries.filter { $0.kind == k && $0.oneTime != true } }

    public func data(_ e: Entry) -> Data? { try? Data(contentsOf: folder.appendingPathComponent(e.file)) }
    /// The picture by entry id or title (the appearance setting stores either).
    public func picture(named n: String) -> Data? {
        guard let e = entries.first(where: { $0.id == n }) ?? entries.first(where: { $0.title == n }) else { return nil }
        return data(e)
    }

    @discardableResult
    public func add(_ pdf: Data, title: String, kind: Kind, source: Source, oneTime: Bool = false) throws -> Entry {
        let size = StampLibrary.pageSize(pdf) ?? CGSize(width: 200, height: 60)
        let id = UUID().uuidString.lowercased()
        let e = Entry(id: id, title: title.isEmpty ? kind.rawValue.capitalized : title, kind: kind, source: source,
                      file: id + ".pdf", width: size.width, height: size.height, created: Date(), oneTime: oneTime ? true : nil)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try pdf.write(to: folder.appendingPathComponent(e.file), options: .atomic)
        entries.append(e)
        try save()
        return e
    }

    public func remove(_ id: String) throws {
        guard let i = entries.firstIndex(where: { $0.id == id }) else { return }
        try? FileManager.default.removeItem(at: folder.appendingPathComponent(entries[i].file))
        entries.remove(at: i)
        try save()
    }

    public func rename(_ id: String, title: String) throws {
        guard let i = entries.firstIndex(where: { $0.id == id }) else { return }
        entries[i].title = title
        try save()
    }

    // MARK: moving to another Mac (T-A6.8)

    struct Archive: Codable { var format = 1; var items: [Item]; struct Item: Codable { var entry: Entry; var pdf: Data } }

    /// All saved signatures (or `ids`) in one file, to move them to another Mac.
    public func exportData(_ ids: [String]? = nil) throws -> Data {
        let items = entries.filter { $0.oneTime != true && (ids == nil || ids!.contains($0.id)) }.compactMap { e in data(e).map { Archive.Item(entry: e, pdf: $0) } }
        let enc = JSONEncoder(); enc.outputFormatting = [.sortedKeys]
        return try enc.encode(Archive(items: items))
    }
    /// Adds the signatures of an exported file; returns how many were added (ones already here are skipped).
    @discardableResult
    public func importData(_ d: Data) throws -> Int {
        guard let a = try? JSONDecoder().decode(Archive.self, from: d), a.format == 1 else { throw MakeError.unreadable }
        var n = 0
        for it in a.items where StampLibrary.pageSize(it.pdf) != nil {
            if entries.contains(where: { data($0) == it.pdf }) { continue }
            try add(it.pdf, title: it.entry.title, kind: it.entry.kind, source: it.entry.source); n += 1
        }
        return n
    }

    // MARK: making the pictures

    public enum MakeError: Error { case empty, unreadable }

    /// Strokes drawn with the mouse or trackpad, in a view whose y axis points down, made into a tight vector picture
    /// (T-A6.2). Strokes with a single point become dots.
    public static func drawn(_ strokes: [[CGPoint]], color: AnnotColor, lineWidth: Double = 2.5) throws -> Data {
        let pts = strokes.flatMap { $0 }
        guard !pts.isEmpty else { throw MakeError.empty }
        let pad = lineWidth * 2
        let minX = pts.map(\.x).min()!, maxX = pts.map(\.x).max()!, minY = pts.map(\.y).min()!, maxY = pts.map(\.y).max()!
        let w = max(maxX - minX, 1) + pad * 2, h = max(maxY - minY, 1) + pad * 2
        return PageGenerator.pdf([(size: CGSize(width: w, height: h), draw: { ctx, _ in
            ctx.setStrokeColor(color.cg); ctx.setFillColor(color.cg)
            ctx.setLineWidth(lineWidth); ctx.setLineCap(.round); ctx.setLineJoin(.round)
            func map(_ p: CGPoint) -> CGPoint { CGPoint(x: p.x - minX + pad, y: h - (p.y - minY + pad)) }
            for s in strokes where !s.isEmpty {
                if s.count == 1 {
                    let c = map(s[0])
                    ctx.fillEllipse(in: CGRect(x: c.x - lineWidth / 2, y: c.y - lineWidth / 2, width: lineWidth, height: lineWidth)); continue
                }
                // Smooth the path through the midpoints of the samples.
                ctx.move(to: map(s[0]))
                for i in 1..<s.count {
                    let a = map(s[i - 1]), b = map(s[i])
                    ctx.addQuadCurve(to: CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2), control: a)
                }
                ctx.addLine(to: map(s[s.count - 1]))
                ctx.strokePath()
            }
        })])
    }

    /// Typed text in a handwriting-style font (T-A6.3); the font falls back to the system's if it isn't installed.
    public static func typed(_ text: String, font: String, color: AnnotColor, size: Double = 40) throws -> Data {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { throw MakeError.empty }
        let f = CTFontCreateWithName(font as CFString, size, nil)
        let attr = NSAttributedString(string: t, attributes: [kCTFontAttributeName as NSAttributedString.Key: f,
                                                              kCTForegroundColorAttributeName as NSAttributedString.Key: color.cg])
        let line = CTLineCreateWithAttributedString(attr)
        var asc: CGFloat = 0, desc: CGFloat = 0, lead: CGFloat = 0
        let w = CTLineGetTypographicBounds(line, &asc, &desc, &lead)
        let pad = size * 0.15
        let W = w + pad * 2, H = asc + desc + pad * 2
        return PageGenerator.pdf([(size: CGSize(width: W, height: H), draw: { ctx, _ in
            ctx.textPosition = CGPoint(x: pad, y: pad + desc)
            CTLineDraw(line, ctx)
        })])
    }

    /// A picture of a signature (T-A6.4): PDF as it is; images are cropped to their ink, and a near-white background
    /// can be made clear so only the ink shows on the page.
    public static func picture(_ d: Data, clearBackground: Bool = true) throws -> Data {
        if d.starts(with: Array("%PDF".utf8)) { return d }
        guard let src = CGImageSourceCreateWithData(d as CFData, nil), var img = CGImageSourceCreateImageAtIndex(src, 0, nil) else {
            throw MakeError.unreadable
        }
        if clearBackground, let cleared = clearWhite(img) { img = cleared }
        var w = Double(img.width), h = Double(img.height)
        let s = min(1, 360 / max(w, h)); w *= s; h *= s
        return PageGenerator.pdf([(size: CGSize(width: w, height: h), draw: { ctx, _ in ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h)) })])
    }

    /// Makes near-white pixels clear and crops to what is left.
    static func clearWhite(_ img: CGImage) -> CGImage? {
        let w = img.width, h = img.height
        guard w > 0, h > 0, w * h <= 16_000_000 else { return nil }
        var px = [UInt8](repeating: 0, count: w * h * 4)
        guard let ctx = CGContext(data: &px, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
        var minX = w, minY = h, maxX = -1, maxY = -1
        for y in 0..<h {
            for x in 0..<w {
                let i = (y * w + x) * 4
                let lum = (Int(px[i]) + Int(px[i + 1]) + Int(px[i + 2])) / 3
                if px[i + 3] == 0 || lum > 225 { px[i] = 0; px[i + 1] = 0; px[i + 2] = 0; px[i + 3] = 0; continue }
                minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y)
            }
        }
        guard maxX >= minX, maxY >= minY, let full = ctx.makeImage() else { return nil }
        return full.cropping(to: CGRect(x: minX, y: minY, width: maxX - minX + 1, height: maxY - minY + 1))
    }

    /// Handwriting-style fonts offered for typed signatures, those installed on this Mac first.
    public static let scriptFonts = ["SnellRoundhand", "Zapfino", "BradleyHandITCTT-Bold", "Noteworthy-Light", "MarkerFelt-Thin", "Savoye LET", "Apple Chancery"]
}
