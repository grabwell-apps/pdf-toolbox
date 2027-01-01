import Foundation
import CoreGraphics

/// A PDF rebuilt as a flowing document: paragraphs with their styles, headings, list items, tables and pictures in
/// reading order, page by page, plus the running headers and footers. Word, RTF, HTML, Markdown, EPUB and text
/// export are all written from this model; PowerPoint and Excel use the page contents and tables directly.
public struct FlowDocument {
    public var pages: [FlowPage] = []
    /// The size most body text uses (points).
    public var bodySize: Double = 11
    public var bodyFamily: String = "Times New Roman"
    public var title: String = ""
}

public struct FlowPage {
    public var width: Double, height: Double
    public var blocks: [FlowBlock] = []
    public var header: [FlowParagraph] = []
    public var footer: [FlowParagraph] = []
    /// Margins found from where content sits (points).
    public var margins: (top: Double, left: Double, bottom: Double, right: Double) = (72, 72, 72, 72)
}

public enum FlowBlock {
    case paragraph(FlowParagraph)
    case table(FlowTable)
    case image(PageContents.PlacedImage)
}

public struct FlowParagraph {
    public enum Kind: Equatable { case body, heading(Int), listItem(level: Int, ordered: Bool, marker: String) }
    public enum Alignment: String { case left, center, right, justified }
    public var runs: [PageContents.Run]
    public var kind: Kind = .body
    public var alignment: Alignment = .left
    /// Left indent from the page's left margin, first-line extra indent, space before (points).
    public var indent: Double = 0
    public var firstLineIndent: Double = 0
    public var spaceBefore: Double = 0
    public var lineSpacing: Double = 0
    public var rect: CGRect = .zero
    public var text: String { runs.map(\.text).joined() }
}

public struct FlowTable {
    public struct Cell {
        public var paragraphs: [FlowParagraph] = []
        public var fill: (r: Double, g: Double, b: Double)?
        public var columnSpan = 1
        public var text: String { paragraphs.map(\.text).joined(separator: "\n") }
    }
    public var rows: [[Cell]]
    public var columnWidths: [Double]
    public var rowHeights: [Double]
    public var rect: CGRect
    public var bordered: Bool
}

public enum DocumentRebuilder {
    public struct Options {
        public var detectTables = true
        public var detectHeadersAndFooters = true
        public var detectLists = true
        public var keepImages = true
        public init() {}
    }

