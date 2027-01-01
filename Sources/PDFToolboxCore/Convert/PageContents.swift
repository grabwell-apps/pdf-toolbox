import Foundation
import AppKit
import PDFKit

/// What a page shows, in the terms converters need: lines of text with their fonts and colours, straight rules and
/// filled boxes (table borders and shading), and pictures. Coordinates are points on the page as shown (rotation and
/// crop applied), with the origin at the top left and y growing downwards.
public struct PageContents {
    public var width: Double, height: Double
    public var lines: [TextLine] = []
    public var rules: [Rule] = []
    public var fills: [Fill] = []
    public var images: [PlacedImage] = []

    public struct Font: Equatable, Hashable {
        /// The family as Office apps know it ("Times New Roman"), from the PDF's font name.
        public var family: String
        public var size: Double
        public var bold: Bool
        public var italic: Bool
        public var monospaced: Bool
    }

    public struct Run: Equatable {
        public var text: String
        public var rect: CGRect
        public var font: Font
        /// sRGB, 0…1.
        public var color: (r: Double, g: Double, b: Double)
        public static func == (a: Run, b: Run) -> Bool { a.text == b.text && a.rect == b.rect && a.font == b.font && a.color == b.color }
        public var hexColor: String { String(format: "%02X%02X%02X", Int((color.r * 255).rounded()), Int((color.g * 255).rounded()), Int((color.b * 255).rounded())) }
    }

    public struct TextLine: Equatable {
        public var runs: [Run]
        public var rect: CGRect
        /// Distance from the top of the page to the baseline.
        public var baseline: Double
        public var text: String { runs.map(\.text).joined() }
        /// The most used font on the line.
        public var mainFont: Font {
            var count: [Font: Int] = [:]
            for r in runs { count[r.font, default: 0] += r.text.count }
            return count.max { $0.value < $1.value }?.key ?? runs.first?.font ?? Font(family: "Helvetica", size: 12, bold: false, italic: false, monospaced: false)
        }
    }

    public struct Rule: Equatable {
        public var from: CGPoint, to: CGPoint
        public var width: Double
        public var horizontal: Bool { abs(from.y - to.y) <= 0.5 }
        public var vertical: Bool { abs(from.x - to.x) <= 0.5 }
    }

    public struct Fill: Equatable {
        public var rect: CGRect
        public var color: (r: Double, g: Double, b: Double)
        public static func == (a: Fill, b: Fill) -> Bool { a.rect == b.rect && a.color == b.color }
    }

    public struct PlacedImage {
        public var rect: CGRect
        /// The picture as a file (JPEG passed through when it can be, else PNG), or nil when only rendering can show it.
        public var data: Data?
        public var isJPEG: Bool
        public var pixelWidth: Int, pixelHeight: Int
    }
}

