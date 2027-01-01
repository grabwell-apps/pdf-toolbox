import Foundation
import CoreGraphics

/// Copy-text options (T-A1.72): join the lines of a paragraph, split ligatures into letters, keep or collapse spaces.
public enum TextCopy {
    static let ligatures: [Character: String] = ["\u{FB00}": "ff", "\u{FB01}": "fi", "\u{FB02}": "fl", "\u{FB03}": "ffi",
                                                 "\u{FB04}": "ffl", "\u{FB05}": "st", "\u{FB06}": "st"]

    public static func clean(_ s: String, joinLines: Bool, splitLigatures: Bool, singleSpaces: Bool) -> String {
        var t = s.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        if splitLigatures { t = String(t.flatMap { ligatures[$0].map(Array.init) ?? [$0] }) }
        // Soft hyphens only mark where a word may break; they never belong in copied text.
        t = t.replacingOccurrences(of: "\u{00AD}\n", with: "").replacingOccurrences(of: "\u{00AD}", with: "")
        if joinLines {
            // A blank line ends a paragraph; any other line break inside a paragraph becomes a space.
            let paragraphs = t.components(separatedBy: "\n\n")
            t = paragraphs.map { p in
                p.split(separator: "\n", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
                    .filter { !$0.isEmpty }.joined(separator: " ")
            }.joined(separator: "\n\n")
        }
        if singleSpaces {
            t = t.split(separator: "\n", omittingEmptySubsequences: false).map { line in
                line.split(separator: " ", omittingEmptySubsequences: true).joined(separator: " ")
            }.joined(separator: "\n")
        }
        return t
    }
}

/// Search the web for selected text (T-A1.75). The user edits the list in Settings; `{q}` stands for the text.
public struct WebSearchProvider: Codable, Equatable, Sendable, Identifiable {
    public var name: String
    public var template: String
    public var id: String { name + template }
    public init(name: String, template: String) { self.name = name; self.template = template }

    public static let defaults = [
        WebSearchProvider(name: "DuckDuckGo", template: "https://duckduckgo.com/?q={q}"),
        WebSearchProvider(name: "Google", template: "https://www.google.com/search?q={q}"),
        WebSearchProvider(name: "Bing", template: "https://www.bing.com/search?q={q}"),
        WebSearchProvider(name: "Wikipedia", template: "https://en.wikipedia.org/w/index.php?search={q}"),
    ]

    /// The address for `text`, or nil when the template isn't a web address with `{q}` in it.
    public func url(for text: String) -> URL? {
        let q = text.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "\n", with: " ")
        guard !q.isEmpty, template.contains("{q}"),
              let enc = q.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(CharacterSet(charactersIn: "-._~"))),
              let u = URL(string: template.replacingOccurrences(of: "{q}", with: enc)),
              ["http", "https"].contains(u.scheme?.lowercased() ?? "") else { return nil }
        return u
    }
}

/// Every message that offers "Don't ask again" (T-A15.24), so Settings can list them and turn each back on.
public enum PromptCatalog {
    public static let notPDF = "prompt.not-pdf"
    public static let updateAvailable = "prompt.update-available"
    public static let slideshowTip = "prompt.slideshow-tip"
    public static let autoscrollTip = "prompt.autoscroll-tip"
    public static let all: [(id: String, title: String)] = [
        (notPDF, "Offer to open files that aren’t PDFs with their own app"),
        (updateAvailable, "Tell me when a new version is available"),
        (slideshowTip, "Show the keys for slideshows"),
        (autoscrollTip, "Show the keys for automatic scrolling"),
    ]
}

/// "Actual Size" as the real size on paper (T-A1.25): the zoom that makes one inch of the page one inch on this
/// screen. `pixelsWide` is the screen's width in points, `millimetresWide` its physical width.
public enum PhysicalScale {
    public static func scale(pointsWide: Double, millimetresWide: Double) -> Double? {
        guard pointsWide > 0, millimetresWide > 10 else { return nil }
        let pointsPerInch = pointsWide / (millimetresWide / 25.4)
        return pointsPerInch / 72
    }
}