    public static func rebuild(_ pages: [PageContents], options o: Options = Options()) -> FlowDocument {
        var doc = FlowDocument()
        // Body size and family: the most used by characters.
        var sizes: [Double: Int] = [:], families: [String: Int] = [:]
        for p in pages { for l in p.lines { for r in l.runs { sizes[(r.font.size * 2).rounded() / 2, default: 0] += r.text.count; families[r.font.family, default: 0] += r.text.count } } }
        doc.bodySize = sizes.max { $0.value < $1.value }?.key ?? 11
        doc.bodyFamily = families.max { $0.value < $1.value }?.key ?? "Times New Roman"
        let running = o.detectHeadersAndFooters ? runningLines(pages) : Set<String>()
        // Heading sizes: distinct sizes clearly above body, largest first.
        let headingSizes = sizes.keys.filter { $0 >= doc.bodySize * 1.15 }.sorted(by: >)
        for p in pages {
            var fp = FlowPage(width: p.width, height: p.height)
            var lines = p.lines
            // Running headers and footers.
            var header: [PageContents.TextLine] = [], footer: [PageContents.TextLine] = []
            lines.removeAll { l in
                guard running.contains(runningKey(l, page: p)) else { return false }
                if l.rect.midY < p.height / 2 { header.append(l) } else { footer.append(l) }
                return true
            }
            fp.header = header.map { paragraph([$0], width: p.width) }
            fp.footer = footer.map { paragraph([$0], width: p.width) }
            // Tables from ruled grids; their lines leave the flow.
            var tables: [FlowTable] = []
            if o.detectTables {
                for grid in grids(p) {
                    let (t, used) = table(grid, lines: lines, fills: p.fills, page: p)
                    guard t.rows.count >= 1, t.columnWidths.count >= 1, !used.isEmpty || t.rows.count * t.columnWidths.count >= 4 else { continue }
                    tables.append(t)
                    lines = lines.enumerated().filter { !used.contains($0.offset) }.map(\.element)
                }
            }
            // Margins from what's left.
            let all = lines.map(\.rect) + tables.map(\.rect) + p.images.map(\.rect)
            if let minX = all.map(\.minX).min(), let maxX = all.map(\.maxX).max(), let minY = all.map(\.minY).min(), let maxY = all.map(\.maxY).max() {
                fp.margins = (max(18, min(minY, 144)), max(18, min(minX, 144)), max(18, min(p.height - maxY, 144)), max(18, min(p.width - maxX, 144)))
            }
            // Reading order: cut the page into regions at wide gaps, columns first.
            var items: [(CGRect, FlowBlock?)] = []
            let ordered = readingOrder(lines, page: p)
            for region in ordered {
                for para in paragraphs(region, bodySize: doc.bodySize, headingSizes: headingSizes, leftMargin: fp.margins.left, lists: o.detectLists) {
                    items.append((para.rect, .paragraph(para)))
                }
            }
            for t in tables { items.append((t.rect, .table(t))) }
            if o.keepImages { for im in p.images where im.rect.width >= 8 && im.rect.height >= 8 { items.append((im.rect, .image(im))) } }
            fp.blocks = mergeInOrder(items, regionsFirst: ordered.count > 1)
            doc.pages.append(fp)
        }
        doc.title = doc.pages.first?.blocks.lazy.compactMap { b -> String? in
            if case .paragraph(let p) = b, case .heading = p.kind { return p.text } else { return nil }
        }.first ?? ""
        return doc
    }

    // MARK: running headers and footers

    /// Text repeated near the top or bottom of at least half the pages (numbers ignored, so page numbers count).
    static func runningLines(_ pages: [PageContents]) -> Set<String> {
        guard pages.count >= 2 else { return [] }
        var count: [String: Int] = [:]
        for p in pages {
            var seen = Set<String>()
            for l in p.lines where l.rect.maxY < p.height * 0.1 || l.rect.minY > p.height * 0.9 {
                let k = runningKey(l, page: p)
                if seen.insert(k).inserted { count[k, default: 0] += 1 }
            }
        }
        // Seen on at least two pages and on at least half of them.
        return Set(count.filter { $0.value >= 2 && $0.value * 2 >= pages.count }.map(\.key))
    }

    static func runningKey(_ l: PageContents.TextLine, page p: PageContents) -> String {
        guard l.rect.maxY < p.height * 0.1 || l.rect.minY > p.height * 0.9 else { return "" }
        let digitsOut = l.text.unicodeScalars.map { CharacterSet.decimalDigits.contains($0) ? "#" : String($0) }.joined()
        return (l.rect.midY < p.height / 2 ? "T|" : "B|") + digitsOut.trimmingCharacters(in: .whitespaces)
    }

    // MARK: tables

    struct Grid { var xs: [Double]; var ys: [Double]; var rect: CGRect }