public enum PageContentsReader {
    /// Reads one page. `file` gives the graphics; `page` (PDFKit) gives the text.
    public static func read(_ f: PDFFile, page i: Int, pdfPage: PDFPage?, images wantImages: Bool = true) -> PageContents {
        let crop = f.cropBox(i), rot = f.rotation(i)
        let cw = crop[2] - crop[0], ch = crop[3] - crop[1]
        let (w, h) = rot == 90 || rot == 270 ? (ch, cw) : (cw, ch)
        var layout = PageContents(width: w, height: h)
        // Page space → shown page, origin top left.
        func show(_ x: Double, _ y: Double) -> CGPoint {
            let px = x - crop[0], py = y - crop[1]
            switch rot {
            case 90: return CGPoint(x: py, y: px)
            case 180: return CGPoint(x: cw - px, y: py)
            case 270: return CGPoint(x: ch - py, y: cw - px)
            default: return CGPoint(x: px, y: ch - py)
            }
        }
        func showRect(_ r: CGRect) -> CGRect {
            let a = show(r.minX, r.minY), b = show(r.maxX, r.maxY)
            return CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y))
        }
        if let p = pdfPage { layout.lines = textLines(p, showRect) }
        graphics(f, page: i, show: show, into: &layout, images: wantImages)
        return layout
    }

    // MARK: text (PDFKit reads every font encoding for us)

    static func textLines(_ page: PDFPage, _ showRect: (CGRect) -> CGRect) -> [PageContents.TextLine] {
        // Boxes come from page.string's characters; the attributed string can differ by inserted spaces and line
        // breaks, so its attributes are matched to page.string character by character.
        guard let plain = page.string, !plain.isEmpty else { return [] }
        let ps = plain as NSString
        let attr = page.attributedString
        let astr = (attr?.string ?? "") as NSString
        var attrAt = [Int](repeating: -1, count: ps.length)
        var j = 0, lastGood = -1
        let spaceSet = CharacterSet.whitespacesAndNewlines
        for k in 0..<ps.length {
            let c = ps.character(at: k)
            if let u = UnicodeScalar(c), spaceSet.contains(u) { attrAt[k] = lastGood; continue }
            var jj = j
            while jj < astr.length, jj - j < 64, astr.character(at: jj) != c { jj += 1 }
            if jj < astr.length, astr.character(at: jj) == c { attrAt[k] = jj; lastGood = jj; j = jj + 1 } else { attrAt[k] = lastGood }
        }
        var fontCache: [Int: (PageContents.Font, (r: Double, g: Double, b: Double))] = [:]
        func look(_ k: Int) -> (PageContents.Font, (r: Double, g: Double, b: Double)) {
            let i = attrAt[k]
            guard let attr, i >= 0, i < attr.length else { return (PageContents.Font(family: "Helvetica", size: 12, bold: false, italic: false, monospaced: false), (0, 0, 0)) }
            var range = NSRange()
            let attrs = attr.attributes(at: i, effectiveRange: &range)
            if let c = fontCache[range.location] { return c }
            let v = (Self.font(attrs), Self.color(attrs))
            fontCache[range.location] = v
            return v
        }

        var lines: [PageContents.TextLine] = []
        var runs: [PageContents.Run] = []
        var text = "", rect = CGRect.null
        var curLook: (PageContents.Font, (r: Double, g: Double, b: Double))?
        var pendingSpace = false
        func flushRun() {
            if let l = curLook, !text.isEmpty, !rect.isNull { runs.append(PageContents.Run(text: text, rect: rect, font: l.0, color: l.1)) }
            text = ""; rect = .null; curLook = nil
        }
        func endLine() {
            flushRun()
            pendingSpace = false
            guard !runs.isEmpty else { return }
            let r = runs.dropFirst().reduce(runs[0].rect) { $0.union($1.rect) }
            let base = runs.map { $0.rect.maxY - $0.font.size * 0.22 }.max() ?? r.maxY
            lines.append(PageContents.TextLine(runs: runs, rect: r, baseline: base))
            runs = []
        }
        var lastRect = CGRect.null
        var k = 0
        while k < ps.length {
            let range = ps.rangeOfComposedCharacterSequence(at: k)
            let ch = ps.substring(with: range)
            k = range.location + range.length
            if ch == "\n" || ch == "\r" || ch == "\u{2028}" || ch == "\r\n" { endLine(); lastRect = .null; continue }
            // characterBounds(at:) skips line breaks in its numbering; a selection of the character doesn't.
            let b = page.selection(for: range)?.bounds(for: page) ?? .zero
            if ch.trimmingCharacters(in: .whitespaces).isEmpty || b.isEmpty || b.width.isNaN {
                // Spaces (PDFKit's own or the file's) are kept as one space between words.
                if !lastRect.isNull { pendingSpace = true }
                continue
            }
            let r = showRect(b)
            let l = look(range.location)
            if !lastRect.isNull {
                let size = max(l.0.size, 4)
                let sameLine = abs(r.midY - lastRect.midY) <= max(r.height, lastRect.height) * 0.6
                let gap = r.minX - lastRect.maxX
                // A big jump down, back, or far across starts a new line (columns, table cells, separate items).
                if !sameLine || gap < -size * 0.5 || gap > size * 2.2 { endLine() }
                else if pendingSpace || gap > size * 0.25 {
                    if let cl = curLook, cl.0 == l.0, cl.1 == l.1 { text += " " } else if !text.isEmpty { text += " " } else if var last = runs.popLast() { last.text += " "; runs.append(last) }
                }
            }
            pendingSpace = false
            if let cl = curLook, !(cl.0 == l.0 && cl.1 == l.1) { flushRun() }
            if curLook == nil { curLook = l }
            text += ch
            rect = rect.isNull ? r : rect.union(r)
            lastRect = r
        }
        endLine()
        return lines
    }

    static func font(_ attrs: [NSAttributedString.Key: Any]) -> PageContents.Font {
        let f = attrs[.font] as? NSFont
        let name = f?.fontName ?? "Helvetica"
        let traits = f?.fontDescriptor.symbolicTraits ?? []
        let lower = name.lowercased()
        let bold = traits.contains(.bold) || lower.contains("bold") || lower.contains("black") || lower.contains("heavy") || lower.contains("semibold")
        let italic = traits.contains(.italic) || lower.contains("italic") || lower.contains("oblique")
        let mono = traits.contains(.monoSpace) || lower.contains("courier") || lower.contains("mono")
        return PageContents.Font(family: FontNames.family(postScriptName: name, familyHint: f?.familyName), size: Double(f?.pointSize ?? 12),
                               bold: bold, italic: italic, monospaced: mono)
    }

    static func color(_ attrs: [NSAttributedString.Key: Any]) -> (r: Double, g: Double, b: Double) {
        if let c = (attrs[.foregroundColor] as? NSColor)?.usingColorSpace(.sRGB) { return (Double(c.redComponent), Double(c.greenComponent), Double(c.blueComponent)) }
        return (0, 0, 0)
    }

    // MARK: graphics (our own reading of the content)

    static func graphics(_ f: PDFFile, page i: Int, show: (Double, Double) -> CGPoint, into layout: inout PageContents, images wantImages: Bool) {
        guard let content = try? f.pageContent(i) else { return }
        var rules: [PageContents.Rule] = [], fills: [PageContents.Fill] = [], images: [PageContents.PlacedImage] = []
        var seenImages: [Int: (Data?, Bool, Int, Int)] = [:]

        struct State { var ctm = PDFContent.identity; var lineWidth = 1.0; var fill: (Double, Double, Double) = (0, 0, 0); var stroke: (Double, Double, Double) = (0, 0, 0); var fillSpace = 1; var strokeSpace = 1 }
        enum Seg { case move(Double, Double), line(Double, Double), curve(Double, Double), close, rect(Double, Double, Double, Double) }

        func colour(_ v: [Double], comps: Int) -> (Double, Double, Double) {
            switch (comps, v.count) {
            case (1, 1...): return (v[0], v[0], v[0])
            case (3, 3...): return (v[0], v[1], v[2])
            case (4, 4...): return ((1 - v[0]) * (1 - v[3]), (1 - v[1]) * (1 - v[3]), (1 - v[2]) * (1 - v[3]))
            default: return (0, 0, 0)
            }
        }
        func comps(_ name: String?, _ resources: PDFDict?) -> Int {
            guard let name else { return 1 }
            switch name {
            case "DeviceGray", "G", "CalGray": return 1
            case "DeviceRGB", "RGB", "CalRGB": return 3
            case "DeviceCMYK", "CMYK": return 4
            default:
                if let cs = f.dict(resources?["ColorSpace"])?[name] { return PDFOptimizer.components(f, cs) ?? 0 }
                return 0
            }
        }

        func run(_ data: Data, resources: PDFDict?, ctm start: PDFContent.Matrix, depth: Int, visiting: Set<Int>) {
            guard depth < 10 else { return }
            var g = State(); g.ctm = start
            var saved: [State] = []
            var path: [Seg] = []
            let xobjects = f.dict(resources?["XObject"])
            func pt(_ x: Double, _ y: Double) -> CGPoint {
                let m = g.ctm
                return show(x * m[0] + y * m[2] + m[4], x * m[1] + y * m[3] + m[5])
            }
            func scaleOf(_ m: PDFContent.Matrix) -> Double { ((m[0] * m[0] + m[1] * m[1]).squareRoot() + (m[2] * m[2] + m[3] * m[3]).squareRoot()) / 2 }
            func paint(stroke: Bool, fill: Bool) {
                defer { path = [] }
                let lw = max(0.1, g.lineWidth * scaleOf(g.ctm))
                var cur = CGPoint.zero, startPt = CGPoint.zero
                var lastUser: (Double, Double) = (0, 0)
                for s in path {
                    switch s {
                    case .rect(let x, let y, let w, let h):
                        let a = pt(x, y), b = pt(x + w, y + h), c = pt(x + w, y), d = pt(x, y + h)
                        let xs = [a.x, b.x, c.x, d.x], ys = [a.y, b.y, c.y, d.y]
                        let r = CGRect(x: xs.min()!, y: ys.min()!, width: xs.max()! - xs.min()!, height: ys.max()! - ys.min()!)
                        let axisAligned = abs(a.x - d.x) < 0.5 || abs(a.y - d.y) < 0.5
                        guard axisAligned else { continue }
                        if fill {
                            // Thin filled boxes are drawn rules (many PDFs draw table borders that way).
                            if r.height <= 2.5, r.width > r.height * 3 { rules.append(.init(from: CGPoint(x: r.minX, y: r.midY), to: CGPoint(x: r.maxX, y: r.midY), width: r.height)) }
                            else if r.width <= 2.5, r.height > r.width * 3 { rules.append(.init(from: CGPoint(x: r.midX, y: r.minY), to: CGPoint(x: r.midX, y: r.maxY), width: r.width)) }
                            else if r.width > 1, r.height > 1 { fills.append(.init(rect: r, color: g.fill)) }
                        }
                        if stroke {
                            rules.append(.init(from: CGPoint(x: r.minX, y: r.minY), to: CGPoint(x: r.maxX, y: r.minY), width: lw))
                            rules.append(.init(from: CGPoint(x: r.minX, y: r.maxY), to: CGPoint(x: r.maxX, y: r.maxY), width: lw))
                            rules.append(.init(from: CGPoint(x: r.minX, y: r.minY), to: CGPoint(x: r.minX, y: r.maxY), width: lw))
                            rules.append(.init(from: CGPoint(x: r.maxX, y: r.minY), to: CGPoint(x: r.maxX, y: r.maxY), width: lw))
                        }
                    case .move(let x, let y): cur = pt(x, y); startPt = cur; lastUser = (x, y)
                    case .line(let x, let y):
                        let p = pt(x, y)
                        if stroke, abs(p.x - cur.x) < 0.5 || abs(p.y - cur.y) < 0.5, hypot(p.x - cur.x, p.y - cur.y) > 1 {
                            rules.append(.init(from: CGPoint(x: min(cur.x, p.x), y: min(cur.y, p.y)), to: CGPoint(x: max(cur.x, p.x), y: max(cur.y, p.y)), width: lw))
                        }
                        cur = p; lastUser = (x, y)
                    case .curve(let x, let y): cur = pt(x, y); lastUser = (x, y)
                    case .close:
                        if stroke, (abs(startPt.x - cur.x) < 0.5 || abs(startPt.y - cur.y) < 0.5), hypot(startPt.x - cur.x, startPt.y - cur.y) > 1 {
                            rules.append(.init(from: CGPoint(x: min(cur.x, startPt.x), y: min(cur.y, startPt.y)), to: CGPoint(x: max(cur.x, startPt.x), y: max(cur.y, startPt.y)), width: lw))
                        }
                        cur = startPt
                    }
                }
                _ = lastUser
                // A filled closed path of four axis-aligned lines is a box too.
                if fill, !path.contains(where: { if case .rect = $0 { return true }; return false }) {
                    let pts: [CGPoint] = path.compactMap { s in
                        switch s { case .move(let x, let y), .line(let x, let y): return pt(x, y); default: return nil }
                    }
                    if pts.count >= 4, pts.count <= 5, !path.contains(where: { if case .curve = $0 { return true }; return false }) {
                        let xs = Set(pts.map { ($0.x * 2).rounded() }), ys = Set(pts.map { ($0.y * 2).rounded() })
                        if xs.count == 2, ys.count == 2 {
                            let r = CGRect(x: pts.map(\.x).min()!, y: pts.map(\.y).min()!, width: pts.map(\.x).max()! - pts.map(\.x).min()!, height: pts.map(\.y).max()! - pts.map(\.y).min()!)
                            if r.height <= 2.5, r.width > r.height * 3 { rules.append(.init(from: CGPoint(x: r.minX, y: r.midY), to: CGPoint(x: r.maxX, y: r.midY), width: r.height)) }
                            else if r.width <= 2.5, r.height > r.width * 3 { rules.append(.init(from: CGPoint(x: r.midX, y: r.minY), to: CGPoint(x: r.midX, y: r.maxY), width: r.width)) }
                            else if r.width > 1, r.height > 1 { fills.append(.init(rect: r, color: g.fill)) }
                        }
                    }
                }
            }
            func placeImage(_ d: PDFDict, raw: () -> Data?, key: Int?) {
                let corners = [pt(0, 0), pt(1, 0), pt(0, 1), pt(1, 1)]
                let xs = corners.map(\.x), ys = corners.map(\.y)
                let r = CGRect(x: xs.min()!, y: ys.min()!, width: xs.max()! - xs.min()!, height: ys.max()! - ys.min()!)
                guard r.width > 2, r.height > 2 else { return }
                let pw = d.int("Width") ?? 0, ph = d.int("Height") ?? 0
                var entry: (Data?, Bool, Int, Int) = (nil, false, pw, ph)
                if let key, let e = seenImages[key] { entry = e } else if wantImages, let bytes = raw() {
                    entry = imageFile(f, d, bytes) ?? (nil, false, pw, ph)
                    if let key { seenImages[key] = entry }
                }
                images.append(.init(rect: r, data: entry.0, isJPEG: entry.1, pixelWidth: entry.2, pixelHeight: entry.3))
            }
            for op in PDFContent.tokenize(data) {
                let n = op.operands.compactMap(\.numberValue)
                switch op.name {
                case "q": saved.append(g)
                case "Q": if let s = saved.popLast() { g = s }
                case "cm": if let m = PDFContent.matrix(op.operands) { g.ctm = PDFContent.concat(m, g.ctm) }
                case "w": if let v = n.first { g.lineWidth = v }
                case "g": g.fill = colour(n, comps: 1); g.fillSpace = 1
                case "G": g.stroke = colour(n, comps: 1); g.strokeSpace = 1
                case "rg": g.fill = colour(n, comps: 3); g.fillSpace = 3
                case "RG": g.stroke = colour(n, comps: 3); g.strokeSpace = 3
                case "k": g.fill = colour(n, comps: 4); g.fillSpace = 4
                case "K": g.stroke = colour(n, comps: 4); g.strokeSpace = 4
                case "cs": g.fillSpace = comps(op.operands.first?.nameValue, resources)
                case "CS": g.strokeSpace = comps(op.operands.first?.nameValue, resources)
                case "sc", "scn": if g.fillSpace > 0, n.count >= g.fillSpace { g.fill = colour(n, comps: g.fillSpace) }
                case "SC", "SCN": if g.strokeSpace > 0, n.count >= g.strokeSpace { g.stroke = colour(n, comps: g.strokeSpace) }
                case "m": if n.count >= 2 { path.append(.move(n[0], n[1])) }
                case "l": if n.count >= 2 { path.append(.line(n[0], n[1])) }
                case "c": if n.count >= 6 { path.append(.curve(n[4], n[5])) }
                case "v", "y": if n.count >= 4 { path.append(.curve(n[2], n[3])) }
                case "h": path.append(.close)
                case "re": if n.count >= 4 { path.append(.rect(n[0], n[1], n[2], n[3])) }
                case "S": paint(stroke: true, fill: false)
                case "s": path.append(.close); paint(stroke: true, fill: false)
                case "f", "F", "f*": paint(stroke: false, fill: true)
                case "B", "B*": paint(stroke: true, fill: true)
                case "b", "b*": path.append(.close); paint(stroke: true, fill: true)
                case "n": path = []
                case "Do":
                    guard let name = op.operands.first?.nameValue, let ref = xobjects?[name]?.refValue, case .stream(let d, let stored) = f.object(ref) else { continue }
                    switch d.name("Subtype") {
                    case "Image": placeImage(d, raw: { stored }, key: ref.num)
                    case "Form":
                        guard !visiting.contains(ref.num), let sub = try? f.streamData(ref: ref) else { continue }
                        let m = f.resolve(d["Matrix"]).arrayValue.flatMap { PDFContent.matrix($0) } ?? PDFContent.identity
                        run(sub, resources: f.dict(d["Resources"]) ?? resources, ctm: PDFContent.concat(m, g.ctm), depth: depth + 1, visiting: visiting.union([ref.num]))
                    default: break
                    }
                case "BI":
                    guard op.operands.count == 2, let d = op.operands[0].dictValue, case .string(let bytes, _) = op.operands[1] else { continue }
                    placeImage(PDFLayoutInline.expand(d), raw: { bytes }, key: nil)
                default: break
                }
            }
        }
        run(content, resources: f.dict(f.pages[i].dict["Resources"]), ctm: PDFContent.identity, depth: 0, visiting: [])
        layout.rules = rules; layout.fills = fills; layout.images = images
    }

    /// A picture as a file: JPEG data passed through for grey and RGB JPEGs, else decoded and written as PNG.
    static func imageFile(_ f: PDFFile, _ d: PDFDict, _ raw: Data) -> (Data?, Bool, Int, Int)? {
        let w = d.int("Width") ?? 0, h = d.int("Height") ?? 0
        let filters = f.resolve(d["Filter"])
        let names: [String] = filters.nameValue.map { [$0] } ?? (filters.arrayValue ?? []).compactMap(\.nameValue)
        if names == ["DCTDecode"] || names == ["DCT"], let k = PDFOptimizer.components(f, d["ColorSpace"]), k != 4, d["SMask"] == nil {
            return (raw, true, w, h)
        }
        guard let (px, _) = PDFOptimizer.decodePixels(f, d, raw, isMask: false), let img = PDFOptimizer.cgImage(px) else { return nil }
        let rep = NSBitmapImageRep(cgImage: img)
        return (rep.representation(using: .png, properties: [:]), false, w, h)
    }
}

