import CoreGraphics
import Foundation

/// One run of text: what a single show operator (Tj, TJ, ', ") paints.
public struct TextRun: Equatable, Sendable {
    /// Index of the show operator in the page's operators.
    public var op: Int
    public var text: String
    /// The operator's string and number items, kept to draw the same glyphs elsewhere.
    public var items: [PDFObject]
    /// Font resource name and its base font ("ABCDEF+Garamond-Bold" → shown as "Garamond-Bold").
    public var font: String
    public var baseFont: String
    public var size: Double
    /// Text matrix × CTM at the start of the run (the size, scaling and rise are applied on top).
    public var start: PDFContent.Matrix
    public var tc = 0.0, tw = 0.0, th = 1.0, rise = 0.0
    public var renderMode = 0
    /// Advance of the whole run in unscaled text space (for taking it out without moving what follows).
    public var advance: Double
    /// Baseline start and end on the page, and the box.
    public var origin: CGPoint
    public var end: CGPoint
    public var bounds: CGRect
    /// Fill colour as RRGGBB (nil when not a plain colour).
    public var fill: String?
    /// The characters can be mapped back to codes of this font (for rewriting text in the same font).
    public var fontSize: Double { size * hypot(start[2], start[3]) }
}

/// Something painted on a page that can be selected and edited (T-A8.122).
public struct PageObject: Identifiable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable { case text, image, path, form, shading }
    public var id: Int
    public var kind: Kind
    public var bounds: CGRect
    /// Operators that paint it: show operators for text; the construction and painting operators of a path; the
    /// Do, BI or sh operator otherwise.
    public var ops: [Int]
    /// Operators that set up the graphics state it was painted in (CTM as one cm, colours, line style, extended
    /// states), for drawing it again elsewhere.
    public var state: [PDFContent.Op]
    public var ctm: PDFContent.Matrix
    /// Text objects: the runs, grouped into lines (indices into `runs`).
    public var runs: [TextRun] = []
    public var lines: [[Int]] = []
    public var fill: String?
    public var stroke: String?
    /// Image or form XObject resource name.
    public var resource: String?
    /// Pixel size of a picture.
    public var pixels: CGSize?
    public var lineWidth = 1.0

    /// The text, one line per line.
    public var text: String { lines.map { l in lineText(l) }.joined(separator: "\n") }
    public func lineText(_ l: [Int]) -> String {
        var s = ""
        var lastEnd: CGFloat?
        for i in l {
            let r = runs[i]
            if let e = lastEnd, r.origin.x - e > CGFloat(r.fontSize) * 0.25, !s.hasSuffix(" "), !r.text.hasPrefix(" ") { s += " " }
            s += r.text
            lastEnd = r.end.x
        }
        return s
    }
    public var fontName: String { runs.first.map { PageObjects.plainFontName($0.baseFont) } ?? "" }
    public var fontSize: Double { runs.first?.fontSize ?? 0 }
}

/// The objects of a page and the operators they come from.
public struct PageModel: Sendable {
    public var page: Int
    public var ops: [PDFContent.Op]
    public var objects: [PageObject]
    public var box: CGRect
    /// Text the page draws with fonts that can't be measured is not offered for editing.
    public var unmeasuredText = 0

    public func objects(in r: CGRect, kinds: Set<PageObject.Kind>? = nil) -> [PageObject] {
        objects.filter { (kinds?.contains($0.kind) ?? true) && $0.bounds.intersects(r) }
    }
    /// The topmost object under a point (text first, then the smallest other object).
    public func object(at p: CGPoint, kinds: Set<PageObject.Kind>? = nil, slop: CGFloat = 2) -> PageObject? {
        let hits = objects.filter { (kinds?.contains($0.kind) ?? true) && $0.bounds.insetBy(dx: -slop, dy: -slop).contains(p) }
        if let t = hits.last(where: { $0.kind == .text }) { return t }
        return hits.min { $0.bounds.width * $0.bounds.height < $1.bounds.width * $1.bounds.height }
    }
}

/// Reads the page's own content into objects (M12). Content inside form XObjects stays one object; annotations are
/// not page content.
public enum PageObjects {
    public static func plainFontName(_ base: String) -> String {
        if let plus = base.firstIndex(of: "+"), base.distance(from: base.startIndex, to: plus) == 6 { return String(base[base.index(after: plus)...]) }
        return base
    }

