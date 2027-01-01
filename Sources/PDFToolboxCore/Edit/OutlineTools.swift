import CoreGraphics
import Foundation

/// How text is matched by find-and-replace tools (page text, bookmark titles).
public struct TextMatchOptions: Codable, Equatable, Sendable {
    public var matchCase = false
    public var wholeWord = false
    public var ignoreAccents = false
    /// The search is a regular expression; the replacement may use $1–$9.
    public var regex = false
    public init(matchCase: Bool = false, wholeWord: Bool = false, ignoreAccents: Bool = false, regex: Bool = false) {
        self.matchCase = matchCase; self.wholeWord = wholeWord; self.ignoreAccents = ignoreAccents; self.regex = regex
    }

    public func expression(_ find: String) -> NSRegularExpression? {
        guard !find.isEmpty else { return nil }
        var pattern = regex ? find : NSRegularExpression.escapedPattern(for: find)
        if wholeWord { pattern = "(?<![\\p{L}\\p{N}_])(?:" + pattern + ")(?![\\p{L}\\p{N}_])" }
        var o: NSRegularExpression.Options = []
        if !matchCase { o.insert(.caseInsensitive) }
        return try? NSRegularExpression(pattern: pattern, options: o)
    }
    /// The text searched: accents folded when asked (same length in UTF-16 for precomposed letters).
    public func prepared(_ s: String) -> String {
        guard ignoreAccents else { return s }
        // Fold letter by letter so ranges stay the same.
        var out = ""
        for ch in s {
            let folded = String(ch).folding(options: .diacriticInsensitive, locale: nil)
            out += folded.utf16.count == String(ch).utf16.count ? folded : String(ch)
        }
        return out
    }
    /// Every match in a text, with its replacement (a template with $1–$9 when a regular expression).
    public func replacements(in text: String, find: String, with template: String) -> [(range: NSRange, replacement: String)] {
        guard let re = expression(prepared(find)) else { return [] }
        let hay = prepared(text)
        return re.matches(in: hay, range: NSRange(location: 0, length: (hay as NSString).length)).compactMap { m in
            guard m.range.length > 0 else { return nil }
            let r = regex ? re.replacementString(for: m, in: hay, offset: 0, template: template) : template
            return (m.range, r)
        }
    }
    public func replaceAll(in text: String, find: String, with template: String) -> (String, Int) {
        let reps = replacements(in: text, find: find, with: template)
        guard !reps.isEmpty else { return (text, 0) }
        let s = NSMutableString(string: text)
        for r in reps.reversed() { s.replaceCharacters(in: r.range, with: r.replacement) }
        return (s as String, reps.count)
    }
}

/// Bookmark (outline) editing and the bulk bookmark tools (T-A1.40, T-A1.42, T-A8.170–T-A8.193, T-A10.36).
public enum OutlineTools {
    public enum TitleCase: String, CaseIterable, Codable, Sendable {
        case upper, lower, title, sentence
        public var label: String {
            switch self {
            case .upper: return L("UPPER CASE"); case .lower: return L("lower case"); case .title: return L("Title Case"); case .sentence: return L("Sentence case")
            }
        }
    }
    public enum SortKey: String, CaseIterable, Codable, Sendable { case page, title }
    /// Where the destination's view comes from (T-A8.173, T-A8.181).
    public enum Zoom: String, CaseIterable, Codable, Sendable {
        case inherit, fitPage, fitWidth, fitVisible, actual
        public var label: String {
            switch self {
            case .inherit: return L("Inherit Zoom"); case .fitPage: return L("Fit Page"); case .fitWidth: return L("Fit Width")
            case .fitVisible: return L("Fit Visible"); case .actual: return L("Actual Size")
            }
        }
        /// The destination's view for a page whose top is at `top`.
        public func view(top: Double?) -> [PDFObject] {
            let t: PDFObject = top.map { PageEditor.num($0) } ?? .null
            switch self {
            case .inherit: return [.name("XYZ"), .null, t, .null]
            case .fitPage: return [.name("Fit")]
            case .fitWidth: return [.name("FitH"), t]
            case .fitVisible: return [.name("FitBH"), t]
            case .actual: return [.name("XYZ"), .null, t, .int(1)]
            }
        }
    }

