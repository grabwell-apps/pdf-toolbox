import Foundation
import CoreGraphics

/// What a page uses, for standards checks and print checks: colour kinds, transparency, fonts, pictures and thin
/// lines, found by reading its content and everything it draws (forms, patterns, annotation appearances).
public struct PageUsage: Equatable {
    public var deviceRGB = false, deviceCMYK = false, deviceGray = false
    public var iccRGB = false, iccCMYK = false, iccGray = false, lab = false
    public var spotColours = Set<String>()
    public var transparency = false
    public var transparencyGroups = false
    /// Font names with no font program inside the file.
    public var unembeddedFonts = Set<String>()
    /// Fonts whose characters can't all be mapped to Unicode (no ToUnicode and no standard encoding).
    public var fontsWithoutUnicode = Set<String>()
    /// Effective resolution of each picture drawn (pixels per inch, the lower of the two directions).
    public var imagePPI: [Double] = []
    public var lzwStreams = 0
    public var hairlines = 0
    public var thinnestLine: Double?
    public var defaultSpaces = Set<String>()
}

enum ContentWalk {
    struct Target { var num: Int; var resources: PDFDict? }

    /// The content streams of a page (page contents, forms, tiling patterns and annotation appearances, each with the
    /// resources it uses), so they can be read or rewritten.
    static func streams(_ f: PDFFile, page i: Int, annotations: Bool = true) -> [Target] {
        var out: [Target] = []
        var seen = Set<Int>()
        let pageRes = f.dict(f.pages[i].dict["Resources"])
        func addForms(_ res: PDFDict?, depth: Int) {
            guard depth < 16, let res else { return }
            for (_, v) in f.dict(res["XObject"])?.pairs ?? [] {
                guard let r = v.refValue, !seen.contains(r.num), case .stream(let d, _) = f.object(r), d.name("Subtype") == "Form" else { continue }
                seen.insert(r.num)
                let own = f.dict(d["Resources"]) ?? res
                out.append(Target(num: r.num, resources: own))
                addForms(own, depth: depth + 1)
            }
            for (_, v) in f.dict(res["Pattern"])?.pairs ?? [] {
                guard let r = v.refValue, !seen.contains(r.num), case .stream(let d, _) = f.object(r), d.int("PatternType") == 1 else { continue }
                seen.insert(r.num)
                let own = f.dict(d["Resources"]) ?? res
                out.append(Target(num: r.num, resources: own))
                addForms(own, depth: depth + 1)
            }
        }
        let contents = f.resolve(f.pages[i].dict["Contents"])
        let refs: [PDFRef] = contents.arrayValue?.compactMap(\.refValue) ?? [f.pages[i].dict["Contents"]?.refValue].compactMap { $0 }
        for r in refs where !seen.contains(r.num) { seen.insert(r.num); out.append(Target(num: r.num, resources: pageRes)) }
        addForms(pageRes, depth: 0)
        if annotations {
            for a in f.array(f.pages[i].dict["Annots"]) ?? [] {
                guard let ad = f.dict(a), let ap = f.dict(ad["AP"]) else { continue }
                for key in ["N", "R", "D"] {
                    var states: [PDFObject] = []
                    if let r = ap[key]?.refValue, case .stream = f.object(r) { states = [ap[key]!] } else { states = f.dict(ap[key])?.pairs.map(\.1) ?? [] }
                    for s in states {
                        guard let r = s.refValue, !seen.contains(r.num), case .stream(let d, _) = f.object(r) else { continue }
                        seen.insert(r.num)
                        let own = f.dict(d["Resources"])
                        out.append(Target(num: r.num, resources: own))
                        addForms(own, depth: 1)
                    }
                }
            }
        }
        return out
    }

