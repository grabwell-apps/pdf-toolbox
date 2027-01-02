import Foundation
import CoreText
import CoreGraphics

/// What redaction needs to know about a font to place every glyph of a string: how bytes split into codes, each
/// code's advance width and the glyph's height. A font it can't measure makes the page fall back to a picture.
struct RedactFont {
    /// Bytes per code for each leading byte pattern; simple fonts are 1.
    private var ranges: [(len: Int, lo: [UInt8], hi: [UInt8])] = []
    private var oneByte = true
    private var widths: [Int: Double] = [:]
    private var defaultWidth = 0.0
    /// Code → CID for composite fonts with an embedded CMap (nil = Identity).
    private var cidMap: [Int: Int]?
    private var cidRanges: [(lo: Int, hi: Int, start: Int)] = []
    /// Glyph space → text space (1/1000 for all but Type 3).
    var scale = 0.001
    var ascent = 0.9, descent = -0.25
    var composite = false
    /// The font can be measured (otherwise text in it can't be redacted glyph by glyph).
    var usable = true

    init(_ f: PDFFile, _ fontObj: PDFObject?) {
        guard let d = f.dict(fontObj) else { usable = false; return }
        let subtype = d.name("Subtype") ?? ""
        var desc = f.dict(d["FontDescriptor"])
        if subtype == "Type0" {
            composite = true
            oneByte = false
            let enc = f.resolve(d["Encoding"])
            let cid = f.dict(f.array(d["DescendantFonts"])?.first)
            desc = f.dict(cid?["FontDescriptor"])
            if let n = enc.nameValue {
                switch n {
                case "Identity-H": ranges = [(2, [0, 0], [255, 255])]
                default:
                    // Vertical writing or a predefined CMap whose code-to-CID mapping we don't carry.
                    usable = false
                }
            } else if case .stream(let ed, _) = enc, let data = try? f.streamData(enc) {
                if ed.int("WMode") == 1 { usable = false }
                parseCMap(String(decoding: data, as: UTF8.self))
                if ranges.isEmpty { usable = false }
            } else { usable = false }
            defaultWidth = cid?["DW"]?.numberValue ?? 1000
            var w = f.array(cid?["W"]) ?? []
            var k = 0
            while k < w.count {
                guard let first = f.resolve(w[k]).intValue else { break }
                if k + 1 < w.count, let list = f.array(w[k + 1]) {
                    for (j, v) in list.enumerated() { widths[first + j] = f.resolve(v).numberValue ?? defaultWidth }
                    k += 2
                } else if k + 2 < w.count, let last = f.resolve(w[k + 1]).intValue, let v = f.resolve(w[k + 2]).numberValue {
                    if last - first < 70_000 { for c in first...max(first, last) { widths[c] = v } }
                    k += 3
                } else { break }
            }
            w = []
        } else {
            let first = d.int("FirstChar") ?? 0
            if subtype == "Type3" {
                let fm = (f.array(d["FontMatrix"]) ?? []).compactMap { f.resolve($0).numberValue }
                scale = fm.count == 6 ? fm[0] : 0.001
                if let bb = f.array(d["FontBBox"])?.compactMap({ f.resolve($0).numberValue }), bb.count == 4, fm.count == 6 {
                    ascent = max(bb[1], bb[3]) * fm[3]; descent = min(bb[1], bb[3]) * fm[3]
                }
                if fm.count == 6, abs(fm[1]) > 1e-9 || abs(fm[2]) > 1e-9 { usable = false }
            }
            if let ws = f.array(d["Widths"]) {
                for (j, v) in ws.enumerated() { widths[first + j] = f.resolve(v).numberValue ?? 0 }
                defaultWidth = desc?["MissingWidth"]?.numberValue ?? 0
            } else if subtype != "Type3" {
                // The standard fonts may leave out their widths: measure the Mac's copy of the same font.
                guard let std = Self.standardWidths(f, d) else { usable = false; return }
                widths = std.widths; defaultWidth = std.missing
            } else { usable = false }
        }
        if subtype != "Type3", let desc {
            let a = desc["Ascent"]?.numberValue ?? 0, dsc = desc["Descent"]?.numberValue ?? 0
            // The font's own line box decides what a mark takes. Its bounding box (the extent of its tallest glyph,
            // often 1.6 em high) reaches into the lines above and below, so a mark drawn snugly around one line took
            // letters from its neighbours too; it is used only when the font gives no sensible ascent or descent.
            let hasAscent = a >= 500 && a <= 1500, hasDescent = dsc <= -10 && dsc >= -600
            if hasAscent { ascent = a / 1000 }
            if hasDescent { descent = dsc / 1000 }
            if !hasAscent || !hasDescent, let bb = f.array(desc["FontBBox"])?.compactMap({ f.resolve($0).numberValue }), bb.count == 4 {
                if !hasAscent { ascent = max(ascent, min(bb[3] / 1000, 1.5)) }
                if !hasDescent { descent = min(descent, max(bb[1] / 1000, -0.6)) }
            }
        }
    }

