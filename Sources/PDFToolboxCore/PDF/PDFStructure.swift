import Foundation

/// Where an outline entry or link goes: a page (with the rest of the destination array, e.g. /XYZ 0 800 0), an
/// action kept as it is (web address, launch, script), or nowhere.
public enum PDFTarget: Equatable {
    case page(Int, view: [PDFObject])
    case action(PDFObject)
    case none
}

/// An outline (bookmark) entry (ISO 32000-2 §12.3.3).
public struct PDFOutlineItem: Equatable {
    public var title: String
    public var target: PDFTarget
    public var children: [PDFOutlineItem]
    public var open: Bool
    /// RGB 0–1, nil for the reader's default colour.
    public var color: [Double]?
    /// 1 = italic, 2 = bold.
    public var flags: Int
    public init(title: String, target: PDFTarget, children: [PDFOutlineItem] = [], open: Bool = false, color: [Double]? = nil, flags: Int = 0) {
        self.title = title; self.target = target; self.children = children; self.open = open; self.color = color; self.flags = flags
    }
    /// Pages this entry and its children point at.
    public var allPages: [Int] {
        var out: [Int] = []
        if case .page(let p, _) = target { out.append(p) }
        for c in children { out += c.allPages }
        return out
    }
}

/// A page-label range (ISO 32000-2 §12.4.2): from page `start` on, labels are prefix + number in a style.
public struct PDFPageLabelRange: Equatable {
    public enum Style: String, CaseIterable { case decimal = "D", upperRoman = "R", lowerRoman = "r", upperLetters = "A", lowerLetters = "a" }
    public var start: Int
    public var style: Style?
    public var prefix: String
    public var firstNumber: Int
    public init(start: Int, style: Style?, prefix: String = "", firstNumber: Int = 1) {
        self.start = start; self.style = style; self.prefix = prefix; self.firstNumber = max(1, firstNumber)
    }

    public func label(forPage page: Int) -> String {
        prefix + (style.map { Self.format(firstNumber + page - start, $0) } ?? "")
    }

    public static func format(_ n: Int, _ s: Style) -> String {
        switch s {
        case .decimal: return String(n)
        case .upperRoman: return roman(n)
        case .lowerRoman: return roman(n).lowercased()
        case .upperLetters, .lowerLetters:
            // A…Z, then AA…ZZ, AAA… (the letter repeats).
            let letter = Character(UnicodeScalar(UInt8(65 + (n - 1) % 26)))
            let t = String(repeating: letter, count: (n - 1) / 26 + 1)
            return s == .upperLetters ? t : t.lowercased()
        }
    }
    static func roman(_ n: Int) -> String {
        guard n > 0 else { return String(n) }
        let table: [(Int, String)] = [(1000, "M"), (900, "CM"), (500, "D"), (400, "CD"), (100, "C"), (90, "XC"), (50, "L"), (40, "XL"),
                                       (10, "X"), (9, "IX"), (5, "V"), (4, "IV"), (1, "I")]
        var v = n, out = ""
        for (k, s) in table { while v >= k { out += s; v -= k } }
        return out
    }

    /// The label of every page, or nil when the document has no labels.
    public static func labels(_ ranges: [PDFPageLabelRange], pageCount: Int) -> [String]? {
        guard !ranges.isEmpty else { return nil }
        let sorted = ranges.sorted { $0.start < $1.start }
        return (0..<pageCount).map { p in
            guard let r = sorted.last(where: { $0.start <= p }) else { return String(p + 1) }
            return r.label(forPage: p)
        }
    }
}

extension PDFFile {
    /// The page a destination points at, and the rest of its array.
    public func resolveDestination(_ o: PDFObject?) -> PDFTarget {
        var d = resolve(o)
        // A named destination: look it up.
        if case .string(let n, _) = d { d = namedDestination(PDFText.decode(n)) ?? .null }
        if case .name(let n) = d { d = namedDestination(n) ?? .null }
        if let dict = d.dictValue, let inner = dict["D"] { d = resolve(inner) }
        guard let a = d.arrayValue, let first = a.first else { return .none }
        let tail = Array(a.dropFirst()).map { resolve($0) }
        if let r = first.refValue, let p = pageIndexByRef[r] { return .page(p, view: tail) }
        if let n = first.intValue, n >= 0, n < pageCount { return .page(n, view: tail) }   // remote-style page number
        return .none
    }

    private var namesRoot: PDFDict? { dict(catalog["Names"]) }

    /// Looks a name up in /Names /Dests, then in the old /Dests dictionary.
    public func namedDestination(_ name: String) -> PDFObject? {
        if let tree = dict(namesRoot?["Dests"]), let v = nameTreeLookup(tree, name) { return resolve(v) }
        if let old = dict(catalog["Dests"]), let v = old[name] { return resolve(v) }
        return nil
    }