    /// The colour family of a colour space: "rgb", "cmyk", "gray", "iccrgb", "icccmyk", "iccgray", "lab", "sep:<name>",
    /// "pattern", "indexed:<base>".
    static func family(_ f: PDFFile, _ cs: PDFObject?, resources: PDFDict?, depth: Int = 0) -> String {
        guard depth < 6 else { return "?" }
        var o = f.resolve(cs)
        if case .name(let n) = o {
            switch n {
            case "DeviceRGB", "RGB": return "rgb"
            case "DeviceCMYK", "CMYK": return "cmyk"
            case "DeviceGray", "G": return "gray"
            case "Pattern": return "pattern"
            default:
                guard let named = f.dict(resources?["ColorSpace"])?[n] else { return "?" }
                o = f.resolve(named)
            }
        }
        if case .name = o { return family(f, o, resources: resources, depth: depth + 1) }
        guard let a = o.arrayValue, let kind = a.first?.nameValue else { return "?" }
        switch kind {
        case "ICCBased":
            let n = (a.count > 1 ? f.dict(a[1]) : nil)?.int("N") ?? { if a.count > 1, case .stream(let d, _) = f.resolve(a[1]) { return d.int("N") ?? 3 }; return 3 }()
            return n == 4 ? "icccmyk" : n == 1 ? "iccgray" : "iccrgb"
        case "CalRGB": return "iccrgb"
        case "CalGray": return "iccgray"
        case "Lab": return "lab"
        case "Separation": return "sep:" + (a.count > 1 ? (a[1].nameValue ?? "?") : "?")
        case "DeviceN": return "sep:" + ((a.count > 1 ? f.array(a[1]) : nil)?.compactMap(\.nameValue).joined(separator: "+") ?? "?")
        case "Indexed", "I": return "indexed:" + family(f, a.count > 1 ? a[1] : nil, resources: resources, depth: depth + 1)
        case "Pattern": return "pattern"
        default: return "?"
        }
    }

    static func note(_ fam: String, into u: inout PageUsage) {
        let base = fam.hasPrefix("indexed:") ? String(fam.dropFirst(8)) : fam
        switch base {
        case "rgb": u.deviceRGB = true
        case "cmyk": u.deviceCMYK = true
        case "gray": u.deviceGray = true
        case "iccrgb": u.iccRGB = true
        case "icccmyk": u.iccCMYK = true
        case "iccgray": u.iccGray = true
        case "lab": u.lab = true
        default:
            if base.hasPrefix("sep:") { let n = String(base.dropFirst(4)); if !["All", "None", "Black", "?"].contains(n) { u.spotColours.insert(n) } }
        }
    }

    static func fontEmbedded(_ f: PDFFile, _ font: PDFDict) -> Bool {
        if font.name("Subtype") == "Type3" { return true }
        var fd = f.dict(font["FontDescriptor"])
        if font.name("Subtype") == "Type0", let desc = f.array(font["DescendantFonts"])?.first, let dd = f.dict(desc) { fd = f.dict(dd["FontDescriptor"]) }
        guard let fd else { return false }
        return fd["FontFile"] != nil || fd["FontFile2"] != nil || fd["FontFile3"] != nil
    }

    static func fontHasUnicode(_ f: PDFFile, _ font: PDFDict) -> Bool {
        if font["ToUnicode"] != nil { return true }
        if font.name("Subtype") == "Type0" {
            let enc = font.name("Encoding") ?? ""
            return enc.hasPrefix("Uni") || enc.hasSuffix("UCS2") || enc.hasSuffix("UTF16")
        }
        let enc = f.resolve(font["Encoding"])
        if let n = enc.nameValue { return ["WinAnsiEncoding", "MacRomanEncoding", "StandardEncoding"].contains(n) }
        if let d = enc.dictValue { return d["Differences"] == nil || d.name("BaseEncoding") != nil }
        return font.name("Subtype") != "Type3" && fontEmbedded(f, font) == false
    }

