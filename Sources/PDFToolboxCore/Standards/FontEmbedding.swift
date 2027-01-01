import Foundation
import CoreText
import CoreGraphics

/// Embeds fonts a document uses but doesn't carry (T-A9.135): each simple font gets an installed TrueType font with
/// the same name, or a look-alike with the same widths (Helvetica → Arial, Times → Times New Roman, Courier →
/// Courier New). The text keeps its original widths, so lines don't move; only the glyphs the text uses are kept.
/// A font is left alone when no installed font has every character it shows (the text would go blank) or the font's
/// own embedding permission forbids it.
public enum FontEmbedding {
    public struct Missing: Equatable, Sendable {
        public var name: String
        /// The installed font that would be embedded, or nil with a reason.
        public var substitute: String?
        public var reason: String?
        public var pages: [Int]
    }

    public struct Outcome {
        public var data: Data
        /// Font name → the font embedded for it.
        public var embedded: [String: String]
        /// Font name → why it stays unembedded.
        public var failed: [String: String]
    }

    // MARK: Finding fonts

    struct Use { var codes = Set<UInt8>(); var pages = Set<Int>() }

    /// Unembedded simple fonts by object number, with the codes the text shows in them.
    static func uses(_ f: PDFFile) -> [Int: Use] {
        var out: [Int: Use] = [:]
        for i in 0..<f.pageCount {
            for t in ContentWalk.streams(f, page: i) {
                guard let data = try? f.streamData(ref: PDFRef(t.num)) else { continue }
                var current: Int?
                for op in PDFContent.tokenize(data) {
                    switch op.name {
                    case "Tf":
                        current = nil
                        guard let n = op.operands.first?.nameValue, let r = f.dict(t.resources?["Font"])?[n]?.refValue, let fd = f.dict(.ref(r)) else { continue }
                        guard ["Type1", "TrueType", "MMType1"].contains(fd.name("Subtype") ?? ""), !ContentWalk.fontEmbedded(f, fd) else { continue }
                        current = r.num
                        out[r.num, default: Use()].pages.insert(i)
                    case "Tj", "'", "\"", "TJ":
                        guard let c = current else { continue }
                        let items = op.name == "TJ" ? (op.operands.first?.arrayValue ?? []) : op.operands
                        for it in items { if case .string(let s, _) = it { out[c]?.codes.formUnion(s) } }
                    default: break
                    }
                }
            }
        }
        return out
    }

    /// The fonts that aren't embedded, with what would be embedded for each.
    public static func missing(_ f: PDFFile) -> [Missing] {
        uses(f).compactMap { num, use in
            guard let fd = f.dict(.ref(PDFRef(num))) else { return nil }
            let name = fd.name("BaseFont") ?? "?"
            let plan = Plan.make(f, font: fd, codes: use.codes)
            return Missing(name: name, substitute: plan.font?.displayName, reason: plan.failure, pages: use.pages.sorted())
        }.sorted { $0.name < $1.name }
    }

    // MARK: Embedding

    public static func embed(_ f: PDFFile, names: Set<String>? = nil, producer: String) throws -> Outcome {
        try PageJob.check(f, name: "", modify: true)
        let found = uses(f)
        var plans: [Int: Plan] = [:]
        var embedded: [String: String] = [:], failed: [String: String] = [:]
        for (num, use) in found {
            guard let fd = f.dict(.ref(PDFRef(num))) else { continue }
            let name = fd.name("BaseFont") ?? "?"
            if let names, !names.contains(name) { continue }
            let plan = Plan.make(f, font: fd, codes: use.codes)
            if let reason = plan.failure { failed[name] = reason; continue }
            plans[num] = plan
            embedded[name] = plan.font?.displayName
        }
        guard !plans.isEmpty else { return Outcome(data: Data(f.bytes), embedded: [:], failed: failed) }
        let c = PDFComposer.wholeDocument(f, producer: producer)
        var built: [Int: PDFObject] = [:]
        for (num, plan) in plans { if let o = plan.build(c) { built[num] = o } else { failed[f.dict(.ref(PDFRef(num)))?.name("BaseFont") ?? "?"] = L("The installed font couldn't be read.") } }
        c.objectTransform = { _, num, obj in built[num] ?? obj }
        return Outcome(data: try c.write(), embedded: embedded.filter { k, _ in failed[k] == nil }, failed: failed)
    }