/// Named sessions (T-A15.9): a saved set of open documents with their pages, opened again in one step.
public struct SavedSession: Codable, Equatable, Sendable, Identifiable {
    public struct File: Codable, Equatable, Sendable {
        public var path: String
        public var bookmark: Data?
        public var page: Int
        public init(path: String, bookmark: Data?, page: Int) { self.path = path; self.bookmark = bookmark; self.page = page }
    }
    public var name: String
    public var saved: Date
    public var files: [File]
    public var id: String { name }
    public init(name: String, saved: Date, files: [File]) { self.name = name; self.saved = saved; self.files = files }
}

public final class SessionStore {
    static let key = "sessions.saved"
    let defaults: UserDefaults
    public private(set) var sessions: [SavedSession] = []

    public init(defaults: UserDefaults) {
        self.defaults = defaults
        if let d = defaults.data(forKey: Self.key), let s = try? JSONDecoder().decode([SavedSession].self, from: d) { sessions = s }
    }
    /// Most recently saved first.
    public var list: [SavedSession] { sessions.sorted { $0.saved > $1.saved } }

    /// Saves under `name`, replacing a session with the same name.
    public func save(_ s: SavedSession) {
        sessions.removeAll { $0.name.caseInsensitiveCompare(s.name) == .orderedSame }
        sessions.append(s)
        store()
    }
    public func remove(_ name: String) { sessions.removeAll { $0.name == name }; store() }
    public func rename(_ name: String, to new: String) {
        guard !new.isEmpty, let i = sessions.firstIndex(where: { $0.name == name }) else { return }
        sessions.removeAll { $0.name == new && $0.name != name }
        if let j = sessions.firstIndex(where: { $0.name == name }) { sessions[j].name = new } else { sessions[i].name = new }
        store()
    }
    /// A session as a file the user can keep or share (T-A15.9 "save to a file / open a session file").
    public static func fileData(_ s: SavedSession) throws -> Data {
        let e = JSONEncoder(); e.outputFormatting = [.prettyPrinted, .sortedKeys]; e.dateEncodingStrategy = .iso8601
        return try e.encode(s)
    }
    public static func read(fileData: Data) throws -> SavedSession {
        let d = JSONDecoder(); d.dateDecodingStrategy = .iso8601
        return try d.decode(SavedSession.self, from: fileData)
    }
    func store() { if let d = try? JSONEncoder().encode(sessions) { defaults.set(d, forKey: Self.key) } }
}

/// Reads parts of a PDF that PDFKit doesn't show (T-A1.44, T-A1.51, T-A1.52): named destinations, embedded files
/// and article threads. Read only; nothing here changes the file.
public enum CatalogReader {
    public struct Destination: Equatable, Sendable { public var name: String; public var page: Int }
    public struct Attachment: Equatable, Sendable {
        public var name: String
        public var description: String
        public var size: Int?
        public var modified: Date?
        /// Page the attachment is pinned to (file attachment annotations), nil for document-level files.
        public var page: Int?
        public var data: Data?
    }
    public struct Thread: Equatable, Sendable { public var title: String; public var beads: [Int] }

    /// Identity of a dictionary inside the open document (the same object always gives the same value).
    static func key(_ d: CGPDFDictionaryRef) -> Int { unsafeBitCast(d, to: Int.self) }

    /// Index of each page dictionary, to turn page references into page numbers.
    static func pageIndex(_ doc: CGPDFDocument) -> [Int: Int] {
        var m: [Int: Int] = [:]
        for i in 0..<doc.numberOfPages { if let d = doc.page(at: i + 1)?.dictionary { m[key(d)] = i } }
        return m
    }

    static func string(_ d: CGPDFDictionaryRef, _ key: String) -> String? {
        var s: CGPDFStringRef?
        guard CGPDFDictionaryGetString(d, key, &s), let str = s, let cf = CGPDFStringCopyTextString(str) else { return nil }
        return cf as String
    }

