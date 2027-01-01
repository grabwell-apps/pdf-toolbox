import CoreGraphics
import Foundation
import PDFKit

/// Links on pages: list, add, change, delete, and the bulk link tools (T-A8.150–T-A8.160, T-A8.183, T-A8.289,
/// T-A8.290), plus named destinations (T-A8.196).
public enum LinkTools {
    public enum Action: Equatable, Sendable {
        /// A page of this document (0-based) with a zoom and the top of the view (nil = keep the reader's).
        case page(Int, zoom: OutlineTools.Zoom, top: Double?)
        case named(String)
        case web(String)
        /// A file next to this one (relative path or absolute), optionally in a new window.
        case file(String, newWindow: Bool)
        /// Kept as it is (script, form action, sound…).
        case other(String)

        public var label: String {
            switch self {
            case .page(let p, _, _): return String(format: L("Go to page %d"), p + 1)
            case .named(let n): return String(format: L("Go to “%@”"), n)
            case .web(let u): return u
            case .file(let f, _): return String(format: L("Open %@"), f)
            case .other(let s): return s
            }
        }
    }
    public enum Highlight: String, CaseIterable, Codable, Sendable {
        case none = "N", invert = "I", outline = "O", push = "P"
        public var label: String {
            switch self { case .none: return L("None"); case .invert: return L("Invert"); case .outline: return L("Outline"); case .push: return L("Inset") }
        }
    }
    public enum BorderStyle: String, CaseIterable, Codable, Sendable {
        case solid = "S", dashed = "D", underline = "U"
        public var label: String { switch self { case .solid: return L("Solid"); case .dashed: return L("Dashed"); case .underline: return L("Underline") } }
    }
    /// How a link looks (T-A8.152). Invisible by default, as most apps make them.
    public struct Look: Equatable, Sendable, Codable {
        public var visible = false
        public var colour = "0000FF"
        public var width = 1.0
        public var style = BorderStyle.solid
        public var highlight = Highlight.invert
        public init() {}
    }
    public struct Link: Equatable, Sendable, Identifiable {
        public var id: String { "\(page)-\(index)" }
        public var page: Int
        /// Position in the page's annotation list, and the object number when it is its own object.
        public var index: Int
        public var ref: Int?
        public var rect: CGRect
        public var action: Action
        public var look: Look
    }

    // MARK: reading

    static func action(_ f: PDFFile, _ d: PDFDict) -> Action {
        if let dest = d["Dest"] { return destination(f, dest) }
        guard let a = f.dict(d["A"]) else { return .other(L("No action")) }
        switch a.name("S") {
        case "GoTo": return destination(f, a["D"] ?? .null)
        case "URI": return .web(f.resolve(a["URI"]).textValue ?? f.resolve(a["URI"]).stringData.map { String(decoding: $0, as: UTF8.self) } ?? "")
        case "Launch", "GoToR":
            let fs = f.resolve(a["F"])
            let name = fs.textValue ?? f.dict(fs).flatMap { f.resolve($0["UF"] ?? $0["F"]).textValue } ?? ""
            return .file(name, newWindow: f.resolve(a["NewWindow"]).boolValue ?? false)
        case let s?: return .other(s)
        default: return .other(L("Unknown action"))
        }
    }
    static func destination(_ f: PDFFile, _ o: PDFObject) -> Action {
        let r = f.resolve(o)
        if let n = r.nameValue ?? r.textValue { return .named(n) }
        if case .page(let p, let v) = f.resolveDestination(r) {
            let mode = v.first?.nameValue
            let top: Double? = mode == "XYZ" && v.count >= 3 ? v[2].numberValue : (mode == "FitH" || mode == "FitBH") && v.count >= 2 ? v[1].numberValue : nil
            let zoom: OutlineTools.Zoom
            switch mode {
            case "Fit": zoom = .fitPage
            case "FitH": zoom = .fitWidth
            case "FitB", "FitBH": zoom = .fitVisible
            case "XYZ": zoom = (v.count >= 4 && v[3].numberValue == 1) ? .actual : .inherit
            default: zoom = .inherit
            }
            return .page(p, zoom: zoom, top: top)
        }
        return .other(L("Unknown destination"))
    }

