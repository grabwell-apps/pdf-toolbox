import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

/// Makes PDFs smaller (T-A3 rows): downsamples and re-encodes pictures to the resolution they are shown at,
/// compresses streams that aren't, and can strip data a reader doesn't need. The whole file is rewritten through
/// the page engine, so bookmarks, links, forms, labels and protection are kept, and objects nothing uses are left out.
public enum PDFOptimizer {

    public enum Preset: String, CaseIterable, Codable, Sendable {
        /// Smallest file: 72 ppi pictures, strong JPEG compression.
        case low
        /// Good for the screen and e-mail: 150 ppi, medium JPEG.
        case medium
        /// Good for printing: 300 ppi, light JPEG.
        case high
        /// No loss: pictures keep every pixel; only lossless re-compression.
        case lossless
    }

    /// Black-and-white (1-bit) pictures.
    public enum Monochrome: String, CaseIterable, Codable, Sendable {
        /// Leave them as they are.
        case keep
        /// JBIG2, lossless (kept only when smaller).
        case lossless
        /// JBIG2 with shapes shared across pictures: smaller, but look-alike characters may be merged.
        case symbols
        /// CCITT Group 4: lossless and read by every PDF reader, a little larger than JBIG2.
        case ccitt
    }

    /// Scanned pages: pictures that cover most of a page.
    public enum ScanMode: String, CaseIterable, Codable, Sendable {
        /// Treat them like any other picture.
        case keep
        /// Turn them into black and white (1-bit), for text documents.
        case blackAndWhite
        /// Layered: a sharp 1-bit text layer over a low-resolution background picture; keeps colour.
        case layered
        /// Black and white for scans that are already nearly black and white, layered for the rest.
        case automatic
    }

    public struct Options: Codable, Equatable, Sendable {
        /// Pictures shown above `downsampleAbove` × this resolution are brought down to it (pixels per inch).
        public var targetPPI: Double = 150
        public var downsampleAbove: Double = 1.5
        /// Downsample colour and grey pictures (masks follow their picture).
        public var downsample = true
        /// Encode colour and grey pictures as JPEG at this quality (0…1); nil keeps them lossless (Flate).
        public var jpegQuality: Double? = 0.6
        /// Re-encode JPEG pictures that don't need downsampling, kept only when that saves at least 10%.
        public var recompressJPEG = false
        /// Compress streams that have no compression, and swap older compression (LZW, ASCII, run length) for Flate.
        public var compressStreams = true
        /// Pack the file's structure into compressed object streams (PDF 1.5; not for password-protected files).
        public var objectStreams = true
        /// Keep only the glyphs each embedded TrueType CID font draws (fonts whose uses can all be read).
        public var subsetFonts = true
        /// Black-and-white pictures (JBIG2 needs the engine built by scripts/build-tesseract.sh; without it, Group 4).
        public var monochrome: Monochrome = .lossless
        /// What to do with scanned pages.
        public var scans: ScanMode = .keep
        /// Resolution of the background layer of layered scans.
        public var scanBackgroundPPI: Double = 100
        // Clean-up.
        public var removeMetadata = false
        public var removeThumbnails = true
        public var removePrivateData = true      // application data (PieceInfo)
        public var removeJavaScript = false
        public var removeAttachments = false
        public var removeAlternateImages = true

        public init() {}