    /// Reads one page.
    static func usage(_ f: PDFFile, page i: Int, hairline: Double = 0.25) -> PageUsage {
        var u = PageUsage()
        var seenFonts = Set<Int>()
        for t in streams(f, page: i) {
            guard let data = try? f.streamData(ref: PDFRef(t.num)) else { continue }
            if case .stream(let d, _) = f.object(PDFRef(t.num)) {
                if f.dict(d["Group"])?.name("S") == "Transparency", d.name("Subtype") == "Form" { u.transparencyGroups = true }
            }
            let res = t.resources
            for k in ["DefaultRGB", "DefaultCMYK", "DefaultGray"] where f.dict(res?["ColorSpace"])?[k] != nil { u.defaultSpaces.insert(k) }
            var ctm = PDFContent.identity, saved: [(PDFContent.Matrix, Double)] = [], lw = 1.0
            for op in PDFContent.tokenize(data) {
                let n = op.operands.compactMap(\.numberValue)
                switch op.name {
                case "q": saved.append((ctm, lw))
                case "Q": if let s = saved.popLast() { ctm = s.0; lw = s.1 }
                case "cm": if let m = PDFContent.matrix(op.operands) { ctm = PDFContent.concat(m, ctm) }
                case "w": if let v = n.first { lw = v }
                case "S", "s", "B", "B*", "b", "b*":
                    let scale = sqrt(abs(ctm[0] * ctm[3] - ctm[1] * ctm[2]))
                    let width = lw * scale
                    u.thinnestLine = min(u.thinnestLine ?? width, width)
                    if width < hairline { u.hairlines += 1 }
                case "rg", "RG": u.deviceRGB = true
                case "k", "K": u.deviceCMYK = true
                case "g", "G": u.deviceGray = true
                case "cs", "CS": note(family(f, op.operands.first, resources: res), into: &u)
                case "sh":
                    if let name = op.operands.first?.nameValue, let sd = f.dict(f.dict(res?["Shading"])?[name]) { note(family(f, sd["ColorSpace"], resources: res), into: &u) }
                case "gs":
                    if let name = op.operands.first?.nameValue, let gd = f.dict(f.dict(res?["ExtGState"])?[name]) {
                        if let sm = gd["SMask"], f.resolve(sm).nameValue != "None" { u.transparency = true }
                        if let ca = gd["CA"]?.numberValue ?? f.resolve(gd["CA"]).numberValue, ca < 1 { u.transparency = true }
                        if let ca = gd["ca"]?.numberValue ?? f.resolve(gd["ca"]).numberValue, ca < 1 { u.transparency = true }
                        if let bm = f.resolve(gd["BM"]).nameValue ?? f.array(gd["BM"])?.first?.nameValue, !["Normal", "Compatible"].contains(bm) { u.transparency = true }
                    }
                case "Tf":
                    guard let name = op.operands.first?.nameValue, let ref = f.dict(res?["Font"])?[name] else { continue }
                    let key = ref.refValue?.num ?? -(seenFonts.count + 1)
                    guard !seenFonts.contains(key), let fd = f.dict(ref) else { continue }
                    seenFonts.insert(key)
                    let base = fd.name("BaseFont") ?? name
                    if !fontEmbedded(f, fd) { u.unembeddedFonts.insert(base) }
                    if !fontHasUnicode(f, fd) { u.fontsWithoutUnicode.insert(base) }
                case "Do":
                    guard let name = op.operands.first?.nameValue, let r = f.dict(res?["XObject"])?[name]?.refValue, case .stream(let d, _) = f.object(r), d.name("Subtype") == "Image" else { continue }
                    if d["SMask"] != nil || d.int("SMaskInData").map({ $0 > 0 }) == true { u.transparency = true }
                    if d["ImageMask"]?.boolValue != true { note(family(f, d["ColorSpace"], resources: res), into: &u) }
                    let filters = f.resolve(d["Filter"])
                    if filters.nameValue == "LZWDecode" || (filters.arrayValue ?? []).contains(where: { $0.nameValue == "LZWDecode" }) { u.lzwStreams += 1 }
                    let w = Double(d.int("Width") ?? 0), h = Double(d.int("Height") ?? 0)
                    let sx = sqrt(ctm[0] * ctm[0] + ctm[1] * ctm[1]), sy = sqrt(ctm[2] * ctm[2] + ctm[3] * ctm[3])
                    if sx > 0.5, sy > 0.5, w > 1, h > 1 { u.imagePPI.append(min(w / (sx / 72), h / (sy / 72))) }
                case "BI":
                    guard op.operands.count == 2, let d = op.operands[0].dictValue else { continue }
                    let e = PDFLayoutInline.expand(d)
                    if e["ImageMask"]?.boolValue != true { note(family(f, e["ColorSpace"], resources: res), into: &u) }
                default: break
                }
            }
        }
        return u
    }
}