    /// Position of an item: its path of indices from the top.
    public typealias Path = [Int]

    // MARK: tree editing

    public static func item(_ items: [PDFOutlineItem], at path: Path) -> PDFOutlineItem? {
        guard let first = path.first, first >= 0, first < items.count else { return nil }
        return path.count == 1 ? items[first] : item(items[first].children, at: Array(path.dropFirst()))
    }
    static func modify(_ items: inout [PDFOutlineItem], at path: Path, _ f: (inout [PDFOutlineItem], Int) -> Void) {
        guard let first = path.first else { return }
        if path.count == 1 { f(&items, first); return }
        guard first >= 0, first < items.count else { return }
        modify(&items[first].children, at: Array(path.dropFirst()), f)
    }
    /// Inserts an item at a path (the last index is the position among its siblings).
    public static func insert(_ new: PDFOutlineItem, at path: Path, into items: inout [PDFOutlineItem]) {
        modify(&items, at: path) { list, i in list.insert(new, at: max(0, min(i, list.count))) }
    }
    @discardableResult
    public static func remove(at path: Path, from items: inout [PDFOutlineItem], keepChildren: Bool = false) -> PDFOutlineItem? {
        var removed: PDFOutlineItem?
        modify(&items, at: path) { list, i in
            guard i >= 0, i < list.count else { return }
            let r = list.remove(at: i)
            removed = r
            if keepChildren { list.insert(contentsOf: r.children, at: i) }
        }
        return removed
    }
    public static func update(at path: Path, in items: inout [PDFOutlineItem], _ f: (inout PDFOutlineItem) -> Void) {
        modify(&items, at: path) { list, i in if i >= 0, i < list.count { f(&list[i]) } }
    }
    /// Moves an item to a new path (given as it is before the move).
    public static func move(from: Path, to: Path, in items: inout [PDFOutlineItem]) {
        guard from != to, !(to.starts(with: from) && to.count > from.count), let it = item(items, at: from) else { return }
        var dest = to
        // Removing the item first shifts later siblings on the same level of the destination path.
        if from.count <= dest.count, Array(dest.prefix(from.count - 1)) == Array(from.dropLast()), dest[from.count - 1] > from[from.count - 1] {
            dest[from.count - 1] -= 1
        }
        remove(at: from, from: &items)
        insert(it, at: dest, into: &items)
    }
    /// One level up (after its parent) or down (into the previous sibling, as its last child) (T-A8.171).
    public static func promote(_ path: Path, in items: inout [PDFOutlineItem]) -> Path? {
        guard path.count >= 2, let it = item(items, at: path) else { return nil }
        remove(at: path, from: &items)
        var dest = Array(path.dropLast()); dest[dest.count - 1] += 1
        insert(it, at: dest, into: &items)
        return dest
    }
    public static func demote(_ path: Path, in items: inout [PDFOutlineItem]) -> Path? {
        guard let last = path.last, last > 0, let it = item(items, at: path) else { return nil }
        var prev = path; prev[prev.count - 1] = last - 1
        let n = item(items, at: prev)?.children.count ?? 0
        remove(at: path, from: &items)
        insert(it, at: prev + [n], into: &items)
        return prev + [n]
    }
    public static func count(_ items: [PDFOutlineItem]) -> Int { items.reduce(0) { $0 + 1 + count($1.children) } }

    // MARK: macros (T-A10.36)

    struct Context { var level: Int; var index: [Int]; var sequence: Int }
    /// Calls `f` on every item in reading order with its level (0 = top), hierarchical index and running number.
    static func walk(_ items: inout [PDFOutlineItem], level: Int = 0, index: [Int] = [], seq: inout Int, _ f: (inout PDFOutlineItem, Context) -> Void) {
        for k in items.indices {
            seq += 1
            let ctx = Context(level: level, index: index + [k + 1], sequence: seq)
            f(&items[k], ctx)
            walk(&items[k].children, level: level + 1, index: index + [k + 1], seq: &seq, f)
        }
    }
    static func each(_ items: inout [PDFOutlineItem], _ f: (inout PDFOutlineItem, Context) -> Void) { var s = 0; walk(&items, seq: &s, f) }