        enum CodingKeys: String, CodingKey {
            case targetPPI, downsampleAbove, downsample, jpegQuality, recompressJPEG, compressStreams, objectStreams
            case monochrome, scans, scanBackgroundPPI, subsetFonts
            case removeMetadata, removeThumbnails, removePrivateData, removeJavaScript, removeAttachments, removeAlternateImages
        }
        /// Field by field, so settings saved by an older version keep what they have.
        public init(from decoder: Decoder) throws {
            self.init()
            let c = try decoder.container(keyedBy: CodingKeys.self)
            func get<T: Decodable>(_ k: CodingKeys, _ into: inout T) { if let v = try? c.decode(T.self, forKey: k) { into = v } }
            get(.targetPPI, &targetPPI); get(.downsampleAbove, &downsampleAbove); get(.downsample, &downsample)
            jpegQuality = c.contains(.jpegQuality) ? (try? c.decode(Double?.self, forKey: .jpegQuality)) ?? nil : jpegQuality
            get(.recompressJPEG, &recompressJPEG); get(.compressStreams, &compressStreams); get(.objectStreams, &objectStreams)
            get(.monochrome, &monochrome); get(.scans, &scans); get(.scanBackgroundPPI, &scanBackgroundPPI); get(.subsetFonts, &subsetFonts)
            get(.removeMetadata, &removeMetadata); get(.removeThumbnails, &removeThumbnails); get(.removePrivateData, &removePrivateData)
            get(.removeJavaScript, &removeJavaScript); get(.removeAttachments, &removeAttachments); get(.removeAlternateImages, &removeAlternateImages)
        }

        public init(preset: Preset) {
            switch preset {
            case .low: targetPPI = 72; jpegQuality = 0.4; recompressJPEG = true; scanBackgroundPPI = 72
            case .medium: targetPPI = 150; jpegQuality = 0.6
            case .high: targetPPI = 300; jpegQuality = 0.8
            case .lossless: downsample = false; jpegQuality = nil; scans = .keep
            }
        }
    }

    public struct Report: Equatable, Sendable {
        public var originalSize = 0
        public var newSize = 0
        public var imagesDownsampled = 0
        public var imagesReencoded = 0
        public var streamsCompressed = 0
        public var imageBytesSaved = 0
        public var streamBytesSaved = 0
        /// Black-and-white pictures now in JBIG2, or in CCITT Group 4.
        public var imagesToJBIG2 = 0
        public var imagesToCCITT = 0
        /// Scanned pictures turned black and white, or layered.
        public var scansToBlackAndWhite = 0
        public var scansLayered = 0
        /// Embedded fonts cut down to the glyphs they draw.
        public var fontsSubset = 0
        public var fontBytesSaved = 0
        /// The file was signed: the smaller copy no longer has valid signatures.
        public var signaturesInvalidated = false
        /// The new file is not smaller: callers should keep the original.
        public var notSmaller: Bool { newSize >= originalSize }
        public var savedPercent: Double { originalSize == 0 ? 0 : max(0, Double(originalSize - newSize) / Double(originalSize) * 100) }
    }

    /// How large a picture is shown, at most, across the pages that draw it.
    public struct ImageUse: Equatable, Sendable {
        public var widthPt: Double
        public var heightPt: Double
        /// The largest share of a page's area it covers (0…1).
        public var pageFraction: Double = 0
        /// Drawn on a page that also shows text (not counting an invisible OCR layer): not a scan.
        public var onTextPage = false
        public init(widthPt: Double, heightPt: Double, pageFraction: Double = 0, onTextPage: Bool = false) {
            self.widthPt = widthPt; self.heightPt = heightPt; self.pageFraction = pageFraction; self.onTextPage = onTextPage
        }
    }

    // MARK: finding how pictures are shown