    // MARK: One font

    struct Plan {
        var font: SystemFont?
        var failure: String?
        var dict = PDFDict()
        /// code → (unicode, glyph id, width in thousandths)
        var map: [UInt8: (UInt32, Int, Double)] = [:]
        var codes = Set<UInt8>()

        static func make(_ f: PDFFile, font fd: PDFDict, codes: Set<UInt8>) -> Plan {
            var p = Plan(); p.dict = fd; p.codes = codes
            let base = fd.name("BaseFont") ?? ""
            guard let sys = SystemFont.find(for: base) else { p.failure = L("No installed font matches it."); return p }
            p.font = sys
            if sys.fsType & 0x000F == 2 || sys.fsType & 0x0200 != 0 { p.failure = L("The font's licence doesn't allow embedding."); return p }
            let unicodes = Encoding.unicodes(f, fd["Encoding"], symbolic: base.contains("Symbol") || base.contains("Dingbat"))
            let widths = f.array(fd["Widths"])?.compactMap { f.resolve($0).numberValue } ?? []
            let first = fd.int("FirstChar") ?? 0
            var blank: [UInt8] = []
            for code in codes.sorted() {
                guard let u = unicodes[code] else { if code >= 32 { blank.append(code) }; continue }
                guard let gid = sys.cmap[u], gid != 0 else { if u > 32 { blank.append(code) }; continue }
                let k = Int(code) - first
                let w = k >= 0 && k < widths.count ? widths[k] : Double(sys.advance(gid)) * 1000 / Double(sys.unitsPerEm)
                p.map[code] = (u, gid, w)
            }
            if !blank.isEmpty { p.failure = String(format: L("%@ has no glyph for %d of its characters."), sys.displayName, blank.count) }
            return p
        }

        func build(_ c: PDFComposer) -> PDFObject? {
            guard let sys = font, let program = sys.subset(keeping: Dictionary(map.values.map { ($0.1, $0.2) }, uniquingKeysWith: { a, _ in a })) else { return nil }
            let original = (dict.name("BaseFont") ?? sys.postScriptName).replacingOccurrences(of: ",", with: "")
            let tag = String((0..<6).map { _ in "ABCDEFGHIJKLMNOPQRSTUVWXYZ".randomElement()! })
            let name = tag + "+" + (original.split(separator: "+").last.map(String.init) ?? original).replacingOccurrences(of: " ", with: "")
            let upem = Double(sys.unitsPerEm)
            func s(_ v: Int) -> PDFObject { .int(Int((Double(v) * 1000 / upem).rounded())) }
            var flags = 32
            if sys.fixedPitch { flags |= 1 }
            if sys.serif { flags |= 2 }
            if sys.italicAngle != 0 { flags |= 64 }
            let file = c.add(.stream(PDFDict([("Length1", .int(program.count)), ("Filter", .name("FlateDecode"))]), PDFFilters.deflate(program)))
            let fdesc = PDFDict([("Type", .name("FontDescriptor")), ("FontName", .name(name)), ("Flags", .int(flags)),
                                 ("FontBBox", .array(sys.bbox.map { s($0) })), ("ItalicAngle", .real(sys.italicAngle)),
                                 ("Ascent", s(sys.ascent)), ("Descent", s(sys.descent)), ("CapHeight", s(sys.capHeight)),
                                 ("StemV", .int(sys.bold ? 120 : 80)), ("FontFile2", .ref(file))])
            var d = PDFDict()
            d["Type"] = .name("Font"); d["Subtype"] = .name("TrueType"); d["BaseFont"] = .name(name)
            d["FontDescriptor"] = .ref(c.add(.dict(fdesc)))
            // Codes keep their glyphs: WinAnsi as the base, differences named with the font's own glyph names.
            var diffs: [PDFObject] = []
            var last = -2
            for (code, v) in map.sorted(by: { $0.key < $1.key }) {
                guard Encoding.winAnsi(code) != v.0 else { continue }
                if Int(code) != last + 1 { diffs.append(.int(Int(code))) }
                diffs.append(.name(sys.glyphName(v.1) ?? String(format: "uni%04X", v.0)))
                last = Int(code)
            }
            d["Encoding"] = diffs.isEmpty ? .name("WinAnsiEncoding")
                : .dict(PDFDict([("Type", .name("Encoding")), ("BaseEncoding", .name("WinAnsiEncoding")), ("Differences", .array(diffs))]))
            let lo = Int(map.keys.min() ?? 32), hi = Int(map.keys.max() ?? 32)
            d["FirstChar"] = .int(lo); d["LastChar"] = .int(hi)
            d["Widths"] = .array((lo...hi).map { code in map[UInt8(code)].map { .real(($0.2 * 100).rounded() / 100) } ?? .int(0) })
            d["ToUnicode"] = .ref(c.add(.stream(PDFDict([("Filter", .name("FlateDecode"))]), PDFFilters.deflate(Data(toUnicode().utf8)))))
            return .dict(d)
        }

