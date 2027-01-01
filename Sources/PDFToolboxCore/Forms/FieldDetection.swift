import CoreGraphics
import Foundation
import PDFKit
import Vision

/// Finds the places on a flat or scanned form where something is meant to be filled in (T-A5.7, T-A5.53, T-A5.63,
/// T-A5.89): boxes and empty table cells, rows of comb boxes, check squares, and lines to write on. Each place gets
/// a name from the label next to it; check squares in a row with short labels can become one radio group.
/// Our own method, from what the page shows: a greyscale picture for lines and boxes, the page text (or Vision's
/// text recognition on scans) for labels.
public enum FieldDetection {
    public enum Sensitivity: String, CaseIterable, Codable, Sendable {
        /// Only clear boxes and labelled lines.
        case strict
        case balanced
        /// Also short lines and lines without a label.
        case thorough
    }

    public struct Options: Sendable, Equatable {
        public var sensitivity: Sensitivity = .balanced
        public var findRadioGroups = true
        public var useTableCells = true
        /// Languages for reading labels on scans (Vision codes, e.g. "en-US"); empty = automatic.
        public var ocrLanguages: [String] = []
        /// 0-based pages; nil = all.
        public var pages: [Int]? = nil
        public init() {}
    }

    /// One place found, in the page's user space (unrotated).
    public struct Place: Equatable, Sendable {
        public enum Kind: Equatable, Sendable { case text, checkBox, radio }
        public var kind: Kind
        public var page: Int
        public var rect: CGRect
        public var label: String?
        /// Number of comb boxes (0 = an ordinary text field).
        public var comb = 0
        public var multiline = false
        /// Radio places with the same group number belong together; `export` is the button's own value.
        public var group: Int? = nil
        public var groupLabel: String? = nil
        public var export: String? = nil
        public init(kind: Kind, page: Int, rect: CGRect, label: String? = nil) { self.kind = kind; self.page = page; self.rect = rect; self.label = label }
    }

    /// A line of text on the page with its box (user space).
    public struct TextLine: Equatable, Sendable {
        public var text: String
        public var rect: CGRect
        public init(_ text: String, _ rect: CGRect) { self.text = text; self.rect = rect }
    }

    // MARK: whole documents

    /// Every place on the chosen pages, skipping places covered by `skip` (existing fields and comments, per page).
    public static func detect(_ data: Data, password: String? = nil, options: Options = Options(), skip: [Int: [CGRect]] = [:]) -> [Place] {
        guard let cg = PageRender.document(data, password: password) else { return [] }
        let kit = PDFDocument(data: data)
        if let k = kit, k.isLocked { _ = k.unlock(withPassword: password ?? "") }
        var out: [Place] = []
        var group = 0
        for i in options.pages ?? Array(0..<cg.numberOfPages) where i < cg.numberOfPages {
            guard let page = cg.page(at: i + 1) else { continue }
            var places = detect(page: page, index: i, text: textLines(kit?.page(at: i), page: page, languages: options.ocrLanguages), options: options)
            places = places.filter { p in !(skip[i] ?? []).contains { $0.intersection(p.rect).area > p.rect.area * 0.3 } }
            // Group numbers stay unique across pages.
            var map: [Int: Int] = [:]
            for k in places.indices { if let g = places[k].group { if map[g] == nil { group += 1; map[g] = group }; places[k].group = map[g] } }
            out += places
        }
        return out
    }

    /// A quick look for the forms prompt (T-A5.63): the first pages hold at least three fill-in places.
    public static func looksLikeForm(_ data: Data, password: String? = nil) -> Bool {
        guard let cg = PageRender.document(data, password: password) else { return false }
        var o = Options(); o.sensitivity = .strict; o.findRadioGroups = false
        o.pages = Array(0..<min(2, cg.numberOfPages))
        return detect(data, password: password, options: o).count >= 3
    }