    /// For each picture drawn by page content (directly or through forms), its largest shown size in points.
    /// Pictures used elsewhere (patterns, soft masks, appearances) are not listed and are left as they are.
    public static func imageUses(_ f: PDFFile) -> [Int: ImageUse] {
        var uses: [Int: ImageUse] = [:]
        var notOnlyContent = Set<Int>()
        func run(_ data: Data, resources: PDFDict?, ctm start: PDFContent.Matrix, depth: Int, visiting: Set<Int>, pageArea: Double, textPage: Bool) {
            guard depth < 12 else { return }
            var ctm = start
            var saved: [PDFContent.Matrix] = []
            let xobjects = f.dict(resources?["XObject"])
            for op in PDFContent.tokenize(data) {
                switch op.name {
                case "q": saved.append(ctm)
                case "Q": if let m = saved.popLast() { ctm = m }
                case "cm": if let m = PDFContent.matrix(op.operands) { ctm = PDFContent.concat(m, ctm) }
                case "Do":
                    guard let name = op.operands.first?.nameValue, let ref = xobjects?[name]?.refValue else { continue }
                    guard case .stream(let d, _) = f.object(ref) else { continue }
                    switch d.name("Subtype") {
                    case "Image":
                        let w = (ctm[0] * ctm[0] + ctm[1] * ctm[1]).squareRoot()
                        let h = (ctm[2] * ctm[2] + ctm[3] * ctm[3]).squareRoot()
                        var u = uses[ref.num] ?? ImageUse(widthPt: 0, heightPt: 0)
                        u.widthPt = max(u.widthPt, w); u.heightPt = max(u.heightPt, h)
                        if textPage { u.onTextPage = true }
                        if pageArea > 0 { u.pageFraction = max(u.pageFraction, min(1, abs(ctm[0] * ctm[3] - ctm[1] * ctm[2]) / pageArea)) }
                        uses[ref.num] = u
                    case "Form":
                        guard !visiting.contains(ref.num), let content = try? f.streamData(ref: ref) else { continue }
                        let m = f.resolve(d["Matrix"]).arrayValue.flatMap { PDFContent.matrix($0) } ?? PDFContent.identity
                        let res = f.dict(d["Resources"]) ?? resources
                        run(content, resources: res, ctm: PDFContent.concat(m, ctm), depth: depth + 1, visiting: visiting.union([ref.num]), pageArea: pageArea, textPage: textPage)
                    default: break
                    }
                default: break
                }
            }
        }
        for i in 0..<f.pageCount {
            guard let content = try? f.pageContent(i) else { continue }
            let cb = f.cropBox(i)
            let area = cb.count == 4 ? abs((cb[2] - cb[0]) * (cb[3] - cb[1])) : 0
            let res = f.dict(f.pages[i].dict["Resources"])
            let textPage = ScanCompression.showsText(f, content, resources: res)
            run(content, resources: res, ctm: PDFContent.identity, depth: 0, visiting: [], pageArea: area, textPage: textPage)
        }
        // A picture also used by a pattern, an appearance or a soft mask may be shown larger there: leave it alone.
        for num in f.objectNumbers {
            guard let d = f.object(PDFRef(num)).dictValue else { continue }
            if d.name("PatternType") != nil || d.name("Type") == "Annot" || d.name("Type") == "ExtGState" || d["AP"] != nil {
                collectRefs(f, .dict(d), into: &notOnlyContent, depth: 0)
            }
        }
        for n in notOnlyContent { uses[n] = nil }
        return uses
    }

    /// Every picture reached from `o` through dictionaries, arrays and form resources.
    static func collectRefs(_ f: PDFFile, _ o: PDFObject, into set: inout Set<Int>, depth: Int) {
        guard depth < 8 else { return }
        switch o {
        case .ref(let r):
            guard !set.contains(r.num) else { return }
            let v = f.object(r)
            if case .stream(let d, _) = v, d.name("Subtype") == "Image" { set.insert(r.num); return }
            if case .stream(let d, _) = v { set.insert(r.num); collectRefs(f, .dict(d), into: &set, depth: depth + 1); return }
            collectRefs(f, v, into: &set, depth: depth + 1)
        case .dict(let d): for (k, v) in d.pairs where k != "Parent" && k != "P" { collectRefs(f, v, into: &set, depth: depth + 1) }
        case .array(let a): for v in a { collectRefs(f, v, into: &set, depth: depth + 1) }
        default: break
        }
    }

    /// Whether any signature field holds a signature (rewriting the file makes it invalid).
    public static func isSigned(_ f: PDFFile) -> Bool {
        guard let af = f.dict(f.catalog["AcroForm"]) else { return false }
        if let flags = f.resolve(af["SigFlags"]).intValue, flags & 1 != 0 { return true }
        var stack = f.array(af["Fields"]) ?? []
        var seen = 0
        while let o = stack.popLast(), seen < 10_000 {
            seen += 1
            guard let d = f.dict(o) else { continue }
            if d.name("FT") == "Sig", d["V"] != nil { return true }
            stack += f.array(d["Kids"]) ?? []
        }
        return false
    }