        func toUnicode() -> String {
            var s = "/CIDInit /ProcSet findresource begin 12 dict begin begincmap /CIDSystemInfo << /Registry (Adobe) /Ordering (UCS) /Supplement 0 >> def\n"
            s += "/CMapName /Adobe-Identity-UCS def /CMapType 2 def 1 begincodespacerange <00> <FF> endcodespacerange\n"
            let entries = map.sorted { $0.key < $1.key }
            for chunk in stride(from: 0, to: entries.count, by: 100) {
                let part = entries[chunk..<min(chunk + 100, entries.count)]
                s += "\(part.count) beginbfchar\n"
                for (code, v) in part { s += String(format: "<%02X> <%04X>\n", code, v.0) }
                s += "endbfchar\n"
            }
            return s + "endcmap CMapName currentdict /CMap defineresource pop end end"
        }
    }

    // MARK: Encodings

    enum Encoding {
        static func winAnsi(_ c: UInt8) -> UInt32? {
            if c == 0x7F || c < 0x20 { return nil }
            guard let s = String(bytes: [c], encoding: .windowsCP1252), let u = s.unicodeScalars.first else { return nil }
            return u.value == 0xFFFD ? nil : u.value
        }
        static func macRoman(_ c: UInt8) -> UInt32? {
            guard c >= 0x20, c != 0x7F, let s = String(bytes: [c], encoding: .macOSRoman) else { return nil }
            return s.unicodeScalars.first?.value
        }
        /// Adobe StandardEncoding where it differs from ASCII, and its upper half.
        static let standardHigh: [UInt8: UInt32] = [
            0x27: 0x2019, 0x60: 0x2018, 0xA1: 0xA1, 0xA2: 0xA2, 0xA3: 0xA3, 0xA4: 0x2044, 0xA5: 0xA5, 0xA6: 0x192, 0xA7: 0xA7, 0xA8: 0xA4,
            0xA9: 0x27, 0xAA: 0x201C, 0xAB: 0xAB, 0xAC: 0x2039, 0xAD: 0x203A, 0xAE: 0xFB01, 0xAF: 0xFB02, 0xB1: 0x2013, 0xB2: 0x2020,
            0xB3: 0x2021, 0xB4: 0xB7, 0xB6: 0xB6, 0xB7: 0x2022, 0xB8: 0x201A, 0xB9: 0x201E, 0xBA: 0x201D, 0xBB: 0xBB, 0xBC: 0x2026,
            0xBD: 0x2030, 0xBF: 0xBF, 0xC1: 0x60, 0xC2: 0xB4, 0xC3: 0x2C6, 0xC4: 0x2DC, 0xC5: 0xAF, 0xC6: 0x2D8, 0xC7: 0x2D9, 0xC8: 0xA8,
            0xCA: 0x2DA, 0xCB: 0xB8, 0xCD: 0x2DD, 0xCE: 0x2DB, 0xCF: 0x2C7, 0xD0: 0x2014, 0xE1: 0xC6, 0xE3: 0xAA, 0xE8: 0x141, 0xE9: 0xD8,
            0xEA: 0x152, 0xEB: 0xBA, 0xF1: 0xE6, 0xF5: 0x131, 0xF8: 0x142, 0xF9: 0xF8, 0xFA: 0x153, 0xFB: 0xDF,
        ]
        static func standard(_ c: UInt8) -> UInt32? {
            if let u = standardHigh[c] { return u }
            return c >= 0x20 && c < 0x7F ? UInt32(c) : nil
        }
        /// A few glyph names outside "uniXXXX" form that Differences arrays commonly use.
        static let names: [String: UInt32] = [
            "space": 0x20, "quotesingle": 0x27, "quoteright": 0x2019, "quoteleft": 0x2018, "quotedblleft": 0x201C, "quotedblright": 0x201D,
            "endash": 0x2013, "emdash": 0x2014, "bullet": 0x2022, "ellipsis": 0x2026, "fi": 0xFB01, "fl": 0xFB02, "Euro": 0x20AC,
            "dagger": 0x2020, "daggerdbl": 0x2021, "trademark": 0x2122, "minus": 0x2212, "hyphen": 0x2D, "periodcentered": 0xB7,
            "quotesinglbase": 0x201A, "quotedblbase": 0x201E, "perthousand": 0x2030, "florin": 0x192, "circumflex": 0x2C6, "tilde": 0x2DC,
            "Lslash": 0x141, "lslash": 0x142, "OE": 0x152, "oe": 0x153, "dotlessi": 0x131, "Scaron": 0x160, "scaron": 0x161,
            "Zcaron": 0x17D, "zcaron": 0x17E, "Ydieresis": 0x178, "fraction": 0x2044, "guilsinglleft": 0x2039, "guilsinglright": 0x203A,
        ]
        static func unicode(forName n: String) -> UInt32? {
            if let u = names[n] { return u }
            if n.hasPrefix("uni"), n.count == 7, let u = UInt32(n.dropFirst(3), radix: 16) { return u }
            if n.hasPrefix("u"), (5...7).contains(n.count), let u = UInt32(n.dropFirst(), radix: 16) { return u }
            // Single letters and Latin-1 names via the WinAnsi table built from the font-independent names.
            if n.count == 1, let s = n.unicodeScalars.first { return s.value }
            if let u = latinNames[n] { return u }
            return nil
        }
        /// Names of WinAnsi characters (ASCII punctuation, digits and accented Latin-1 letters).
        static let latinNames: [String: UInt32] = {
            var m: [String: UInt32] = [:]
            let ascii = ["exclam", "quotedbl", "numbersign", "dollar", "percent", "ampersand", "quotesingle", "parenleft", "parenright", "asterisk",
                         "plus", "comma", "hyphen", "period", "slash", "zero", "one", "two", "three", "four", "five", "six", "seven", "eight", "nine",
                         "colon", "semicolon", "less", "equal", "greater", "question", "at"]
            for (k, n) in ascii.enumerated() { m[n] = UInt32(0x21 + k) }
            for (n, u) in [("bracketleft", 0x5B), ("backslash", 0x5C), ("bracketright", 0x5D), ("asciicircum", 0x5E), ("underscore", 0x5F),
                           ("grave", 0x60), ("braceleft", 0x7B), ("bar", 0x7C), ("braceright", 0x7D), ("asciitilde", 0x7E)] { m[n] = UInt32(u) }
            let accents = [("grave", 0x300), ("acute", 0x301), ("circumflex", 0x302), ("tilde", 0x303), ("dieresis", 0x308), ("ring", 0x30A), ("cedilla", 0x327)]
            for base in "AEIOUYCNaeiouycn" {
                for (suffix, mark) in accents {
                    let composed = (String(base) + String(UnicodeScalar(mark)!)).precomposedStringWithCanonicalMapping
                    if composed.unicodeScalars.count == 1, let u = composed.unicodeScalars.first { m[String(base) + suffix] = u.value }
                }
            }
            for (n, u) in [("AE", 0xC6), ("ae", 0xE6), ("Oslash", 0xD8), ("oslash", 0xF8), ("germandbls", 0xDF), ("Eth", 0xD0), ("eth", 0xF0),
                           ("Thorn", 0xDE), ("thorn", 0xFE), ("exclamdown", 0xA1), ("questiondown", 0xBF), ("cent", 0xA2), ("sterling", 0xA3),
                           ("currency", 0xA4), ("yen", 0xA5), ("brokenbar", 0xA6), ("section", 0xA7), ("dieresis", 0xA8), ("copyright", 0xA9),
                           ("ordfeminine", 0xAA), ("guillemotleft", 0xAB), ("logicalnot", 0xAC), ("registered", 0xAE), ("macron", 0xAF),
                           ("degree", 0xB0), ("plusminus", 0xB1), ("twosuperior", 0xB2), ("threesuperior", 0xB3), ("acute", 0xB4), ("mu", 0xB5),
                           ("paragraph", 0xB6), ("cedilla", 0xB8), ("onesuperior", 0xB9), ("ordmasculine", 0xBA), ("guillemotright", 0xBB),
                           ("onequarter", 0xBC), ("onehalf", 0xBD), ("threequarters", 0xBE), ("multiply", 0xD7), ("divide", 0xF7)] { m[n] = UInt32(u) }
            return m
        }()