    /// The macros a title template may use, for the help line beside the field.
    public static let macros = ["%[Title]", "%[Level]", "%[Index]", "%[Number]", "%[Seq]", "%[Page]"]
    static func expand(_ template: String, _ it: PDFOutlineItem, _ c: Context, labels: [String]? = nil) -> String {
        var page = ""
        if case .page(let p, _) = it.target { page = labels.map { p < $0.count ? $0[p] : String(p + 1) } ?? String(p + 1) }
        return template.replacingOccurrences(of: "%[Title]", with: it.title)
            .replacingOccurrences(of: "%[Level]", with: String(c.level + 1))
            .replacingOccurrences(of: "%[Index]", with: c.index.map(String.init).joined(separator: "."))
            .replacingOccurrences(of: "%[Number]", with: String(c.index.last ?? 1))
            .replacingOccurrences(of: "%[Seq]", with: String(c.sequence))
            .replacingOccurrences(of: "%[Page]", with: page)
    }

    // MARK: bulk tools

    /// Text before and after titles, excess spaces removed; all levels or one level (with its sub-levels) (T-A8.178).
    public static func addText(_ items: [PDFOutlineItem], prefix: String, suffix: String, trimSpaces: Bool, level: Int? = nil,
                               includeSublevels: Bool = true, labels: [String]? = nil) -> [PDFOutlineItem] {
        var out = items
        each(&out) { it, c in
            if let level { guard c.level == level || (includeSublevels && c.level > level) else { return } }
            var t = it.title
            if trimSpaces { t = t.split(whereSeparator: \.isWhitespace).joined(separator: " ") }
            it.title = expand(prefix, it, c, labels: labels) + t + expand(suffix, it, c, labels: labels)
        }
        return out
    }

    /// A bookmark every N pages from a template ("Page %[Page]") (T-A8.179).
    public static func everyNthPage(pageCount: Int, every n: Int, from: Int = 0, to: Int? = nil, template: String = "Page %[Page]",
                                    labels: [String]? = nil, zoom: Zoom = .inherit) -> [PDFOutlineItem] {
        guard n > 0, pageCount > 0 else { return [] }
        let last = min(to ?? pageCount - 1, pageCount - 1)
        var out: [PDFOutlineItem] = []
        var seq = 0
        for p in stride(from: max(0, from), through: last, by: n) {
            seq += 1
            let it = PDFOutlineItem(title: "", target: .page(p, view: zoom.view(top: nil)))
            out.append(PDFOutlineItem(title: expand(template, it, Context(level: 0, index: [seq], sequence: seq), labels: labels), target: it.target))
        }
        return out
    }

    /// Title case changes, leaving the listed words alone (T-A8.180).
    public static func changeCase(_ items: [PDFOutlineItem], to mode: TitleCase, keep: [String] = []) -> [PDFOutlineItem] {
        let kept = Dictionary(keep.map { ($0.lowercased(), $0) }, uniquingKeysWith: { a, _ in a })
        var out = items
        each(&out) { it, _ in it.title = recase(it.title, mode, kept) }
        return out
    }
    static func recase(_ s: String, _ mode: TitleCase, _ kept: [String: String]) -> String {
        var words: [String] = []
        var first = true
        for part in s.split(separator: " ", omittingEmptySubsequences: false) {
            let w = String(part)
            if let k = kept[w.lowercased()] { words.append(k); if !w.isEmpty { first = false }; continue }
            switch mode {
            case .upper: words.append(w.uppercased())
            case .lower: words.append(w.lowercased())
            case .title: words.append(w.prefix(1).uppercased() + w.dropFirst().lowercased())
            case .sentence: words.append(first ? w.prefix(1).uppercased() + w.dropFirst().lowercased() : w.lowercased())
            }
            if !w.isEmpty { first = false }
        }
        return words.joined(separator: " ")
    }