    struct GState {
        var ctm = PDFContent.identity
        var fillOps: [PDFContent.Op] = [PDFContent.Op("g", [.int(0)])]
        var strokeOps: [PDFContent.Op] = [PDFContent.Op("G", [.int(0)])]
        var fill: String? = "000000"
        var stroke: String? = "000000"
        var line: [String: PDFContent.Op] = [:]
        var extStates: [PDFContent.Op] = []
        var lineWidth = 1.0
        var fontName = "", size = 0.0, tc = 0.0, tw = 0.0, th = 1.0, tl = 0.0, rise = 0.0, mode = 0
        var font: TextFont?
    }

    public static func read(_ f: PDFFile, page i: Int) throws -> PageModel {
        let c = f.cropBox(i)
        let box = CGRect(x: c[0], y: c[1], width: c[2] - c[0], height: c[3] - c[1])
        let ops = PDFContent.tokenize(try f.pageContent(i))
        let res = f.dict(f.pages[i].dict["Resources"])
        let fonts = f.dict(res?["Font"])
        let xobjects = f.dict(res?["XObject"])
        var fontCache: [String: TextFont] = [:]
        var gs = GState(), stack: [GState] = []
        var tm = PDFContent.identity, tlm = PDFContent.identity
        var objects: [PageObject] = []
        var runs: [TextRun] = []
        var unmeasured = 0
        var pathStart: Int?
        var pathPts: [CGPoint] = []
        var cur = CGPoint.zero
        var clipPending = false

        func n(_ o: PDFObject?) -> Double { o?.numberValue ?? 0 }
        func page(_ p: CGPoint, _ m: PDFContent.Matrix) -> CGPoint {
            CGPoint(x: m[0] * p.x + m[2] * p.y + m[4], y: m[1] * p.x + m[3] * p.y + m[5])
        }
        func bounds(_ pts: [CGPoint]) -> CGRect {
            guard let f0 = pts.first else { return .null }
            var r = CGRect(origin: f0, size: .zero)
            for p in pts.dropFirst() { r = r.union(CGRect(origin: p, size: .zero)) }
            return r
        }
        func stateOps() -> [PDFContent.Op] {
            var out = [PDFContent.Op("cm", gs.ctm.map { PageEditor.num($0) })]
            out += gs.extStates
            out += gs.fillOps + gs.strokeOps
            out += gs.line.keys.sorted().compactMap { gs.line[$0] }
            return out
        }
        func colourHex(_ op: PDFContent.Op) -> String? {
            let v = op.operands.compactMap(\.numberValue)
            switch op.name {
            case "g", "G": return v.count == 1 ? hex(v[0], v[0], v[0]) : nil
            case "rg", "RG": return v.count == 3 ? hex(v[0], v[1], v[2]) : nil
            case "k", "K": return v.count == 4 ? hex((1 - v[0]) * (1 - v[3]), (1 - v[1]) * (1 - v[3]), (1 - v[2]) * (1 - v[3])) : nil
            case "sc", "scn", "SC", "SCN":
                if v.count == 1 { return hex(v[0], v[0], v[0]) }
                if v.count == 3 { return hex(v[0], v[1], v[2]) }
                if v.count == 4 { return hex((1 - v[0]) * (1 - v[3]), (1 - v[1]) * (1 - v[3]), (1 - v[2]) * (1 - v[3])) }
                return nil
            default: return nil
            }
        }
        func hex(_ r: Double, _ g: Double, _ b: Double) -> String {
            String(format: "%02X%02X%02X", Int((max(0, min(1, r)) * 255).rounded()), Int((max(0, min(1, g)) * 255).rounded()), Int((max(0, min(1, b)) * 255).rounded()))
        }
        func show(_ items: [PDFObject], op: Int) {
            guard let font = gs.font, font.usable else {
                unmeasured += items.reduce(0) { $0 + ($1.stringData?.count ?? 0) }
                return
            }
            let startTm = tm
            var text = ""
            var adv = 0.0
            for it in items {
                if let s = it.stringData {
                    for g in font.codes(s) {
                        text += font.unicode(g.code)
                        let space = g.single && g.code == 32 ? gs.tw : 0
                        let a = (font.width(g.code) * font.scale * gs.size + gs.tc + space) * gs.th
                        adv += a
                        tm = PDFContent.concat([1, 0, 0, 1, a, 0], tm)
                    }
                } else if let x = it.numberValue {
                    let a = -x / 1000 * gs.size * gs.th
                    adv += a
                    tm = PDFContent.concat([1, 0, 0, 1, a, 0], tm)
                }
            }
            let start = PDFContent.concat(startTm, gs.ctm)
            let trm0 = PDFContent.concat([gs.size * gs.th, 0, 0, gs.size, 0, gs.rise], start)
            let origin = page(.zero, trm0)
            let endM = PDFContent.concat([1, 0, 0, 1, adv, 0], start)
            let end = page(CGPoint(x: 0, y: gs.rise), endM)
            // Box: baseline run with the font's ascent and descent.
            let up = CGPoint(x: trm0[2] * font.ascent, y: trm0[3] * font.ascent)
            let down = CGPoint(x: trm0[2] * font.descent, y: trm0[3] * font.descent)
            let pts = [origin, end].flatMap { [CGPoint(x: $0.x + up.x, y: $0.y + up.y), CGPoint(x: $0.x + down.x, y: $0.y + down.y)] }
            let base = f.dict(fonts?[gs.fontName])?.name("BaseFont") ?? gs.fontName
            runs.append(TextRun(op: op, text: text, items: items, font: gs.fontName, baseFont: base, size: gs.size, start: start,
                                tc: gs.tc, tw: gs.tw, th: gs.th, rise: gs.rise, renderMode: gs.mode, advance: adv,
                                origin: origin, end: end, bounds: bounds(pts), fill: gs.mode == 1 ? gs.stroke : gs.fill))
        }
        func nextLine() { tlm = PDFContent.concat([1, 0, 0, 1, 0, -gs.tl], tlm); tm = tlm }

        for (k, op) in ops.enumerated() {
            let a = op.operands
            switch op.name {
            case "q": stack.append(gs)
            case "Q": if let s = stack.popLast() { gs = s }
            case "cm": if a.count == 6 { gs.ctm = PDFContent.concat(a.map { n($0) }, gs.ctm) }
            case "w": gs.lineWidth = n(a.first); gs.line["w"] = op
            case "J", "j", "M", "d", "ri", "i": gs.line[op.name] = op
            case "gs": gs.extStates.append(op)
            case "cs": gs.fillOps = [op]; gs.fill = nil
            case "CS": gs.strokeOps = [op]; gs.stroke = nil
            case "g", "rg", "k": gs.fillOps = [op]; gs.fill = colourHex(op)
            case "G", "RG", "K": gs.strokeOps = [op]; gs.stroke = colourHex(op)
            case "sc", "scn": gs.fillOps = Array(gs.fillOps.prefix { $0.name == "cs" }) + [op]; gs.fill = a.last?.nameValue == nil ? colourHex(op) : nil
            case "SC", "SCN": gs.strokeOps = Array(gs.strokeOps.prefix { $0.name == "CS" }) + [op]; gs.stroke = a.last?.nameValue == nil ? colourHex(op) : nil
            case "BT": tm = PDFContent.identity; tlm = PDFContent.identity
            case "Tf":
                gs.fontName = a.first?.nameValue ?? ""; gs.size = n(a.last)
                if let c = fontCache[gs.fontName] { gs.font = c } else {
                    let t = TextFont(f, fonts?[gs.fontName]); fontCache[gs.fontName] = t; gs.font = t
                }
            case "Tc": gs.tc = n(a.first)
            case "Tw": gs.tw = n(a.first)
            case "Tz": gs.th = n(a.first) / 100
            case "TL": gs.tl = n(a.first)
            case "Ts": gs.rise = n(a.first)
            case "Tr": gs.mode = Int(n(a.first))
            case "Td": tlm = PDFContent.concat([1, 0, 0, 1, n(a.first), n(a.last)], tlm); tm = tlm
            case "TD": gs.tl = -n(a.last); tlm = PDFContent.concat([1, 0, 0, 1, n(a.first), n(a.last)], tlm); tm = tlm
            case "Tm": if a.count == 6 { tlm = a.map { n($0) }; tm = tlm }
            case "T*": nextLine()
            case "Tj": show(a, op: k)
            case "TJ": show(a.first?.arrayValue ?? [], op: k)
            case "'": nextLine(); show(a, op: k)
            case "\"":
                if a.count == 3 { gs.tw = n(a[0]); gs.tc = n(a[1]) }
                nextLine(); show(a.count == 3 ? [a[2]] : [], op: k)
            case "m":
                if pathStart == nil { pathStart = k; pathPts = [] }
                cur = CGPoint(x: n(a.first), y: n(a.last)); pathPts.append(page(cur, gs.ctm))
            case "l":
                if pathStart == nil { pathStart = k; pathPts = [] }
                cur = CGPoint(x: n(a.first), y: n(a.last)); pathPts.append(page(cur, gs.ctm))
            case "c", "v", "y":
                if pathStart == nil { pathStart = k; pathPts = [] }
                var i = 0
                while i + 1 < a.count { pathPts.append(page(CGPoint(x: n(a[i]), y: n(a[i + 1])), gs.ctm)); i += 2 }
                if a.count >= 2 { cur = CGPoint(x: n(a[a.count - 2]), y: n(a[a.count - 1])) }
            case "re":
                if pathStart == nil { pathStart = k; pathPts = [] }
                if a.count == 4 {
                    let x = n(a[0]), y = n(a[1]), w = n(a[2]), h = n(a[3])
                    for p in [CGPoint(x: x, y: y), CGPoint(x: x + w, y: y), CGPoint(x: x + w, y: y + h), CGPoint(x: x, y: y + h)] { pathPts.append(page(p, gs.ctm)) }
                }
            case "h": break
            case "W", "W*": clipPending = true
            case "S", "s", "f", "F", "f*", "B", "B*", "b", "b*", "n":
                defer { pathStart = nil; pathPts = []; clipPending = false }
                guard let s = pathStart, op.name != "n" else { continue }
                let strokes = ["S", "s", "B", "B*", "b", "b*"].contains(op.name)
                let fills = !["S", "s"].contains(op.name)
                var r = bounds(pathPts)
                if strokes { let w = max(gs.lineWidth, 0.5) * hypot(gs.ctm[0], gs.ctm[1]); r = r.insetBy(dx: -w / 2, dy: -w / 2) }
                guard !r.isNull else { continue }
                var o = PageObject(id: 0, kind: .path, bounds: r, ops: Array(s...k), state: stateOps(), ctm: gs.ctm)
                o.fill = fills ? gs.fill : nil; o.stroke = strokes ? gs.stroke : nil; o.lineWidth = gs.lineWidth
                _ = clipPending
                objects.append(o)
            case "Do":
                guard let name = a.first?.nameValue, let x = f.dict(xobjects?[name]) else { continue }
                let sub = x.name("Subtype")
                if sub == "Image" {
                    let corners = [CGPoint(x: 0, y: 0), CGPoint(x: 1, y: 0), CGPoint(x: 1, y: 1), CGPoint(x: 0, y: 1)].map { page($0, gs.ctm) }
                    var o = PageObject(id: 0, kind: .image, bounds: bounds(corners), ops: [k], state: stateOps(), ctm: gs.ctm)
                    o.resource = name
                    o.pixels = CGSize(width: x.int("Width") ?? 0, height: x.int("Height") ?? 0)
                    objects.append(o)
                } else if sub == "Form" {
                    let bb = f.array(x["BBox"])?.compactMap { f.resolve($0).numberValue } ?? [0, 0, 0, 0]
                    let fm = f.array(x["Matrix"])?.compactMap { f.resolve($0).numberValue } ?? PDFContent.identity
                    let m = PDFContent.concat(fm.count == 6 ? fm : PDFContent.identity, gs.ctm)
                    guard bb.count == 4 else { continue }
                    let corners = [CGPoint(x: bb[0], y: bb[1]), CGPoint(x: bb[2], y: bb[1]), CGPoint(x: bb[2], y: bb[3]), CGPoint(x: bb[0], y: bb[3])].map { page($0, m) }
                    var o = PageObject(id: 0, kind: .form, bounds: bounds(corners).intersection(box.insetBy(dx: -box.width, dy: -box.height)), ops: [k], state: stateOps(), ctm: gs.ctm)
                    o.resource = name
                    o.fill = gs.fill
                    objects.append(o)
                }
            case "BI":
                let corners = [CGPoint(x: 0, y: 0), CGPoint(x: 1, y: 0), CGPoint(x: 1, y: 1), CGPoint(x: 0, y: 1)].map { page($0, gs.ctm) }
                var o = PageObject(id: 0, kind: .image, bounds: bounds(corners), ops: [k], state: stateOps(), ctm: gs.ctm)
                if let d = a.first?.dictValue { o.pixels = CGSize(width: d.int("W") ?? d.int("Width") ?? 0, height: d.int("H") ?? d.int("Height") ?? 0) }
                objects.append(o)
            case "sh":
                objects.append(PageObject(id: 0, kind: .shading, bounds: box, ops: [k], state: stateOps(), ctm: gs.ctm))
            default: break
            }
        }
        // Text: runs → lines → paragraphs.
        objects += paragraphs(runs, stateFor: { _ in [] })
        objects.sort { ($0.ops.first ?? 0) < ($1.ops.first ?? 0) }
        for k in objects.indices { objects[k].id = k }
        return PageModel(page: i, ops: ops, objects: objects, box: box, unmeasuredText: unmeasured)
    }