    public static func list(_ f: PDFFile, pages: [Int]? = nil) -> [Link] {
        var out: [Link] = []
        for p in pages ?? Array(0..<f.pageCount) {
            for (k, a) in (f.array(f.pages[p].dict["Annots"]) ?? []).enumerated() {
                guard let d = f.dict(a), d.name("Subtype") == "Link" else { continue }
                let r = (f.array(d["Rect"]) ?? []).compactMap { f.resolve($0).numberValue }
                guard r.count == 4 else { continue }
                var look = Look()
                let border = (f.array(d["Border"]) ?? []).compactMap { f.resolve($0).numberValue }
                let bs = f.dict(d["BS"])
                let w = bs.flatMap { f.resolve($0["W"]).numberValue } ?? (border.count >= 3 ? border[2] : 1)
                look.visible = w > 0
                look.width = w > 0 ? w : 1
                if let c = (f.array(d["C"]) ?? []).compactMap({ f.resolve($0).numberValue }) as [Double]?, let col = AnnotColor(pdf: c) { look.colour = String(col.hex.dropFirst()) }
                if let s = bs?.name("S"), let st = BorderStyle(rawValue: s) { look.style = st }
                if let h = d.name("H"), let hl = Highlight(rawValue: h) { look.highlight = hl }
                out.append(Link(page: p, index: k, ref: a.refValue?.num, rect: CGRect(x: min(r[0], r[2]), y: min(r[1], r[3]), width: abs(r[2] - r[0]), height: abs(r[3] - r[1])),
                                action: action(f, d), look: look))
            }
        }
        return out
    }

    // MARK: writing

    /// A web address as links take it: http, https or mailto (a bare "www." gets https); nil when not usable
    /// (local-file addresses are refused).
    public static func webAddress(_ s: String) -> String? {
        var t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty, !t.contains(" ") else { return nil }
        if t.lowercased().hasPrefix("www.") { t = "https://" + t }
        if !t.contains(":"), t.contains("@"), t.contains(".") { t = "mailto:" + t }
        guard let u = URL(string: t), let scheme = u.scheme?.lowercased(), ["http", "https", "mailto"].contains(scheme) else { return nil }
        if scheme != "mailto", u.host?.isEmpty ?? true { return nil }
        return t
    }

    static func annotation(_ f: PDFFile, rect: CGRect, action: Action, look: Look) -> PDFDict {
        var d = PDFDict([("Type", .name("Annot")), ("Subtype", .name("Link")), ("Rect", .rect([rect.minX, rect.minY, rect.maxX, rect.maxY]))])
        if look.visible {
            var bs = PDFDict([("W", PageEditor.num(look.width > 0 ? look.width : 1)), ("S", .name(look.style.rawValue))])
            if look.style == .dashed { bs["D"] = .array([.int(3), .int(2)]) }
            d["BS"] = .dict(bs)
            let c = AnnotColor(hex: look.colour) ?? .blue
            d["C"] = .array([PageEditor.num(c.r), PageEditor.num(c.g), PageEditor.num(c.b)])
        } else {
            d["Border"] = .array([.int(0), .int(0), .int(0)])
        }
        d["H"] = .name(look.highlight.rawValue)
        switch action {
        case .page(let p, let zoom, let top):
            if p >= 0, p < f.pageCount, let ref = f.pages[p].ref { d["Dest"] = .array([.ref(ref)] + zoom.view(top: top)) }
        case .named(let n): d["Dest"] = .text(n)
        case .web(let u): d["A"] = .dict(PDFDict([("S", .name("URI")), ("URI", .string(Data(u.utf8), hex: false))]))
        case .file(let path, let newWindow):
            let fs = PDFObject.dict(PDFDict([("Type", .name("Filespec")), ("F", .text(path)), ("UF", .text(path))]))
            let pdf = path.lowercased().hasSuffix(".pdf")
            var a = PDFDict([("S", .name(pdf ? "GoToR" : "Launch")), ("F", fs), ("NewWindow", .bool(newWindow))])
            if pdf { a["D"] = .array([.int(0), .name("Fit")]) }
            d["A"] = .dict(a)
        case .other: break
        }
        return d
    }

    public struct NewLink: Equatable, Sendable {
        public var page: Int
        public var rect: CGRect
        public var action: Action
        public var look = Look()
        public init(page: Int, rect: CGRect, action: Action, look: Look = Look()) { self.page = page; self.rect = rect; self.action = action; self.look = look }
    }

    /// Adds, changes and deletes links in one pass. Changed links keep their place in the annotation list.
    public static func apply(_ f: PDFFile, add: [NewLink] = [], change: [Link] = [], delete: [Link] = [], producer: String) throws -> Data {
        try PageJob.check(f, name: "", modify: true)
        let c = PDFComposer.wholeDocument(f, producer: producer)
        for l in add where l.page >= 0 && l.page < f.pageCount { c.pages[l.page].extraAnnots.append(.ref(c.add(.dict(annotation(f, rect: l.rect, action: l.action, look: l.look)), file: f))) }
        for l in delete { if let r = l.ref { c.pages[l.page].dropAnnotationRefs.insert(r) } }
        // Changes: the old object goes, the new one is added (links have no replies or appearances to keep).
        for l in change {
            guard let r = l.ref else { continue }
            c.pages[l.page].dropAnnotationRefs.insert(r)
            c.pages[l.page].extraAnnots.append(.ref(c.add(.dict(annotation(f, rect: l.rect, action: l.action, look: l.look)), file: f)))
        }
        return try c.write()
    }