    public func nameTreeLookup(_ node: PDFDict, _ key: String, depth: Int = 0) -> PDFObject? {
        guard depth < 32 else { return nil }
        if let names = array(node["Names"]) {
            var i = 0
            while i + 1 < names.count {
                if let k = resolve(names[i]).stringData, PDFText.decode(k) == key || String(decoding: k, as: UTF8.self) == key { return names[i + 1] }
                i += 2
            }
        }
        for kid in array(node["Kids"]) ?? [] {
            guard let kd = dict(kid) else { continue }
            if let lim = array(kd["Limits"]), lim.count == 2, let lo = resolve(lim[0]).stringData, let hi = resolve(lim[1]).stringData {
                let l = PDFText.decode(lo), h = PDFText.decode(hi)
                if key < l || key > h { continue }
            }
            if let v = nameTreeLookup(kd, key, depth: depth + 1) { return v }
        }
        return nil
    }

    /// Every entry of a name tree, in order.
    public func nameTreeEntries(_ node: PDFDict?, depth: Int = 0) -> [(String, PDFObject)] {
        guard let node, depth < 32 else { return [] }
        var out: [(String, PDFObject)] = []
        if let names = array(node["Names"]) {
            var i = 0
            while i + 1 < names.count {
                if let k = resolve(names[i]).stringData { out.append((PDFText.decode(k), names[i + 1])) }
                i += 2
            }
        }
        for kid in array(node["Kids"]) ?? [] { out += nameTreeEntries(dict(kid), depth: depth + 1) }
        return out
    }

    /// All named destinations with the pages they point at.
    public var namedDestinations: [(name: String, target: PDFTarget)] {
        var out: [(String, PDFTarget)] = []
        for (n, v) in nameTreeEntries(dict(namesRoot?["Dests"])) { out.append((n, resolveDestination(v))) }
        if let old = dict(catalog["Dests"]) { for (k, v) in old.pairs { out.append((k, resolveDestination(v))) } }
        return out.map { (name: $0.0, target: $0.1) }
    }

    /// The outline as a tree.
    public var outline: [PDFOutlineItem] {
        guard let root = dict(catalog["Outlines"]) else { return [] }
        var visited = Set<Int>()
        func items(_ first: PDFObject?, depth: Int) -> [PDFOutlineItem] {
            guard depth < 64 else { return [] }
            var out: [PDFOutlineItem] = []
            var cur = first
            var count = 0
            while let c = cur, let r = c.refValue, !visited.contains(r.num), count < 100_000 {
                visited.insert(r.num); count += 1
                guard let d = dict(c) else { break }
                var target = PDFTarget.none
                if let dest = d["Dest"] { target = resolveDestination(dest) }
                else if let a = dict(d["A"]) {
                    if a.name("S") == "GoTo" { target = resolveDestination(a["D"]) }
                    else { target = .action(resolveDeep(d["A"], depth: 6) ?? .null) }
                }
                let title = resolve(d["Title"]).textValue ?? ""
                let color = array(d["C"])?.compactMap { resolve($0).numberValue }
                let item = PDFOutlineItem(title: title, target: target, children: items(d["First"], depth: depth + 1),
                                          open: (resolve(d["Count"]).intValue ?? 0) > 0,
                                          color: color?.count == 3 && color != [0, 0, 0] ? color : nil,
                                          flags: resolve(d["F"]).intValue ?? 0)
                out.append(item)
                cur = d["Next"]
            }
            return out
        }
        return items(root["First"], depth: 0)
    }

    /// Page-label ranges from the /PageLabels number tree.
    public var pageLabelRanges: [PDFPageLabelRange] {
        guard let tree = dict(catalog["PageLabels"]) else { return [] }
        var out: [PDFPageLabelRange] = []
        func walk(_ node: PDFDict, depth: Int) {
            guard depth < 32 else { return }
            if let nums = array(node["Nums"]) {
                var i = 0
                while i + 1 < nums.count {
                    if let start = resolve(nums[i]).intValue, let d = dict(nums[i + 1]) {
                        out.append(PDFPageLabelRange(start: start, style: d.name("S").flatMap(PDFPageLabelRange.Style.init(rawValue:)),
                                                     prefix: resolve(d["P"]).textValue ?? "", firstNumber: resolve(d["St"]).intValue ?? 1))
                    }
                    i += 2
                }
            }
            for k in array(node["Kids"]) ?? [] { if let kd = dict(k) { walk(kd, depth: depth + 1) } }
        }
        walk(tree, depth: 0)
        return out.sorted { $0.start < $1.start }
    }

    /// A page's label triple (style, prefix, number), nil when the document has no labels.
    public func labelParts(_ page: Int) -> (PDFPageLabelRange.Style?, String, Int)? {
        let ranges = pageLabelRanges
        guard !ranges.isEmpty else { return nil }
        guard let r = ranges.last(where: { $0.start <= page }) else { return (.decimal, "", page + 1) }
        return (r.style, r.prefix, r.firstNumber + page - r.start)
    }
}