    /// The page's text lines: PDFKit's text where the page has some, otherwise Vision's reading of the picture.
    static func textLines(_ kitPage: PDFPage?, page: CGPDFPage, languages: [String]) -> [TextLine] {
        if let p = kitPage, let s = p.string, s.trimmingCharacters(in: .whitespacesAndNewlines).count >= 12,
           let sel = p.selection(for: p.bounds(for: .cropBox)) {
            return sel.selectionsByLine().flatMap { splitLine($0, page: p) }
        }
        // A scan: read the picture.
        let box = page.getBoxRect(.cropBox)
        let s = 2.0
        guard let g = PageRender.gray(unrotated: page, scale: s), let img = g.image else { return [] }
        let req = VNRecognizeTextRequest()
        req.recognitionLevel = .accurate
        req.usesLanguageCorrection = false
        if !languages.isEmpty { req.recognitionLanguages = languages }
        try? VNImageRequestHandler(cgImage: img).perform([req])
        return (req.results ?? []).compactMap { o in
            guard let t = o.topCandidates(1).first?.string, !t.isEmpty else { return nil }
            let b = o.boundingBox
            return TextLine(t, CGRect(x: box.minX + b.minX * box.width, y: box.minY + b.minY * box.height, width: b.width * box.width, height: b.height * box.height))
        }
    }

    /// PDFKit joins pieces of a line that are far apart ("Name ______ Date ______"); labels need them apart.
    /// Runs of underscores are lines to write on, not text.
    static func splitLine(_ sel: PDFSelection, page: PDFPage) -> [TextLine] {
        guard sel.numberOfTextRanges(on: page) > 0 else { return [] }
        let range = sel.range(at: 0, on: page)
        var out: [TextLine] = []
        var cur = "", curRect = CGRect.null, lastMax: CGFloat = -.greatestFiniteMagnitude
        func flush() {
            let t = cur.trimmingCharacters(in: .whitespacesAndNewlines)
            if !t.isEmpty, !curRect.isNull { out.append(TextLine(t, curRect)) }
            cur = ""; curRect = .null
        }
        // Letters from the line's own text; boxes from one-character selections (ligatures share a box).
        guard let str = sel.string as NSString? else { return [] }
        for k in 0..<min(str.length, range.length) {
            let ch = str.substring(with: NSRange(location: k, length: 1))
            if ch == "_" { flush(); continue }
            let cb = page.selection(for: NSRange(location: range.location + k, length: 1))?.bounds(for: page) ?? .zero
            if ch.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || cb.width <= 0 { if !cur.isEmpty { cur += " " }; continue }
            if !curRect.isNull, cb.minX - lastMax > max(12, cb.height * 1.5) { flush() }
            cur += ch
            curRect = curRect.union(cb)
            lastMax = cb.maxX
        }
        flush()
        return out
    }

    // MARK: one page

    struct Gray {
        let px: [UInt8], w: Int, h: Int
        @inline(__always) func dark(_ x: Int, _ y: Int) -> Bool { px[y * w + x] < 150 }
        func ink(_ x0: Int, _ y0: Int, _ x1: Int, _ y1: Int) -> Double {
            let a = max(0, x0), b = max(0, y0), c = min(w, x1), d = min(h, y1)
            guard c > a, d > b else { return 0 }
            var n = 0
            for y in b..<d { let row = y * w; for x in a..<c where px[row + x] < 150 { n += 1 } }
            return Double(n) / Double((c - a) * (d - b))
        }
    }

    /// A line found in the picture (pixels; y grows downward).
    struct Seg { var a: Int; var b: Int; var lo: Int; var hi: Int; var used = false
        var mid: Int { (lo + hi) / 2 }
        var length: Int { b - a }
    }

    struct Cell { var x0: Int, y0: Int, x1: Int, y1: Int
        var w: Int { x1 - x0 }; var h: Int { y1 - y0 }
    }