    /// Groups runs into lines (same baseline direction and height, touching) and lines into paragraphs (evenly
    /// spaced, aligned lines of the same size) (T-A8.104, T-A8.105).
    static func paragraphs(_ runs: [TextRun], stateFor: (TextRun) -> [PDFContent.Op]) -> [PageObject] {
        let visible = runs.enumerated().filter { !$0.element.text.trimmingCharacters(in: .whitespaces).isEmpty && $0.element.renderMode != 3 }
        // Lines in drawing order.
        var lines: [[Int]] = []
        for (i, r) in visible {
            if let last = lines.last?.last {
                let p = runs[last]
                let sameLine = abs(p.origin.y - r.origin.y) < CGFloat(max(p.fontSize, r.fontSize)) * 0.3
                    && r.origin.x >= p.origin.x - 1 && r.origin.x - p.end.x < CGFloat(max(p.fontSize, r.fontSize)) * 3
                    && abs(p.start[1]) < 1e-6 && abs(r.start[1]) < 1e-6
                if sameLine { lines[lines.count - 1].append(i); continue }
            }
            lines.append([i])
        }
        // Paragraphs.
        var paras: [[[Int]]] = []
        for l in lines {
            let first = runs[l[0]]
            if let prev = paras.last?.last, let pf = paras.last?.first {
                let p0 = runs[prev[0]]
                let size = CGFloat(first.fontSize), psize = CGFloat(p0.fontSize)
                let gap = p0.origin.y - first.origin.y
                let left = abs(first.origin.x - runs[pf[0]].origin.x)
                // Spacing like the paragraph's own (when it has two lines already).
                var even = true
                if let lines2 = paras.last, lines2.count >= 2 {
                    let g0 = runs[lines2[lines2.count - 2][0]].origin.y - p0.origin.y
                    even = abs(gap - g0) < size * 0.35
                }
                if abs(size - psize) < size * 0.2, gap > size * 0.6, gap < size * 1.9, left < size * 1.5 || (abs(p0.origin.x - first.origin.x) < size * 1.5), even {
                    paras[paras.count - 1].append(l); continue
                }
            }
            paras.append([l])
        }
        return paras.map { p in
            let ids = p.flatMap { $0 }
            let local = ids.map { runs[$0] }
            var map: [Int: Int] = [:]
            for (n, i) in ids.enumerated() { map[i] = n }
            var o = PageObject(id: 0, kind: .text, bounds: local.reduce(CGRect.null) { $0.union($1.bounds) }, ops: local.map(\.op),
                               state: [], ctm: PDFContent.identity)
            o.runs = local
            o.lines = p.map { $0.map { map[$0]! } }
            o.fill = local.first?.fill
            return o
        }
    }
}