/// Colour arithmetic for conversions (simple device formulas: no colour profiles).
enum ColourMath {
    static func grey(r: Double, g: Double, b: Double) -> Double { min(1, max(0, 0.3 * r + 0.59 * g + 0.11 * b)) }
    static func grey(c: Double, m: Double, y: Double, k: Double) -> Double { max(0, 1 - min(1, 0.3 * c + 0.59 * m + 0.11 * y + k)) }
    static func cmyk(r: Double, g: Double, b: Double) -> [Double] {
        let k = 1 - max(r, g, b)
        if k >= 1 { return [0, 0, 0, 1] }
        return [(1 - r - k) / (1 - k), (1 - g - k) / (1 - k), (1 - b - k) / (1 - k), k]
    }
}

/// Changes colours in content: everything to greys, or RGB and grey to CMYK; pictures, shadings, annotation colours
/// and appearances included. Spot colours stay (they print on their own plate).
public enum ColourConversion {
    public enum Target: String, Codable, CaseIterable, Sendable { case grey, cmyk }

    public struct Result { public var data: Data; public var keptSpotColours: Set<String>; public var unchangedShadings: Int; public var pictures: Int }

    public static func convert(_ f: PDFFile, pages: [Int]? = nil, to target: Target, producer: String) throws -> Result {
        try PageJob.check(f, name: "", modify: true)
        let list = (pages ?? Array(0..<f.pageCount)).filter { $0 >= 0 && $0 < f.pageCount }
        var targets: [Int: PDFDict?] = [:]
        var spots = Set<String>()
        for i in list { for t in ContentWalk.streams(f, page: i) { targets[t.num] = t.resources } }
        // Pictures, shadings and colour spaces reachable from those streams.
        var imageRefs = Set<Int>(), shadingRefs = Set<Int>()
        func collect(_ res: PDFDict?) {
            for (_, v) in f.dict(res?["XObject"])?.pairs ?? [] { if let r = v.refValue, case .stream(let d, _) = f.object(r), d.name("Subtype") == "Image" { imageRefs.insert(r.num); if let sm = d["SMask"]?.refValue { _ = sm } } }
            for (_, v) in f.dict(res?["Shading"])?.pairs ?? [] { if let r = v.refValue { shadingRefs.insert(r.num) } }
            for (_, v) in f.dict(res?["Pattern"])?.pairs ?? [] { if let pd = f.dict(v), let sh = pd["Shading"]?.refValue { shadingRefs.insert(sh.num) } }
        }
        for (_, res) in targets { collect(res) }
        var unchangedShadings = 0, pictures = 0
        let c = PDFComposer.wholeDocument(f, producer: producer)
        c.objectTransform = { file, num, obj in
            if let res = targets[num], case .stream(var d, _) = obj, let data = try? file.streamData(ref: PDFRef(num)) {
                let ops = rewrite(PDFContent.tokenize(data), file: file, resources: res ?? nil, target: target, spots: &spots)
                d["Filter"] = .name("FlateDecode"); d["DecodeParms"] = nil; d["Length"] = nil
                return .stream(d, PDFFilters.deflate(PDFContent.serialize(ops)))
            }
            if imageRefs.contains(num), case .stream(let d, let raw) = obj, let img = convertImage(file, d, raw, target: target) { pictures += 1; return img }
            if shadingRefs.contains(num) {
                if let s = convertShading(file, obj, target: target) { return s }
                unchangedShadings += 1
            }
            // Annotation colours.
            if case .dict(var d) = obj, d.name("Type") == "Annot" || d["Rect"] != nil && d["Subtype"] != nil {
                for k in ["C", "IC"] { if let a = file.array(d[k]) { d[k] = .array(convertColour(a.compactMap(\.numberValue), target: target).map { .real($0) }) } }
                if var mk = file.dict(d["MK"]) {
                    for k in ["BC", "BG"] { if let a = file.array(mk[k]) { mk[k] = .array(convertColour(a.compactMap(\.numberValue), target: target).map { .real($0) }) } }
                    d["MK"] = .dict(mk)
                }
                return .dict(d)
            }
            return obj
        }
        let data = try c.write()
        return Result(data: data, keptSpotColours: spots, unchangedShadings: unchangedShadings, pictures: pictures)
    }