        /// code → Unicode for a simple font's Encoding entry (Symbol-like fonts have no Unicode meaning here).
        static func unicodes(_ f: PDFFile, _ enc: PDFObject?, symbolic: Bool) -> [UInt8: UInt32] {
            if symbolic { return [:] }
            var base: (UInt8) -> UInt32? = standard
            var diffs: [PDFObject] = []
            let r = f.resolve(enc)
            func pick(_ n: String?) {
                switch n { case "WinAnsiEncoding": base = winAnsi; case "MacRomanEncoding": base = macRoman; default: break }
            }
            if let n = r.nameValue { pick(n) }
            if let d = r.dictValue { pick(f.resolve(d["BaseEncoding"]).nameValue); diffs = f.array(d["Differences"]) ?? [] }
            var out: [UInt8: UInt32] = [:]
            for c in 0...255 { if let u = base(UInt8(c)) { out[UInt8(c)] = u } }
            var code = 0
            for item in diffs {
                if let n = f.resolve(item).numberValue { code = Int(n); continue }
                if let name = f.resolve(item).nameValue, code >= 0, code < 256 {
                    out[UInt8(code)] = unicode(forName: name)
                    code += 1
                }
            }
            return out
        }
    }
}

/// An installed TrueType font file, read for embedding.
struct SystemFont {
    let path: String
    let data: [UInt8]
    let tables: [String: (offset: Int, length: Int)]
    let displayName: String
    let postScriptName: String
    var unitsPerEm = 1000, bbox = [0, 0, 1000, 1000], ascent = 800, descent = -200, capHeight = 700
    var italicAngle = 0.0, fixedPitch = false, serif = false, bold = false
    var fsType = 0
    var numGlyphs = 0, numberOfHMetrics = 0, longLoca = false
    var cmap: [UInt32: Int] = [:]
    let cgFont: CGFont?