    public static func page(_ it: PDFOutlineItem) -> Int? { if case .page(let p, _) = it.target { return p }; return nil }
    static func top(_ it: PDFOutlineItem) -> Double? {
        if case .page(_, let v) = it.target, v.first?.nameValue == "XYZ", v.count >= 3 { return v[2].numberValue }
        return nil
    }

    /// Sorting by page (then from the top of the page down) or by title; children too when `deep` (T-A8.192).
    public static func sort(_ items: [PDFOutlineItem], by key: SortKey, ascending: Bool = true, ignoreCase: Bool = true, deep: Bool = true) -> [PDFOutlineItem] {
        func less(_ a: PDFOutlineItem, _ b: PDFOutlineItem) -> Bool {
            switch key {
            case .page:
                let pa = page(a) ?? Int.max, pb = page(b) ?? Int.max
                if pa != pb { return pa < pb }
                return (top(a) ?? .infinity) > (top(b) ?? .infinity)
            case .title:
                return ignoreCase ? a.title.localizedCaseInsensitiveCompare(b.title) == .orderedAscending : a.title.localizedCompare(b.title) == .orderedAscending
            }
        }
        var out = items.enumerated().sorted { x, y in
            if less(x.element, y.element) { return ascending }
            if less(y.element, x.element) { return !ascending }
            return x.offset < y.offset
        }.map(\.element)
        if deep { for k in out.indices { out[k].children = sort(out[k].children, by: key, ascending: ascending, ignoreCase: ignoreCase, deep: true) } }
        return out
    }

    /// Siblings with the same title (and target) become one; their children are joined (T-A8.190).
    public static func mergeDuplicates(_ items: [PDFOutlineItem], ignoreCase: Bool = true, ignoreSpaces: Bool = true, sameTarget: Bool = false) -> (items: [PDFOutlineItem], merged: Int) {
        func key(_ it: PDFOutlineItem) -> String {
            var t = it.title
            if ignoreSpaces { t = t.filter { !$0.isWhitespace } }
            if ignoreCase { t = t.lowercased() }
            if sameTarget { t += "\u{0}\(String(describing: it.target))" }
            return t
        }
        var merged = 0
        func run(_ list: [PDFOutlineItem]) -> [PDFOutlineItem] {
            var out: [PDFOutlineItem] = []
            var at: [String: Int] = [:]
            for it in list {
                let k = key(it)
                if let i = at[k] { out[i].children += it.children; merged += 1 } else { at[k] = out.count; out.append(it) }
            }
            for i in out.indices { out[i].children = run(out[i].children) }
            return out
        }
        let r = run(items)
        return (r, merged)
    }

    /// Find and replace in titles (T-A8.186).
    public static func replace(_ items: [PDFOutlineItem], find: String, with template: String, options: TextMatchOptions) -> (items: [PDFOutlineItem], count: Int) {
        var out = items, n = 0
        each(&out) { it, _ in let (t, c) = options.replaceAll(in: it.title, find: find, with: template); it.title = t; n += c }
        return (out, n)
    }

    public enum ActionKind: String, CaseIterable, Codable, Sendable {
        case page, web, file, script, other
        public var label: String {
            switch self {
            case .page: return L("Go to a page"); case .web: return L("Open a web link"); case .file: return L("Open a file")
            case .script: return L("Run a JavaScript"); case .other: return L("Other actions")
            }
        }
    }
    public static func kind(_ t: PDFTarget) -> ActionKind? {
        switch t {
        case .page: return .page
        case .none: return nil
        case .action(let a):
            switch a.dictValue?.name("S") {
            case "URI": return .web
            case "Launch", "GoToR", "GoToE": return .file
            case "JavaScript": return .script
            default: return .other
            }
        }
    }
    /// Takes away actions of some kinds (the bookmark stays without one), or deletes bookmarks that have them (T-A8.191).
    public static func removeActions(_ items: [PDFOutlineItem], kinds: Set<ActionKind>, deleteBookmarks: Bool = false, keepChildren: Bool = true) -> (items: [PDFOutlineItem], count: Int) {
        var n = 0
        func run(_ list: [PDFOutlineItem]) -> [PDFOutlineItem] {
            var out: [PDFOutlineItem] = []
            for var it in list {
                it.children = run(it.children)
                if let k = kind(it.target), kinds.contains(k) {
                    n += 1
                    if deleteBookmarks { if keepChildren { out += it.children }; continue }
                    it.target = .none
                }
                out.append(it)
            }
            return out
        }
        let r = run(items)
        return (r, n)
    }