    /// A colour given by 1, 3 or 4 numbers in the target space.
    static func convertColour(_ v: [Double], target: Target) -> [Double] {
        switch (v.count, target) {
        case (3, .grey): return [ColourMath.grey(r: v[0], g: v[1], b: v[2])]
        case (4, .grey): return [ColourMath.grey(c: v[0], m: v[1], y: v[2], k: v[3])]
        case (3, .cmyk): return ColourMath.cmyk(r: v[0], g: v[1], b: v[2])
        case (1, .cmyk): return [0, 0, 0, 1 - v[0]]
        default: return v
        }
    }

    static func rewrite(_ ops: [PDFContent.Op], file f: PDFFile, resources: PDFDict?, target: Target, spots: inout Set<String>) -> [PDFContent.Op] {
        var out: [PDFContent.Op] = []
        var fillComps = 1, strokeComps = 1           // components of the current non-device space being converted
        var fillKeep = false, strokeKeep = false      // spot, pattern or unknown spaces are left alone
        let targetName = target == .grey ? "DeviceGray" : "DeviceCMYK"
        func colourOp(_ v: [Double], stroke: Bool) -> PDFContent.Op {
            let c = convertColour(v, target: target)
            if c.count == 1 { return PDFContent.Op(stroke ? "G" : "g", c.map { .real($0) }) }
            if c.count == 4 { return PDFContent.Op(stroke ? "K" : "k", c.map { .real($0) }) }
            return PDFContent.Op(stroke ? "RG" : "rg", c.map { .real($0) })
        }
        for op in ops {
            let n = op.operands.compactMap(\.numberValue)
            switch op.name {
            case "rg", "RG": out.append(n.count == 3 ? colourOp(n, stroke: op.name == "RG") : op)
            case "k", "K":
                if target == .grey, n.count == 4 { out.append(colourOp(n, stroke: op.name == "K")) } else { out.append(op) }
            case "g", "G":
                if target == .cmyk, n.count == 1 { out.append(colourOp(n, stroke: op.name == "G")) } else { out.append(op) }
            case "cs", "CS":
                let stroke = op.name == "CS"
                let fam = ContentWalk.family(f, op.operands.first, resources: resources)
                var comps = 0
                switch fam {
                case "rgb", "iccrgb": comps = 3
                case "cmyk", "icccmyk": comps = target == .grey ? 4 : 0
                case "gray", "iccgray": comps = target == .cmyk ? 1 : 0
                case "lab": comps = -1
                default: comps = 0
                }
                if fam.hasPrefix("sep:") { spots.insert(String(fam.dropFirst(4))) }
                if comps == 0 {
                    if stroke { strokeKeep = true } else { fillKeep = true }
                    out.append(op)
                    if fam == "gray" || fam == "cmyk" || fam == "iccgray" || fam == "icccmyk" { if stroke { strokeKeep = false; strokeComps = 0 } else { fillKeep = false; fillComps = 0 } }
                    continue
                }
                if stroke { strokeKeep = false; strokeComps = comps } else { fillKeep = false; fillComps = comps }
                out.append(PDFContent.Op(op.name, [.name(targetName)]))
            case "sc", "scn", "SC", "SCN":
                let stroke = op.name.hasPrefix("S")
                let keep = stroke ? strokeKeep : fillKeep, comps = stroke ? strokeComps : fillComps
                if keep || comps == 0 || op.operands.contains(where: { $0.nameValue != nil }) { out.append(op); continue }
                var v = n
                if comps == -1, v.count >= 1 { v = [v[0] / 100] }                       // Lab: lightness as grey
                let c = comps == -1 ? (target == .grey ? v : [0, 0, 0, 1 - v[0]]) : convertColour(v, target: target)
                out.append(PDFContent.Op(op.name, c.map { .real($0) }))
            case "BI":
                guard op.operands.count == 2, let d = op.operands[0].dictValue, case .string(let bytes, _) = op.operands[1] else { out.append(op); continue }
                let e = PDFLayoutInline.expand(d)
                if let conv = convertImage(f, e, bytes, target: target), case .stream(var nd, let nb) = conv {
                    nd["Length"] = nil
                    out.append(PDFContent.Op("BI", [.dict(nd), .string(nb, hex: false)]))
                } else { out.append(op) }
            default: out.append(op)
            }
        }
        return out
    }