    /// Look-alikes with the same widths for the standard fonts.
    static let lookAlikes: [(keys: [String], family: String, serif: Bool)] = [
        (["helvetica", "arial", "arialmt", "helveticaneue"], "Arial", false),
        (["times", "timesroman", "timesnewroman", "timesnewromanps", "timesnewromanpsmt"], "Times New Roman", true),
        (["courier", "couriernew", "couriernewps", "couriernewpsmt"], "Courier New", false),
    ]

    static func find(for baseFont: String) -> SystemFont? {
        var name = baseFont
        if let plus = name.firstIndex(of: "+"), name.distance(from: name.startIndex, to: plus) == 6 { name = String(name[name.index(after: plus)...]) }
        let lower = name.lowercased()
        let bold = lower.contains("bold") || lower.contains("black") || lower.contains("heavy")
        let italic = lower.contains("italic") || lower.contains("oblique")
        let family = lower.components(separatedBy: CharacterSet(charactersIn: "-,")).first?.replacingOccurrences(of: " ", with: "") ?? lower
        let dir = "/System/Library/Fonts/Supplemental/"
        for l in lookAlikes where l.keys.contains(family) {
            let style = bold && italic ? " Bold Italic" : bold ? " Bold" : italic ? " Italic" : ""
            if var s = SystemFont(path: dir + l.family + style + ".ttf") { s.serif = l.serif; s.bold = bold; return s }
        }
        // The same font installed on this Mac (TrueType files only).
        let ct = CTFontCreateWithName(name as CFString, 12, nil)
        let ps = CTFontCopyPostScriptName(ct) as String
        guard ps.replacingOccurrences(of: "-", with: "").lowercased() == name.replacingOccurrences(of: "-", with: "").replacingOccurrences(of: ",", with: "").lowercased(),
              let url = CTFontCopyAttribute(ct, kCTFontURLAttribute) as? URL, url.pathExtension.lowercased() == "ttf" else { return nil }
        var s = SystemFont(path: url.path)
        s?.bold = bold
        return s
    }

