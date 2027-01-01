import Foundation

/// A tiny TrueType font with one empty glyph, written from the OpenType specification's table layouts. OCR text is
/// drawn with it invisibly (render mode 3) so the words can be searched and copied while the scan stays as it is.
/// Character codes are UTF-16 units; every code shows the empty glyph, which is one em wide.
public enum GlyphlessFont {
    public static let unitsPerEm = 1000

    /// The font file (sfnt): head, hhea, maxp, OS/2, hmtx, cmap, loca, glyf, name, post.
    public static func data() -> Data {
        var tables: [(String, [UInt8])] = []
        // head
        var head = Bytes()
        head.u32(0x0001_0000); head.u32(0x0001_0000)          // version, font revision
        head.u32(0)                                            // checksum adjustment (patched below)
        head.u32(0x5F0F_3CF5)                                  // magic
        head.u16(0x000B); head.u16(UInt16(unitsPerEm))         // flags, units per em
        head.u64(0); head.u64(0)                               // created, modified
        head.i16(0); head.i16(-200); head.i16(1000); head.i16(800) // bounding box
        head.u16(0); head.u16(8); head.i16(2)                  // style, smallest size, direction hint
        head.i16(0); head.i16(0)                               // short loca, glyph data format
        tables.append(("head", head.b))
        // hhea
        var hhea = Bytes()
        hhea.u32(0x0001_0000); hhea.i16(800); hhea.i16(-200); hhea.i16(0)
        hhea.u16(UInt16(unitsPerEm)); hhea.i16(0); hhea.i16(0); hhea.i16(UInt16(unitsPerEm).signed)
        hhea.i16(1); hhea.i16(0); hhea.i16(0)
        for _ in 0..<4 { hhea.i16(0) }
        hhea.i16(0); hhea.u16(2)                               // metric format, number of h metrics
        tables.append(("hhea", hhea.b))
        // maxp (version 1.0 for TrueType outlines)
        var maxp = Bytes()
        maxp.u32(0x0001_0000); maxp.u16(2)
        maxp.u16(0); maxp.u16(0); maxp.u16(0); maxp.u16(0)     // points, contours, composite points and contours
        maxp.u16(1)                                            // zones
        for _ in 0..<8 { maxp.u16(0) }
        tables.append(("maxp", maxp.b))
        // OS/2 version 4
        var os2 = Bytes()
        os2.u16(4); os2.i16(500); os2.u16(400); os2.u16(5); os2.u16(0)
        for _ in 0..<10 { os2.i16(0) }                         // sub/superscript, strikeout sizes and positions
        os2.i16(0)                                             // family class
        for _ in 0..<10 { os2.u8(0) }                          // panose
        for _ in 0..<4 { os2.u32(0) }                          // unicode ranges
        os2.b += Array("GPDF".utf8)
        os2.u16(0x0040); os2.u16(0x20); os2.u16(0xFFFF)        // selection (regular), first/last char
        os2.i16(800); os2.i16(-200); os2.i16(0); os2.u16(800); os2.u16(200)
        os2.u32(1); os2.u32(0)                                 // code page ranges
        os2.i16(500); os2.i16(700); os2.u16(0); os2.u16(0x20); os2.u16(0)
        tables.append(("OS/2", os2.b))
        // hmtx: both glyphs one em wide
        var hmtx = Bytes()
        hmtx.u16(UInt16(unitsPerEm)); hmtx.i16(0); hmtx.u16(UInt16(unitsPerEm)); hmtx.i16(0)
        tables.append(("hmtx", hmtx.b))
        // cmap: format 4, the space to glyph 1 (PDF use goes through CIDToGIDMap; this keeps font checkers happy)
        var sub = Bytes()
        let segs: [(UInt16, UInt16, Int16)] = [(0x0020, 0x0020, Int16(1 - 0x20)), (0xFFFF, 0xFFFF, 1)]
        let segX2 = UInt16(segs.count * 2)
        sub.u16(4); sub.u16(UInt16(16 + segs.count * 8)); sub.u16(0)
        sub.u16(segX2); sub.u16(4); sub.u16(1); sub.u16(0)
        for s in segs { sub.u16(s.1) }
        sub.u16(0)
        for s in segs { sub.u16(s.0) }
        for s in segs { sub.i16(s.2) }
        for _ in segs { sub.u16(0) }
        var cmap = Bytes()
        cmap.u16(0); cmap.u16(1); cmap.u16(3); cmap.u16(1); cmap.u32(12)
        cmap.b += sub.b
        tables.append(("cmap", cmap.b))
        // loca and glyf: two empty glyphs
        var loca = Bytes()
        loca.u16(0); loca.u16(0); loca.u16(0)
        tables.append(("loca", loca.b))
        tables.append(("glyf", [0, 0, 0, 0]))
        // name: family and full name
        let names: [(UInt16, String)] = [(1, "GPDFGlyphless"), (2, "Regular"), (4, "GPDFGlyphless"), (6, "GPDFGlyphless")]
        var nameStrings = Bytes()
        var name = Bytes()
        name.u16(0); name.u16(UInt16(names.count)); name.u16(UInt16(6 + names.count * 12))
        for (id, s) in names {
            let u = Array(s.utf16).flatMap { [UInt8($0 >> 8), UInt8($0 & 0xFF)] }
            name.u16(3); name.u16(1); name.u16(0x0409); name.u16(id); name.u16(UInt16(u.count)); name.u16(UInt16(nameStrings.b.count))
            nameStrings.b += u
        }
        name.b += nameStrings.b
        tables.append(("name", name.b))
        // post version 3 (no glyph names)
        var post = Bytes()
        post.u32(0x0003_0000); post.u32(0); post.i16(-100); post.i16(50)
        post.u32(0); post.u32(0); post.u32(0); post.u32(0); post.u32(0)
        tables.append(("post", post.b))

        // Table directory, sorted by tag, each table on a 4-byte boundary.
        tables.sort { $0.0 < $1.0 }
        let n = tables.count
        var font = Bytes()
        var es: UInt16 = 0
        while (1 << (es + 1)) <= n { es += 1 }
        font.u32(0x0001_0000); font.u16(UInt16(n)); font.u16(UInt16((1 << es) * 16)); font.u16(es); font.u16(UInt16(n * 16) - UInt16((1 << es) * 16))
        var offset = 12 + n * 16
        var body: [UInt8] = []
        var headOffset = 0
        for (tag, t) in tables {
            font.b += Array(tag.utf8)
            font.u32(checksum(t)); font.u32(UInt32(offset)); font.u32(UInt32(t.count))
            if tag == "head" { headOffset = offset }
            let padded = t + [UInt8](repeating: 0, count: (4 - t.count % 4) % 4)
            body += padded
            offset += padded.count
        }
        var all = font.b + body
        let adj = 0xB1B0_AFBA &- checksum(all)
        all[headOffset + 8] = UInt8(adj >> 24); all[headOffset + 9] = UInt8((adj >> 16) & 0xFF)
        all[headOffset + 10] = UInt8((adj >> 8) & 0xFF); all[headOffset + 11] = UInt8(adj & 0xFF)
        return Data(all)
    }