    /// Tries stronger settings until the file is at most `bytes` (each try starts from the original); returns the
    /// smallest result and whether the target was met (T-A3.2).
    /// Thrown when the progress callback asks to stop; nothing is changed.
    public enum Stopped: Error { case byUser }

    /// Counts work done for a progress callback (pictures handled), and remembers a request to stop.
    final class Progress {
        let report: (Double) -> Bool
        var total: Int, done = 0, stopped = false
        let base: Double, span: Double
        init(total: Int, base: Double = 0, span: Double = 1, report: @escaping (Double) -> Bool) {
            self.total = max(1, total); self.base = base; self.span = span; self.report = report
        }
        func step() {
            done += 1
            if !report(base + span * min(1, Double(done) / Double(total))) { stopped = true }
        }
    }

    public static func optimize(_ f: PDFFile, data original: Data, toTarget bytes: Int, producer: String, name: String = "",
                                progress: @escaping (Double) -> Bool = { _ in true }) throws -> (data: Data, report: Report, met: Bool) {
        var best: (Data, Report)?
        let ladder: [Options] = [
            .init(preset: .lossless), .init(preset: .high), .init(preset: .medium), .init(preset: .low),
            { var o = Options(preset: .low); o.targetPPI = 50; o.jpegQuality = 0.3; return o }(),
            { var o = Options(preset: .low); o.targetPPI = 36; o.jpegQuality = 0.2; return o }(),
        ]
        for o in ladder {
            let k = Double(ladder.firstIndex(of: o) ?? 0), n = Double(ladder.count)
            let r = try optimize(f, data: original, options: o, producer: producer, name: name) { progress((k + $0) / n) }
            if best == nil || r.data.count < best!.0.count { best = (r.data, r.report) }
            if r.data.count <= bytes { return (r.data, r.report, true) }
        }
        return (best!.0, best!.1, false)
    }

    // MARK: optimising

