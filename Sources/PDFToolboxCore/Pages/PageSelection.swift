import Foundation

/// Page selections beyond plain ranges (T-A2.4, T-A2.5): keywords (all, odd, even, last, current, selected),
/// progressions ("2n", "2n-1", "3n+1"), and AND / OR / NOT with parentheses ("1-20 and odd", "not 5-7").
/// Without operators the pages come back in the order typed (repeats kept), like `PageRange`; with operators they
/// come back sorted.
public enum PageSelection {
    public enum Subset: String, CaseIterable, Codable, Sendable { case all, odd, even }

    /// Keeps the odd or even pages (by page number, 1-based) of `pages`.
    public static func apply(_ subset: Subset, to pages: [Int]) -> [Int] {
        switch subset {
        case .all: return pages
        case .odd: return pages.filter { $0 % 2 == 0 }
        case .even: return pages.filter { $0 % 2 == 1 }
        }
    }

    public static func evaluate(_ text: String, pageCount: Int, current: Int = 0, selected: [Int] = []) throws -> [Int] {
        let lower = text.lowercased()
        let hasOps = lower.range(of: #"(\band\b|\bor\b|\bnot\b|[&|!()])"#, options: .regularExpression) != nil
        if !hasOps { return try orderedTerms(text, pageCount: pageCount, current: current, selected: selected) }
        var p = Parser(tokens: tokenize(lower), pageCount: pageCount, current: current, selected: selected)
        let set = try p.parseOr()
        guard p.pos == p.tokens.count else { throw PageRange.Problem.notUnderstood(p.tokens[p.pos]) }
        if set.isEmpty { throw PageRange.Problem.empty }
        return set.sorted()
    }

    /// Comma-separated terms, each a range or a keyword, in order.
    static func orderedTerms(_ text: String, pageCount: Int, current: Int, selected: [Int]) throws -> [Int] {
        var out: [Int] = []
        for raw in text.split(whereSeparator: { $0 == "," || $0 == ";" }) {
            let t = raw.trimmingCharacters(in: .whitespaces)
            if t.isEmpty { continue }
            if let k = try keyword(t.lowercased(), pageCount: pageCount, current: current, selected: selected) { out += k; continue }
            out += try PageRange.parse(t.replacingOccurrences(of: "last", with: "^1"), pageCount: pageCount, allowReversed: true).pages
        }
        if out.isEmpty { throw PageRange.Problem.empty }
        return out
    }

    static func keyword(_ t: String, pageCount: Int, current: Int, selected: [Int]) throws -> [Int]? {
        switch t {
        case "all", "*": return Array(0..<pageCount)
        case "odd": return stride(from: 0, to: pageCount, by: 2).map { $0 }
        case "even": return stride(from: 1, to: pageCount, by: 2).map { $0 }
        case "last": return pageCount > 0 ? [pageCount - 1] : []
        case "first": return pageCount > 0 ? [0] : []
        case "current": return [current]
        case "selected": return selected
        default: break
        }
        // Progression: a·n + b for n = 0, 1, 2… ("2n", "2n-1", "3n+1", "n+4").
        if let m = t.range(of: #"^(\d*)n\s*([+-]\s*\d+)?$"#, options: .regularExpression), m.lowerBound == t.startIndex {
            let parts = t.replacingOccurrences(of: " ", with: "").split(separator: "n", maxSplits: 1, omittingEmptySubsequences: false)
            let a = Int(parts[0]) ?? 1
            let b = parts.count > 1 && !parts[1].isEmpty ? Int(parts[1]) ?? 0 : 0
            guard a > 0 else { throw PageRange.Problem.notUnderstood(t) }
            var out: [Int] = []
            var n = 0
            while true {
                let page = a * n + b
                if page > pageCount { break }
                if page >= 1 { out.append(page - 1) }
                n += 1
                if n > pageCount + abs(b) + 1 { break }
            }
            return out
        }
        return nil
    }

    /// Operators and parentheses become their own tokens; the words between them form one term each.
    static func tokenize(_ s: String) -> [String] {
        var padded = ""
        for c in s { padded += "()&|!,".contains(c) ? " \(c) " : String(c) }
        let ops: [String: String] = ["and": "and", "&": "and", "or": "or", "|": "or", ",": "or", "not": "not", "!": "not", "(": "(", ")": ")"]
        var out: [String] = [], term: [String] = []
        for w in padded.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init) {
            if let op = ops[w] {
                if !term.isEmpty { out.append(term.joined(separator: " ")); term = [] }
                out.append(op)
            } else { term.append(w) }
        }
        if !term.isEmpty { out.append(term.joined(separator: " ")) }
        return out
    }

