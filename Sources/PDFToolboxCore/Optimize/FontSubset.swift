import Foundation

/// TrueType tables in and out (our own reader and writer).
enum TrueTypeFont {
    /// The tables of a TrueType font (not a collection); nil when it isn't one.
    static func tables(_ d: Data) -> [String: [UInt8]]? {
        let b = [UInt8](d)
        guard b.count >= 12 else { return nil }
        let version = u32(b, 0)
        guard version == 0x0001_0000 || version == 0x7472_7565 else { return nil }   // 1.0 or 'true'
        let n = Int(u16(b, 4))
        var out: [String: [UInt8]] = [:]
        for k in 0..<n {
            let e = 12 + k * 16
            guard e + 16 <= b.count else { return nil }
            let tag = String(bytes: b[e..<(e + 4)], encoding: .ascii) ?? ""
            let off = Int(u32(b, e + 8)), len = Int(u32(b, e + 12))
            guard off >= 0, len >= 0, off + len <= b.count else { return nil }
            out[tag] = Array(b[off..<(off + len)])
        }
        return out
    }

    static func u16(_ b: [UInt8], _ o: Int) -> UInt16 { o + 1 < b.count ? UInt16(b[o]) << 8 | UInt16(b[o + 1]) : 0 }
    static func u32(_ b: [UInt8], _ o: Int) -> UInt32 { UInt32(u16(b, o)) << 16 | UInt32(u16(b, o + 2)) }
    static func put16(_ b: inout [UInt8], _ o: Int, _ v: UInt16) { b[o] = UInt8(v >> 8); b[o + 1] = UInt8(v & 0xFF) }

    /// A font file from tables: directory sorted by tag, 4-byte aligned, checksums and head's adjustment set.
    static func assemble(_ tables: [String: [UInt8]]) -> Data {
        var list = tables.sorted { $0.key < $1.key }
        if let i = list.firstIndex(where: { $0.key == "head" }), list[i].value.count >= 12 {
            for k in 8..<12 { list[i].value[k] = 0 }   // adjustment is worked out over the whole file below
        }
        let n = list.count
        var es = 0
        while (1 << (es + 1)) <= n { es += 1 }
        var dir: [UInt8] = []
        func w16(_ v: Int) { dir.append(UInt8((v >> 8) & 0xFF)); dir.append(UInt8(v & 0xFF)) }
        func w32(_ v: UInt32) { for s in [24, 16, 8, 0] { dir.append(UInt8((v >> UInt32(s)) & 0xFF)) } }
        w32(0x0001_0000); w16(n); w16((1 << es) * 16); w16(es); w16(n * 16 - (1 << es) * 16)
        var offset = 12 + n * 16
        var body: [UInt8] = []
        var headOffset = -1
        for (tag, t) in list {
            dir += Array(tag.utf8)
            w32(GlyphlessFont.checksum(t)); w32(UInt32(offset)); w32(UInt32(t.count))
            if tag == "head" { headOffset = offset }
            let padded = t + [UInt8](repeating: 0, count: (4 - t.count % 4) % 4)
            body += padded
            offset += padded.count
        }
        var all = dir + body
        if headOffset >= 0 {
            let adj = 0xB1B0_AFBA &- GlyphlessFont.checksum(all)
            all[headOffset + 8] = UInt8(adj >> 24); all[headOffset + 9] = UInt8((adj >> 16) & 0xFF)
            all[headOffset + 10] = UInt8((adj >> 8) & 0xFF); all[headOffset + 11] = UInt8(adj & 0xFF)
        }
        return Data(all)
    }

    /// Tables a PDF reader never uses for drawing (layout features, signatures, device hints).
    static let droppable: Set<String> = ["DSIG", "GSUB", "GPOS", "GDEF", "JSTF", "BASE", "kern", "morx", "mort", "feat", "hdmx", "VDMX", "LTSH", "PCLT"]

