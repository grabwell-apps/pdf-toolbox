import Foundation
import CoreGraphics
import ImageIO
#if canImport(CTesseract)
import CTesseract
#endif

/// A 1-bit picture: rows packed most-significant bit first, 1 = ink (black, or painted for a stencil mask).
struct Bitonal: Equatable {
    var width: Int, height: Int
    var bytesPerRow: Int { (width + 7) / 8 }
    var bits: [UInt8]

    init(width: Int, height: Int, bits: [UInt8]? = nil) {
        self.width = width; self.height = height
        self.bits = bits ?? [UInt8](repeating: 0, count: ((width + 7) / 8) * height)
    }
    func ink(_ x: Int, _ y: Int) -> Bool { bits[y * bytesPerRow + x >> 3] & (0x80 >> UInt8(x & 7)) != 0 }
    mutating func set(_ x: Int, _ y: Int) { bits[y * bytesPerRow + x >> 3] |= 0x80 >> UInt8(x & 7) }

    /// The PDF form of the same picture with no Decode array: 1 = white (DeviceGray), 0 = ink.
    var pdfSamples: Data {
        var d = Data(bits.map { ~$0 })
        let tail = width % 8
        if tail != 0 {   // padding bits are white too
            let pad = UInt8(0xFF >> tail)
            for y in 0..<height { d[y * bytesPerRow + bytesPerRow - 1] |= pad }
        }
        return d
    }
}

/// JBIG2 encoding through jbig2enc (Apache-2.0), built into the app with Tesseract; absent when that build isn't.
public enum JBIG2 {
    #if canImport(CTesseract)
    public static let available = true
    #else
    public static let available = false
    #endif

    /// Lossless: one generic region per picture (PDF embedded form, no file header).
    static func generic(_ b: Bitonal, ppi: Int = 300) -> Data? {
        #if canImport(CTesseract)
        var len: Int32 = 0
        let out = b.bits.withUnsafeBufferPointer { p in
            gpdf_jbig2_generic(p.baseAddress, Int32(b.width), Int32(b.height), Int32(b.bytesPerRow), Int32(ppi), Int32(ppi), &len)
        }
        guard let out, len > 0 else { return nil }
        defer { gpdf_jbig2_free(out) }
        return Data(bytes: out, count: Int(len))
        #else
        return nil
        #endif
    }

    /// Smaller: the pictures share one dictionary of symbol shapes (the JBIG2Globals stream). Look-alike shapes are
    /// merged, so a character can come out as a similar one; offered only as an explicit choice.
    static func symbols(_ pages: [Bitonal], threshold: Double = 0.85, ppi: Int = 300) -> (globals: Data, pages: [Data])? {
        #if canImport(CTesseract)
        guard !pages.isEmpty, let ctx = gpdf_jbig2_begin(Float(threshold), 0.5, Int32(ppi), Int32(ppi)) else { return nil }
        defer { gpdf_jbig2_end(ctx) }
        for b in pages {
            b.bits.withUnsafeBufferPointer { p in gpdf_jbig2_add(ctx, p.baseAddress, Int32(b.width), Int32(b.height), Int32(b.bytesPerRow)) }
        }
        func take(_ p: UnsafeMutablePointer<UInt8>?, _ len: Int32) -> Data? {
            guard let p, len > 0 else { return nil }
            defer { gpdf_jbig2_free(p) }
            return Data(bytes: p, count: Int(len))
        }
        var len: Int32 = 0
        guard let globals = take(gpdf_jbig2_globals(ctx, &len), len) else { return nil }
        var out: [Data] = []
        for i in pages.indices {
            guard let d = take(gpdf_jbig2_page(ctx, Int32(i), &len), len) else { return nil }
            out.append(d)
        }
        return (globals, out)
        #else
        return nil
        #endif
    }
}

/// Turning scanned pictures into smaller forms (T-A3.45, T-A3.16): 1-bit pictures as JBIG2, scans as black and
/// white, or layered ("mixed raster"): a sharp 1-bit text layer over a low-resolution background picture.
enum ScanCompression {

    // MARK: reading 1-bit pictures