    struct Parser {
        let tokens: [String]
        var pos = 0
        let pageCount: Int, current: Int, selected: [Int]
        init(tokens: [String], pageCount: Int, current: Int, selected: [Int]) {
            self.tokens = tokens; self.pageCount = pageCount; self.current = current; self.selected = selected
        }
        mutating func parseOr() throws -> Set<Int> {
            var s = try parseAnd()
            while pos < tokens.count, tokens[pos] == "or" { pos += 1; s.formUnion(try parseAnd()) }
            return s
        }
        mutating func parseAnd() throws -> Set<Int> {
            var s = try parseNot()
            while pos < tokens.count, tokens[pos] == "and" { pos += 1; s.formIntersection(try parseNot()) }
            return s
        }
        mutating func parseNot() throws -> Set<Int> {
            if pos < tokens.count, tokens[pos] == "not" { pos += 1; return Set(0..<pageCount).subtracting(try parseNot()) }
            return try parseAtom()
        }
        mutating func parseAtom() throws -> Set<Int> {
            guard pos < tokens.count else { throw PageRange.Problem.empty }
            let t = tokens[pos]; pos += 1
            if t == "(" {
                let s = try parseOr()
                guard pos < tokens.count, tokens[pos] == ")" else { throw PageRange.Problem.notUnderstood("(") }
                pos += 1
                return s
            }
            return Set(try PageSelection.orderedTerms(t, pageCount: pageCount, current: current, selected: selected))
        }
    }
}

/// How pages are put in a new order (T-A2.53, T-A2.54, T-A2.22, T-A2.23).
public enum PageOrder {
    public static func reversed(_ n: Int) -> [Int] { Array((0..<n).reversed()) }

    /// Scans of a two-sided stack done one side at a time: fronts 1…k, then backs in reverse (k+1 is the last back).
    /// Result: front 1, back 1, front 2, back 2…
    public static func duplexCollate(_ n: Int) -> [Int] {
        let k = (n + 1) / 2
        var out: [Int] = []
        for i in 0..<k {
            out.append(i)
            let back = n - 1 - i
            if back >= k { out.append(back) }
        }
        return out
    }

    /// The order to print single pages so that folded sheets read in order (booklet order, padded to a multiple of 4
    /// with -1 for blank pages): n, 1, 2, n-1, n-2, 3…
    public static func booklet(_ n: Int, rightToLeft: Bool = false) -> [Int] {
        let total = max(4, (n + 3) / 4 * 4)
        var out: [Int] = []
        var lo = 0, hi = total - 1
        while lo < hi {
            out += [hi, lo, lo + 1, hi - 1]
            lo += 2; hi -= 2
        }
        let mapped = out.map { $0 < n ? $0 : -1 }
        if !rightToLeft { return mapped }
        // Right-to-left booklets swap the two pages of each side.
        var r: [Int] = []
        var i = 0
        while i + 1 < mapped.count { r += [mapped[i + 1], mapped[i]]; i += 2 }
        return r
    }

    /// All odd pages, then all even pages.
    public static func oddThenEven(_ n: Int) -> [Int] { stride(from: 0, to: n, by: 2).map { $0 } + stride(from: 1, to: n, by: 2).map { $0 } }