    static func convertImage(_ f: PDFFile, _ d: PDFDict, _ raw: Data, target: Target) -> PDFObject? {
        guard d["ImageMask"]?.boolValue != true else { return nil }
        let cs = f.resolve(d["ColorSpace"])
        // Indexed pictures: only the palette changes.
        if let a = cs.arrayValue, let k = a.first?.nameValue, k == "Indexed" || k == "I", a.count == 4 {
            let baseComps = PDFOptimizer.components(f, a[1]) ?? 0
            guard baseComps == 3 || (baseComps == 4 && target == .grey) || (baseComps == 1 && target == .cmyk) else { return nil }
            let table: Data
            switch f.resolve(a[3]) { case .string(let s, _): table = s; case .stream: table = (try? f.streamData(a[3])) ?? Data(); default: return nil }
            let bytes = [UInt8](table)
            var out: [UInt8] = []
            var k2 = 0
            while k2 + baseComps <= bytes.count {
                let v = bytes[k2..<k2 + baseComps].map { Double($0) / 255 }
                out += convertColour(v, target: target).map { UInt8(max(0, min(255, ($0 * 255).rounded()))) }
                k2 += baseComps
            }
            var nd = d
            nd["ColorSpace"] = .array([.name("Indexed"), .name(target == .grey ? "DeviceGray" : "DeviceCMYK"), a[2], .string(Data(out), hex: true)])
            return .stream(nd, raw)
        }
        guard let comps = PDFOptimizer.components(f, d["ColorSpace"]), comps == 3 || (comps == 4 && target == .grey) || (comps == 1 && target == .cmyk),
              let (px, wasJPEG) = PDFOptimizer.decodePixels(f, d, raw, isMask: false), px.components == comps else { return nil }
        let outComps = target == .grey ? 1 : 4
        var bytes = [UInt8](repeating: 0, count: px.width * px.height * outComps)
        for p in 0..<(px.width * px.height) {
            let v = (0..<comps).map { Double(px.bytes[p * comps + $0]) / 255 }
            let c = convertColour(v, target: target)
            for k in 0..<outComps { bytes[p * outComps + k] = UInt8(max(0, min(255, (c[k] * 255).rounded()))) }
        }
        let np = PDFOptimizer.Pixels(width: px.width, height: px.height, components: outComps, bytes: bytes)
        var nd = PDFDict()
        for (k, v) in d.pairs where !["Filter", "DecodeParms", "Length", "ColorSpace", "Decode", "BitsPerComponent"].contains(k) { nd[k] = v }
        nd["ColorSpace"] = .name(target == .grey ? "DeviceGray" : "DeviceCMYK")
        nd["BitsPerComponent"] = .int(8)
        if wasJPEG, let jpg = PDFOptimizer.jpeg(np, quality: 0.85) {
            nd["Filter"] = .name("DCTDecode")
            return .stream(nd, jpg)
        }
        nd["Filter"] = .name("FlateDecode")
        return .stream(nd, PDFFilters.deflate(Data(bytes)))
    }