    static func checksum(_ b: [UInt8]) -> UInt32 {
        var sum: UInt32 = 0
        var i = 0
        while i < b.count {
            var v: UInt32 = 0
            for k in 0..<4 { v = v << 8 | UInt32(i + k < b.count ? b[i + k] : 0) }
            sum = sum &+ v
            i += 4
        }
        return sum
    }

    struct Bytes {
        var b: [UInt8] = []
        mutating func u8(_ v: UInt8) { b.append(v) }
        mutating func u16(_ v: UInt16) { b += [UInt8(v >> 8), UInt8(v & 0xFF)] }
        mutating func i16(_ v: Int16) { u16(UInt16(bitPattern: v)) }
        mutating func u32(_ v: UInt32) { b += [UInt8(v >> 24), UInt8((v >> 16) & 0xFF), UInt8((v >> 8) & 0xFF), UInt8(v & 0xFF)] }
        mutating func u64(_ v: UInt64) { u32(UInt32(v >> 32)); u32(UInt32(v & 0xFFFF_FFFF)) }
    }

    // MARK: PDF objects

    /// The Type0 font for the text layer, added to `composer`; returns the font's reference.
    public static func addFont(to composer: PDFComposer) -> PDFRef {
        let file = data()
        var ffd = PDFDict(); ffd["Length1"] = .int(file.count); ffd["Filter"] = .name("FlateDecode")
        let fontFile = composer.add(.stream(ffd, PDFFilters.deflate(file)))
        // Every CID to glyph 1.
        var map = Data(capacity: 131_072)
        for _ in 0..<65_536 { map.append(0); map.append(1) }
        let cidToGid = composer.add(.stream(PDFDict([("Filter", .name("FlateDecode"))]), PDFFilters.deflate(map)))
        let toUnicode = composer.add(.stream(PDFDict([("Filter", .name("FlateDecode"))]), PDFFilters.deflate(Data(toUnicodeCMap().utf8))))
        let desc = composer.add(.dict(PDFDict([
            ("Type", .name("FontDescriptor")), ("FontName", .name("GPDFGlyphless")), ("Flags", .int(5)),
            ("FontBBox", .array([.int(0), .int(-200), .int(1000), .int(800)])), ("ItalicAngle", .int(0)),
            ("Ascent", .int(800)), ("Descent", .int(-200)), ("CapHeight", .int(800)), ("StemV", .int(80)),
            ("FontFile2", .ref(fontFile)),
        ])))
        let cid = composer.add(.dict(PDFDict([
            ("Type", .name("Font")), ("Subtype", .name("CIDFontType2")), ("BaseFont", .name("GPDFGlyphless")),
            ("CIDSystemInfo", .dict(PDFDict([("Registry", .string(Data("Adobe".utf8), hex: false)), ("Ordering", .string(Data("Identity".utf8), hex: false)), ("Supplement", .int(0))]))),
            ("FontDescriptor", .ref(desc)), ("DW", .int(unitsPerEm)), ("CIDToGIDMap", .ref(cidToGid)),
        ])))
        return composer.add(.dict(PDFDict([
            ("Type", .name("Font")), ("Subtype", .name("Type0")), ("BaseFont", .name("GPDFGlyphless")),
            ("Encoding", .name("Identity-H")), ("DescendantFonts", .array([.ref(cid)])), ("ToUnicode", .ref(toUnicode)),
        ])))
    }

    /// Codes are UTF-16 units, so each maps to itself (surrogate halves combine when text is copied).
    static func toUnicodeCMap() -> String {
        var s = """
        /CIDInit /ProcSet findresource begin
        12 dict begin
        begincmap
        /CIDSystemInfo << /Registry (Adobe) /Ordering (UCS) /Supplement 0 >> def
        /CMapName /Adobe-Identity-UCS def
        /CMapType 2 def
        1 begincodespacerange
        <0000> <FFFF>
        endcodespacerange

        """
        // At most 100 entries per block; each range stays within one high byte.
        var ranges: [String] = []
        for hi in 0..<256 where !(0xD8...0xDF).contains(hi) {
            let h = String(format: "%02X", hi)
            ranges.append("<\(h)00> <\(h)FF> <\(h)00>")
        }
        var k = 0
        while k < ranges.count {
            let chunk = ranges[k..<min(k + 100, ranges.count)]
            s += "\(chunk.count) beginbfrange\n" + chunk.joined(separator: "\n") + "\nendbfrange\n"
            k += 100
        }
        s += "endcmap\nCMapName currentdict /CMap defineresource pop\nend\nend\n"
        return s
    }
}

private extension UInt16 { var signed: Int16 { Int16(bitPattern: self) } }