/// A font as text editing needs it: codes, widths and the characters they stand for.
struct TextFont {
    var measure: RedactFont
    var toUnicode: [Int: String] = [:]
    var usable: Bool { measure.usable }
    var scale: Double { measure.scale }
    var ascent: Double { measure.ascent }
    var descent: Double { measure.descent }
    /// Characters → codes, for writing new text in this font (only characters it has glyphs for).
    var reverse: [String: Int] = [:]
    var composite: Bool { measure.composite }

    init(_ f: PDFFile, _ obj: PDFObject?) {
        measure = RedactFont(f, obj)
        guard let d = f.dict(obj) else { return }
        if d["ToUnicode"] != nil, let data = try? f.streamData(f.resolve(d["ToUnicode"])) {
            toUnicode = TextFont.parseToUnicode(String(decoding: data, as: UTF8.self))
        }
        if toUnicode.isEmpty, d.name("Subtype") != "Type0" {
            let base = d.name("BaseFont") ?? ""
            for (code, u) in FontEmbedding.Encoding.unicodes(f, d["Encoding"], symbolic: base.contains("Symbol") || base.contains("Dingbat")) {
                if let sc = Unicode.Scalar(u) { toUnicode[Int(code)] = String(Character(sc)) }
            }
        }
        for (code, s) in toUnicode where reverse[s] == nil && measure.width(code) > 0 || (s == " " && reverse[s] == nil) { reverse[s] = code }
    }