    /// The ink of a 1-bit grey picture or stencil mask; nil when we can't read it or it isn't one.
    static func bitonal(_ f: PDFFile, _ d: PDFDict, _ raw: Data) -> Bitonal? {
        guard let w = d.int("Width"), let h = d.int("Height"), w > 0, h > 0, w * h < 400_000_000 else { return nil }
        let isStencil = f.resolve(d["ImageMask"]).boolValue == true
        guard isStencil || (f.resolve(d["BitsPerComponent"]).intValue == 1 && PDFOptimizer.components(f, d["ColorSpace"]) == 1) else { return nil }
        if d["Mask"]?.arrayValue != nil { return nil }   // a colour key names sample values; keep those as they are
        // Which sample value is ink: 0, unless the Decode array is [1 0].
        var inkIsOne = false
        if let dec = f.resolve(d["Decode"]).arrayValue {
            guard dec.count == 2, let a = dec[0].numberValue, let b = dec[1].numberValue else { return nil }
            if a == 1 && b == 0 { inkIsOne = true } else if !(a == 0 && b == 1) { return nil }
        }
        guard let dec = try? PDFFilters.decode(raw, dict: f.resolveFilterParams(d)) else { return nil }
        let rowBytes = (w + 7) / 8
        if dec.remaining.isEmpty {
            guard dec.data.count >= rowBytes * h else { return nil }
            let src = [UInt8](dec.data.prefix(rowBytes * h))
            return Bitonal(width: w, height: h, bits: inkIsOne ? src : src.map { ~$0 })
        }
        guard dec.remaining.count == 1, ["CCITTFaxDecode", "CCF"].contains(dec.remaining[0].0) else { return nil }
        return ccitt(dec.data, params: dec.remaining[0].1 ?? PDFDict(), width: w, height: h, inkIsOne: inkIsOne)
    }

    /// Decodes CCITT fax data by wrapping it in a minimal TIFF for ImageIO.
    static func ccitt(_ data: Data, params p: PDFDict, width w: Int, height h: Int, inkIsOne: Bool) -> Bitonal? {
        let k = p.int("K") ?? 0
        let columns = p.int("Columns") ?? 1728
        guard columns == w else { return nil }
        let blackIs1 = p["BlackIs1"]?.boolValue ?? false
        let byteAlign = p["EncodedByteAlign"]?.boolValue ?? false
        let compression = k < 0 ? 4 : 3
        var t4: UInt32 = k > 0 ? 1 : 0
        if byteAlign { t4 |= 4 }
        guard let tiff = minimalTIFF(width: w, height: h, compression: compression, t4Options: compression == 3 ? t4 : nil, data: data),
              let src = CGImageSourceCreateWithData(tiff as CFData, nil), let img = CGImageSourceCreateImageAtIndex(src, 0, nil),
              img.width == w, img.height == h, let px = PDFOptimizer.draw(img, width: w, height: h, components: 1) else { return nil }
        // A black pixel on screen is sample 0 (or 1 with BlackIs1); ink is sample 0 (or 1 with Decode [1 0]).
        var b = Bitonal(width: w, height: h)
        for y in 0..<h {
            for x in 0..<w {
                let black = px.bytes[y * w + x] < 128
                let sample = black == blackIs1
                if sample == inkIsOne { b.set(x, y) }
            }
        }
        return b
    }

    static func minimalTIFF(width: Int, height: Int, compression: Int, t4Options: UInt32?, data: Data) -> Data? {
        var entries: [(UInt16, UInt16, UInt32)] = [   // tag, type (3 short, 4 long), value
            (256, 4, UInt32(width)), (257, 4, UInt32(height)), (258, 3, 1), (259, 3, UInt32(compression)),
            (262, 3, 0),   // white is zero: fax runs decode to black on white
            (273, 4, 0), (277, 3, 1), (278, 4, UInt32(height)), (279, 4, UInt32(data.count)),
        ]
        if let t = t4Options { entries.append((compression == 3 ? 292 : 293, 4, t)) }
        entries.sort { $0.0 < $1.0 }
        let ifdSize = 2 + entries.count * 12 + 4
        let dataOffset = UInt32(8 + ifdSize)
        var out = Data([0x49, 0x49, 42, 0])
        func u16(_ v: UInt16) { out.append(UInt8(v & 0xFF)); out.append(UInt8(v >> 8)) }
        func u32(_ v: UInt32) { for s in stride(from: 0, to: 32, by: 8) { out.append(UInt8((v >> UInt32(s)) & 0xFF)) } }
        u32(8)
        u16(UInt16(entries.count))
        for (tag, type, value) in entries {
            u16(tag); u16(type); u32(1)
            let v = tag == 273 ? dataOffset : value
            if type == 3 { u16(UInt16(v)); u16(0) } else { u32(v) }
        }
        u32(0)
        out.append(data)
        return out
    }