    /// Splits a string into codes.
    func codes(_ s: Data) -> [(code: Int, bytes: Data, single: Bool)] {
        let b = [UInt8](s)
        if oneByte { return b.map { (Int($0), Data([$0]), true) } }
        var out: [(Int, Data, Bool)] = []
        var i = 0
        while i < b.count {
            var len = 0
            for n in 1...4 where i + n <= b.count {
                if ranges.contains(where: { r in
                    r.len == n && (0..<n).allSatisfy { b[i + $0] >= r.lo[$0] && b[i + $0] <= r.hi[$0] }
                }) { len = n; break }
            }
            if len == 0 { len = min(ranges.first?.len ?? 1, b.count - i) }
            var c = 0
            for k in 0..<len { c = c << 8 | Int(b[i + k]) }
            out.append((c, Data(b[i..<(i + len)]), len == 1))
            i += len
        }
        return out
    }

    /// Advance width in glyph space (thousandths of text space except for Type 3).
    func width(_ code: Int) -> Double {
        var key = code
        if composite {
            if let m = cidMap?[code] { key = m }
            else if let r = cidRanges.first(where: { code >= $0.lo && code <= $0.hi }) { key = r.start + code - r.lo }
            else if cidMap != nil || !cidRanges.isEmpty { key = 0 }
        }
        return widths[key] ?? defaultWidth
    }

    // MARK: embedded CMaps