    /// Shadings whose colours come from exponential functions (also stitched): the end colours are converted.
    static func convertShading(_ f: PDFFile, _ obj: PDFObject, target: Target) -> PDFObject? {
        var dict: PDFDict, stream: Data?
        switch obj {
        case .dict(let d): dict = d; stream = nil
        case .stream(let d, let s): dict = d; stream = s
        default: return nil
        }
        guard stream == nil else { return nil }       // mesh shadings keep their colours
        let cs = ContentWalk.family(f, dict["ColorSpace"], resources: nil)
        let comps = cs == "rgb" || cs == "iccrgb" ? 3 : cs == "cmyk" || cs == "icccmyk" ? 4 : cs == "gray" || cs == "iccgray" ? 1 : 0
        guard comps > 0, comps != (target == .grey ? 1 : 4) else { return nil }
        func fn(_ o: PDFObject?) -> PDFObject? {
            guard let fd = f.dict(o) else { return nil }
            switch fd.int("FunctionType") {
            case 2:
                var n = fd
                for k in ["C0", "C1"] {
                    let v = f.array(fd[k])?.compactMap(\.numberValue) ?? (k == "C0" ? [Double](repeating: 0, count: comps) : [Double](repeating: 1, count: comps))
                    n[k] = .array(convertColour(v, target: target).map { .real($0) })
                }
                return .dict(n)
            case 3:
                var n = fd
                var subs: [PDFObject] = []
                for s in f.array(fd["Functions"]) ?? [] { guard let c = fn(s) else { return nil }; subs.append(c) }
                n["Functions"] = .array(subs)
                return .dict(n)
            default: return nil
            }
        }
        guard let newFn = fn(dict["Function"]) else { return nil }
        dict["Function"] = newFn
        dict["ColorSpace"] = .name(target == .grey ? "DeviceGray" : "DeviceCMYK")
        if let bg = f.array(dict["Background"]) { dict["Background"] = .array(convertColour(bg.compactMap(\.numberValue), target: target).map { .real($0) }) }
        return .dict(dict)
    }
}

/// Lines thinner than a width are drawn at that width (T-A9.172).
public enum Hairlines {
    public static func fix(_ f: PDFFile, pages: [Int]? = nil, minimum: Double = 0.25, producer: String) throws -> (data: Data, changed: Int) {
        try PageJob.check(f, name: "", modify: true)
        let list = (pages ?? Array(0..<f.pageCount)).filter { $0 >= 0 && $0 < f.pageCount }
        var targets = Set<Int>()
        for i in list { for t in ContentWalk.streams(f, page: i, annotations: false) { targets.insert(t.num) } }
        var changed = 0
        let c = PDFComposer.wholeDocument(f, producer: producer)
        c.objectTransform = { file, num, obj in
            guard targets.contains(num), case .stream(var d, _) = obj, let data = try? file.streamData(ref: PDFRef(num)) else { return obj }
            var ops = PDFContent.tokenize(data)
            var ctm = PDFContent.identity, saved: [PDFContent.Matrix] = []
            var touched = false
            for k in ops.indices {
                switch ops[k].name {
                case "q": saved.append(ctm)
                case "Q": if let s = saved.popLast() { ctm = s }
                case "cm": if let m = PDFContent.matrix(ops[k].operands) { ctm = PDFContent.concat(m, ctm) }
                case "w":
                    guard let v = ops[k].operands.first?.numberValue else { continue }
                    let scale = max(1e-6, sqrt(abs(ctm[0] * ctm[3] - ctm[1] * ctm[2])))
                    if v * scale < minimum - 1e-9 { ops[k].operands = [.real(minimum / scale)]; touched = true; changed += 1 }
                default: break
                }
            }
            // A stream that strokes without setting a width uses 1 (never a hairline), so only set widths change.
            guard touched else { return obj }
            d["Filter"] = .name("FlateDecode"); d["DecodeParms"] = nil; d["Length"] = nil
            return .stream(d, PDFFilters.deflate(PDFContent.serialize(ops)))
        }
        return (try c.write(), changed)
    }
}

extension PDFComposer {
    /// A composer that writes the whole document back: every page in order, bookmarks, tags, attachments and form,
    /// and the file's protection when it was opened with its password (standards that forbid encryption pass false).
    public static func wholeDocument(_ f: PDFFile, producer: String, keepProtection: Bool = true) -> PDFComposer {
        let c = PDFComposer()
        c.primary = f; c.keepStructure = true; c.attachmentSources = [f]; c.outline = f.outline; c.producer = producer
        c.pages = (0..<f.pageCount).map { PDFComposer.Page(file: f, index: $0) }
        if keepProtection, let sec = f.security, sec.isAuthenticated { c.encryption = sec; c.encryptionID = f.trailerID.first }
        return c
    }
}