    /// The font with every glyph outside `keep` emptied (glyph numbers stay the same, so nothing that draws text
    /// changes). Composite glyphs keep their parts. nil when the font can't be read.
    static func subset(_ data: Data, keep wanted: Set<Int>) -> Data? {
        guard var t = tables(data), var head = t["head"], head.count >= 54, let maxp = t["maxp"], maxp.count >= 6,
              let loca = t["loca"], let glyf = t["glyf"] else { return nil }
        let numGlyphs = Int(u16(maxp, 4))
        let longLoca = u16(head, 50) != 0
        func offset(_ g: Int) -> Int { longLoca ? Int(u32(loca, g * 4)) : Int(u16(loca, g * 2)) * 2 }
        guard loca.count >= (longLoca ? 4 : 2) * (numGlyphs + 1) else { return nil }
        func glyph(_ g: Int) -> ArraySlice<UInt8> {
            let a = offset(g), b = offset(g + 1)
            guard a <= b, b <= glyf.count else { return [] }
            return glyf[a..<b]
        }
        // Glyph 0 (.notdef) always stays; composites pull in their parts.
        var keep = Set(wanted.filter { $0 >= 0 && $0 < numGlyphs }).union([0])
        var stack = Array(keep)
        while let g = stack.popLast() {
            let d = Array(glyph(g))
            guard d.count >= 10, Int16(bitPattern: u16(d, 0)) < 0 else { continue }
            var p = 10
            while p + 4 <= d.count {
                let flags = u16(d, p), part = Int(u16(d, p + 2))
                if part < numGlyphs, keep.insert(part).inserted { stack.append(part) }
                p += 4 + (flags & 0x1 != 0 ? 4 : 2)
                if flags & 0x8 != 0 { p += 2 } else if flags & 0x40 != 0 { p += 4 } else if flags & 0x80 != 0 { p += 8 }
                if flags & 0x20 == 0 { break }
            }
        }
        var newGlyf: [UInt8] = []
        var offsets: [Int] = []
        for g in 0..<numGlyphs {
            offsets.append(newGlyf.count)
            if keep.contains(g) {
                newGlyf += glyph(g)
                while newGlyf.count % 4 != 0 { newGlyf.append(0) }
            }
        }
        offsets.append(newGlyf.count)
        let useLong = newGlyf.count > 0x1FFFE
        var newLoca: [UInt8] = []
        for o in offsets {
            if useLong { for s in [24, 16, 8, 0] { newLoca.append(UInt8((o >> s) & 0xFF)) } }
            else { newLoca.append(UInt8((o / 2) >> 8)); newLoca.append(UInt8((o / 2) & 0xFF)) }
        }
        put16(&head, 50, useLong ? 1 : 0)
        t["head"] = head; t["glyf"] = newGlyf; t["loca"] = newLoca
        for tag in droppable { t[tag] = nil }
        return assemble(t)
    }
}

/// Which glyphs each embedded TrueType CID font draws (T-A3.49), for subsetting. Only fonts whose every use we can
/// read are listed: Type 0 fonts with Identity encoding over a TrueType (CIDFontType2) font. A font file also used by
/// form-field defaults or by anything not scanned (patterns, Type 3 glyphs) is left whole.
enum FontUsage {
    struct Plan {
        /// Font file stream (object number) → glyphs used.
        var glyphs: [Int: Set<Int>] = [:]
    }