    // MARK: telling scans from designed pages

    /// Whether content (and the forms it draws) shows visible text; text in render mode 3 or 7 (an invisible OCR
    /// layer, or clipping only) doesn't count.
    static func showsText(_ f: PDFFile, _ data: Data, resources: PDFDict?, depth: Int = 0, visiting: Set<Int> = []) -> Bool {
        guard depth < 8 else { return false }
        var mode = 0
        var saved: [Int] = []
        let xobjects = f.dict(resources?["XObject"])
        for op in PDFContent.tokenize(data) {
            switch op.name {
            case "q": saved.append(mode)
            case "Q": if let m = saved.popLast() { mode = m }
            case "Tr": mode = op.operands.first?.numberValue.map { Int($0) } ?? mode
            case "Tj", "TJ", "'", "\"":
                if mode != 3 && mode != 7 { return true }
            case "Do":
                guard let name = op.operands.first?.nameValue, let ref = xobjects?[name]?.refValue, !visiting.contains(ref.num),
                      case .stream(let d, _) = f.object(ref), d.name("Subtype") == "Form", let content = try? f.streamData(ref: ref) else { continue }
                if showsText(f, content, resources: f.dict(d["Resources"]) ?? resources, depth: depth + 1, visiting: visiting.union([ref.num])) { return true }
            default: break
            }
        }
        return false
    }

    // MARK: thresholding

    /// Brightness 0…255 per pixel of a grey or RGB picture; `invert` for a grey picture with Decode [1 0].
    static func luminance(_ p: PDFOptimizer.Pixels, invert: Bool = false) -> [UInt8] {
        let n = p.width * p.height
        var out = [UInt8](repeating: 0, count: n)
        if p.components == 1 {
            for i in 0..<n { out[i] = invert ? 255 - p.bytes[i] : p.bytes[i] }
        } else {
            for i in 0..<n {
                let r = Int(p.bytes[i * 3]), g = Int(p.bytes[i * 3 + 1]), b = Int(p.bytes[i * 3 + 2])
                out[i] = UInt8((r * 299 + g * 587 + b * 114) / 1000)
            }
        }
        return out
    }

    /// A threshold between the ink and paper brightness peaks (Otsu's method over the histogram).
    static func threshold(_ lum: [UInt8]) -> UInt8 {
        var hist = [Int](repeating: 0, count: 256)
        for v in lum { hist[Int(v)] += 1 }
        let total = Double(lum.count)
        guard total > 0 else { return 128 }
        var sumAll = 0.0
        for i in 0..<256 { sumAll += Double(i * hist[i]) }
        var sumB = 0.0, wB = 0.0, best = 0.0, at = 128
        for t in 0..<256 {
            wB += Double(hist[t]); if wB == 0 { continue }
            let wF = total - wB; if wF == 0 { break }
            sumB += Double(t * hist[t])
            let mB = sumB / wB, mF = (sumAll - sumB) / wF
            let between = wB * wF * (mB - mF) * (mB - mF)
            if between > best { best = between; at = t }
        }
        return UInt8(min(254, at))
    }

    static func bitonal(lum: [UInt8], width: Int, height: Int, threshold t: UInt8) -> Bitonal {
        var b = Bitonal(width: width, height: height)
        for y in 0..<height { for x in 0..<width where lum[y * width + x] <= t { b.set(x, y) } }
        return b
    }

    /// How much of a picture is already near black or near white (0…1): high for scans of printed text.
    static func bitonalShare(_ lum: [UInt8]) -> Double {
        guard !lum.isEmpty else { return 0 }
        var n = 0
        for v in lum where v < 64 || v > 191 { n += 1 }
        return Double(n) / Double(lum.count)
    }