    init?(path: String) {
        guard let d = FileManager.default.contents(atPath: path), d.count > 12 else { return nil }
        self.path = path
        data = [UInt8](d)
        let tag = UInt32(data[0]) << 24 | UInt32(data[1]) << 16 | UInt32(data[2]) << 8 | UInt32(data[3])
        guard tag == 0x0001_0000 || tag == 0x7472_7565 else { return nil }   // TrueType outlines
        var t: [String: (Int, Int)] = [:]
        let n = Int(data[4]) << 8 | Int(data[5])
        for i in 0..<n {
            let o = 12 + i * 16
            guard o + 16 <= data.count else { return nil }
            let name = String(bytes: data[o..<o + 4], encoding: .ascii) ?? ""
            t[name] = (SystemFont.u32(data, o + 8), SystemFont.u32(data, o + 12))
        }
        tables = t
        guard let head = t["head"], let hhea = t["hhea"], let maxp = t["maxp"], t["glyf"] != nil, t["loca"] != nil, t["hmtx"] != nil, let cm = t["cmap"] else { return nil }
        let provider = CGDataProvider(data: d as CFData)
        cgFont = provider.flatMap { CGFont($0) }
        postScriptName = (cgFont?.postScriptName as String?) ?? (path as NSString).lastPathComponent
        displayName = (cgFont?.fullName as String?) ?? postScriptName
        unitsPerEm = SystemFont.u16(data, head.0 + 18)
        bbox = [SystemFont.i16(data, head.0 + 36), SystemFont.i16(data, head.0 + 38), SystemFont.i16(data, head.0 + 40), SystemFont.i16(data, head.0 + 42)]
        longLoca = SystemFont.i16(data, head.0 + 50) == 1
        ascent = SystemFont.i16(data, hhea.0 + 4); descent = SystemFont.i16(data, hhea.0 + 6)
        numberOfHMetrics = SystemFont.u16(data, hhea.0 + 34)
        numGlyphs = SystemFont.u16(data, maxp.0 + 4)
        capHeight = ascent * 7 / 10
        if let os2 = t["OS/2"] {
            fsType = SystemFont.u16(data, os2.0 + 8)
            if SystemFont.u16(data, os2.0) >= 2, os2.1 >= 90 { capHeight = SystemFont.i16(data, os2.0 + 88) }
        }
        if let post = t["post"] {
            italicAngle = Double(Int32(bitPattern: UInt32(SystemFont.u32(data, post.0 + 4)))) / 65536
            fixedPitch = SystemFont.u32(data, post.0 + 12) != 0
        }
        cmap = SystemFont.readCmap(data, cm.0)
        guard !cmap.isEmpty else { return nil }
    }