    /// Walks a name tree (/Names → /Dests or /EmbeddedFiles), calling `visit` with each name and value.
    static func walkNameTree(_ node: CGPDFDictionaryRef, depth: Int = 0, _ visit: (String, CGPDFObjectRef) -> Void) {
        guard depth < 32 else { return }
        var names: CGPDFArrayRef?
        if CGPDFDictionaryGetArray(node, "Names", &names), let a = names {
            var i = 0
            while i + 1 < CGPDFArrayGetCount(a) {
                var s: CGPDFStringRef?, o: CGPDFObjectRef?
                if CGPDFArrayGetString(a, i, &s), let str = s, CGPDFArrayGetObject(a, i + 1, &o), let obj = o,
                   let name = CGPDFStringCopyTextString(str) { visit(name as String, obj) }
                i += 2
            }
        }
        var kids: CGPDFArrayRef?
        if CGPDFDictionaryGetArray(node, "Kids", &kids), let k = kids {
            for i in 0..<CGPDFArrayGetCount(k) {
                var kid: CGPDFDictionaryRef?
                if CGPDFArrayGetDictionary(k, i, &kid), let kd = kid { walkNameTree(kd, depth: depth + 1, visit) }
            }
        }
    }

    static func page(ofDestination obj: CGPDFObjectRef, _ pages: [Int: Int]) -> Int? {
        var arr: CGPDFArrayRef?
        if !CGPDFObjectGetValue(obj, .array, &arr) {
            var d: CGPDFDictionaryRef?
            if CGPDFObjectGetValue(obj, .dictionary, &d), let dd = d { CGPDFDictionaryGetArray(dd, "D", &arr) }
        }
        guard let a = arr else { return nil }
        var pd: CGPDFDictionaryRef?
        if CGPDFArrayGetDictionary(a, 0, &pd), let p = pd { return pages[key(p)] }
        var n: CGPDFInteger = 0
        if CGPDFArrayGetInteger(a, 0, &n) { return Int(n) }   // remote-style destinations give a page number
        return nil
    }