    /// Places on one page. `text` is in user space.
    public static func detect(page: CGPDFPage, index: Int, text: [TextLine], options: Options) -> [Place] {
        let s = 2.0
        guard let g0 = PageRender.gray(unrotated: page, scale: s) else { return [] }
        let g = Gray(px: g0.pixels, w: g0.width, h: g0.height)
        let box = page.getBoxRect(.cropBox)
        func pt(_ px: Int) -> Double { Double(px) / s }
        func toUser(_ c: Cell) -> CGRect {
            CGRect(x: box.minX + pt(c.x0), y: box.maxY - pt(c.y1), width: pt(c.w), height: pt(c.h))
        }
        func toPix(_ r: CGRect) -> Cell {
            Cell(x0: Int((r.minX - box.minX) * s), y0: Int((box.maxY - r.maxY) * s), x1: Int((r.maxX - box.minX) * s), y1: Int((box.maxY - r.minY) * s))
        }
        let sens = options.sensitivity
        let minLine = Int(s * (sens == .strict ? 9 : sens == .balanced ? 7 : 5))
        let maxThick = Int(s * 2.6)

        // Lines: runs of dark pixels (small gaps allowed for scans), stacked rows merged.
        func runs(horizontal: Bool) -> [Seg] {
            let outer = horizontal ? g.h : g.w, inner = horizontal ? g.w : g.h
            var open: [Seg] = [], done: [Seg] = []
            for o in 0..<outer {
                var rowRuns: [(Int, Int)] = []
                var i = 0
                while i < inner {
                    if horizontal ? g.dark(i, o) : g.dark(o, i) {
                        let start = i
                        var gap = 0, end = i
                        while i < inner {
                            if horizontal ? g.dark(i, o) : g.dark(o, i) { end = i; gap = 0 } else { gap += 1; if gap > 2 { break } }
                            i += 1
                        }
                        if end - start + 1 >= minLine { rowRuns.append((start, end + 1)) }
                    }
                    i += 1
                }
                var next: [Seg] = []
                var matched = Set<Int>()
                for r in rowRuns {
                    if let k = open.indices.first(where: { !matched.contains($0) && abs(open[$0].a - r.0) <= 3 && abs(open[$0].b - r.1) <= 3 }) {
                        var sg = open[k]; sg.hi = o; sg.a = min(sg.a, r.0); sg.b = max(sg.b, r.1)
                        matched.insert(k); next.append(sg)
                    } else { next.append(Seg(a: r.0, b: r.1, lo: o, hi: o)) }
                }
                for k in open.indices where !matched.contains(k) { done.append(open[k]) }
                open = next
            }
            done += open
            return done.filter { $0.hi - $0.lo + 1 <= maxThick }
        }
        var hs = runs(horizontal: true), vs = runs(horizontal: false)
        // Long vertical strokes of letters sit inside text lines; keep only verticals clear of text.
        let textPix = text.map { toPix($0.rect) }
        vs = vs.filter { v in !textPix.contains { t in v.mid >= t.x0 - 1 && v.mid <= t.x1 + 1 && v.a >= t.y0 - 3 && v.b <= t.y1 + 3 } }
        hs = hs.filter { h in !textPix.contains { t in h.mid >= t.y0 - 1 && h.mid <= t.y1 + 1 && h.a >= t.x0 - 3 && h.b <= t.x1 + 3 } }
        hs.sort { $0.mid < $1.mid }
        vs.sort { $0.mid < $1.mid }

        // Cells: a top line, a left and right line hanging from it, and the nearest bottom line spanning both.
        let tol = Int(s * 2)
        let minCell = Int(s * 5)
        var cells: [Cell] = []
        var usedH = Set<Int>(), usedV = Set<Int>()
        for (hi, h) in hs.enumerated() {
            let lefts = vs.indices.filter { vs[$0].mid >= h.a - tol && vs[$0].mid <= h.b - minCell && vs[$0].a <= h.mid + tol && vs[$0].b >= h.mid + minCell }
            for li in lefts {
                let l = vs[li]
                guard let ri = vs.indices.first(where: { vs[$0].mid >= l.mid + minCell && vs[$0].mid <= h.b + tol
                                                         && vs[$0].a <= h.mid + tol && vs[$0].b >= h.mid + minCell }) else { continue }
                let r = vs[ri]
                let bottomLimit = min(l.b, r.b) + tol
                guard let bi = hs.indices.first(where: { hs[$0].mid >= h.mid + minCell && hs[$0].mid <= bottomLimit
                                                         && hs[$0].a <= l.mid + tol && hs[$0].b >= r.mid - tol }) else { continue }
                let c = Cell(x0: l.mid, y0: h.mid, x1: r.mid, y1: hs[bi].mid)
                if !cells.contains(where: { abs($0.x0 - c.x0) <= tol && abs($0.y0 - c.y0) <= tol && abs($0.x1 - c.x1) <= tol && abs($0.y1 - c.y1) <= tol }) {
                    cells.append(c)
                }
                usedH.insert(hi); usedH.insert(bi); usedV.insert(li); usedV.insert(ri)
            }
        }
        // Frames around other cells (page borders, sections) aren't places.
        cells = cells.filter { c in
            !cells.contains { o in (o.x0 != c.x0 || o.y0 != c.y0 || o.x1 != c.x1 || o.y1 != c.y1)
                && o.x0 >= c.x0 - tol && o.x1 <= c.x1 + tol && o.y0 >= c.y0 - tol && o.y1 <= c.y1 + tol }
                && Double(c.w * c.h) < Double(g.w * g.h) * 0.4
        }

        var places: [Place] = [], tablePlaces: [Place] = []
        let inset = Int(s * 1.5)
        func empty(_ c: Cell) -> Bool { g.ink(c.x0 + inset, c.y0 + inset, c.x1 - inset, c.y1 - inset) < 0.004 }
        func textIn(_ c: Cell) -> [TextLine] {
            let r = toUser(c)
            return text.filter { r.intersection($0.rect).area > $0.rect.area * 0.5 }
        }

        // Comb rows: four or more small, similar cells side by side.
        let small = Int(s * 30)
        var combUsed = Set<Int>()
        let byRow = cells.indices.sorted { (cells[$0].y0, cells[$0].x0) < (cells[$1].y0, cells[$1].x0) }
        var k = 0
        while k < byRow.count {
            var run = [byRow[k]]
            var j = k + 1
            while j < byRow.count {
                let a = cells[run.last!], b = cells[byRow[j]]
                guard abs(a.y0 - b.y0) <= tol, abs(a.h - b.h) <= tol, abs(b.x0 - a.x1) <= tol,
                      a.w <= small, b.w <= small, Double(abs(a.w - b.w)) <= Double(a.w) * 0.3 else { break }
                run.append(byRow[j]); j += 1
            }
            if run.count >= 4, run.allSatisfy({ empty(cells[$0]) }) {
                let f = cells[run.first!], l = cells[run.last!]
                var p = Place(kind: .text, page: index, rect: toUser(Cell(x0: f.x0, y0: f.y0, x1: l.x1, y1: l.y1)))
                p.comb = run.count
                places.append(p)
                combUsed.formUnion(run)
                k = j
            } else { k += 1 }
        }

        // Cells in a grid: sharing a whole edge with a cell above or below.
        func inTable(_ c: Cell) -> Bool {
            cells.contains { o in (abs(o.y1 - c.y0) <= tol || abs(o.y0 - c.y1) <= tol) && abs(o.x0 - c.x0) <= tol && abs(o.x1 - c.x1) <= tol }
        }
        let minW = s * (sens == .strict ? 40 : sens == .balanced ? 26 : 18), minH = s * (sens == .strict ? 11 : 9)
        for (ci, c) in cells.enumerated() where !combUsed.contains(ci) {
            let wpt = pt(c.w), hpt = pt(c.h)
            let aspect = wpt / hpt
            if aspect >= 0.7, aspect <= 1.45, wpt >= 5, wpt <= 24, empty(c) {
                places.append(Place(kind: .checkBox, page: index, rect: toUser(c)))
                continue
            }
            guard Double(c.w) >= minW, Double(c.h) >= minH, hpt <= 160 else { continue }
            let table = inTable(c)
            if !options.useTableCells, table { continue }
            var r = toUser(c)
            if table {
                // In a table, cells with text are headings; empty ones are named "<column heading> <row>".
                guard empty(c) else { continue }
                let column = cells.filter { abs($0.x0 - c.x0) <= tol && abs($0.x1 - c.x1) <= tol }.sorted { $0.y0 < $1.y0 }
                let heading = column.first { !empty($0) }.flatMap { textIn($0).first?.text }
                let row = column.filter { empty($0) && $0.y0 <= c.y0 }.count
                var p = Place(kind: .text, page: index, rect: r)
                p.label = heading.map { "\($0) \(row)" }
                p.multiline = r.height > 40
                tablePlaces.append(p)
                continue
            }
            if !empty(c) {
                // A label inside the box: the free part right of it or under it is the place.
                let inside = textIn(c)
                guard !inside.isEmpty else { continue }
                let tx = inside.map(\.rect.maxX).max()!, tyBottom = inside.map(\.rect.minY).min()!
                if r.maxX - tx >= 40, inside.allSatisfy({ $0.rect.minY > r.minY + 1 || true }) && hpt <= 40 {
                    r = CGRect(x: tx + 3, y: r.minY, width: r.maxX - tx - 3, height: r.height)
                } else if tyBottom - r.minY >= 12 {
                    r = CGRect(x: r.minX, y: r.minY, width: r.width, height: tyBottom - r.minY - 1)
                } else { continue }
                // The free part must really be free.
                if g.ink(toPix(r).x0 + inset, toPix(r).y0 + inset, toPix(r).x1 - inset, toPix(r).y1 - inset) > 0.004 { continue }
            }
            var p = Place(kind: .text, page: index, rect: r)
            p.multiline = r.height > 40
            places.append(p)
        }

        // Lines to write on: long horizontal lines that aren't box edges, with room above.
        let minUnderline = s * (sens == .strict ? 50 : sens == .balanced ? 30 : 18)
        for (hi, h) in hs.enumerated() where !usedH.contains(hi) && Double(h.length) >= minUnderline {
            if cells.contains(where: { abs($0.y0 - h.mid) <= tol || abs($0.y1 - h.mid) <= tol }) && cells.contains(where: { h.a < $0.x1 && h.b > $0.x0 }) { continue }
            // Height: up to 20 pt, less when something sits close above.
            var x0 = h.a, x1 = h.b
            let lineTop = h.lo
            // A label written on the line's left end: start after it.
            let lineUser = box.maxY - pt(lineTop)
            for t in text where t.rect.minY < lineUser + 14 && t.rect.maxY > lineUser + 1 {
                let tp = toPix(t.rect)
                if tp.x1 > x0 && tp.x0 <= x0 + Int(s * 4) { x0 = max(x0, tp.x1 + Int(s * 3)) }
                if tp.x0 < x1 && tp.x1 >= x1 - Int(s * 4) { x1 = min(x1, tp.x0 - Int(s * 3)) }
            }
            guard Double(x1 - x0) >= minUnderline * 0.8 else { continue }
            var height = Int(s * 20)
            let minHeight = Int(s * 10)
            for hh in stride(from: minHeight, through: height, by: 2) {
                if g.ink(x0 + 2, lineTop - hh, x1 - 2, lineTop - 2) > 0.003 { height = hh - 2; break }
            }
            guard height >= minHeight, g.ink(x0 + 2, lineTop - height, x1 - 2, lineTop - 2) <= 0.003 else { continue }
            let r = toUser(Cell(x0: x0, y0: lineTop - height, x1: x1, y1: lineTop))
            var p = Place(kind: .text, page: index, rect: r)
            p.label = nil
            // Strict and balanced want a label beside or under the line.
            if sens != .thorough, label(for: p, text: text, under: true) == nil { continue }
            places.append(p)
        }

        // Labels and radio groups.
        for i in places.indices { places[i].label = label(for: places[i], text: text, under: true) }
        for t in tablePlaces { var p = t; if p.label == nil { p.label = label(for: p, text: text, under: false) }; places.append(p) }
        if options.findRadioGroups { groupRadios(&places, text: text) }
        return places
    }

