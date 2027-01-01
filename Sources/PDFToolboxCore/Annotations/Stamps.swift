import Foundation
import CoreGraphics

/// The stamp chooser: standard business stamps by category, dynamic stamps (name, date and time), sign-here stamps,
/// numbered stamps and text tokens for custom text stamps.
public enum Stamps {
    public struct Stamp: Identifiable, Equatable, Sendable {
        /// The /Name written to the file (standard names where ISO 32000 has one).
        public var id: String
        public var title: String
        public var category: String
        /// Shows "By {name} at {time}, {date}" under the title.
        public var dynamic: Bool
    }

    public static let categories = ["Standard Business", "Dynamic", "Sign Here"]

    public static let all: [Stamp] = {
        func s(_ id: String, _ t: String, _ c: String, _ d: Bool = false) -> Stamp { Stamp(id: id, title: t, category: c, dynamic: d) }
        let b = "Standard Business"
        return [
            s("Approved", "Approved", b), s("NotApproved", "Not Approved", b), s("Draft", "Draft", b), s("Final", "Final", b),
            s("Completed", "Completed", b), s("Confidential", "Confidential", b), s("ForPublicRelease", "For Public Release", b),
            s("NotForPublicRelease", "Not For Public Release", b), s("ForComment", "For Comment", b), s("Void", "Void", b),
            s("PreliminaryResults", "Preliminary Results", b), s("InformationOnly", "Information Only", b),
            s("Experimental", "Experimental", b), s("Expired", "Expired", b), s("Sold", "Sold", b), s("TopSecret", "Top Secret", b),
            s("Departmental", "Departmental", b), s("AsIs", "As Is", b), s("Paid", "Paid", b), s("Emergency", "Emergency", b),
            s("Rejected", "Rejected", b), s("Accepted", "Accepted", b),
            s("Approved#d", "Approved", "Dynamic", true), s("Confidential#d", "Confidential", "Dynamic", true),
            s("Received#d", "Received", "Dynamic", true), s("Reviewed#d", "Reviewed", "Dynamic", true),
            s("Revised#d", "Revised", "Dynamic", true), s("Completed#d", "Completed", "Dynamic", true),
            s("Rejected#d", "Rejected", "Dynamic", true), s("Paid#d", "Paid", "Dynamic", true),
            s("SignHere", "Sign Here", "Sign Here"), s("InitialHere", "Initial Here", "Sign Here"), s("Witness", "Witness", "Sign Here"),
        ]
    }()

    /// The title shown for a stamp name (standard names spelled out; unknown names as they are).
    public static func title(for name: String) -> String {
        if let s = all.first(where: { $0.id == name || $0.id == name + "#d" }) { return s.title }
        // "#d" marks the dynamic variant in the chooser only; the file gets the plain name.
        let base = name.replacingOccurrences(of: "#d", with: "")
        if let s = all.first(where: { $0.id == base }) { return s.title }
        return base.replacingOccurrences(of: "([a-z])([A-Z])", with: "$1 $2", options: .regularExpression)
    }

    /// File name for the stamp (no "#d").
    public static func fileName(_ id: String) -> String { id.replacingOccurrences(of: "#d", with: "") }

    /// The second line of a dynamic stamp.
    public static func detail(name: String, date: Date, timeZone: TimeZone = .current, locale: Locale = .current) -> String {
        let f = DateFormatter(); f.locale = locale; f.timeZone = timeZone
        f.dateStyle = .medium; f.timeStyle = .short
        return "By \(name) at \(f.string(from: date))"
    }

    /// Fills text tokens in custom text stamps: %name%, %login%, %email%, %org%, %date%, %time%, %datetime%, %counter%.
    public static func fill(_ text: String, name: String, login: String = NSUserName(), email: String = "", organisation: String = "",
                            date: Date = Date(), counter: Int = 1, counterFormat: String = "%d", locale: Locale = .current) -> String {
        let df = DateFormatter(); df.locale = locale; df.dateStyle = .medium; df.timeStyle = .none
        let tf = DateFormatter(); tf.locale = locale; tf.dateStyle = .none; tf.timeStyle = .short
        let pairs: [(String, String)] = [("%name%", name), ("%login%", login), ("%email%", email), ("%org%", organisation),
                                         ("%datetime%", df.string(from: date) + " " + tf.string(from: date)),
                                         ("%date%", df.string(from: date)), ("%time%", tf.string(from: date)),
                                         ("%counter%", String(format: counterFormat, counter))]
        var s = text
        for (k, v) in pairs { s = s.replacingOccurrences(of: k, with: v) }
        return s
    }