    /// Share of pixels with a clear colour (channels apart by more than 40); 0 for grey pictures.
    static func colourShare(_ p: PDFOptimizer.Pixels) -> Double {
        guard p.components == 3 else { return 0 }
        var n = 0
        let count = p.width * p.height
        for i in 0..<count {
            let r = Int(p.bytes[i * 3]), g = Int(p.bytes[i * 3 + 1]), b = Int(p.bytes[i * 3 + 2])
            if max(r, g, b) - min(r, g, b) > 40 { n += 1 }
        }
        return count == 0 ? 0 : Double(n) / Double(count)
    }

    // MARK: layered (mixed raster) pictures

    struct Layers {
        var mask: Bitonal
        var background: PDFOptimizer.Pixels
        var foreground: PDFOptimizer.Pixels
    }

    /// Splits a scan into a full-resolution text mask, a background at `backgroundScale` with the text painted
    /// over by the paper around it, and a very small foreground picture holding the text colours.
    static func layers(_ p: PDFOptimizer.Pixels, mask: Bitonal, backgroundScale: Double, foregroundCell: Int = 16) -> Layers {
        let n = p.components
        func cellPicture(cell: Int, wantInk: Bool) -> PDFOptimizer.Pixels {
            let cw = max(1, (p.width + cell - 1) / cell), ch = max(1, (p.height + cell - 1) / cell)
            var sums = [Double](repeating: 0, count: cw * ch * n), counts = [Int](repeating: 0, count: cw * ch)
            var global = [Double](repeating: 0, count: n), globalCount = 0
            for y in 0..<p.height {
                let cy = y / cell
                for x in 0..<p.width where mask.ink(x, y) == wantInk {
                    let c = cy * cw + x / cell
                    counts[c] += 1; globalCount += 1
                    for k in 0..<n { let v = Double(p.bytes[(y * p.width + x) * n + k]); sums[c * n + k] += v; global[k] += v }
                }
            }
            let fallback = global.map { globalCount > 0 ? $0 / Double(globalCount) : (wantInk ? 0 : 255) }
            var out = [UInt8](repeating: 0, count: cw * ch * n)
            var have = [Bool](repeating: false, count: cw * ch)
            for c in 0..<(cw * ch) where counts[c] > 0 {
                have[c] = true
                for k in 0..<n { out[c * n + k] = UInt8(max(0, min(255, (sums[c * n + k] / Double(counts[c])).rounded()))) }
            }
            // Cells with nothing of their kind take a neighbour's colour (a few passes), then the page average.
            for _ in 0..<4 {
                var changed = false
                var next = have
                for cy in 0..<ch { for cx in 0..<cw where !have[cy * cw + cx] {
                    var acc = [Int](repeating: 0, count: n), m = 0
                    for (dx, dy) in [(-1, 0), (1, 0), (0, -1), (0, 1)] {
                        let x = cx + dx, y = cy + dy
                        guard x >= 0, y >= 0, x < cw, y < ch, have[y * cw + x] else { continue }
                        for k in 0..<n { acc[k] += Int(out[(y * cw + x) * n + k]) }; m += 1
                    }
                    if m > 0 { for k in 0..<n { out[(cy * cw + cx) * n + k] = UInt8(acc[k] / m) }; next[cy * cw + cx] = true; changed = true }
                } }
                have = next
                if !changed { break }
            }
            for c in 0..<(cw * ch) where !have[c] { for k in 0..<n { out[c * n + k] = UInt8(fallback[k].rounded()) } }
            return PDFOptimizer.Pixels(width: cw, height: ch, components: n, bytes: out)
        }
        // The background is always at least halved: it holds no text edges, only paper and pictures.
        let bgCell = max(2, Int((1 / max(0.01, min(1, backgroundScale))).rounded()))
        return Layers(mask: mask, background: cellPicture(cell: bgCell, wantInk: false), foreground: cellPicture(cell: foregroundCell, wantInk: true))
    }
}

