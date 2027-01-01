import CoreGraphics
import CoreText
import Foundation

/// A font for text the user types into the page (T-A8.106, T-A8.107): an installed TrueType font, shaped by Core Text
/// (so joined scripts and right-to-left text come out right), written as a subset with glyph numbers as codes and a
/// map back to the characters for copying and searching.
public final class EditFont {
    let sys: SystemFont
    let ct: CTFont
    /// Glyph → (characters, advance in thousandths of the size).
    private(set) var used: [Int: (text: String, width: Double)] = [:]
    public var displayName: String { sys.displayName }
    public var postScriptName: String { sys.postScriptName }
    public var ascent: Double { Double(sys.ascent) / Double(sys.unitsPerEm) }
    public var descent: Double { Double(sys.descent) / Double(sys.unitsPerEm) }

    init?(_ sys: SystemFont) {
        guard let cg = sys.cgFont else { return nil }
        self.sys = sys
        ct = CTFontCreateWithGraphicsFont(cg, 1000, nil, nil)
    }

    /// Installed TrueType fonts that can be used for page text: name → file.
    public static func available() -> [(name: String, path: String)] {
        var out: [String: String] = [:]
        let dirs = ["/System/Library/Fonts/Supplemental", "/Library/Fonts", NSHomeDirectory() + "/Library/Fonts"]
        for d in dirs {
            for file in (try? FileManager.default.contentsOfDirectory(atPath: d)) ?? [] where file.lowercased().hasSuffix(".ttf") {
                let path = d + "/" + file
                guard let data = CGDataProvider(filename: path), let cg = CGFont(data), let n = cg.fullName as String? else { continue }
                if out[n] == nil { out[n] = path }
            }
        }
        return out.map { (name: $0.key, path: $0.value) }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// The font for a name: a font from the document's name ("ABCDEF+Garamond-Bold"), an installed font's full name,
    /// or a family; nil when no TrueType file is installed for it.
    public static func named(_ name: String) -> EditFont? {
        if let s = SystemFont.find(for: name), let f = EditFont(s) { return f }
        if let path = available().first(where: { $0.name == name })?.path, let s = SystemFont(path: path) { return EditFont(s) }
        return nil
    }

    /// The font to use for some text: the wanted one when it has every character, else a font that does (Arial,
    /// then Arial Unicode). `substituted` says when the wanted font couldn't be used.
    public static func choose(_ wanted: String, for text: String) -> (font: EditFont, substituted: Bool)? {
        if let f = named(wanted), f.covers(text) { return (f, !sameFamily(wanted, f)) }
        for fallback in ["Arial", "Arial Unicode MS", "Times New Roman"] {
            if let f = named(fallback), f.covers(text) { return (f, true) }
        }
        return nil
    }

    /// The font is the one asked for (not a look-alike such as Arial for Helvetica).
    static func sameFamily(_ wanted: String, _ f: EditFont) -> Bool {
        func key(_ s: String) -> String {
            String(PageObjects.plainFontName(s).split(separator: "-").first ?? "").lowercased().filter { $0.isLetter || $0.isNumber }
        }
        let w = key(wanted)
        return !w.isEmpty && (key(f.postScriptName).hasPrefix(w) || key(f.displayName).hasPrefix(w) || w.hasPrefix(key(f.postScriptName)))
    }

    /// Every character of the text has a glyph in this font.
    public func covers(_ text: String) -> Bool {
        for u in text.unicodeScalars where !CharacterSet.whitespacesAndNewlines.contains(u) && !CharacterSet.controlCharacters.contains(u) {
            if !CharacterSet(charactersIn: "\u{200C}\u{200D}\u{200E}\u{200F}").contains(u), sys.cmap[u.value] == nil { return false }
        }
        return true
    }

    /// Glyphs of one line in visual order, each with its advance and the extra space before the next one, in
    /// thousandths of the size; nil when Core Text needs another font for some character.
    public func shape(_ line: String) -> [(gid: Int, advance: Double, gap: Double)]? {
        guard !line.isEmpty else { return [] }
        let a = NSAttributedString(string: line, attributes: [NSAttributedString.Key(kCTFontAttributeName as String): ct])
        let ctLine = CTLineCreateWithAttributedString(a)
        let runs = CTLineGetGlyphRuns(ctLine) as? [CTRun] ?? []
        var glyphs: [(gid: Int, x: Double, idx: Int)] = []
        let ns = line as NSString
        for run in runs {
            let attrs = CTRunGetAttributes(run) as NSDictionary
            let runFont = attrs[kCTFontAttributeName as String] as! CTFont
            guard (CTFontCopyPostScriptName(runFont) as String) == sys.postScriptName else { return nil }
            let n = CTRunGetGlyphCount(run)
            var gs = [CGGlyph](repeating: 0, count: n), ps = [CGPoint](repeating: .zero, count: n), idx = [CFIndex](repeating: 0, count: n)
            CTRunGetGlyphs(run, CFRange(location: 0, length: n), &gs)
            CTRunGetPositions(run, CFRange(location: 0, length: n), &ps)
            CTRunGetStringIndices(run, CFRange(location: 0, length: n), &idx)
            for k in 0..<n { glyphs.append((Int(gs[k]), Double(ps[k].x), idx[k])) }
        }
        glyphs.sort { $0.x < $1.x }
        let upem = Double(sys.unitsPerEm)
        var out: [(Int, Double, Double)] = []
        let total = CTLineGetTypographicBounds(ctLine, nil, nil, nil)
        for (k, g) in glyphs.enumerated() {
            let adv = Double(sys.advance(g.gid)) * 1000 / upem
            let nextX = k + 1 < glyphs.count ? glyphs[k + 1].x : total
            out.append((g.gid, adv, nextX - g.x - adv))
            if used[g.gid] == nil {
                let r = ns.rangeOfComposedCharacterSequence(at: min(g.idx, ns.length - 1))
                used[g.gid] = (ns.substring(with: r), adv)
            }
        }
        return out
    }

    /// Width of a line in thousandths of the size.
    public func width(_ line: String) -> Double {
        guard let s = shape(line) else { return 0 }
        return s.reduce(0) { $0 + $1.advance + $1.gap }
    }

    /// The operand of a TJ showing the shaped glyphs (two-byte glyph codes, adjustments between).
    func tj(_ glyphs: [(gid: Int, advance: Double, gap: Double)]) -> PDFObject {
        var items: [PDFObject] = []
        var run = Data()
        for g in glyphs {
            run.append(UInt8(g.gid >> 8 & 0xFF)); run.append(UInt8(g.gid & 0xFF))
            if abs(g.gap) > 0.01 {
                items.append(.string(run, hex: true)); run = Data()
                items.append(PageEditor.num(-g.gap))
            }
        }
        if !run.isEmpty { items.append(.string(run, hex: true)) }
        return .array(items)
    }

    /// The Type0 font object with the glyphs used so far.
    func object(_ c: PDFComposer) -> PDFObject? {
        guard let program = sys.subset(keeping: used.mapValues(\.width)) else { return nil }
        let tag = String((0..<6).map { _ in "ABCDEFGHIJKLMNOPQRSTUVWXYZ".randomElement()! })
        let name = tag + "+" + sys.postScriptName.replacingOccurrences(of: " ", with: "")
        let upem = Double(sys.unitsPerEm)
        func s(_ v: Int) -> PDFObject { .int(Int((Double(v) * 1000 / upem).rounded())) }
        var flags = 4
        if sys.fixedPitch { flags |= 1 }
        if sys.serif { flags |= 2 }
        if sys.italicAngle != 0 { flags |= 64 }
        let file = c.add(.stream(PDFDict([("Length1", .int(program.count)), ("Filter", .name("FlateDecode"))]), PDFFilters.deflate(program)))
        let desc = c.add(.dict(PDFDict([("Type", .name("FontDescriptor")), ("FontName", .name(name)), ("Flags", .int(flags)),
                                         ("FontBBox", .array(sys.bbox.map { s($0) })), ("ItalicAngle", .real(sys.italicAngle)),
                                         ("Ascent", s(sys.ascent)), ("Descent", s(sys.descent)), ("CapHeight", s(sys.capHeight)),
                                         ("StemV", .int(sys.bold ? 120 : 80)), ("FontFile2", .ref(file))])))
        var w: [PDFObject] = []
        for (gid, v) in used.sorted(by: { $0.key < $1.key }) { w.append(.int(gid)); w.append(.array([.real((v.width * 100).rounded() / 100)])) }
        let cid = c.add(.dict(PDFDict([("Type", .name("Font")), ("Subtype", .name("CIDFontType2")), ("BaseFont", .name(name)),
                                        ("CIDSystemInfo", .dict(PDFDict([("Registry", .string(Data("Adobe".utf8), hex: false)),
                                                                         ("Ordering", .string(Data("Identity".utf8), hex: false)), ("Supplement", .int(0))]))),
                                        ("FontDescriptor", .ref(desc)), ("CIDToGIDMap", .name("Identity")), ("DW", .int(1000)), ("W", .array(w))])))
        var cmap = "/CIDInit /ProcSet findresource begin 12 dict begin begincmap /CIDSystemInfo << /Registry (Adobe) /Ordering (UCS) /Supplement 0 >> def\n"
        cmap += "/CMapName /Adobe-Identity-UCS def /CMapType 2 def 1 begincodespacerange <0000> <FFFF> endcodespacerange\n"
        let entries = used.sorted { $0.key < $1.key }
        for chunk in stride(from: 0, to: entries.count, by: 100) {
            let part = entries[chunk..<min(chunk + 100, entries.count)]
            cmap += "\(part.count) beginbfchar\n"
            for (gid, v) in part {
                let hex = v.text.utf16.map { String(format: "%04X", $0) }.joined()
                cmap += String(format: "<%04X> <", gid) + (hex.isEmpty ? "0020" : hex) + ">\n"
            }
            cmap += "endbfchar\n"
        }
        cmap += "endcmap CMapName currentdict /CMap defineresource pop end end"
        let toUnicode = c.add(.stream(PDFDict([("Filter", .name("FlateDecode"))]), PDFFilters.deflate(Data(cmap.utf8))))
        return .dict(PDFDict([("Type", .name("Font")), ("Subtype", .name("Type0")), ("BaseFont", .name(name)),
                              ("Encoding", .name("Identity-H")), ("DescendantFonts", .array([.ref(cid)])), ("ToUnicode", .ref(toUnicode))]))
    }
}