    /// Ruled grids: groups of horizontal and vertical rules that cross each other.
    static func grids(_ p: PageContents) -> [Grid] {
        let hs = p.rules.filter { $0.horizontal && $0.to.x - $0.from.x > 8 }
        let vs = p.rules.filter { $0.vertical && $0.to.y - $0.from.y > 4 }
        guard hs.count >= 2 else { return [] }
        // Cluster rules that touch into connected groups.
        var groups: [[PageContents.Rule]] = []
        var all = hs + vs
        while let first = all.popLast() {
            var group = [first]
            var changed = true
            while changed {
                changed = false
                all.removeAll { r in
                    if group.contains(where: { touches($0, r) }) { group.append(r); changed = true; return true }
                    return false
                }
            }
            groups.append(group)
        }
        var out: [Grid] = []
        for g in groups {
            let h = g.filter(\.horizontal), v = g.filter(\.vertical)
            guard h.count >= 2 else { continue }
            var ys = unique(h.map { Double($0.from.y) }), xs = unique(v.map { Double($0.from.x) })
            let minX = Double(h.map(\.from.x).min()!), maxX = Double(h.map(\.to.x).max()!)
            if xs.isEmpty || xs.first! > minX + 3 { xs.insert(minX, at: 0) }
            if xs.last! < maxX - 3 { xs.append(maxX) }
            xs = unique(xs); ys = unique(ys)
            guard xs.count >= 2, ys.count >= 2 else { continue }
            let rect = CGRect(x: xs.first!, y: ys.first!, width: xs.last! - xs.first!, height: ys.last! - ys.first!)
            // A single box around text (a frame) isn't a table unless it is divided.
            if xs.count == 2, ys.count == 2 { continue }
            guard rect.width > 20, rect.height > 8 else { continue }
            out.append(Grid(xs: xs, ys: ys, rect: rect))
        }
        return out.sorted { $0.rect.minY < $1.rect.minY }
    }

    static func touches(_ a: PageContents.Rule, _ b: PageContents.Rule) -> Bool {
        let ra = CGRect(x: min(a.from.x, a.to.x) - 2, y: min(a.from.y, a.to.y) - 2, width: abs(a.to.x - a.from.x) + 4, height: abs(a.to.y - a.from.y) + 4)
        let rb = CGRect(x: min(b.from.x, b.to.x) - 2, y: min(b.from.y, b.to.y) - 2, width: abs(b.to.x - b.from.x) + 4, height: abs(b.to.y - b.from.y) + 4)
        return ra.intersects(rb)
    }

    static func unique(_ v: [Double], tolerance: Double = 2.5) -> [Double] {
        var out: [Double] = []
        for x in v.sorted() { if let last = out.last, x - last <= tolerance { continue }; out.append(x) }
        return out
    }

    static func table(_ g: Grid, lines: [PageContents.TextLine], fills: [PageContents.Fill], page: PageContents) -> (FlowTable, Set<Int>) {
        let rows = g.ys.count - 1, cols = g.xs.count - 1
        var cellRuns = Array(repeating: Array(repeating: [[PageContents.Run]](), count: cols), count: rows)
        var used = Set<Int>()
        func cellIndex(_ p: CGPoint) -> (Int, Int)? {
            guard g.rect.insetBy(dx: -1, dy: -1).contains(p) else { return nil }
            guard let c = (0..<cols).first(where: { p.x >= g.xs[$0] - 1 && p.x <= g.xs[$0 + 1] + 1 }),
                  let r = (0..<rows).first(where: { p.y >= g.ys[$0] - 1 && p.y <= g.ys[$0 + 1] + 1 }) else { return nil }
            return (r, c)
        }
        for (i, l) in lines.enumerated() where g.rect.insetBy(dx: -2, dy: -2).contains(CGPoint(x: l.rect.midX, y: l.rect.midY)) || g.rect.contains(l.rect) {
            used.insert(i)
            // A line may cross several cells: give each run to the cell its middle is in, splitting runs at borders.
            var perCell: [String: [PageContents.Run]] = [:]
            var order: [(Int, Int)] = []
            for run in splitAtBorders(l.runs, xs: g.xs) {
                guard let (r, c) = cellIndex(CGPoint(x: run.rect.midX, y: run.rect.midY)) else { continue }
                let key = "\(r),\(c)"
                if perCell[key] == nil { order.append((r, c)) }
                perCell[key, default: []].append(run)
            }
            for (r, c) in order { cellRuns[r][c].append(perCell["\(r),\(c)"]!) }
        }
        var out: [[FlowTable.Cell]] = []
        for r in 0..<rows {
            var row: [FlowTable.Cell] = []
            for c in 0..<cols {
                var cell = FlowTable.Cell()
                cell.paragraphs = cellRuns[r][c].map { runs in
                    var p = FlowParagraph(runs: trimmed(runs))
                    p.rect = runs.dropFirst().reduce(runs[0].rect) { $0.union($1.rect) }
                    return p
                }
                let rect = CGRect(x: g.xs[c], y: g.ys[r], width: g.xs[c + 1] - g.xs[c], height: g.ys[r + 1] - g.ys[r])
                if let fill = fills.first(where: { $0.rect.insetBy(dx: -2, dy: -2).contains(rect.insetBy(dx: 2, dy: 2)) && !isWhite($0.color) }) { cell.fill = fill.color }
                row.append(cell)
            }
            out.append(row)
        }
        let t = FlowTable(rows: out, columnWidths: (0..<cols).map { g.xs[$0 + 1] - g.xs[$0] }, rowHeights: (0..<rows).map { g.ys[$0 + 1] - g.ys[$0] },
                          rect: g.rect, bordered: true)
        return (t, used)
    }