    /// The text that names a place: left on the same line, then above, then (for lines) below; check boxes
    /// prefer the text to their right.
    static func label(for p: Place, text: [TextLine], under: Bool) -> String? {
        let r = p.rect
        func clean(_ s: String) -> String? {
            var t = s.trimmingCharacters(in: .whitespacesAndNewlines)
            while let l = t.last, ":_.…*".contains(l) { t.removeLast() }
            t = t.trimmingCharacters(in: .whitespaces)
            return t.isEmpty ? nil : String(t.prefix(60))
        }
        let sameRow = text.filter { $0.rect.midY >= r.minY - 3 && $0.rect.midY <= r.maxY + 3 }
        if p.kind == .checkBox || p.kind == .radio {
            if let right = sameRow.filter({ $0.rect.minX >= r.maxX - 1 && $0.rect.minX - r.maxX <= 40 }).min(by: { $0.rect.minX < $1.rect.minX }) {
                return clean(right.text)
            }
        }
        if let left = sameRow.filter({ $0.rect.maxX <= r.minX + 3 && r.minX - $0.rect.maxX <= 160 }).max(by: { $0.rect.maxX < $1.rect.maxX }) {
            return clean(left.text)
        }
        if let above = text.filter({ $0.rect.minY >= r.maxY - 2 && $0.rect.minY - r.maxY <= 16 && $0.rect.maxX > r.minX && $0.rect.minX < r.maxX })
            .min(by: { $0.rect.minY < $1.rect.minY }) {
            return clean(above.text)
        }
        if under, let below = text.filter({ $0.rect.maxY <= r.minY + 2 && r.minY - $0.rect.maxY <= 12 && $0.rect.maxX > r.minX && $0.rect.minX < r.maxX })
            .max(by: { $0.rect.maxY < $1.rect.maxY }) {
            return clean(below.text)
        }
        return nil
    }