    public static func namedDestinations(_ doc: CGPDFDocument) -> [Destination] {
        guard let cat = doc.catalog else { return [] }
        let pages = pageIndex(doc)
        var out: [Destination] = []
        var names: CGPDFDictionaryRef?, tree: CGPDFDictionaryRef?
        if CGPDFDictionaryGetDictionary(cat, "Names", &names), let n = names, CGPDFDictionaryGetDictionary(n, "Dests", &tree), let t = tree {
            walkNameTree(t) { name, obj in if let p = page(ofDestination: obj, pages) { out.append(Destination(name: name, page: p)) } }
        }
        // Older files keep a /Dests dictionary in the catalogue.
        var old: CGPDFDictionaryRef?
        if CGPDFDictionaryGetDictionary(cat, "Dests", &old), let o = old {
            final class Box { var items: [(String, CGPDFObjectRef)] = [] }
            let box = Box()
            CGPDFDictionaryApplyBlock(o, { key, obj, _ in box.items.append((String(cString: key), obj)); return true }, nil)
            for (k, obj) in box.items { if let p = page(ofDestination: obj, pages) { out.append(Destination(name: k, page: p)) } }
        }
        return out.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    static func fileSpec(_ spec: CGPDFDictionaryRef, fallbackName: String, withData: Bool) -> Attachment {
        var a = Attachment(name: string(spec, "UF") ?? string(spec, "F") ?? fallbackName, description: string(spec, "Desc") ?? "")
        var ef: CGPDFDictionaryRef?, stream: CGPDFStreamRef?
        if CGPDFDictionaryGetDictionary(spec, "EF", &ef), let e = ef,
           CGPDFDictionaryGetStream(e, "UF", &stream) || CGPDFDictionaryGetStream(e, "F", &stream), let s = stream {
            if let dict = CGPDFStreamGetDictionary(s) {
                var params: CGPDFDictionaryRef?
                if CGPDFDictionaryGetDictionary(dict, "Params", &params), let p = params {
                    var size: CGPDFInteger = 0
                    if CGPDFDictionaryGetInteger(p, "Size", &size) { a.size = Int(size) }
                    var ds: CGPDFStringRef?
                    if CGPDFDictionaryGetString(p, "ModDate", &ds), let d = ds { a.modified = CGPDFStringCopyDate(d) as Date? }
                }
            }
            if withData {
                var fmt = CGPDFDataFormat.raw
                if let d = CGPDFStreamCopyData(s, &fmt), fmt == .raw { a.data = d as Data; if a.size == nil { a.size = a.data?.count } }
            }
        }
        return a
    }

    /// Document-level embedded files and files attached to pages.
    public static func attachments(_ doc: CGPDFDocument, withData: Bool = false) -> [Attachment] {
        var out: [Attachment] = []
        if let cat = doc.catalog {
            var names: CGPDFDictionaryRef?, tree: CGPDFDictionaryRef?
            if CGPDFDictionaryGetDictionary(cat, "Names", &names), let n = names, CGPDFDictionaryGetDictionary(n, "EmbeddedFiles", &tree), let t = tree {
                walkNameTree(t) { name, obj in
                    var spec: CGPDFDictionaryRef?
                    if CGPDFObjectGetValue(obj, .dictionary, &spec), let s = spec { out.append(fileSpec(s, fallbackName: name, withData: withData)) }
                }
            }
        }
        for i in 0..<doc.numberOfPages {
            guard let pd = doc.page(at: i + 1)?.dictionary else { continue }
            var annots: CGPDFArrayRef?
            guard CGPDFDictionaryGetArray(pd, "Annots", &annots), let a = annots else { continue }
            for j in 0..<CGPDFArrayGetCount(a) {
                var an: CGPDFDictionaryRef?, sub: UnsafePointer<Int8>?, fs: CGPDFDictionaryRef?
                guard CGPDFArrayGetDictionary(a, j, &an), let ad = an, CGPDFDictionaryGetName(ad, "Subtype", &sub), let st = sub,
                      String(cString: st) == "FileAttachment", CGPDFDictionaryGetDictionary(ad, "FS", &fs), let f = fs else { continue }
                var att = fileSpec(f, fallbackName: "attachment", withData: withData)
                att.page = i
                out.append(att)
            }
        }
        return out
    }

    /// Article threads: each thread's title and the pages its beads sit on, in reading order.
    public static func threads(_ doc: CGPDFDocument) -> [Thread] {
        guard let cat = doc.catalog else { return [] }
        var arr: CGPDFArrayRef?
        guard CGPDFDictionaryGetArray(cat, "Threads", &arr), let a = arr else { return [] }
        let pages = pageIndex(doc)
        var out: [Thread] = []
        for i in 0..<CGPDFArrayGetCount(a) {
            var th: CGPDFDictionaryRef?
            guard CGPDFArrayGetDictionary(a, i, &th), let t = th else { continue }
            var info: CGPDFDictionaryRef?
            var title = String(format: "Article %d", i + 1)
            if CGPDFDictionaryGetDictionary(t, "I", &info), let inf = info, let s = string(inf, "Title"), !s.isEmpty { title = s }
            var beads: [Int] = []
            var first: CGPDFDictionaryRef?
            if CGPDFDictionaryGetDictionary(t, "F", &first), var bead = first {
                let start = key(bead)
                for _ in 0..<10_000 {
                    var pg: CGPDFDictionaryRef?
                    if CGPDFDictionaryGetDictionary(bead, "P", &pg), let p = pg, let n = pages[key(p)] { beads.append(n) }
                    var next: CGPDFDictionaryRef?
                    guard CGPDFDictionaryGetDictionary(bead, "N", &next), let nx = next, key(nx) != start else { break }
                    bead = nx
                }
            }
            out.append(Thread(title: title, beads: beads))
        }
        return out
    }
}