    static func isWhite(_ c: (r: Double, g: Double, b: Double)) -> Bool { c.r > 0.97 && c.g > 0.97 && c.b > 0.97 }

    /// Runs cut where a column border passes between their characters (estimated from the run's width).
    static func splitAtBorders(_ runs: [PageContents.Run], xs: [Double]) -> [PageContents.Run] {
        var out: [PageContents.Run] = []
        for run in runs {
            let inner = xs.filter { $0 > run.rect.minX + 1 && $0 < run.rect.maxX - 1 }
            guard !inner.isEmpty, run.text.count > 1 else { out.append(run); continue }
            let chars = Array(run.text)
            let per = run.rect.width / Double(chars.count)
            var start = 0
            for x in inner + [run.rect.maxX + 1] {
                let end = min(chars.count, max(start, Int(((x - run.rect.minX) / per).rounded())))
                if end > start {
                    var piece = run
                    piece.text = String(chars[start..<end])
                    piece.rect = CGRect(x: run.rect.minX + Double(start) * per, y: run.rect.minY, width: Double(end - start) * per, height: run.rect.height)
                    if !piece.text.trimmingCharacters(in: .whitespaces).isEmpty { out.append(piece) }
                }
                start = end
            }
        }
        return out
    }

    static func trimmed(_ runs: [PageContents.Run]) -> [PageContents.Run] {
        var r = runs
        if var f = r.first { f.text = String(f.text.drop(while: { $0 == " " })); r[0] = f }
        if var l = r.last { while l.text.hasSuffix(" ") { l.text.removeLast() }; r[r.count - 1] = l }
        return r.filter { !$0.text.isEmpty }
    }

    // MARK: reading order (recursive cuts at whitespace)