    /// Pages from several files taken in turn (zipper): each file with its own pace (pages per turn) and order.
    /// Returns (file, page) pairs.
    public static func interleave(counts: [Int], paces: [Int], reverse: [Bool]) -> [(file: Int, page: Int)] {
        var queues: [[Int]] = counts.enumerated().map { i, c in
            let pages = Array(0..<c)
            return i < reverse.count && reverse[i] ? pages.reversed() : pages
        }
        var out: [(Int, Int)] = []
        while queues.contains(where: { !$0.isEmpty }) {
            for i in queues.indices {
                let pace = max(1, i < paces.count ? paces[i] : 1)
                let take = Array(queues[i].prefix(pace))
                queues[i].removeFirst(take.count)
                out += take.map { (i, $0) }
            }
        }
        return out.map { (file: $0.0, page: $0.1) }
    }

    /// Insert `insertCount` pages of a second file after every `every` pages of the first: A1 A2 B A3 A4 B …
    /// `atEnd` also adds them after the last group when it is shorter.
    public static func insertRepeatedly(baseCount: Int, every: Int, insertPages: [Int], atEnd: Bool = true) -> [(file: Int, page: Int)] {
        let e = max(1, every)
        var out: [(Int, Int)] = []
        var i = 0
        while i < baseCount {
            let end = min(baseCount, i + e)
            out += (i..<end).map { (0, $0) }
            if end - i == e || atEnd { out += insertPages.map { (1, $0) } }
            i = end
        }
        return out.map { (file: $0.0, page: $0.1) }
    }
}

/// How a document is cut into parts (T-A2.26–T-A2.33). Each plan is a list of parts, each a list of pages.
public enum SplitPlan {
    public static func everyN(_ n: Int, pageCount: Int) -> [[Int]] {
        let k = max(1, n)
        return stride(from: 0, to: pageCount, by: k).map { Array($0..<min(pageCount, $0 + k)) }
    }

    /// Cut after each listed page (0-based). Pages past the end are ignored.
    public static func after(_ cuts: [Int], pageCount: Int) -> [[Int]] {
        let points = Set(cuts.filter { $0 >= 0 && $0 < pageCount - 1 }).sorted()
        var out: [[Int]] = [], start = 0
        for c in points { out.append(Array(start...c)); start = c + 1 }
        if start < pageCount { out.append(Array(start..<pageCount)) }
        return out
    }

    /// Cut after every odd (or even) page number.
    public static func afterEveryOdd(_ odd: Bool, pageCount: Int) -> [[Int]] {
        after((0..<pageCount).filter { odd ? $0 % 2 == 0 : $0 % 2 == 1 }, pageCount: pageCount)
    }

    /// N parts with pages spread as evenly as possible (the first parts get one more page when it doesn't divide).
    public static func parts(_ n: Int, pageCount: Int) -> [[Int]] {
        let k = max(1, min(n, pageCount))
        let base = pageCount / k, extra = pageCount % k
        var out: [[Int]] = [], start = 0
        for i in 0..<k {
            let len = base + (i < extra ? 1 : 0)
            out.append(Array(start..<(start + len)))
            start += len
        }
        return out.filter { !$0.isEmpty }
    }