    /// Check squares on one row, 2 to 6 of them, each with a short label: one radio group named by the question
    /// to their left.
    static func groupRadios(_ places: inout [Place], text: [TextLine]) {
        let boxes = places.indices.filter { places[$0].kind == .checkBox }.sorted { (places[$0].rect.midY, places[$0].rect.minX) > (places[$1].rect.midY, places[$1].rect.minX) }
        var done = Set<Int>()
        var group = 0
        for i in boxes where !done.contains(i) {
            var row = boxes.filter { !done.contains($0) && abs(places[$0].rect.midY - places[i].rect.midY) <= 3 }
            row.sort { places[$0].rect.minX < places[$1].rect.minX }
            // Neighbours no more than 160 pt apart.
            var run = [row[0]]
            for j in row.dropFirst() where places[j].rect.minX - places[run.last!].rect.maxX <= 160 { run.append(j) }
            done.formUnion(run)
            guard (2...6).contains(run.count),
                  run.allSatisfy({ (places[$0].label?.count ?? 99) <= 24 }) else { continue }
            let first = places[run[0]].rect
            let question = text.filter { $0.rect.midY >= first.minY - 3 && $0.rect.midY <= first.maxY + 3 && $0.rect.maxX <= first.minX + 1 && first.minX - $0.rect.maxX <= 200 }
                .max(by: { $0.rect.maxX < $1.rect.maxX })
            let labels = run.compactMap { places[$0].label?.lowercased() }
            let yesNo = Set(labels).isSubset(of: ["yes", "no", "n/a", "na", "y", "n", "male", "female", "true", "false", "other"])
            guard question != nil || yesNo else { continue }
            group += 1
            for j in run {
                places[j].kind = .radio
                places[j].group = group
                places[j].groupLabel = question.map { label(for: Place(kind: .text, page: 0, rect: $0.rect.offsetBy(dx: $0.rect.width + 2, dy: 0)), text: [$0], under: false) ?? $0.text }
                places[j].export = places[j].label
            }
        }
    }