extension PDFOptimizer {
    /// Replacements for black-and-white pictures and scanned pages, worked out before writing (JBIG2 symbols need
    /// every picture at once). Keys are source object numbers; each value takes the place of that object.
    static func planScans(_ f: PDFFile, uses: [Int: ImageUse], options o: Options, composer c: PDFComposer, report: inout Report,
                          progress: Progress? = nil) -> [Int: PDFObject] {
        var out: [Int: PDFObject] = [:]
        let wantMono = o.monochrome != .keep
        guard wantMono || o.scans != .keep else { return out }
        struct Mono { var num: Int; var dict: PDFDict; var bits: Bitonal; var rawCount: Int; var converted: Bool }
        var mono: [Mono] = []
        for num in f.objectNumbers {
            guard case .stream(let d, let raw) = f.object(PDFRef(num)), d.name("Subtype") == "Image" else { continue }
            progress?.step()
            if progress?.stopped == true { return [:] }
            let chain = PDFFilters.chain(f.resolveFilterParams(d)).map(\.0)
            if chain.contains("JBIG2Decode") || chain.contains("JPXDecode") { continue }
            if let b = ScanCompression.bitonal(f, d, raw) {
                let isFax = chain.contains("CCITTFaxDecode") || chain.contains("CCF")
                if wantMono && !(isFax && (o.monochrome == .ccitt || !JBIG2.available)) {
                    mono.append(Mono(num: num, dict: d, bits: b, rawCount: raw.count, converted: false))
                }
                continue
            }
            guard o.scans != .keep, let u = uses[num], u.pageFraction >= 0.5, !u.onTextPage, u.widthPt > 0.01 else { continue }
            guard d["SMask"] == nil, d["Mask"] == nil, f.resolve(d["ImageMask"]).boolValue != true else { continue }
            guard let (px, _) = decodePixels(f, d, raw, isMask: false), px.components != 4 else { continue }
            var invert = false
            if let dec = f.resolve(d["Decode"]).arrayValue {
                guard px.components == 1, dec.count == 2, dec[0].numberValue == 1, dec[1].numberValue == 0 else { continue }
                invert = true
            }
            let lum = ScanCompression.luminance(px, invert: invert)
            let bits = ScanCompression.bitonal(lum: lum, width: px.width, height: px.height, threshold: ScanCompression.threshold(lum))
            var mode = o.scans
            if mode == .automatic {
                mode = ScanCompression.bitonalShare(lum) >= 0.9 && ScanCompression.colourShare(px) < 0.005 ? .blackAndWhite : .layered
            }
            if mode == .blackAndWhite {
                var nd = d
                nd["ColorSpace"] = .name("DeviceGray"); nd["Decode"] = nil; nd["Intent"] = nil
                mono.append(Mono(num: num, dict: nd, bits: bits, rawCount: raw.count, converted: true))
                continue
            }
            let ppi = Double(px.width) / (u.widthPt / 72)
            let layers = ScanCompression.layers(px, mask: bits, backgroundScale: min(1, o.scanBackgroundPPI / max(1, ppi)))
            guard let (form, size) = layeredForm(f, d, layers, quality: o.jpegQuality ?? 0.75, composer: c), size < raw.count else { continue }
            out[num] = form
            report.scansLayered += 1
            report.imageBytesSaved += raw.count - size
        }
        guard !mono.isEmpty else { return out }

        func monoDict(_ d: PDFDict) -> PDFDict {
            var nd = d
            for k in ["Filter", "DecodeParms", "DP", "Decode", "Length", "F", "FFilter", "FDecodeParms"] { nd[k] = nil }
            nd["BitsPerComponent"] = .int(1)
            return nd
        }
        func accept(_ m: Mono, _ nd: PDFDict, _ data: Data, jbig2: Bool = false, ccitt: Bool = false) {
            out[m.num] = .stream(nd, data)
            if jbig2 { report.imagesToJBIG2 += 1 }
            if ccitt { report.imagesToCCITT += 1 }
            if m.converted { report.scansToBlackAndWhite += 1 }
            report.imageBytesSaved += max(0, m.rawCount - data.count)
        }
        if JBIG2.available, o.monochrome == .symbols, let enc = JBIG2.symbols(mono.map(\.bits)),
           enc.globals.count + enc.pages.reduce(0) { $0 + $1.count } < mono.reduce(0) { $0 + $1.rawCount } {
            let globals = c.add(.stream(PDFDict(), enc.globals))
            for (m, data) in zip(mono, enc.pages) {
                var nd = monoDict(m.dict)
                nd["Filter"] = .name("JBIG2Decode")
                var parms = PDFDict(); parms["JBIG2Globals"] = .ref(globals)
                nd["DecodeParms"] = .dict(parms)
                accept(m, nd, data, jbig2: true)
            }
            return out
        }
        // Each picture takes the smallest of the encodings allowed, and only when it beats what is there.
        for m in mono {
            enum Kind { case jbig2, ccitt, flate }
            var options: [(Kind, Data)] = []
            let jbig2OK = JBIG2.available && (o.monochrome == .lossless || o.monochrome == .symbols)
            if jbig2OK, let j = JBIG2.generic(m.bits) { options.append((.jbig2, j)) }
            if o.monochrome == .ccitt || !jbig2OK { options.append((.ccitt, CCITTG4.encode(m.bits))) }
            if m.converted { options.append((.flate, PDFFilters.deflate(m.bits.pdfSamples))) }
            guard let best = options.min(by: { $0.1.count < $1.1.count }), best.1.count < m.rawCount else { continue }
            var nd = monoDict(m.dict)
            switch best.0 {
            case .jbig2: nd["Filter"] = .name("JBIG2Decode"); accept(m, nd, best.1, jbig2: true)
            case .ccitt:
                nd["Filter"] = .name("CCITTFaxDecode"); nd["DecodeParms"] = .dict(CCITTG4.params(width: m.bits.width, height: m.bits.height))
                accept(m, nd, best.1, ccitt: true)
            case .flate: nd["Filter"] = .name("FlateDecode"); accept(m, nd, best.1)
            }
        }
        return out
    }