    func advance(_ gid: Int) -> Int {
        let h = tables["hmtx"]!.offset
        return SystemFont.u16(data, h + 4 * min(gid, numberOfHMetrics - 1))
    }
    func glyphName(_ gid: Int) -> String? { cgFont?.name(for: CGGlyph(gid)) as String? }

    static func u16(_ d: [UInt8], _ o: Int) -> Int { o + 1 < d.count ? Int(d[o]) << 8 | Int(d[o + 1]) : 0 }
    static func i16(_ d: [UInt8], _ o: Int) -> Int { Int(Int16(bitPattern: UInt16(u16(d, o)))) }
    static func u32(_ d: [UInt8], _ o: Int) -> Int { o + 3 < d.count ? Int(d[o]) << 24 | Int(d[o + 1]) << 16 | Int(d[o + 2]) << 8 | Int(d[o + 3]) : 0 }

    /// The Windows Unicode (3,1) format 4 subtable as Unicode → glyph id.
    static func readCmap(_ d: [UInt8], _ base: Int) -> [UInt32: Int] {
        let n = u16(d, base + 2)
        var sub: Int?
        for i in 0..<n {
            let o = base + 4 + i * 8
            if u16(d, o) == 3, u16(d, o + 2) == 1 { sub = base + u32(d, o + 4) }
        }
        guard let s = sub, u16(d, s) == 4 else { return [:] }
        let segs = u16(d, s + 6) / 2
        let ends = s + 14, starts = ends + segs * 2 + 2, deltas = starts + segs * 2, ranges = deltas + segs * 2
        var out: [UInt32: Int] = [:]
        for i in 0..<segs {
            let end = u16(d, ends + i * 2), start = u16(d, starts + i * 2), delta = i16(d, deltas + i * 2), ro = u16(d, ranges + i * 2)
            guard start <= end, end != 0xFFFF || start != 0xFFFF else { continue }
            for c in start...end where c != 0xFFFF {
                var g: Int
                if ro == 0 { g = (c + delta) & 0xFFFF }
                else {
                    let at = ranges + i * 2 + ro + (c - start) * 2
                    g = u16(d, at); if g != 0 { g = (g + delta) & 0xFFFF }
                }
                if g != 0 { out[UInt32(c)] = g }
            }
        }
        return out
    }