    /// Lines grouped into regions in reading order: a region is cut down at a gutter between columns of prose, or
    /// else across at its widest gap between lines, recursively (so a full-width heading over two columns comes
    /// first, then the left column, then the right).
    static func readingOrder(_ lines: [PageContents.TextLine], page: PageContents) -> [[PageContents.TextLine]] {
        guard !lines.isEmpty else { return [] }
        var out: [[PageContents.TextLine]] = []
        func cut(_ ls: [PageContents.TextLine], depth: Int) {
            guard ls.count > 1, depth < 40 else { out.append(ls.sorted(by: lineOrder)); return }
            let body = ls.map(\.mainFont.size).sorted()[ls.count / 2]
            let minX = ls.map(\.rect.minX).min()!, maxX = ls.map(\.rect.maxX).max()!
            if let x = gutter(ls, minWidth: max(10, body * 1.2)) {
                let left = ls.filter { $0.rect.midX < x }, right = ls.filter { $0.rect.midX >= x }
                func medianWidth(_ v: [PageContents.TextLine]) -> Double { Double(v.map(\.rect.width).sorted()[v.count / 2]) }
                if !left.isEmpty, !right.isEmpty {
                    let overlap = min(left.map(\.rect.maxY).max()!, right.map(\.rect.maxY).max()!) - max(left.map(\.rect.minY).min()!, right.map(\.rect.minY).min()!)
                    // Columns of prose: both sides wide and side by side for a while (labels and values aren't columns).
                    if overlap > body * 3, medianWidth(left) > (maxX - minX) * 0.25, medianWidth(right) > (maxX - minX) * 0.25 {
                        cut(left, depth: depth + 1); cut(right, depth: depth + 1); return
                    }
                }
            }
            // Across: the widest gap between consecutive lines (by their vertical extent).
            let sorted = ls.sorted { $0.rect.minY < $1.rect.minY }
            var bottom = sorted[0].rect.maxY
            var best: (gap: Double, at: Int)? = nil
            for k in 1..<sorted.count {
                let gap = sorted[k].rect.minY - bottom
                if gap > body * 0.8, best == nil || gap > best!.gap { best = (gap, k) }
                bottom = max(bottom, sorted[k].rect.maxY)
            }
            if let b = best {
                cut(Array(sorted[..<b.at]), depth: depth + 1); cut(Array(sorted[b.at...]), depth: depth + 1); return
            }
            out.append(ls.sorted(by: lineOrder))
        }
        cut(lines, depth: 0)
        return out
    }

    static func gutter(_ ls: [PageContents.TextLine], minWidth: Double) -> Double? {
        guard ls.count >= 4 else { return nil }
        let minX = ls.map(\.rect.minX).min()!, maxX = ls.map(\.rect.maxX).max()!
        guard maxX - minX > minWidth * 4 else { return nil }
        // Coverage of x positions by lines, in 2-pt steps.
        let step = 2.0
        let n = Int(((maxX - minX) / step).rounded(.up)) + 1
        var cover = [Int](repeating: 0, count: n)
        for l in ls {
            let a = Int(((l.rect.minX - minX) / step).rounded(.down)), b = Int(((l.rect.maxX - minX) / step).rounded(.up))
            for k in max(0, a)...min(n - 1, b) { cover[k] += 1 }
        }
        // The widest empty band away from the edges.
        var best: (Int, Int)? = nil, start: Int? = nil
        let edge = Int(Double(n) * 0.15)
        for k in 0..<n {
            if cover[k] == 0 { if start == nil { start = k } } else if let s = start {
                if s > edge, k < n - edge, (best == nil || k - s > best!.1 - best!.0) { best = (s, k) }
                start = nil
            }
        }
        guard let b = best, Double(b.1 - b.0) * step >= minWidth else { return nil }
        return minX + Double(b.0 + b.1) / 2 * step
    }

    static func lineOrder(_ a: PageContents.TextLine, _ b: PageContents.TextLine) -> Bool {
        if abs(a.baseline - b.baseline) > min(a.rect.height, b.rect.height) * 0.5 { return a.baseline < b.baseline }
        return a.rect.minX < b.rect.minX
    }

    // MARK: paragraphs

    static let bullets: Set<Character> = ["\u{2022}", "\u{25E6}", "\u{25AA}", "\u{25A0}", "\u{25A1}", "\u{25CF}", "\u{25CB}", "\u{2013}", "-", "*", "\u{00B7}", "\u{2023}", "\u{2043}", "\u{F0B7}", "\u{2713}", "\u{27A2}", "\u{25BA}"]