    /// A Form XObject drawing a layered scan in the picture's place (the unit square), and its total size.
    static func layeredForm(_ f: PDFFile, _ d: PDFDict, _ l: ScanCompression.Layers, quality: Double, composer c: PDFComposer) -> (PDFObject, Int)? {
        guard let bg = jpeg(l.background, quality: quality), let fg = jpeg(l.foreground, quality: min(quality, 0.6)) else { return nil }
        var md = PDFDict()
        md["Type"] = .name("XObject"); md["Subtype"] = .name("Image")
        md["Width"] = .int(l.mask.width); md["Height"] = .int(l.mask.height)
        md["ImageMask"] = .bool(true); md["BitsPerComponent"] = .int(1)
        let maskData: Data
        if let j = JBIG2.generic(l.mask) { md["Filter"] = .name("JBIG2Decode"); maskData = j }
        else { md["Filter"] = .name("FlateDecode"); maskData = PDFFilters.deflate(l.mask.pdfSamples) }
        let maskRef = c.add(.stream(md, maskData))
        func picture(_ p: PDFOptimizer.Pixels, _ data: Data, mask: PDFRef?) -> PDFRef {
            var pd = PDFDict()
            pd["Type"] = .name("XObject"); pd["Subtype"] = .name("Image")
            pd["Width"] = .int(p.width); pd["Height"] = .int(p.height)
            pd["ColorSpace"] = d["ColorSpace"] ?? .name(p.components == 1 ? "DeviceGray" : "DeviceRGB")
            pd["BitsPerComponent"] = .int(8); pd["Filter"] = .name("DCTDecode"); pd["Interpolate"] = .bool(true)
            if let dec = d["Decode"] { pd["Decode"] = dec }
            if let m = mask { pd["Mask"] = .ref(m) }
            return c.add(.stream(pd, data), file: f)
        }
        let bgRef = picture(l.background, bg, mask: nil)
        let fgRef = picture(l.foreground, fg, mask: maskRef)
        var xo = PDFDict(); xo["B"] = .ref(bgRef); xo["F"] = .ref(fgRef)
        var res = PDFDict(); res["XObject"] = .dict(xo)
        var fd = PDFDict()
        fd["Type"] = .name("XObject"); fd["Subtype"] = .name("Form")
        fd["BBox"] = .rect([0, 0, 1, 1]); fd["Resources"] = .dict(res)
        let content = Data("/B Do /F Do".utf8)
        return (.stream(fd, content), bg.count + fg.count + maskData.count + content.count + 300)
    }
}