    // MARK: making fields

    /// Fields for the places: names from labels (unique, also against `existing`), radios joined into groups,
    /// comb fields with their length.
    public static func fields(_ places: [Place], existing: Set<String>) -> [FormField] {
        var used = existing
        func name(_ base: String?, _ fallback: String) -> String {
            let b = (base ?? "").replacingOccurrences(of: ".", with: "").components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }.joined(separator: " ")
            let root = b.isEmpty ? fallback : b
            var n = root, k = 1
            while used.contains(n) { k += 1; n = b.isEmpty ? fallback.dropLast(fallback.hasSuffix("1") ? 1 : 0) + "\(k)" : "\(root) \(k)" }
            used.insert(n)
            return n
        }
        var out: [FormField] = []
        var groups: [Int: Int] = [:]
        var textN = 0, checkN = 0, groupN = 0
        for p in places {
            switch p.kind {
            case .radio:
                let g = p.group ?? -1
                var w = FormWidget(page: p.page, rect: p.rect)
                w.look.borderColor = nil; w.look.checkStyle = .circle
                var export = (p.export ?? "").replacingOccurrences(of: " ", with: "")
                if export.isEmpty { export = "Choice\((groups[g].map { out[$0].widgets.count } ?? 0) + 1)" }
                w.onState = export
                if let k = groups[g] {
                    if out[k].widgets.contains(where: { $0.onState == export }) { w.onState = export + "\(out[k].widgets.count + 1)" }
                    out[k].widgets.append(w)
                } else {
                    groupN += 1
                    var f = FormField(name: name(p.groupLabel, "Group\(groupN)"), kind: .radio)
                    f.widgets = [w]
                    f.flags.insert(.noToggleToOff)
                    groups[g] = out.count
                    out.append(f)
                }
            case .checkBox:
                checkN += 1
                var f = FormField(name: name(p.label, "Check Box\(checkN)"), kind: .checkBox)
                var w = FormWidget(page: p.page, rect: p.rect); w.onState = "Yes"; w.look.borderColor = nil
                f.widgets = [w]
                out.append(f)
            case .text:
                textN += 1
                var f = FormField(name: name(p.label, "Text\(textN)"), kind: .text)
                f.widgets = [FormWidget(page: p.page, rect: p.rect)]
                f.widgets[0].look.borderColor = nil
                if p.comb > 0 { f.maxLength = p.comb; f.flags.insert(.comb) }
                if p.multiline { f.flags.insert(.multiline) }
                if p.label != nil { f.tooltip = p.label }
                out.append(f)
            }
        }
        return out
    }

    /// The place under a point (designer assistant, click-to-fill on flat forms).
    public static func place(at point: CGPoint, page: Int, in places: [Place]) -> Place? {
        places.filter { $0.page == page && $0.rect.insetBy(dx: -2, dy: -2).contains(point) }.min { $0.rect.area < $1.rect.area }
    }

    /// Counts per kind for the result message ("4 text fields, 2 check boxes, 1 radio group").
    public static func summary(_ fields: [FormField]) -> (text: Int, checkBoxes: Int, radioGroups: Int) {
        (fields.filter { $0.kind == .text }.count, fields.filter { $0.kind == .checkBox }.count, fields.filter { $0.kind == .radio }.count)
    }
}

extension CGRect {
    var area: CGFloat { isNull || isEmpty ? 0 : width * height }
}

extension PageRender {
    /// A greyscale picture of a page's crop box in its own (unrotated) space, so pixels map straight to user space.
    static func gray(unrotated page: CGPDFPage, scale: Double) -> (pixels: [UInt8], width: Int, height: Int, image: CGImage?)? {
        let box = page.getBoxRect(.cropBox)
        let w = max(1, Int(box.width * scale)), h = max(1, Int(box.height * scale))
        guard w * h <= 40_000_000 else { return nil }
        var px = [UInt8](repeating: 255, count: w * h)
        var image: CGImage?
        let ok = px.withUnsafeMutableBytes { buf -> Bool in
            guard let ctx = CGContext(data: buf.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                                      space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
            ctx.setFillColor(gray: 1, alpha: 1)
            ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
            ctx.scaleBy(x: scale, y: scale)
            ctx.translateBy(x: -box.minX, y: -box.minY)
            ctx.drawPDFPage(page)
            image = ctx.makeImage()
            return true
        }
        return ok ? (px, w, h, image) : nil
    }
}