    static func paragraphs(_ lines: [PageContents.TextLine], bodySize: Double, headingSizes: [Double], leftMargin: Double, lists: Bool) -> [FlowParagraph] {
        guard !lines.isEmpty else { return [] }
        // Lines on the same baseline (pieces PDFKit split) join first.
        var joined: [PageContents.TextLine] = []
        for l in lines {
            if var last = joined.last, abs(last.baseline - l.baseline) < max(2, l.mainFont.size * 0.3), l.rect.minX >= last.rect.maxX - 1, l.rect.minX - last.rect.maxX < l.mainFont.size * 3 {
                var runs = last.runs
                if l.rect.minX - last.rect.maxX > l.mainFont.size * 0.15, let r = runs.last, !r.text.hasSuffix(" ") { runs[runs.count - 1].text += " " }
                runs += l.runs
                last.runs = runs; last.rect = last.rect.union(l.rect)
                joined[joined.count - 1] = last
            } else { joined.append(l) }
        }
        let regionLeft = joined.map(\.rect.minX).min()!, regionRight = joined.map(\.rect.maxX).max()!
        let width = regionRight - regionLeft
        var out: [FlowParagraph] = []
        var cur: [PageContents.TextLine] = []
        var prevBottom: Double?
        func close() {
            guard !cur.isEmpty else { return }
            var p = paragraph(cur, width: width, regionLeft: regionLeft, regionRight: regionRight)
            p.indent = max(0, cur.map(\.rect.minX).min()! - leftMargin)
            if cur.count > 1 { p.firstLineIndent = cur[0].rect.minX - cur[1].rect.minX }
            if let pb = prevBottom { p.spaceBefore = max(0, cur[0].rect.minY - pb) }
            if cur.count > 1 { p.lineSpacing = (cur.last!.baseline - cur[0].baseline) / Double(cur.count - 1) }
            let size = cur[0].mainFont.size
            if let level = headingSizes.firstIndex(where: { abs($0 - (size * 2).rounded() / 2) < 0.6 }), cur.count <= 3 {
                p.kind = .heading(min(level + 1, 6))
            } else if cur.count == 1, cur[0].mainFont.bold, !cur[0].mainFont.italic, cur[0].text.count < 80, size >= bodySize * 0.98,
                      !cur[0].text.hasSuffix("."), out.isEmpty || p.spaceBefore > size * 0.6 {
                p.kind = .heading(min(headingSizes.count + 1, 6))
            }
            if lists, case .body = p.kind, let m = listMarker(p.text) {
                p.kind = .listItem(level: min(8, Int(p.indent / 18)), ordered: m.ordered, marker: m.marker)
                p.runs = dropMarker(p.runs, count: m.length)
            }
            out.append(p)
            prevBottom = cur.last!.rect.maxY
            cur = []
        }
        for l in joined {
            guard let last = cur.last else { cur = [l]; continue }
            let size = max(l.mainFont.size, last.mainFont.size)
            let gap = l.rect.minY - last.rect.maxY
            let spacing = cur.count >= 2 ? cur[cur.count - 1].baseline - cur[cur.count - 2].baseline : size * 1.25
            let lineStep = l.baseline - last.baseline
            let differentSize = abs(l.mainFont.size - last.mainFont.size) > 0.6
            let shortLast = last.rect.maxX < regionRight - max(size * 4, width * 0.15)
            let startsList = lists && listMarker(l.text) != nil
            let indentJump = abs(l.rect.minX - last.rect.minX) > size * 1.5 && cur.count >= 2
            let bigGap = gap > size * 0.9 || lineStep > spacing * 1.35 + 1
            if differentSize || bigGap || startsList || (shortLast && !last.text.hasSuffix("-")) || indentJump || last.mainFont.bold != l.mainFont.bold && cur.count == 1 && last.text.count < 80 {
                close()
            }
            cur.append(l)
        }
        close()
        return out
    }