/// Inline image keys come abbreviated (W, H, CS, BPC, F…); converters want the full names.
enum PDFLayoutInline {
    static func expand(_ d: PDFDict) -> PDFDict {
        let keys = ["W": "Width", "H": "Height", "CS": "ColorSpace", "BPC": "BitsPerComponent", "F": "Filter", "DP": "DecodeParms", "IM": "ImageMask", "D": "Decode", "I": "Interpolate"]
        let names = ["G": "DeviceGray", "RGB": "DeviceRGB", "CMYK": "DeviceCMYK", "AHx": "ASCIIHexDecode", "A85": "ASCII85Decode", "LZW": "LZWDecode",
                     "Fl": "FlateDecode", "RL": "RunLengthDecode", "CCF": "CCITTFaxDecode", "DCT": "DCTDecode"]
        var out = PDFDict()
        for (k, v) in d.pairs {
            var value = v
            if case .name(let n) = v, let full = names[n] { value = .name(full) }
            if case .array(let a) = v { value = .array(a.map { if case .name(let n) = $0, let full = names[n] { return .name(full) }; return $0 }) }
            out[keys[k] ?? k] = value
        }
        return out
    }
}

/// Font names in PDFs ("ABCDEF+TimesNewRomanPS-BoldMT") turned into the family names Office apps use.
public enum FontNames {
    public static func family(postScriptName raw: String, familyHint: String? = nil) -> String {
        var name = raw
        if let plus = name.firstIndex(of: "+"), name.distance(from: name.startIndex, to: plus) == 6 { name = String(name[name.index(after: plus)...]) }
        if let known = NSFont(name: name, size: 12)?.familyName, !known.isEmpty, !known.hasPrefix(".") { return known }
        if let hint = familyHint, !hint.isEmpty, !hint.hasPrefix("."), !hint.contains("+") { return hint }
        var base = name.split(whereSeparator: { $0 == "-" || $0 == "," }).first.map(String.init) ?? name
        for suffix in ["PSMT", "PS", "MT", "Std", "Pro", "LT"] where base.hasSuffix(suffix) && base.count > suffix.count + 2 { base.removeLast(suffix.count) }
        let standard = ["Helvetica": "Helvetica", "Arial": "Arial", "Times": "Times New Roman", "TimesNewRoman": "Times New Roman", "Courier": "Courier New",
                        "CourierNew": "Courier New", "Symbol": "Symbol", "ZapfDingbats": "Zapf Dingbats"]
        if let s = standard[base] { return s }
        // "TimesNewRoman" → "Times New Roman"
        var out = ""
        for (k, ch) in base.enumerated() {
            if k > 0, ch.isUppercase, let prev = out.last, prev.isLowercase { out.append(" ") }
            out.append(ch)
        }
        return out.isEmpty ? "Helvetica" : out
    }
}