    /// The font file with only these glyphs drawn (others empty, ids unchanged) and their advance widths set to
    /// `widths` (thousandths of the em), keeping the tables a PDF needs.
    func subset(keeping widths: [Int: Double]) -> Data? {
        guard let glyf = tables["glyf"], let loca = tables["loca"], let hmtx = tables["hmtx"], let hhea = tables["hhea"], let head = tables["head"] else { return nil }
        func offset(_ g: Int) -> Int { longLoca ? SystemFont.u32(data, loca.offset + g * 4) : SystemFont.u16(data, loca.offset + g * 2) * 2 }
        var keep = Set(widths.keys); keep.insert(0)
        // Parts of composite glyphs.
        var queue = Array(keep)
        while let g = queue.popLast() {
            guard g < numGlyphs else { continue }
            let s = glyf.offset + offset(g), e = glyf.offset + offset(g + 1)
            guard e - s > 10, SystemFont.i16(data, s) < 0 else { continue }
            var p = s + 10
            while p + 4 <= e {
                let flags = SystemFont.u16(data, p), comp = SystemFont.u16(data, p + 2)
                if !keep.contains(comp) { keep.insert(comp); queue.append(comp) }
                p += 4 + (flags & 1 != 0 ? 4 : 2)
                if flags & 8 != 0 { p += 2 } else if flags & 0x40 != 0 { p += 4 } else if flags & 0x80 != 0 { p += 8 }
                if flags & 0x20 == 0 { break }
            }
        }
        var newGlyf: [UInt8] = [], newLoca: [UInt8] = []
        func putLoca(_ v: Int) {
            if longLoca { newLoca += [UInt8(v >> 24 & 255), UInt8(v >> 16 & 255), UInt8(v >> 8 & 255), UInt8(v & 255)] }
            else { newLoca += [UInt8(v / 2 >> 8 & 255), UInt8(v / 2 & 255)] }
        }
        for g in 0..<numGlyphs {
            putLoca(newGlyf.count)
            if keep.contains(g) {
                let s = glyf.offset + offset(g), e = glyf.offset + offset(g + 1)
                if e > s, e <= data.count { newGlyf += data[s..<e] }
                while newGlyf.count % 4 != 0 { newGlyf.append(0) }
            }
        }
        putLoca(newGlyf.count)
        // Every glyph gets its own advance, so widths can follow the document.
        var newHmtx: [UInt8] = []
        let lsbBase = hmtx.offset + numberOfHMetrics * 4
        var maxAdvance = 0
        for g in 0..<numGlyphs {
            var adv = advance(g)
            let lsb = g < numberOfHMetrics ? SystemFont.u16(data, hmtx.offset + g * 4 + 2) : SystemFont.u16(data, lsbBase + (g - numberOfHMetrics) * 2)
            if let w = widths[g] { adv = Int((w * Double(unitsPerEm) / 1000).rounded()) }
            maxAdvance = max(maxAdvance, adv)
            newHmtx += [UInt8(adv >> 8 & 255), UInt8(adv & 255), UInt8(lsb >> 8 & 255), UInt8(lsb & 255)]
        }
        var newHhea = Array(data[hhea.offset..<hhea.offset + hhea.length])
        newHhea[10] = UInt8(maxAdvance >> 8 & 255); newHhea[11] = UInt8(maxAdvance & 255)
        newHhea[34] = UInt8(numGlyphs >> 8 & 255); newHhea[35] = UInt8(numGlyphs & 255)
        var newHead = Array(data[head.offset..<head.offset + head.length])
        for k in 8..<12 { newHead[k] = 0 }
        var out: [String: [UInt8]] = ["glyf": newGlyf, "loca": newLoca, "hmtx": newHmtx, "hhea": newHhea, "head": newHead]
        for t in ["cmap", "cvt ", "fpgm", "maxp", "name", "OS/2", "post", "prep"] {
            if let x = tables[t] { out[t] = Array(data[x.offset..<min(data.count, x.offset + x.length)]) }
        }
        return SystemFont.assemble(out)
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

    static func assemble(_ tables: [String: [UInt8]]) -> Data {
        let tags = tables.keys.sorted()
        let n = tags.count
        var pow2 = 1, log = 0
        while pow2 * 2 <= n { pow2 *= 2; log += 1 }
        func be16(_ v: Int) -> [UInt8] { [UInt8(v >> 8 & 255), UInt8(v & 255)] }
        func be32(_ v: UInt32) -> [UInt8] { [UInt8(v >> 24 & 255), UInt8(v >> 16 & 255), UInt8(v >> 8 & 255), UInt8(v & 255)] }
        var out: [UInt8] = [0, 1, 0, 0] + be16(n) + be16(pow2 * 16) + be16(log) + be16(n * 16 - pow2 * 16)
        var offset = 12 + n * 16
        var body: [UInt8] = []
        var headAt = 0
        for t in tags {
            let b = tables[t]!
            out += Array(t.utf8.prefix(4)) + be32(checksum(b)) + be32(UInt32(offset)) + be32(UInt32(b.count))
            if t == "head" { headAt = offset }
            body += b
            while body.count % 4 != 0 { body.append(0) }
            offset = 12 + n * 16 + body.count
        }
        out += body
        if headAt > 0 {
            let adj = 0xB1B0_AFBA &- checksum(out)
            out.replaceSubrange(headAt + 8..<headAt + 12, with: be32(adj))
        }
        return Data(out)
    }
}