    /// Parts that start where outline entries of `level` (1 = top) start; entries whose title doesn't match `pattern`
    /// (a regular expression, empty = all) are ignored. Pages before the first entry form a part of their own.
    /// Returns (title, pages).
    public static func byBookmarks(_ outline: [PDFOutlineItem], level: Int, pattern: String = "", pageCount: Int) -> [(title: String, pages: [Int])] {
        var starts: [(Int, String)] = []
        let regex = pattern.isEmpty ? nil : try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive])
        func walk(_ items: [PDFOutlineItem], depth: Int) {
            for it in items {
                if depth == level, case .page(let p, _) = it.target {
                    if let r = regex, r.firstMatch(in: it.title, range: NSRange(it.title.startIndex..., in: it.title)) == nil { continue }
                    starts.append((p, it.title))
                }
                if depth < level { walk(it.children, depth: depth + 1) }
            }
        }
        walk(outline, depth: 1)
        var uniq: [(Int, String)] = []
        for s in starts.sorted(by: { $0.0 < $1.0 }) where !uniq.contains(where: { $0.0 == s.0 }) { uniq.append(s) }
        guard !uniq.isEmpty else { return [("", Array(0..<pageCount))] }
        var out: [(String, [Int])] = []
        if uniq[0].0 > 0 { out.append(("", Array(0..<uniq[0].0))) }
        for (k, s) in uniq.enumerated() {
            let end = k + 1 < uniq.count ? uniq[k + 1].0 : pageCount
            if s.0 < end { out.append((s.1, Array(s.0..<end))) }
        }
        return out.map { (title: $0.0, pages: $0.1) }
    }

    /// Parts no bigger than `maxBytes`, cutting only between pages; `size(of:)` gives the bytes a set of pages takes
    /// (shared fonts and pictures counted once). A single page that is already too big becomes a part on its own.
    public static func bySize(maxBytes: Int, pageCount: Int, size: ([Int]) -> Int) -> [[Int]] {
        var out: [[Int]] = [], cur: [Int] = []
        for p in 0..<pageCount {
            if cur.isEmpty { cur = [p]; continue }
            if size(cur + [p]) > maxBytes { out.append(cur); cur = [p] } else { cur.append(p) }
        }
        if !cur.isEmpty { out.append(cur) }
        return out
    }

    /// Parts between separator pages (blank pages or divider sheets); separators are dropped when `removeSeparators`.
    public static func atSeparators(_ separators: Set<Int>, pageCount: Int, removeSeparators: Bool) -> [[Int]] {
        var out: [[Int]] = [], cur: [Int] = []
        for p in 0..<pageCount {
            if separators.contains(p) {
                if !removeSeparators { cur.append(p) }
                if !cur.isEmpty { out.append(cur) }
                cur = []
            } else { cur.append(p) }
        }
        if !cur.isEmpty { out.append(cur) }
        return out
    }

    /// A new part starts whenever the value found on a page changes (an invoice number, a name…). Pages with no
    /// value stay with the part before. `values[p]` is what the pattern captured on page p.
    public static func byValue(_ values: [String?]) -> [(value: String, pages: [Int])] {
        var out: [(String, [Int])] = []
        for (p, v) in values.enumerated() {
            if let v, out.last?.0 != v { out.append((v, [p])) }
            else if out.isEmpty { out.append(("", [p])) }
            else { out[out.count - 1].1.append(p) }
        }
        return out.map { (value: $0.0, pages: $0.1) }
    }
}

/// File names for generated parts (T-A2.79): a pattern with [BASENAME], [FILENUMBER], [TOTAL_FILESNUMBER],
/// [CURRENTPAGE], [PAGES], [BOOKMARK_NAME], [TIMESTAMP]. Characters macOS can't use in names are replaced.
public enum PartNaming {
    public static let defaultPattern = "[BASENAME]-[FILENUMBER]"

    public static func name(_ pattern: String, base: String, number: Int, total: Int, firstPage: Int, lastPage: Int,
                            bookmark: String = "", date: Date = Date()) -> String {
        let width = String(total).count
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyyMMdd_HHmmss"
        var s = pattern
        let pages = firstPage == lastPage ? "\(firstPage + 1)" : "\(firstPage + 1)-\(lastPage + 1)"
        let swaps: [(String, String)] = [
            ("[BASENAME]", base), ("[FILENUMBER]", String(format: "%0\(width)d", number)), ("[TOTAL_FILESNUMBER]", String(total)),
            ("[CURRENTPAGE]", String(firstPage + 1)), ("[PAGES]", pages), ("[BOOKMARK_NAME]", bookmark), ("[TIMESTAMP]", f.string(from: date)),
        ]
        for (k, v) in swaps { s = s.replacingOccurrences(of: k, with: v) }
        s = s.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-").trimmingCharacters(in: .whitespaces)
        if s.hasPrefix(".") { s = "_" + s.dropFirst() }
        return s.isEmpty ? "\(base)-\(number)" : String(s.prefix(200))
    }
}