    func codes(_ s: Data) -> [(code: Int, bytes: Data, single: Bool)] { measure.codes(s) }
    func width(_ code: Int) -> Double { measure.width(code) }
    func unicode(_ code: Int) -> String {
        if let s = toUnicode[code] { return s }
        if !composite, let sc = Unicode.Scalar(code), code >= 32 { return String(Character(sc)) }
        return ""
    }

    /// Codes for a string, or nil when a character has no glyph in this font.
    func encode(_ s: String) -> Data? {
        var out = Data()
        for ch in s {
            guard let c = reverse[String(ch)] else { return nil }
            if composite { out.append(UInt8(c >> 8 & 0xFF)); out.append(UInt8(c & 0xFF)) } else { out.append(UInt8(c & 0xFF)) }
        }
        return out
    }

    static func parseToUnicode(_ text: String) -> [Int: String] {
        var out: [Int: String] = [:]
        func hexInt(_ s: Substring) -> Int? { Int(s, radix: 16) }
        func utf16(_ s: Substring) -> String {
            var units: [UInt16] = []
            var i = s.startIndex
            while s.distance(from: i, to: s.endIndex) >= 4 {
                let j = s.index(i, offsetBy: 4)
                if let v = UInt16(s[i..<j], radix: 16) { units.append(v) }
                i = j
            }
            return String(decoding: units, as: UTF16.self)
        }
        let scanner = text
        // bfchar blocks.
        for block in scanner.components(separatedBy: "beginbfchar").dropFirst() {
            let body = block.components(separatedBy: "endbfchar").first ?? ""
            // Only what lies between < and > (the text before the first < is not a code).
            let hexes = body.split(separator: "<", omittingEmptySubsequences: false).dropFirst().compactMap { $0.contains(">") ? $0.split(separator: ">", omittingEmptySubsequences: false).first : nil }
            var k = 0
            while k + 1 < hexes.count {
                if let c = hexInt(hexes[k]) { out[c] = utf16(hexes[k + 1]) }
                k += 2
            }
        }
        // bfrange blocks: <lo> <hi> <dst> or <lo> <hi> [<d1> <d2> …].
        for block in scanner.components(separatedBy: "beginbfrange").dropFirst() {
            let body = block.components(separatedBy: "endbfrange").first ?? ""
            // Tokens: hex strings and brackets.
            var tokens: [Substring] = []
            var i = body.startIndex
            while i < body.endIndex {
                let ch = body[i]
                if ch == "<", let e = body[i...].firstIndex(of: ">") { tokens.append(body[body.index(after: i)..<e]); i = body.index(after: e); continue }
                if ch == "[" || ch == "]" { tokens.append(body[i...i]) }
                i = body.index(after: i)
            }
            var k = 0
            while k + 2 < tokens.count {
                guard let lo = hexInt(tokens[k]), let hi = hexInt(tokens[k + 1]), hi >= lo, hi - lo < 65536 else { k += 1; continue }
                if tokens[k + 2] == "[" {
                    var j = k + 3, n = 0
                    while j < tokens.count, tokens[j] != "]" { if lo + n <= hi { out[lo + n] = utf16(tokens[j]) }; n += 1; j += 1 }
                    k = j + 1
                } else {
                    let base = Array(utf16(tokens[k + 2]).utf16)
                    if let last = base.last {
                        for c in lo...hi { var u = base; u[u.count - 1] = last &+ UInt16(c - lo); out[c] = String(decoding: u, as: UTF16.self) }
                    }
                    k += 3
                }
            }
        }
        return out
    }
}