    /// Writes a smaller copy of `f`. Throws when the file is locked or its permissions don't allow changes.
    public static func optimize(_ f: PDFFile, data original: Data, options: Options, producer: String, name: String = "",
                                progress report_: @escaping (Double) -> Bool = { _ in true }) throws -> (data: Data, report: Report) {
        try PageJob.check(f, name: name, modify: true)
        let imageCount = f.objectNumbers.filter { if case .stream(let d, _) = f.object(PDFRef($0)) { return d.name("Subtype") == "Image" }; return false }.count
        let planning = options.scans != .keep || options.monochrome != .keep
        let planProgress = Progress(total: imageCount, span: planning ? 0.5 : 0, report: report_)
        let writeProgress = Progress(total: imageCount, base: planning ? 0.5 : 0, span: planning ? 0.5 : 1, report: report_)
        var report = Report()
        report.originalSize = original.count
        let uses = options.downsample || options.scans != .keep ? imageUses(f) : [:]
        // Each picture's scale (≤ 1); soft masks follow their picture's.
        var scale: [Int: Double] = [:]
        if options.downsample {
            for (num, u) in uses {
                guard case .stream(let d, _) = f.object(PDFRef(num)), let w = d.int("Width"), let h = d.int("Height"), w > 0, h > 0,
                      u.widthPt > 0.01, u.heightPt > 0.01 else { continue }
                let ppi = min(Double(w) / (u.widthPt / 72), Double(h) / (u.heightPt / 72))
                guard ppi > options.targetPPI * options.downsampleAbove else { continue }
                if d["Mask"]?.arrayValue != nil { continue }   // colour-key masks don't survive resampling
                let s = options.targetPPI / ppi
                if let sm = d["SMask"]?.refValue {
                    if f.dict(.ref(sm))?["Matte"] != nil { continue }   // pre-blended: picture and mask must stay the same size
                    scale[sm.num] = min(scale[sm.num] ?? 1, s)
                }
                scale[num] = min(scale[num] ?? 1, s)
            }
        }
        var softMasks = Set<Int>()
        for num in f.objectNumbers {
            if case .stream(let d, _) = f.object(PDFRef(num)), d.name("Subtype") == "Image", let sm = d["SMask"]?.refValue { softMasks.insert(sm.num) }
        }

        let job = PageJob(producer: producer)
        let c = job.composer
        let planned = planScans(f, uses: uses, options: options, composer: c, report: &report, progress: planProgress)
        let fontPlan = options.subsetFonts ? FontUsage.plan(f).glyphs : [:]
        if planProgress.stopped { throw Stopped.byUser }
        c.useObjectStreams = options.objectStreams
        if options.removeThumbnails { c.dropPageKeys.insert("Thumb") }
        if options.removePrivateData { c.dropPageKeys.insert("PieceInfo"); c.dropCatalogKeys.insert("PieceInfo") }
        if options.removeMetadata {
            c.dropCatalogKeys.insert("Metadata"); c.dropPageKeys.insert("Metadata"); c.keepPrimaryInfo = false
        }
        if options.removeJavaScript {
            c.dropNameTrees.insert("JavaScript"); c.dropCatalogKeys.insert("AA"); c.dropPageKeys.insert("AA")
            if let oa = f.dict(f.catalog["OpenAction"]), oa.name("S") == "JavaScript" { c.dropCatalogKeys.insert("OpenAction") }
        }
        if options.removeAttachments { c.dropNameTrees.insert("EmbeddedFiles") }

        c.objectTransform = { file, num, obj in
            var o = obj
            if case .dict(var d) = o {
                strip(&d, file, options)
                o = .dict(d)
            } else if case .stream(var d, let raw) = o {
                strip(&d, file, options)
                if let g = fontPlan[num], let (nd, nraw) = subsetFontFile(file, d, raw, glyphs: g) {
                    report.fontsSubset += 1
                    report.fontBytesSaved += raw.count - nraw.count
                    return .stream(nd, nraw)
                }
                if let p = planned[num] {
                    if case .stream(var pd, let pdata) = p { strip(&pd, file, options); return .stream(pd, pdata) }
                    return p
                }
                if d.name("Subtype") == "Image" {
                    writeProgress.step()
                    if writeProgress.stopped { return .stream(d, raw) }   // finish quickly; the result is thrown away
                    if let (nd, nraw, resized) = reencodeImage(file, d, raw, scale: scale[num], options: options, isMask: softMasks.contains(num)),
                       nraw.count < raw.count {
                        report.imageBytesSaved += raw.count - nraw.count
                        if resized { report.imagesDownsampled += 1 } else { report.imagesReencoded += 1 }
                        return .stream(nd, nraw)
                    }
                }
                if options.compressStreams, let (nd, nraw) = compressStream(file, d, raw), nraw.count < raw.count {
                    report.streamBytesSaved += raw.count - nraw.count
                    report.streamsCompressed += 1
                    return .stream(nd, nraw)
                }
                o = .stream(d, raw)
            }
            return o
        }
        var jo = PageJob.Options()
        jo.primary = f
        jo.keepProtection = true
        let out = try job.write((0..<f.pageCount).map { OutPage(f, $0) }, options: jo)
        if writeProgress.stopped { throw Stopped.byUser }
        report.newSize = out.count
        report.signaturesInvalidated = isSigned(f)
        return (out, report)
    }

    /// Clean-up options applied to every copied dictionary.
    static func strip(_ d: inout PDFDict, _ f: PDFFile, _ o: Options) {
        if o.removePrivateData { d["PieceInfo"] = nil }
        if o.removeAlternateImages, d.name("Subtype") == "Image" { d["Alternates"] = nil }
        if o.removeMetadata { d["Metadata"] = nil }
        if o.removeJavaScript {
            d["AA"] = nil
            if let a = f.dict(d["A"]), a.name("S") == "JavaScript" { d["A"] = nil }
        }
    }

    // MARK: streams

    static let keepAsIs: Set<String> = ["XRef", "ObjStm", "Metadata"]