/// Which pages a page command works on (T-A2.3, T-A2.4): the selected pages, the current page, all pages or what
/// was typed, then optionally only the odd or even ones of those.
public struct PageTarget: Codable, Equatable, Sendable {
    public enum Choice: String, CaseIterable, Codable, Sendable { case selected, current, all, typed }
    public var choice: Choice
    public var text: String
    public var subset: PageSelection.Subset
    public init(choice: Choice = .selected, text: String = "", subset: PageSelection.Subset = .all) {
        self.choice = choice; self.text = text; self.subset = subset
    }

    /// The pages (0-based, in document order, no repeats). Throws for typing that can't be understood.
    public func resolve(pageCount: Int, current: Int, selected: [Int]) throws -> [Int] {
        var pages: [Int]
        switch choice {
        case .selected: pages = selected.isEmpty ? [current] : selected
        case .current: pages = [current]
        case .all: pages = Array(0..<pageCount)
        case .typed: pages = try PageSelection.evaluate(text, pageCount: pageCount, current: current, selected: selected)
        }
        pages = Array(Set(pages.filter { $0 >= 0 && $0 < pageCount })).sorted()
        // Odd and even mean page numbers, not positions in the list.
        switch subset {
        case .all: return pages
        case .odd: return pages.filter { $0 % 2 == 0 }
        case .even: return pages.filter { $0 % 2 == 1 }
        }
    }
}

/// Pages chosen by what they hold (T-A2.6, T-A2.7).
public enum PageContentQuery {
    public enum Kind: String, CaseIterable, Codable, Sendable { case comments, links, formFields, bookmarks, images, noText }

    public static func pages(_ f: PDFFile, kind: Kind, texts: [String] = []) -> [Int] {
        switch kind {
        case .bookmarks:
            return Array(Set(f.outline.flatMap(\.allPages))).filter { $0 < f.pageCount }.sorted()
        case .noText:
            return texts.enumerated().filter { $0.element.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }.map(\.offset)
        case .images:
            return (0..<f.pageCount).filter { i in
                let xo = f.dict(f.dict(f.pages[i].dict["Resources"])?["XObject"])
                return xo?.pairs.contains { f.resolve($0.1).dictValue?.name("Subtype") == "Image" } ?? false
            }
        case .comments, .links, .formFields:
            return (0..<f.pageCount).filter { i in
                (f.array(f.pages[i].dict["Annots"]) ?? []).contains { a in
                    let t = f.dict(a)?.name("Subtype") ?? ""
                    switch kind {
                    case .links: return t == "Link"
                    case .formFields: return t == "Widget"
                    default: return !["Link", "Widget", "Popup", ""].contains(t)
                    }
                }
            }
        }
    }

    /// Pages of outline entries (with their children's pages, or the whole section up to the next entry).
    public static func pages(of items: [PDFOutlineItem], wholeSections: Bool, outline: [PDFOutlineItem], pageCount: Int) -> [Int] {
        var out = Set<Int>()
        // Start pages of every entry in reading order, to find where a section ends.
        var starts: [Int] = []
        func collect(_ list: [PDFOutlineItem]) { for it in list { if case .page(let p, _) = it.target { starts.append(p) }; collect(it.children) } }
        collect(outline)
        let sortedStarts = Array(Set(starts)).sorted()
        for it in items {
            for p in it.allPages { out.insert(p) }
            if wholeSections, case .page(let p, _) = it.target {
                let next = sortedStarts.first { $0 > p } ?? pageCount
                for q in p..<max(p + 1, next) { out.insert(q) }
            }
        }
        return out.filter { $0 < pageCount }.sorted()
    }
}