    /// One paragraph from lines: runs joined with spaces (or nothing after a hyphen at a line end), alignment guessed.
    static func paragraph(_ lines: [PageContents.TextLine], width: Double, regionLeft: Double? = nil, regionRight: Double? = nil) -> FlowParagraph {
        var runs: [PageContents.Run] = []
        for (k, l) in lines.enumerated() {
            var lr = l.runs
            if k < lines.count - 1, var last = lr.last {
                if last.text.hasSuffix("-"), let next = lines[k + 1].text.first, next.isLowercase {
                    last.text.removeLast()               // a word broken at the line end
                } else if !last.text.hasSuffix(" ") { last.text += " " }
                lr[lr.count - 1] = last
            }
            runs += lr
        }
        // Neighbouring runs with the same look become one.
        var merged: [PageContents.Run] = []
        for r in runs {
            if var last = merged.last, last.font == r.font, last.hexColor == r.hexColor { last.text += r.text; last.rect = last.rect.union(r.rect); merged[merged.count - 1] = last }
            else { merged.append(r) }
        }
        var p = FlowParagraph(runs: merged)
        p.rect = lines.dropFirst().reduce(lines[0].rect) { $0.union($1.rect) }
        if let left = regionLeft, let right = regionRight, right - left > 40 {
            let lefts = lines.map { $0.rect.minX - left }, rights = lines.map { right - $0.rect.maxX }
            let tol = max(3, lines[0].mainFont.size * 0.5)
            let centred = zip(lefts, rights).allSatisfy { abs($0 - $1) < tol * 2 } && lefts.contains { $0 > tol * 2 }
            if centred { p.alignment = .center }
            else if rights.allSatisfy({ $0 < tol }) && lefts.contains(where: { $0 > tol * 3 }) { p.alignment = .right }
            else if lines.count >= 3, rights.dropLast().allSatisfy({ $0 < tol }), lefts.allSatisfy({ $0 < tol * 3 }) { p.alignment = .justified }
        }
        return p
    }

    static func listMarker(_ text: String) -> (marker: String, ordered: Bool, length: Int)? {
        let t = text.drop(while: { $0 == " " })
        let lead = text.count - t.count
        guard let first = t.first else { return nil }
        if bullets.contains(first), t.dropFirst().first == " " || t.dropFirst().first == "\t" {
            return (String(first), false, lead + 2)
        }
        // 1. 1) (1) a. a) i. iv)
        let scalars = Array(t.prefix(8))
        var k = 0
        var open = false
        if scalars.first == "(" { open = true; k = 1 }
        let startBody = k
        while k < scalars.count, scalars[k].isNumber || (k - startBody < 4 && scalars[k].isLetter && scalars[k].isLowercase && "ivxlc".contains(scalars[k])) || (k == startBody && scalars[k].isLetter) { k += 1 }
        guard k > startBody, k < scalars.count, k - startBody <= 4 else { return nil }
        let body = String(scalars[startBody..<k])
        let close = scalars[k]
        guard close == "." || close == ")" , k + 1 < scalars.count, scalars[k + 1] == " " || scalars[k + 1] == "\t" else { return nil }
        if open && close != ")" { return nil }
        // "a." alone at the start of a sentence would be too eager for words; letters only when one or two long.
        if body.allSatisfy(\.isLetter), body.count > 2, !body.allSatisfy({ "ivxlc".contains($0) }) { return nil }
        return (String(scalars[0...k]), true, lead + k + 2)
    }

    static func dropMarker(_ runs: [PageContents.Run], count: Int) -> [PageContents.Run] {
        var left = count
        var out: [PageContents.Run] = []
        for var r in runs {
            if left > 0 {
                let n = min(left, r.text.count)
                r.text = String(r.text.dropFirst(n)); left -= n
                if r.text.isEmpty { continue }
            }
            out.append(r)
        }
        return out
    }

    /// Paragraphs, tables and pictures in reading order: within the flow, a table or picture goes before the first
    /// paragraph that starts below its top.
    static func mergeInOrder(_ items: [(CGRect, FlowBlock?)], regionsFirst: Bool) -> [FlowBlock] {
        let paras = items.filter { if case .paragraph? = $0.1 { return true }; return false }
        let others = items.filter { if case .paragraph? = $0.1 { return false }; return true }.sorted { $0.0.minY < $1.0.minY }
        var out: [FlowBlock] = []
        var pending = others
        for (rect, b) in paras {
            while let o = pending.first, o.0.minY <= rect.minY + 1 { if let ob = o.1 { out.append(ob) }; pending.removeFirst() }
            if let b { out.append(b) }
        }
        for o in pending { if let ob = o.1 { out.append(ob) } }
        return out
    }
}