    /// The same zoom for every bookmark that goes to a page (T-A8.181).
    public static func setZoom(_ items: [PDFOutlineItem], _ zoom: Zoom) -> [PDFOutlineItem] {
        var out = items
        each(&out) { it, _ in if case .page(let p, _) = it.target { it.target = .page(p, view: zoom.view(top: top(it))) } }
        return out
    }

    /// Colour and style for every bookmark (T-A8.172).
    public static func setStyle(_ items: [PDFOutlineItem], color: [Double]?, bold: Bool, italic: Bool) -> [PDFOutlineItem] {
        var out = items
        each(&out) { it, _ in it.color = color; it.flags = (italic ? 1 : 0) | (bold ? 2 : 0) }
        return out
    }

    // MARK: checking (T-A8.193)

    public struct Problem: Equatable, Sendable {
        public var path: Path
        public var title: String
        public var reason: String
    }
    public static func validate(_ items: [PDFOutlineItem], pageCount: Int) -> [Problem] {
        var out: [Problem] = []
        func run(_ list: [PDFOutlineItem], _ path: Path) {
            for (k, it) in list.enumerated() {
                let p = path + [k]
                if it.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { out.append(Problem(path: p, title: it.title, reason: L("The title is empty."))) }
                switch it.target {
                case .none: out.append(Problem(path: p, title: it.title, reason: L("It doesn’t go anywhere.")))
                case .page(let pg, _) where pg < 0 || pg >= pageCount: out.append(Problem(path: p, title: it.title, reason: L("Its page isn’t in the document.")))
                case .action(let a):
                    if a.dictValue?.name("S") == "URI", let u = a.dictValue?["URI"]?.textValue ?? a.dictValue?["URI"]?.stringData.map({ String(decoding: $0, as: UTF8.self) }),
                       URL(string: u)?.scheme == nil {
                        out.append(Problem(path: p, title: it.title, reason: L("The web address isn’t valid.")))
                    }
                default: break
                }
                run(it.children, p)
            }
        }
        run(items, [])
        return out
    }

    // MARK: text and HTML (T-A8.176, T-A8.184, T-A8.185, T-A8.189)