    /// Default size of a stamp box (points); text stamps keep a 3.2:1 shape.
    public static func defaultSize(_ s: Stamp) -> CGSize {
        s.dynamic ? CGSize(width: 180, height: 56) : CGSize(width: 160, height: 50)
    }
}

/// Saved custom stamps: each is a one-page PDF (drawing, image or text made into a page) with a title and category,
/// kept in a folder (the app's support folder; tests pass a scratch folder).
public final class StampLibrary {
    public struct Entry: Codable, Equatable, Identifiable, Sendable {
        public var id: String
        public var title: String
        public var category: String
        public var favourite: Bool
        public var file: String
        public var width: Double
        public var height: Double
        /// Text stamps with tokens (%name%, %date%, %counter%…) keep their text and colour, and are drawn afresh each
        /// time they are placed (T-A8.72).
        public var template: String? = nil
        public var colour: AnnotColor? = nil
    }
    public let folder: URL
    public private(set) var entries: [Entry] = []
    /// Global counters for numbered stamps, by name.
    public private(set) var counters: [String: Int] = [:]

    public init(folder: URL) {
        self.folder = folder
        if let d = try? Data(contentsOf: folder.appendingPathComponent("stamps.json")),
           let s = try? JSONDecoder().decode(Store.self, from: d) { entries = s.entries; counters = s.counters }
    }

    struct Store: Codable { var entries: [Entry]; var counters: [String: Int] }