    /// A Flate-compressed copy of a stream that has no compression or older compression; nil when not worth it.
    static func compressStream(_ f: PDFFile, _ d: PDFDict, _ raw: Data) -> (PDFDict, Data)? {
        if let t = d.name("Type"), keepAsIs.contains(t) { return nil }
        let chain = PDFFilters.chain(f.resolveFilterParams(d))
        if chain.contains(where: { $0.0 == "FlateDecode" || $0.0 == "Fl" || PDFFilters.imageFilters.contains($0.0) }) { return nil }
        guard raw.count > 32 else { return nil }
        guard let plain = try? PDFFilters.decode(raw, dict: f.resolveFilterParams(d)), plain.remaining.isEmpty else { return nil }
        let packed = PDFFilters.deflate(plain.data)
        guard packed.count < raw.count else { return nil }
        var nd = d
        nd["Filter"] = .name("FlateDecode"); nd["DecodeParms"] = nil; nd["DP"] = nil; nd["Length"] = nil
        return (nd, packed)
    }

    // MARK: pictures

    struct Pixels {
        var width: Int, height: Int, components: Int
        var bytes: [UInt8]
    }

    /// Components of a colour space we can resample: grey, RGB, CMYK (device, calibrated or ICC); nil otherwise.
    static func components(_ f: PDFFile, _ cs: PDFObject?) -> Int? {
        let r = f.resolve(cs)
        switch r {
        case .name(let n):
            switch n { case "DeviceGray", "G", "CalGray": return 1; case "DeviceRGB", "RGB", "CalRGB": return 3; case "DeviceCMYK", "CMYK": return 4; default: return nil }
        case .array(let a):
            guard let n = a.first?.nameValue else { return nil }
            switch n {
            case "CalGray": return 1
            case "CalRGB", "Lab": return n == "Lab" ? nil : 3
            case "ICCBased":
                guard a.count > 1, let s = f.dict(a[1]), let k = s.int("N"), [1, 3, 4].contains(k) else { return nil }
                return k
            default: return nil
            }
        default: return nil
        }
    }

    /// Decodes a picture to 8-bit samples when we can; nil for anything we leave alone.
    static func decodePixels(_ f: PDFFile, _ d: PDFDict, _ raw: Data, isMask: Bool) -> (Pixels, wasJPEG: Bool)? {
        guard d["ImageMask"]?.boolValue != true, let w = d.int("Width"), let h = d.int("Height"), w > 0, h > 0, w * h < 120_000_000 else { return nil }
        let n: Int
        if isMask { n = 1 } else { guard let k = components(f, d["ColorSpace"]) else { return nil }; n = k }
        guard let dec = try? PDFFilters.decode(raw, dict: f.resolveFilterParams(d)) else { return nil }
        if dec.remaining.isEmpty {
            guard (f.resolve(d["BitsPerComponent"]).intValue ?? 8) == 8, dec.data.count >= w * h * n else { return nil }
            return (Pixels(width: w, height: h, components: n, bytes: [UInt8](dec.data.prefix(w * h * n))), false)
        }
        guard dec.remaining.count == 1, ["DCTDecode", "DCT"].contains(dec.remaining[0].0), n != 4 else { return nil }
        guard let src = CGImageSourceCreateWithData(dec.data as CFData, nil), let img = CGImageSourceCreateImageAtIndex(src, 0, nil),
              img.width == w, img.height == h, let px = draw(img, width: w, height: h, components: n) else { return nil }
        return (px, true)
    }

    static func cgImage(_ p: Pixels) -> CGImage? {
        let cs: CGColorSpace
        switch p.components { case 1: cs = CGColorSpaceCreateDeviceGray(); case 3: cs = CGColorSpaceCreateDeviceRGB(); default: cs = CGColorSpaceCreateDeviceCMYK() }
        guard let provider = CGDataProvider(data: Data(p.bytes) as CFData) else { return nil }
        return CGImage(width: p.width, height: p.height, bitsPerComponent: 8, bitsPerPixel: 8 * p.components, bytesPerRow: p.width * p.components,
                       space: cs, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue), provider: provider,
                       decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }

    /// Draws `img` at the given size and returns packed 8-bit samples.
    static func draw(_ img: CGImage, width: Int, height: Int, components n: Int) -> Pixels? {
        let cs: CGColorSpace
        let info: UInt32
        let bpp: Int
        switch n {
        case 1: cs = CGColorSpaceCreateDeviceGray(); info = CGImageAlphaInfo.none.rawValue; bpp = 1
        case 3: cs = CGColorSpaceCreateDeviceRGB(); info = CGImageAlphaInfo.noneSkipLast.rawValue; bpp = 4
        default: cs = CGColorSpaceCreateDeviceCMYK(); info = CGImageAlphaInfo.none.rawValue; bpp = 4
        }
        guard let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * bpp, space: cs, bitmapInfo: info) else { return nil }
        ctx.interpolationQuality = .high
        ctx.draw(img, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let base = ctx.data else { return nil }
        let src = base.bindMemory(to: UInt8.self, capacity: width * height * bpp)
        var out = [UInt8](repeating: 0, count: width * height * n)
        if bpp == n {
            for k in 0..<out.count { out[k] = src[k] }
        } else {
            var o = 0
            for k in 0..<(width * height) { out[o] = src[k * 4]; out[o + 1] = src[k * 4 + 1]; out[o + 2] = src[k * 4 + 2]; o += 3 }
        }
        return Pixels(width: width, height: height, components: n, bytes: out)
    }

    static func jpeg(_ p: Pixels, quality: Double) -> Data? {
        guard p.components != 4, let img = cgImage(p) else { return nil }
        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(out as CFMutableData, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, img, [kCGImageDestinationLossyCompressionQuality: quality, kCGImageDestinationOptimizeColorForSharing: false] as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return out as Data
    }

    /// A smaller encoding of one picture: (dictionary, data, whether it was resized); nil to keep it.
    static func reencodeImage(_ f: PDFFile, _ d: PDFDict, _ raw: Data, scale: Double?, options o: Options, isMask: Bool) -> (PDFDict, Data, Bool)? {
        let resize = scale.map { $0 < 0.999 } ?? false
        let wasFlateOrPlain = !PDFFilters.chain(f.resolveFilterParams(d)).contains { PDFFilters.imageFilters.contains($0.0) }
        // Nothing to gain: lossless setting with a JPEG, or a JPEG that is not being resized or re-compressed.
        if !resize {
            if !wasFlateOrPlain && !(o.recompressJPEG && o.jpegQuality != nil) { return nil }
            if wasFlateOrPlain && !o.compressStreams && o.jpegQuality == nil { return nil }
        }
        guard let (px0, wasJPEG) = decodePixels(f, d, raw, isMask: isMask) else { return nil }
        var px = px0
        if resize, let s = scale {
            let nw = max(1, Int((Double(px.width) * s).rounded())), nh = max(1, Int((Double(px.height) * s).rounded()))
            guard let img = cgImage(px), let r = draw(img, width: nw, height: nh, components: px.components) else { return nil }
            px = r
        }
        var nd = d
        nd["Width"] = .int(px.width); nd["Height"] = .int(px.height); nd["BitsPerComponent"] = .int(8)
        nd["DecodeParms"] = nil; nd["DP"] = nil; nd["Length"] = nil
        // Lossy only for colour and grey pictures without colour-key masks; masks and CMYK stay lossless.
        let colourKey = d["Mask"]?.arrayValue != nil
        // A lossless picture is turned into JPEG only when it is resized (screenshots and line art keep their edges).
        let lossyOK = !isMask && !colourKey && px.components != 4 && o.jpegQuality != nil && (resize || wasJPEG)
        if lossyOK, let q = o.jpegQuality, let j = jpeg(px, quality: q) {
            if wasJPEG && !resize && Double(j.count) > Double(raw.count) * 0.9 { return nil }
            nd["Filter"] = .name("DCTDecode")
            if d["Decode"] != nil && !wasJPEG { nd["Decode"] = d["Decode"] }
            return (nd, j, resize)
        }
        if wasJPEG && !resize { return nil }
        nd["Filter"] = .name("FlateDecode")
        if wasJPEG, let dec = d["Decode"]?.arrayValue, px.components == 4 { nd["Decode"] = .array(dec) }
        return (nd, PDFFilters.deflate(Data(px.bytes)), resize)
    }
}