    /// One line per bookmark: tabs for the level, the title, a tab and the page number (1-based), then the web
    /// address for web links.
    public static func exportText(_ items: [PDFOutlineItem], delimiter: String = "\t") -> String {
        var lines: [String] = []
        func run(_ list: [PDFOutlineItem], _ level: Int) {
            for it in list {
                var line = String(repeating: "\t", count: level) + it.title.replacingOccurrences(of: "\n", with: " ")
                switch it.target {
                case .page(let p, _): line += delimiter + String(p + 1)
                case .action(let a): if let u = a.dictValue?["URI"]?.textValue { line += delimiter + u }
                case .none: break
                }
                lines.append(line)
                run(it.children, level + 1)
            }
        }
        run(items, 0)
        return lines.joined(separator: "\n") + (lines.isEmpty ? "" : "\n")
    }
    /// Reads the export format back (also plain titles, one per line, indented with tabs or groups of spaces).
    public static func importText(_ text: String, pageCount: Int, delimiter: String = "\t", zoom: Zoom = .inherit) -> [PDFOutlineItem] {
        var root: [PDFOutlineItem] = []
        var stack: [Path] = []
        for raw in text.components(separatedBy: .newlines) {
            guard !raw.trimmingCharacters(in: .whitespaces).isEmpty else { continue }
            var level = 0, rest = Substring(raw)
            while let c = rest.first, c == "\t" || rest.hasPrefix("    ") {
                if c == "\t" { rest = rest.dropFirst() } else { rest = rest.dropFirst(4) }
                level += 1
            }
            var title = String(rest), target = PDFTarget.none
            if let r = title.range(of: delimiter, options: .backwards), r.lowerBound > title.startIndex {
                let tail = title[r.upperBound...].trimmingCharacters(in: .whitespaces)
                if let n = Int(tail), n >= 1, n <= pageCount { target = .page(n - 1, view: zoom.view(top: nil)); title = String(title[..<r.lowerBound]) }
                else if tail.contains("://") {
                    target = .action(.dict(PDFDict([("S", .name("URI")), ("URI", .string(Data(tail.utf8), hex: false))])))
                    title = String(title[..<r.lowerBound])
                }
            }
            let it = PDFOutlineItem(title: title.trimmingCharacters(in: .whitespaces), target: target)
            level = min(level, stack.count)
            stack = Array(stack.prefix(level))
            if let parent = stack.last {
                let n = item(root, at: parent)?.children.count ?? 0
                insert(it, at: parent + [n], into: &root)
                stack.append(parent + [n])
            } else {
                root.append(it)
                stack.append([root.count - 1])
            }
        }
        return root
    }
    public static func exportHTML(_ items: [PDFOutlineItem], title: String, fileName: String? = nil) -> String {
        func esc(_ s: String) -> String {
            s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
        }
        func list(_ l: [PDFOutlineItem]) -> String {
            guard !l.isEmpty else { return "" }
            var s = "<ul>\n"
            for it in l {
                var label = esc(it.title)
                switch it.target {
                case .page(let p, _):
                    if let fileName { label = "<a href=\"\(esc(fileName))#page=\(p + 1)\">\(label)</a>" }
                    label += " <span class=\"page\">\(p + 1)</span>"
                case .action(let a): if let u = a.dictValue?["URI"]?.textValue { label = "<a href=\"\(esc(u))\">\(label)</a>" }
                case .none: break
                }
                s += "<li>\(label)\(list(it.children))</li>\n"
            }
            return s + "</ul>"
        }
        return """
        <!doctype html>
        <html><head><meta charset="utf-8"><title>\(esc(title))</title>
        <style>body{font:15px -apple-system,Helvetica,sans-serif;margin:2em}ul{list-style:none;padding-left:1.4em}.page{color:#888;margin-left:.5em}</style>
        </head><body><h1>\(esc(title))</h1>
        \(list(items))
        </body></html>

        """
    }

    // MARK: generating

    /// Bookmarks from a table of contents' lines ("Title ..... 12"), with the difference between printed and real
    /// page numbers (T-A8.188).
    public static func fromContents(_ lines: [String], pageOffset: Int, pageCount: Int, zoom: Zoom = .inherit) -> [PDFOutlineItem] {
        guard let re = try? NSRegularExpression(pattern: "^\\s*(.+?)[\\s.·…_-]{2,}(\\d{1,5})\\s*$|^\\s*(.+?)\\s+(\\d{1,5})\\s*$") else { return [] }
        var out: [PDFOutlineItem] = []
        for l in lines {
            let ns = l as NSString
            guard let m = re.firstMatch(in: l, range: NSRange(location: 0, length: ns.length)) else { continue }
            let t = m.range(at: 1).location != NSNotFound ? ns.substring(with: m.range(at: 1)) : ns.substring(with: m.range(at: 3))
            let n = Int(m.range(at: 2).location != NSNotFound ? ns.substring(with: m.range(at: 2)) : ns.substring(with: m.range(at: 4))) ?? 0
            let p = n - 1 + pageOffset
            guard p >= 0, p < pageCount else { continue }
            out.append(PDFOutlineItem(title: t.trimmingCharacters(in: .whitespaces), target: .page(p, view: zoom.view(top: nil))))
        }
        return out
    }