    func save() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try JSONEncoder().encode(Store(entries: entries, counters: counters)).write(to: folder.appendingPathComponent("stamps.json"), options: .atomic)
    }

    public func data(_ e: Entry) -> Data? { try? Data(contentsOf: folder.appendingPathComponent(e.file)) }

    /// Adds a stamp from PDF or image bytes. Images become a one-page PDF so every stamp is drawn the same way.
    @discardableResult
    public func add(title: String, category: String, content: Data) throws -> Entry {
        let pdf = try Self.asPDF(content)
        let size = Self.pageSize(pdf) ?? CGSize(width: 160, height: 50)
        let id = UUID().uuidString.lowercased()
        let e = Entry(id: id, title: title, category: category.isEmpty ? "Custom" : category, favourite: false, file: id + ".pdf",
                      width: size.width, height: size.height)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try pdf.write(to: folder.appendingPathComponent(e.file), options: .atomic)
        entries.append(e)
        try save()
        return e
    }

    /// Adds a text stamp; text with tokens is filled in each time it is placed.
    @discardableResult
    public func addText(_ text: String, color: AnnotColor, title: String, category: String) throws -> Entry {
        var e = try add(title: title, category: category, content: Self.textStamp(text, color: color))
        if text.contains("%") {
            e.template = text; e.colour = color
            if let i = entries.firstIndex(where: { $0.id == e.id }) { entries[i] = e }
            try save()
        }
        return e
    }

    /// The stamp as placed now: text stamps with tokens are filled (the counter goes up by one), others as saved.
    public func placed(_ e: Entry, name: String, email: String = "", organisation: String = "", counterFormat: String = "%d",
                       date: Date = Date()) -> Data? {
        guard let t = e.template else { return data(e) }
        let n = t.contains("%counter%") ? nextCounter(e.id) : 0
        let text = Stamps.fill(t, name: name, email: email, organisation: organisation, date: date, counter: n, counterFormat: counterFormat)
        return Self.textStamp(text, color: e.colour ?? AnnotColor(0.8, 0.1, 0.1))
    }

    /// Adds one stamp per page of a PDF (T-A8.70).
    public func addPages(of pdf: Data, title: String, category: String) throws -> [Entry] {
        guard let doc = CGPDFDocument(CGDataProvider(data: pdf as CFData)!) else { throw StampError.unreadable }
        var out: [Entry] = []
        for i in 1...max(1, doc.numberOfPages) {
            guard let page = doc.page(at: i) else { continue }
            let one = Self.pagePDF(page)
            out.append(try add(title: doc.numberOfPages > 1 ? "\(title) \(i)" : title, category: category, content: one))
        }
        return out
    }

    public func remove(_ id: String) throws {
        guard let i = entries.firstIndex(where: { $0.id == id }) else { return }
        try? FileManager.default.removeItem(at: folder.appendingPathComponent(entries[i].file))
        entries.remove(at: i)
        try save()
    }

    public func rename(_ id: String, title: String, category: String) throws {
        guard let i = entries.firstIndex(where: { $0.id == id }) else { return }
        entries[i].title = title; entries[i].category = category
        try save()
    }

    public func setFavourite(_ id: String, _ on: Bool) throws {
        guard let i = entries.firstIndex(where: { $0.id == id }) else { return }
        entries[i].favourite = on
        try save()
    }

    public func clearFavourites() throws {
        for i in entries.indices { entries[i].favourite = false }
        try save()
    }

    /// The next value of a global counter (numbered stamps), saved at once.
    public func nextCounter(_ name: String, start: Int = 1) -> Int {
        let v = (counters[name] ?? (start - 1)) + 1
        counters[name] = v
        try? save()
        return v
    }

    public func resetCounter(_ name: String, to v: Int = 0) { counters[name] = v; try? save() }

    public enum StampError: Error { case unreadable }

    /// PDF bytes as they are, or an image drawn onto a page of its own size (72 dpi = 1 pixel per point, capped).
    public static func asPDF(_ d: Data) throws -> Data {
        if d.starts(with: Array("%PDF".utf8)) { return d }
        guard let src = CGImageSourceCreateWithData(d as CFData, nil), let img = CGImageSourceCreateImageAtIndex(src, 0, nil) else {
            throw StampError.unreadable
        }
        var w = Double(img.width), h = Double(img.height)
        let s = min(1, 300 / max(w, h)); w *= s; h *= s
        return PageGenerator.pdf([(size: CGSize(width: w, height: h), draw: { ctx, _ in ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h)) })])
    }

    static func pagePDF(_ page: CGPDFPage) -> Data {
        let b = page.getBoxRect(.cropBox)
        return PageGenerator.pdf([(size: b.size, draw: { ctx, _ in ctx.translateBy(x: -b.minX, y: -b.minY); ctx.drawPDFPage(page) })])
    }

    public static func pageSize(_ pdf: Data) -> CGSize? {
        guard let p = CGDataProvider(data: pdf as CFData), let doc = CGPDFDocument(p), let page = doc.page(at: 1) else { return nil }
        return page.getBoxRect(.cropBox).size
    }

    /// A text stamp made into a one-page PDF (T-A8.70): the text in a rounded border, in a colour.
    public static func textStamp(_ text: String, color: AnnotColor, font: String = "Helvetica") -> Data {
        var a = Annotation(kind: .freeText, page: 0, rect: .zero)
        a.fontName = font; a.fontSize = 28; a.bold = true; a.textColor = color; a.alignment = 1
        let lines = text.components(separatedBy: "\n")
        let w = (lines.map { AppearanceBuilder.textWidth($0, a) }.max() ?? 60) + 36
        let h = Double(lines.count) * 34 + 18
        return PageGenerator.pdf([(size: CGSize(width: w, height: h), draw: { ctx, _ in
            ctx.setStrokeColor(color.cg); ctx.setLineWidth(3)
            ctx.addPath(CGPath(roundedRect: CGRect(x: 2, y: 2, width: w - 4, height: h - 4), cornerWidth: 10, cornerHeight: 10, transform: nil))
            ctx.strokePath()
            for (i, l) in lines.enumerated() {
                let lw = AppearanceBuilder.textWidth(l, a)
                let line = CTLineCreateWithAttributedString(AppearanceBuilder.attributed(l, a))
                ctx.textPosition = CGPoint(x: (w - lw) / 2, y: h - 12 - Double(i + 1) * 34 + 8)
                CTLineDraw(line, ctx)
            }
        })])
    }
}

import CoreText
import ImageIO