    private mutating func parseCMap(_ text: String) {
        let tokens = text.replacingOccurrences(of: "\n", with: " ").replacingOccurrences(of: "\r", with: " ")
        func hexes(_ section: String, _ end: String) -> [[String]] {
            var out: [[String]] = []
            var rest = tokens[...]
            while let r = rest.range(of: section) {
                guard let e = rest.range(of: end, range: r.upperBound..<rest.endIndex) else { break }
                let body = rest[r.upperBound..<e.lowerBound]
                out.append(body.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init))
                rest = rest[e.upperBound...]
            }
            return out
        }
        func hexBytes(_ s: String) -> [UInt8]? {
            guard s.hasPrefix("<"), s.hasSuffix(">") else { return nil }
            let h = s.dropFirst().dropLast()
            var out: [UInt8] = []
            var i = h.startIndex
            while i < h.endIndex {
                let j = h.index(i, offsetBy: 2, limitedBy: h.endIndex) ?? h.endIndex
                guard let v = UInt8(h[i..<j], radix: 16) else { return nil }
                out.append(v); i = j
            }
            return out
        }
        for body in hexes("begincodespacerange", "endcodespacerange") {
            var k = 0
            while k + 1 < body.count {
                if let lo = hexBytes(body[k]), let hi = hexBytes(body[k + 1]), lo.count == hi.count, !lo.isEmpty { ranges.append((lo.count, lo, hi)) }
                k += 2
            }
        }
        var map: [Int: Int] = [:]
        for body in hexes("begincidchar", "endcidchar") {
            var k = 0
            while k + 1 < body.count {
                if let c = hexBytes(body[k]), let cid = Int(body[k + 1]) { map[c.reduce(0) { $0 << 8 | Int($1) }] = cid }
                k += 2
            }
        }
        for body in hexes("begincidrange", "endcidrange") {
            var k = 0
            while k + 2 < body.count {
                if let lo = hexBytes(body[k]), let hi = hexBytes(body[k + 1]), let start = Int(body[k + 2]) {
                    cidRanges.append((lo.reduce(0) { $0 << 8 | Int($1) }, hi.reduce(0) { $0 << 8 | Int($1) }, start))
                }
                k += 3
            }
        }
        if !map.isEmpty { cidMap = map }
        // A CMap that maps nothing is treated as Identity.
        if map.isEmpty, cidRanges.isEmpty, text.contains("usecmap") { usable = false }
    }

    // MARK: standard fonts without widths

    private static func standardWidths(_ f: PDFFile, _ d: PDFDict) -> (widths: [Int: Double], missing: Double)? {
        var base = d.name("BaseFont") ?? ""
        if base.count > 7, base.dropFirst(6).first == "+" { base = String(base.dropFirst(7)) }
        let ps: String
        switch base.replacingOccurrences(of: ",", with: "-") {
        case "Helvetica", "Arial", "ArialMT": ps = "Helvetica"
        case "Helvetica-Bold", "Arial-Bold", "Arial-BoldMT": ps = "Helvetica-Bold"
        case "Helvetica-Oblique", "Arial-Italic", "Arial-ItalicMT": ps = "Helvetica-Oblique"
        case "Helvetica-BoldOblique", "Arial-BoldItalic", "Arial-BoldItalicMT": ps = "Helvetica-BoldOblique"
        case "Times-Roman", "TimesNewRoman", "TimesNewRomanPSMT": ps = "Times-Roman"
        case "Times-Bold", "TimesNewRoman-Bold", "TimesNewRomanPS-BoldMT": ps = "Times-Bold"
        case "Times-Italic", "TimesNewRoman-Italic", "TimesNewRomanPS-ItalicMT": ps = "Times-Italic"
        case "Times-BoldItalic", "TimesNewRoman-BoldItalic", "TimesNewRomanPS-BoldItalicMT": ps = "Times-BoldItalic"
        case "Courier", "Courier-Bold", "Courier-Oblique", "Courier-BoldOblique", "CourierNew", "CourierNewPSMT":
            return (Dictionary(uniqueKeysWithValues: (0...255).map { ($0, 600.0) }), 600)
        case "Symbol": ps = "Symbol"
        case "ZapfDingbats": ps = "ZapfDingbatsITC"
        default: return nil
        }
        let font = CTFontCreateWithName(ps as CFString, 1000, nil)
        guard (CTFontCopyPostScriptName(font) as String).lowercased().hasPrefix(ps.prefix(5).lowercased()) else { return nil }
        let symbolic = ps == "Symbol" || ps == "ZapfDingbatsITC"
        let uni = symbolic ? [:] : FontEmbedding.Encoding.unicodes(f, d["Encoding"], symbolic: false)
        var out: [Int: Double] = [:]
        for c in 0...255 {
            var chars: [UniChar]
            if symbolic { chars = [UniChar(0xF000 + c)] } else if let u = uni[UInt8(c)], u < 0x10000 { chars = [UniChar(u)] } else { continue }
            var g = [CGGlyph](repeating: 0, count: 1)
            if !CTFontGetGlyphsForCharacters(font, &chars, &g, 1), symbolic {
                chars = [UniChar(c)]
                guard CTFontGetGlyphsForCharacters(font, &chars, &g, 1) else { continue }
            } else if g[0] == 0 { continue }
            var adv = CGSize.zero
            CTFontGetAdvancesForGlyphs(font, .horizontal, &g, &adv, 1)
            out[c] = Double(adv.width)
        }
        // Unknown codes are measured generously, so a guess never under-covers.
        return (out, 1000)
    }
}