    /// A rule for making bookmarks from page text by its look (T-A8.187): text in a size range (and optionally a
    /// font and colour) becomes a bookmark at this rule's level.
    public struct StyleRule: Codable, Equatable, Sendable {
        public var minSize: Double
        public var maxSize: Double
        /// Part of the font name ("Bold"); empty = any font.
        public var font = ""
        public var colour: String?
        public var level = 0
        public init(minSize: Double, maxSize: Double = 1000, font: String = "", colour: String? = nil, level: Int = 0) {
            self.minSize = minSize; self.maxSize = maxSize; self.font = font; self.colour = colour; self.level = level
        }
    }
    /// Text sizes used on the pages, largest first, with how many characters use each (for suggesting rules).
    public static func textSizes(_ f: PDFFile, pages: [Int]? = nil) -> [(size: Double, font: String, characters: Int)] {
        var count: [String: (Double, String, Int)] = [:]
        for p in pages ?? Array(0..<f.pageCount) {
            guard let m = try? PageObjects.read(f, page: p) else { continue }
            for o in m.objects where o.kind == .text {
                for r in o.runs {
                    let s = (r.fontSize * 2).rounded() / 2
                    let k = "\(s)|\(PageObjects.plainFontName(r.baseFont))"
                    count[k, default: (s, PageObjects.plainFontName(r.baseFont), 0)].2 += r.text.count
                }
            }
        }
        return count.values.map { (size: $0.0, font: $0.1, characters: $0.2) }.sorted { $0.size != $1.size ? $0.size > $1.size : $0.characters > $1.characters }
    }
    public static func generate(_ f: PDFFile, rules: [StyleRule], pages: [Int]? = nil, zoom: Zoom = .inherit, maxTitle: Int = 120) -> [PDFOutlineItem] {
        guard !rules.isEmpty else { return [] }
        var root: [PDFOutlineItem] = []
        var lastAt: [Int: Path] = [:]
        for p in pages ?? Array(0..<f.pageCount) {
            guard let m = try? PageObjects.read(f, page: p) else { continue }
            let box = m.box
            for o in m.objects where o.kind == .text {
                for line in o.lines {
                    let r = o.runs[line[0]]
                    let size = r.fontSize, name = PageObjects.plainFontName(r.baseFont)
                    guard let rule = rules.first(where: { size >= $0.minSize - 0.25 && size <= $0.maxSize + 0.25 && ($0.font.isEmpty || name.localizedCaseInsensitiveContains($0.font)) && ($0.colour == nil || $0.colour == r.fill) }) else { continue }
                    let text = o.lineText(line).trimmingCharacters(in: .whitespaces)
                    guard !text.isEmpty else { continue }
                    let lineTop = Double(min(box.maxY, o.runs[line[0]].bounds.maxY + 4))
                    // A heading split over lines of the same look joins the previous bookmark.
                    if let prev = lastAt[rule.level], let pi = item(root, at: prev), case .page(let pp, _) = pi.target, pp == p,
                       let pt = OutlineTools.top(pi), pt - lineTop < size * 1.9, pt > lineTop, pi.title.count + text.count < maxTitle {
                        update(at: prev, in: &root) { $0.title += " " + text }
                        continue
                    }
                    let it = PDFOutlineItem(title: String(text.prefix(maxTitle)), target: .page(p, view: zoom.view(top: lineTop)))
                    // Under the latest bookmark of a lower level.
                    var parent: Path?
                    for l in stride(from: rule.level - 1, through: 0, by: -1) { if let pa = lastAt[l] { parent = pa; break } }
                    let path: Path
                    if let parent { path = parent + [item(root, at: parent)?.children.count ?? 0] } else { path = [root.count] }
                    insert(it, at: path, into: &root)
                    lastAt[rule.level] = path
                    for l in lastAt.keys where l > rule.level { lastAt[l] = nil }
                }
            }
        }
        return root
    }

    // MARK: writing

    /// The file with a new outline (and, when given, exactly these named destinations); everything else is kept.
    public static func write(_ f: PDFFile, outline: [PDFOutlineItem], destinations: [LinkTools.Destination]? = nil, producer: String) throws -> Data {
        try PageJob.check(f, name: "", modify: true)
        let c = PDFComposer.wholeDocument(f, producer: producer)
        c.outline = outline
        if let destinations {
            c.namedDestinations = destinations.map { (name: $0.name, page: $0.page, view: $0.view) }
            if destinations.isEmpty { c.dropNameTrees.insert("Dests") }
        }
        if outline.isEmpty { c.dropCatalogKeys.insert("Outlines") }
        return try c.write()
    }
}