    static func plan(_ f: PDFFile) -> Plan {
        var used: [Int: Set<Int>] = [:]
        var unsafe = Set<Int>()
        var scannedOwners = Set<Int>()

        /// Font file and code-to-glyph reading for a font, or nil when its uses can't be read.
        func reader(_ fontRef: PDFRef) -> (file: Int, gids: (Data) -> [Int])? {
            guard let font = f.dict(.ref(fontRef)), font.name("Subtype") == "Type0",
                  let enc = f.resolve(font["Encoding"]).nameValue, enc == "Identity-H" || enc == "Identity-V",
                  let desc = f.array(font["DescendantFonts"])?.first, let cid = f.dict(desc), cid.name("Subtype") == "CIDFontType2",
                  let fd = f.dict(cid["FontDescriptor"]), let ff = fd["FontFile2"]?.refValue else { return nil }
            var map: [UInt8]?
            if let m = cid["CIDToGIDMap"], f.resolve(m).nameValue != "Identity" {
                guard let r = m.refValue, let d = try? f.streamData(ref: r) else { return nil }
                map = [UInt8](d)
            }
            return (ff.num, { codes in
                let b = [UInt8](codes)
                var out: [Int] = []
                var i = 0
                while i + 1 < b.count {
                    let c = Int(b[i]) << 8 | Int(b[i + 1])
                    if let m = map { if c * 2 + 1 < m.count { out.append(Int(m[c * 2]) << 8 | Int(m[c * 2 + 1])) } } else { out.append(c) }
                    i += 2
                }
                return out
            })
        }

        /// The font file of any font, readable or not (to mark it unsafe).
        func fontFile(_ fontRef: PDFRef) -> Int? {
            guard let font = f.dict(.ref(fontRef)) else { return nil }
            var fd = f.dict(font["FontDescriptor"])
            if fd == nil, let desc = f.array(font["DescendantFonts"])?.first { fd = f.dict(f.dict(desc)?["FontDescriptor"]) }
            return (fd?["FontFile2"] ?? fd?["FontFile"] ?? fd?["FontFile3"])?.refValue?.num
        }

        func markFonts(_ res: PDFDict?) {
            for (_, v) in f.dict(res?["Font"])?.pairs ?? [] { if let r = v.refValue, let ff = fontFile(r) { unsafe.insert(ff) } }
        }

        func scan(_ data: Data, resources: PDFDict?, owner: Int?, depth: Int, visiting: Set<Int>) {
            guard depth < 12 else { return }
            if let o = owner { scannedOwners.insert(o) }
            let fonts = f.dict(resources?["Font"])
            let xobjects = f.dict(resources?["XObject"])
            var current: (file: Int, gids: (Data) -> [Int])?
            var saved: [(file: Int, gids: (Data) -> [Int])?] = []
            func show(_ s: Data) { if let c = current { used[c.file, default: []].formUnion(c.gids(s)) } }
            for op in PDFContent.tokenize(data) {
                switch op.name {
                case "q": saved.append(current)
                case "Q": if let c = saved.popLast() { current = c }
                case "Tf":
                    current = nil
                    if let name = op.operands.first?.nameValue, let r = fonts?[name]?.refValue {
                        if let rd = reader(r) { current = rd } else if let ff = fontFile(r) { unsafe.insert(ff) }
                    }
                case "Tj", "'": if let s = op.operands.last?.stringData { show(s) }
                case "\"": if let s = op.operands.last?.stringData { show(s) }
                case "TJ": for e in op.operands.first?.arrayValue ?? [] { if let s = e.stringData { show(s) } }
                case "Do":
                    guard let name = op.operands.first?.nameValue, let r = xobjects?[name]?.refValue, !visiting.contains(r.num),
                          case .stream(let d, _) = f.object(r), d.name("Subtype") == "Form", let content = try? f.streamData(ref: r) else { continue }
                    scan(content, resources: f.dict(d["Resources"]) ?? resources, owner: r.num, depth: depth + 1, visiting: visiting.union([r.num]))
                default: break
                }
            }
        }

        for i in 0..<f.pageCount {
            let pd = f.pages[i].dict
            if let content = try? f.pageContent(i) {
                scan(content, resources: f.dict(pd["Resources"]), owner: f.pages[i].ref?.num, depth: 0, visiting: [])
            }
            for a in f.array(pd["Annots"]) ?? [] {
                guard let ad = f.dict(a), let ap = f.dict(ad["AP"]) else { continue }
                for key in ["N", "R", "D"] {
                    guard let entry = ap[key] else { continue }
                    let streams: [PDFObject] = f.dict(entry).flatMap { d in d["Subtype"] == nil ? d.pairs.map(\.1) : nil } ?? [entry]
                    for s in streams {
                        guard let r = s.refValue, case .stream(let d, _) = f.object(r), let content = try? f.streamData(ref: r) else { continue }
                        scan(content, resources: f.dict(d["Resources"]), owner: r.num, depth: 1, visiting: [r.num])
                    }
                }
            }
        }
        // Fonts reachable from anything not scanned stay whole: form defaults, patterns, Type 3 glyphs, inherited resources.
        markFonts(f.dict(f.dict(f.catalog["AcroForm"])?["DR"]))
        for num in f.objectNumbers where !scannedOwners.contains(num) {
            // Page-tree nodes pass their resources down to the pages, which were scanned with them.
            guard let d = f.object(PDFRef(num)).dictValue, d.name("Type") != "Pages", let res = f.dict(d["Resources"]) else { continue }
            markFonts(res)
        }
        var plan = Plan()
        for (file, g) in used where !unsafe.contains(file) { plan.glyphs[file] = g }
        return plan
    }
}

extension PDFOptimizer {
    /// A subset copy of a TrueType font file stream, or nil to keep it.
    static func subsetFontFile(_ f: PDFFile, _ d: PDFDict, _ raw: Data, glyphs: Set<Int>) -> (PDFDict, Data)? {
        guard let plain = try? PDFFilters.decode(raw, dict: f.resolveFilterParams(d)), plain.remaining.isEmpty,
              let sub = TrueTypeFont.subset(plain.data, keep: glyphs), sub.count < plain.data.count else { return nil }
        let packed = PDFFilters.deflate(sub)
        guard packed.count < raw.count else { return nil }
        var nd = d
        nd["Filter"] = .name("FlateDecode"); nd["DecodeParms"] = nil; nd["DP"] = nil; nd["Length"] = nil
        nd["Length1"] = .int(sub.count)
        return (nd, packed)
    }
}