    // MARK: bulk tools

    /// Text found on the pages with its boxes (one per line it spans), using the page text as readers see it.
    static func occurrences(_ f: PDFFile, pages: [Int]?, pattern: NSRegularExpression) -> [(page: Int, text: String, rects: [CGRect])] {
        guard let doc = PDFDocument(data: Data(f.bytes)) else { return [] }
        var out: [(Int, String, [CGRect])] = []
        for p in pages ?? Array(0..<f.pageCount) {
            guard let page = doc.page(at: p), let s = page.string else { continue }
            let ns = s as NSString
            for m in pattern.matches(in: s, range: NSRange(location: 0, length: ns.length)) {
                guard let sel = page.selection(for: m.range) else { continue }
                let rects = sel.selectionsByLine().map { $0.bounds(for: page) }.filter { $0.width > 0.5 && $0.height > 0.5 }
                if !rects.isEmpty { out.append((p, ns.substring(with: m.range), rects)) }
            }
        }
        return out.map { (page: $0.0, text: $0.1, rects: $0.2) }
    }
    static func overlaps(_ r: CGRect, _ existing: [Link]) -> Bool {
        existing.contains { $0.rect.intersection(r).width * $0.rect.intersection(r).height > r.width * r.height * 0.5 }
    }

    public static let urlPattern = try! NSRegularExpression(pattern: "\\b(?:https?://|www\\.)[^\\s<>\"()\\[\\]{}]+[^\\s<>\"()\\[\\]{}.,;:!?'’”]|\\b[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\\.[A-Za-z]{2,}\\b", options: [.caseInsensitive])

    /// Web addresses (and e-mail addresses) in the page text become links; text that already has a link is left
    /// alone (T-A8.155).
    public static func linkWebAddresses(_ f: PDFFile, pages: [Int]? = nil, look: Look = Look(), producer: String) throws -> (data: Data, count: Int) {
        let existing = list(f, pages: pages)
        var new: [NewLink] = []
        for o in occurrences(f, pages: pages, pattern: urlPattern) {
            guard let url = webAddress(o.text) else { continue }
            for r in o.rects where !overlaps(r, existing.filter { $0.page == o.page }) { new.append(NewLink(page: o.page, rect: r, action: .web(url), look: look)) }
        }
        return (try apply(f, add: new, producer: producer), new.count)
    }
    /// Every web link taken away (T-A8.155).
    public static func removeWebLinks(_ f: PDFFile, pages: [Int]? = nil, producer: String) throws -> (data: Data, count: Int) {
        let web = list(f, pages: pages).filter { if case .web = $0.action { return $0.ref != nil }; return false }
        return (try apply(f, delete: web, producer: producer), web.count)
    }
    /// Every instance of a word or phrase linked to one target (T-A8.289).
    public static func linkPhrase(_ f: PDFFile, phrase: String, options: TextMatchOptions, action: Action, pages: [Int]? = nil, look: Look = Look(),
                                  producer: String) throws -> (data: Data, count: Int) {
        guard let re = options.expression(phrase) else { return (try apply(f, producer: producer), 0) }
        let existing = list(f, pages: pages)
        var new: [NewLink] = []
        for o in occurrences(f, pages: pages, pattern: re) {
            for r in o.rects where !overlaps(r, existing.filter { $0.page == o.page }) { new.append(NewLink(page: o.page, rect: r, action: action, look: look)) }
        }
        return (try apply(f, add: new, producer: producer), new.count)
    }
    /// Page numbers printed in an area (a contents page) link to those pages, with the difference between printed
    /// and real numbers (T-A8.290).
    public static func linkPageNumbers(_ f: PDFFile, page: Int, area: CGRect?, offset: Int = 0, wholeLine: Bool = true, look: Look = Look(),
                                       producer: String) throws -> (data: Data, count: Int) {
        guard let doc = PDFDocument(data: Data(f.bytes)), let pg = doc.page(at: page), let s = pg.string else { return (try apply(f, producer: producer), 0) }
        let ns = s as NSString
        let re = try! NSRegularExpression(pattern: "(\\d{1,5})\\s*$", options: [.anchorsMatchLines])
        let existing = list(f, pages: [page])
        var new: [NewLink] = []
        for m in re.matches(in: s, range: NSRange(location: 0, length: ns.length)) {
            guard let n = Int(ns.substring(with: m.range(at: 1))) else { continue }
            let target = n - 1 + offset
            guard target >= 0, target < f.pageCount else { continue }
            let lineRange = ns.lineRange(for: m.range(at: 1))
            guard let sel = pg.selection(for: wholeLine ? NSRange(location: lineRange.location, length: max(0, NSMaxRange(m.range(at: 1)) - lineRange.location)) : m.range(at: 1)) else { continue }
            let r = sel.bounds(for: pg)
            if let area, !area.intersects(r) { continue }
            guard r.width > 0.5, !overlaps(r, existing) else { continue }
            new.append(NewLink(page: page, rect: r, action: .page(target, zoom: .inherit, top: nil), look: look))
        }
        return (try apply(f, add: new, producer: producer), new.count)
    }
    /// Each bookmark's title found in the page text becomes a link to the bookmark's target (T-A8.183).
    public static func linkBookmarkTitles(_ f: PDFFile, pages: [Int]? = nil, look: Look = Look(), producer: String) throws -> (data: Data, count: Int) {
        var new: [NewLink] = []
        let existing = list(f, pages: pages)
        func walk(_ items: [PDFOutlineItem]) {
            for it in items {
                if case .page(let p, let v) = it.target, it.title.count >= 3,
                   let re = TextMatchOptions(matchCase: true).expression(it.title.trimmingCharacters(in: .whitespaces)) {
                    let top = v.first?.nameValue == "XYZ" && v.count >= 3 ? v[2].numberValue : nil
                    for o in occurrences(f, pages: pages, pattern: re) where o.page != p {
                        for r in o.rects where !overlaps(r, existing.filter { $0.page == o.page }) {
                            new.append(NewLink(page: o.page, rect: r, action: .page(p, zoom: .inherit, top: top), look: look))
                        }
                    }
                }
                walk(it.children)
            }
        }
        walk(f.outline)
        return (try apply(f, add: new, producer: producer), new.count)
    }

    /// Links as comma-separated text: page, position, kind, target.
    public static func csv(_ links: [Link]) -> String {
        func q(_ s: String) -> String { "\"" + s.replacingOccurrences(of: "\"", with: "\"\"") + "\"" }
        var rows = ["Page,Left,Bottom,Width,Height,Kind,Target"]
        for l in links {
            let (kind, target): (String, String)
            switch l.action {
            case .page(let p, _, _): (kind, target) = ("page", String(p + 1))
            case .named(let n): (kind, target) = ("destination", n)
            case .web(let u): (kind, target) = ("web", u)
            case .file(let f, _): (kind, target) = ("file", f)
            case .other(let s): (kind, target) = ("other", s)
            }
            rows.append([String(l.page + 1), String(format: "%.1f", l.rect.minX), String(format: "%.1f", l.rect.minY), String(format: "%.1f", l.rect.width),
                         String(format: "%.1f", l.rect.height), kind, q(target)].joined(separator: ","))
        }
        return rows.joined(separator: "\n") + "\n"
    }

    // MARK: named destinations (T-A8.196, T-A8.182)

    public struct Destination: Equatable, Sendable {
        public var name: String
        public var page: Int
        public var view: [PDFObject]
        public init(name: String, page: Int, view: [PDFObject]) { self.name = name; self.page = page; self.view = view }
    }
    public static func destinations(_ f: PDFFile) -> [Destination] {
        f.namedDestinations.compactMap { d in
            if case .page(let p, let v) = d.target { return Destination(name: d.name, page: p, view: v) }
            return nil
        }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
    /// The file with exactly these named destinations.
    public static func setDestinations(_ f: PDFFile, _ list: [Destination], producer: String) throws -> Data {
        try PageJob.check(f, name: "", modify: true)
        let c = PDFComposer.wholeDocument(f, producer: producer)
        c.namedDestinations = list.map { (name: $0.name, page: $0.page, view: $0.view) }
        if list.isEmpty { c.dropNameTrees.insert("Dests") }
        return try c.write()
    }
    /// Bookmarks that go to a page get a named destination each (name from a template with the bookmark macros);
    /// the bookmarks then go to the name (T-A8.182). Returns the new outline and destinations.
    public static func bookmarksToDestinations(_ outline: [PDFOutlineItem], existing: [Destination], template: String = "%[Title]") -> ([PDFOutlineItem], [Destination]) {
        var dests = existing
        var used = Set(existing.map(\.name))
        var out = outline
        OutlineTools.each(&out) { it, c in
            guard case .page(let p, let v) = it.target else { return }
            var name = OutlineTools.expand(template, it, c).trimmingCharacters(in: .whitespaces)
            if name.isEmpty { name = "dest" }
            var unique = name, k = 2
            while used.contains(unique) { unique = "\(name) \(k)"; k += 1 }
            used.insert(unique)
            dests.append(Destination(name: unique, page: p, view: v))
            it.target = .action(.dict(PDFDict([("S", .name("GoTo")), ("D", .text(unique))])))
        }
        return (out, dests)
    }
}
