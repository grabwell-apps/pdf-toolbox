import Foundation
import CoreGraphics
import CoreImage
import ImageIO
import PDFKit
import UniformTypeIdentifiers

/// Page pictures shared by rasterising and the scanner effect: drawing a page and storing the picture in the PDF.
enum PagePicture {
    enum Colour: String, Codable, CaseIterable, Sendable { case colour, grey, blackAndWhite }
    enum Compression: String, Codable, CaseIterable, Sendable { case jpeg, lossless }

    /// A PDFKit document to draw from (protected files are drawn from an unprotected copy in memory).
    static func drawable(_ f: PDFFile, producer: String) throws -> PDFDocument? {
        if f.security == nil { return PDFDocument(data: Data(f.bytes)) }
        let plain = try PDFComposer.wholeDocument(f, producer: producer, keepProtection: false).write()
        return PDFDocument(data: plain)
    }

    /// The page's crop box drawn unrotated at `dpi`, with or without its comments and fields.
    static func render(_ doc: PDFDocument, page i: Int, box: [Double], dpi: Double, colour: Colour, threshold: Double = 0.5,
                       annotations: Bool, background: CGColor = CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)) -> CGImage? {
        guard let page = doc.page(at: i), let copy = page.copy() as? PDFPage else { return nil }
        copy.rotation = 0
        if !annotations { for a in copy.annotations { copy.removeAnnotation(a) } }
        let wPt = box[2] - box[0], hPt = box[3] - box[1]
        var scale = dpi / 72
        if max(wPt, hPt) * scale > Double(ImageExport.maxSide) { scale = Double(ImageExport.maxSide) / max(wPt, hPt) }
        let w = max(1, Int((wPt * scale).rounded())), h = max(1, Int((hPt * scale).rounded()))
        let grey = colour != .colour
        let space = grey ? CGColorSpaceCreateDeviceGray() : (CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB())
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                  bitmapInfo: grey ? CGImageAlphaInfo.none.rawValue : CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        ctx.setFillColor(background); ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        ctx.interpolationQuality = .high
        ctx.scaleBy(x: CGFloat(w) / wPt, y: CGFloat(h) / hPt)
        copy.draw(with: .cropBox, to: ctx)
        guard let img = ctx.makeImage() else { return nil }
        return colour == .blackAndWhite ? ImageExport.blackAndWhite(img, threshold: threshold) : img
    }

    /// An image XObject for a picture: JPEG, or Flate for lossless and black and white (1 bit).
    static func xobject(_ picture: CGImage, colour: Colour, compression: Compression, quality: Double) -> PDFObject? {
        var img = picture
        if colour == .grey, img.colorSpace?.model != .monochrome {
            guard let g = CGContext(data: nil, width: img.width, height: img.height, bitsPerComponent: 8, bytesPerRow: 0,
                                    space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return nil }
            g.draw(img, in: CGRect(x: 0, y: 0, width: img.width, height: img.height))
            guard let gi = g.makeImage() else { return nil }
            img = gi
        }
        var d = PDFDict([("Type", .name("XObject")), ("Subtype", .name("Image")), ("Width", .int(img.width)), ("Height", .int(img.height))])
        if colour == .blackAndWhite {
            guard let bits = pixels(img, bitsPerPixel: 1) else { return nil }
            d["ColorSpace"] = .name("DeviceGray"); d["BitsPerComponent"] = .int(1); d["Filter"] = .name("FlateDecode")
            return .stream(d, PDFFilters.deflate(bits))
        }
        d["ColorSpace"] = .name(colour == .grey ? "DeviceGray" : "DeviceRGB"); d["BitsPerComponent"] = .int(8)
        if compression == .jpeg {
            let out = NSMutableData()
            guard let dest = CGImageDestinationCreateWithData(out, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
            CGImageDestinationAddImage(dest, img, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
            guard CGImageDestinationFinalize(dest) else { return nil }
            d["Filter"] = .name("DCTDecode")
            return .stream(d, out as Data)
        }
        guard let px = pixels(img, bitsPerPixel: colour == .grey ? 8 : 24) else { return nil }
        d["Filter"] = .name("FlateDecode")
        return .stream(d, PDFFilters.deflate(px))
    }

    /// Tightly packed rows: 1-bit grey, 8-bit grey or 8-bit RGB.
    static func pixels(_ img: CGImage, bitsPerPixel: Int) -> Data? {
        let w = img.width, h = img.height
        if bitsPerPixel == 1 {
            guard img.bitsPerComponent == 1, let raw = img.dataProvider?.data as Data? else { return nil }
            let row = (w + 7) / 8
            var out = Data(capacity: row * h)
            for y in 0..<h { out.append(raw.subdata(in: y * img.bytesPerRow..<y * img.bytesPerRow + row)) }
            return out
        }
        let grey = bitsPerPixel == 8
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: grey ? CGColorSpaceCreateDeviceGray() : CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: grey ? CGImageAlphaInfo.none.rawValue : CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
        guard let base = ctx.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
        var out = [UInt8](); out.reserveCapacity(w * h * (grey ? 1 : 3))
        for y in 0..<h {
            let r = base + y * ctx.bytesPerRow
            if grey { out.append(contentsOf: UnsafeBufferPointer(start: r, count: w)) }
            else { for x in 0..<w { out.append(r[x * 4]); out.append(r[x * 4 + 1]); out.append(r[x * 4 + 2]) } }
        }
        return Data(out)
    }

    /// Sets a page of the composer to show only `image` over its crop box.
    static func replace(_ c: PDFComposer, _ f: PDFFile, page i: Int, image: PDFObject) {
        let ref = c.add(image)
        let box = f.cropBox(i)
        let w = box[2] - box[0], h = box[3] - box[1]
        c.pages[i].replacementContent = Data(String(format: "q %.4f 0 0 %.4f %.4f %.4f cm /GwPage Do Q", w, h, box[0], box[1]).utf8)
        var drop: [String: Set<String>] = [:]
        if let res = f.dict(f.pages[i].dict["Resources"]) {
            for k in ["Font", "XObject", "ExtGState", "Shading", "Pattern", "ColorSpace", "Properties"] { if let sub = f.dict(res[k]) { drop[k] = Set(sub.pairs.map(\.0)) } }
        }
        c.pages[i].dropResourceNames = drop
        var extra = c.pages[i].extraResources ?? PDFDict()
        extra["XObject"] = .dict(PDFDict([("GwPage", .ref(ref))]))
        c.pages[i].extraResources = extra
        c.pages[i].extraKeys["Group"] = .null
        c.pages[i].extraKeys["StructParents"] = .null
    }

    /// Annotation kinds on a page other than links (and their pop-ups), for burning comments in.
    static func commentKinds(_ f: PDFFile, page i: Int) -> Set<String> {
        Set((f.array(f.pages[i].dict["Annots"]) ?? []).compactMap { f.dict($0)?.name("Subtype") }.filter { $0 != "Link" })
    }
}

// MARK: - Rasterise (T-A9.91)

/// Turns pages into pictures (an image-based PDF): text and drawings can no longer be selected or changed.
public enum Rasterise {
    public enum Annotations: String, Codable, CaseIterable, Sendable {
        /// Comments and fields stay live on top of the picture.
        case keep
        /// Drawn into the picture and removed (links stay).
        case burnIn
        /// Removed (links stay).
        case remove
    }
    public enum Colour: String, Codable, CaseIterable, Sendable { case colour, grey, blackAndWhite }
    public enum Compression: String, Codable, CaseIterable, Sendable { case jpeg, lossless }

    public struct Options: Codable, Equatable, Sendable {
        public var dpi: Double = 150
        public var colour: Colour = .colour
        public var compression: Compression = .jpeg
        public var quality: Double = 0.85
        public var threshold: Double = 0.5
        public var annotations: Annotations = .keep
        /// The fill behind the page, RRGGBB.
        public var background = "FFFFFF"
        public init() {}
    }

    public static func apply(_ f: PDFFile, pages: [Int]? = nil, options o: Options = Options(), producer: String,
                             progress: ((Int, Int) -> Bool)? = nil) throws -> (data: Data, failed: [Int]) {
        try PageJob.check(f, name: "", modify: true)
        guard let doc = try PagePicture.drawable(f, producer: producer) else { throw PageToolError.invalid(L("The pages couldn't be drawn.")) }
        let list = (pages ?? Array(0..<f.pageCount)).filter { $0 >= 0 && $0 < f.pageCount }
        let c = PDFComposer.wholeDocument(f, producer: producer)
        let v = UInt32(o.background, radix: 16) ?? 0xFFFFFF
        let bg = CGColor(srgbRed: CGFloat(v >> 16 & 255) / 255, green: CGFloat(v >> 8 & 255) / 255, blue: CGFloat(v & 255) / 255, alpha: 1)
        let colour = PagePicture.Colour(rawValue: o.colour.rawValue) ?? .colour
        var failed: [Int] = []
        for (k, i) in list.enumerated() {
            if let progress, !progress(k, list.count) { break }
            guard let img = PagePicture.render(doc, page: i, box: f.cropBox(i), dpi: o.dpi, colour: colour, threshold: o.threshold,
                                               annotations: o.annotations == .burnIn, background: bg),
                  let x = PagePicture.xobject(img, colour: colour, compression: PagePicture.Compression(rawValue: o.compression.rawValue) ?? .jpeg, quality: o.quality)
            else { failed.append(i); continue }
            PagePicture.replace(c, f, page: i, image: x)
            if o.annotations != .keep { c.pages[i].dropAnnotationSubtypes = PagePicture.commentKinds(f, page: i) }
        }
        if failed.count == list.count, !list.isEmpty { throw PageToolError.invalid(L("No pages could be turned into pictures.")) }
        return (try c.write(), failed)
    }
}

// MARK: - Recolour (T-A9.93)

/// Recolours pages while keeping text as text (unlike tools that turn pages into pictures to invert them).
public enum Recolour {
    public enum Mode: Codable, Equatable, Sendable {
        /// Every colour inverted: white paper becomes black, black text white; pictures inverted too.
        case invert
        /// Text in one colour on a plain background (high contrast); drawings and pictures stay.
        case textOnBackground(text: [Double], background: [Double])

        public static let presets: [(name: String, mode: Mode)] = [
            (L("Invert colours"), .invert),
            (L("White text on black"), .textOnBackground(text: [1, 1, 1], background: [0, 0, 0])),
            (L("Yellow text on black"), .textOnBackground(text: [1, 1, 0], background: [0, 0, 0])),
            (L("Green text on black"), .textOnBackground(text: [0, 1, 0], background: [0, 0, 0])),
            (L("Black text on cream"), .textOnBackground(text: [0, 0, 0], background: [1, 0.98, 0.88])),
        ]
    }

    public struct Result { public var data: Data; public var unchangedShadings: Int }

    public static func apply(_ f: PDFFile, pages: [Int]? = nil, mode: Mode, producer: String) throws -> Result {
        try PageJob.check(f, name: "", modify: true)
        let list = (pages ?? Array(0..<f.pageCount)).filter { $0 >= 0 && $0 < f.pageCount }
        var targets: [Int: PDFDict?] = [:]
        var images = Set<Int>(), masks = Set<Int>(), lookups = Set<Int>(), shadings = 0
        for i in list {
            for t in ContentWalk.streams(f, page: i, annotations: false) {
                targets[t.num] = t.resources
                guard case .invert = mode else { continue }
                for (_, v) in f.dict(t.resources?["XObject"])?.pairs ?? [] {
                    guard let r = v.refValue, case .stream(let d, _) = f.object(r), d.name("Subtype") == "Image" else { continue }
                    images.insert(r.num)
                    if let m = d["SMask"]?.refValue { masks.insert(m.num) }
                    if let m = d["Mask"]?.refValue { masks.insert(m.num) }
                    if let cs = f.array(d["ColorSpace"]), cs.first?.nameValue == "Indexed", cs.count > 3, let l = cs[3].refValue { lookups.insert(l.num) }
                }
                shadings += (f.dict(t.resources?["Shading"])?.pairs.count ?? 0)
            }
        }
        let c = PDFComposer.wholeDocument(f, producer: producer)
        for i in list {
            let m = f.mediaBox(i)
            let bg: [Double] = { if case .textOnBackground(_, let b) = mode { return b }; return [0, 0, 0] }()
            var prefix = String(format: "q %.4f %.4f %.4f rg %.4f %.4f %.4f %.4f re f Q ", bg[0], bg[1], bg[2], m[0], m[1], m[2] - m[0], m[3] - m[1])
            if case .invert = mode { prefix += "1 g 1 G" }
            c.pages[i].wrapPrefix = Data(prefix.utf8)
        }
        c.objectTransform = { file, num, obj in
            if let res = targets[num], case .stream(var d, _) = obj, let data = try? file.streamData(ref: PDFRef(num)) {
                let ops = PDFContent.tokenize(data)
                let out: [PDFContent.Op]
                switch mode {
                case .invert: out = invert(ops, file: file, resources: res ?? nil)
                case .textOnBackground(let t, _): out = textColour(ops, colour: t)
                }
                d["Filter"] = .name("FlateDecode"); d["DecodeParms"] = nil; d["Length"] = nil
                return .stream(d, PDFFilters.deflate(PDFContent.serialize(out)))
            }
            if images.contains(num), !masks.contains(num), case .stream(var d, let raw) = obj, d["ImageMask"]?.boolValue != true {
                if let decode = invertedDecode(file, d) { d["Decode"] = .array(decode.map { .real($0) }); return .stream(d, raw) }
                return obj
            }
            if lookups.contains(num), case .stream(var d, _) = obj, let bytes = try? file.streamData(ref: PDFRef(num)) {
                d["Filter"] = .name("FlateDecode"); d["DecodeParms"] = nil; d["Length"] = nil
                return .stream(d, PDFFilters.deflate(Data(bytes.map { 255 - $0 })))
            }
            return obj
        }
        let data = try c.write()
        return Result(data: data, unchangedShadings: { if case .invert = mode { return shadings }; return 0 }())
    }

    /// Decode array that inverts an image, or nil for spaces where that doesn't invert the colour.
    static func invertedDecode(_ f: PDFFile, _ d: PDFDict) -> [Double]? {
        let bits = d.int("BitsPerComponent") ?? 8
        let fam = ContentWalk.family(f, d["ColorSpace"], resources: nil)
        if fam.hasPrefix("indexed:") {
            // Indexed pictures with an inline palette: the palette is inverted where it is stored (stream) or left.
            return nil
        }
        let n: Int
        switch fam {
        case "gray", "iccgray": n = 1
        case "rgb", "iccrgb": n = 3
        case "cmyk", "icccmyk": n = 4
        default: if fam.hasPrefix("sep:") { n = max(1, fam.split(separator: "+").count) } else { return nil }
        }
        _ = bits
        let current = f.array(d["Decode"])?.compactMap { f.resolve($0).numberValue }
        var out: [Double] = []
        for k in 0..<n {
            let lo = current.flatMap { $0.count > 2 * k + 1 ? $0[2 * k] : nil } ?? 0
            let hi = current.flatMap { $0.count > 2 * k + 1 ? $0[2 * k + 1] : nil } ?? 1
            out += [hi, lo]
        }
        return out
    }

    static func invert(_ ops: [PDFContent.Op], file f: PDFFile, resources: PDFDict?) -> [PDFContent.Op] {
        var fillFam = "gray", strokeFam = "gray"
        var famStack: [(String, String)] = []
        func inv(_ v: [Double], fam: String) -> [Double]? {
            switch fam {
            case "gray", "iccgray", "rgb", "iccrgb": return v.map { 1 - $0 }
            case "cmyk", "icccmyk":
                guard v.count == 4 else { return nil }
                let r = (1 - v[0]) * (1 - v[3]), g = (1 - v[1]) * (1 - v[3]), b = (1 - v[2]) * (1 - v[3])
                return ColourMath.cmyk(r: 1 - r, g: 1 - g, b: 1 - b)
            case "lab": return v.isEmpty ? nil : [100 - v[0]] + v.dropFirst()
            default: return fam.hasPrefix("sep:") ? v.map { 1 - $0 } : nil
            }
        }
        var out: [PDFContent.Op] = []
        for op in ops {
            let n = op.operands.compactMap(\.numberValue)
            switch op.name {
            case "q": famStack.append((fillFam, strokeFam)); out.append(op)
            case "Q": if let s = famStack.popLast() { (fillFam, strokeFam) = s }; out.append(op)
            case "rg", "RG", "g", "G":
                out.append(PDFContent.Op(op.name, n.map { .real(1 - $0) }))
                if op.name == "rg" { fillFam = "rgb" } else if op.name == "RG" { strokeFam = "rgb" } else if op.name == "g" { fillFam = "gray" } else { strokeFam = "gray" }
            case "k", "K":
                if let c = inv(n, fam: "cmyk") { out.append(PDFContent.Op(op.name, c.map { .real($0) })) } else { out.append(op) }
                if op.name == "k" { fillFam = "cmyk" } else { strokeFam = "cmyk" }
            case "cs", "CS":
                let fam = ContentWalk.family(f, op.operands.first, resources: resources)
                if op.name == "cs" { fillFam = fam } else { strokeFam = fam }
                out.append(op)
                // Choosing a space sets its initial colour (black for most); show it inverted.
                if let initial = initialColour(fam), let c = inv(initial, fam: fam) { out.append(PDFContent.Op(op.name == "cs" ? "sc" : "SC", c.map { .real($0) })) }
            case "sc", "scn", "SC", "SCN":
                let fam = op.name.hasPrefix("S") ? strokeFam : fillFam
                if op.operands.contains(where: { $0.nameValue != nil }) || n.isEmpty { out.append(op); continue }
                if let c = inv(n, fam: fam) { out.append(PDFContent.Op(op.name, c.map { .real($0) })) } else { out.append(op) }
            case "BI":
                guard op.operands.count == 2, var d = op.operands[0].dictValue else { out.append(op); continue }
                let e = PDFLayoutInline.expand(d)
                if e["ImageMask"]?.boolValue != true, let dec = invertedDecode(f, e) { d["Decode"] = .array(dec.map { .real($0) }); d["D"] = nil }
                out.append(PDFContent.Op("BI", [.dict(d), op.operands[1]]))
            default: out.append(op)
            }
        }
        return out
    }

    static func initialColour(_ fam: String) -> [Double]? {
        switch fam {
        case "gray", "iccgray": return [0]
        case "rgb", "iccrgb": return [0, 0, 0]
        case "cmyk", "icccmyk": return [0, 0, 0, 1]
        default: return fam.hasPrefix("sep:") ? [1] : nil
        }
    }

    /// Text drawn in one colour; the colour outside text is put back after each text block.
    static func textColour(_ ops: [PDFContent.Op], colour t: [Double]) -> [PDFContent.Op] {
        var fill: [PDFContent.Op] = [PDFContent.Op("g", [.int(0)])], stroke: [PDFContent.Op] = [PDFContent.Op("G", [.int(0)])]
        var stack: [([PDFContent.Op], [PDFContent.Op])] = []
        var inText = false
        var out: [PDFContent.Op] = []
        let rgb = t.map { PDFObject.real($0) }
        for op in ops {
            switch op.name {
            case "q": stack.append((fill, stroke)); out.append(op)
            case "Q": if let s = stack.popLast() { (fill, stroke) = s }; out.append(op)
            case "BT":
                inText = true
                out.append(op); out.append(PDFContent.Op("rg", rgb)); out.append(PDFContent.Op("RG", rgb))
            case "ET":
                inText = false
                out.append(op); out += fill; out += stroke
            case "rg", "g", "k": if !inText { fill = [op]; out.append(op) }
            case "RG", "G", "K": if !inText { stroke = [op]; out.append(op) }
            case "cs": if !inText { fill = [op]; out.append(op) }
            case "CS": if !inText { stroke = [op]; out.append(op) }
            case "sc", "scn": if !inText { fill = Array(fill.prefix { $0.name == "cs" }) + [op]; out.append(op) }
            case "SC", "SCN": if !inText { stroke = Array(stroke.prefix { $0.name == "CS" }) + [op]; out.append(op) }
            default: out.append(op)
            }
        }
        return out
    }
}

// MARK: - Scanner effect (T-A9.97)

/// Makes a PDF look scanned: each page becomes a slightly rotated, noisy, softer picture on paper-coloured stock.
public enum ScannerEffect {
    public enum Quality: String, Codable, CaseIterable, Sendable {
        case low, medium, high
        var dpi: Double { switch self { case .low: 100; case .medium: 150; case .high: 200 } }
        var jpeg: Double { switch self { case .low: 0.55; case .medium: 0.7; case .high: 0.85 } }
    }

    public struct Options: Codable, Equatable, Sendable {
        public var quality: Quality = .medium
        /// Overrides the quality's resolution when set.
        public var dpi: Double?
        /// −1…1 (0 = unchanged).
        public var brightness = 0.02
        /// 0.5…2 (1 = unchanged).
        public var contrast = 1.1
        /// Blur radius in pixels.
        public var blur = 0.6
        /// 0…1.
        public var noise = 0.25
        /// Degrees; each page turns by this plus or minus `rotationVariance`.
        public var rotation = 0.4
        public var rotationVariance = 0.6
        public var grey = true
        public var yellowed = false
        /// Darker edges like a scanner lid.
        public var border = 0.3
        /// The same seed gives the same pages (for previews and tests).
        public var seed: UInt64 = 1
        public init() {}
    }

    public static func apply(_ f: PDFFile, pages: [Int]? = nil, options o: Options = Options(), producer: String,
                             progress: ((Int, Int) -> Bool)? = nil) throws -> Data {
        try PageJob.check(f, name: "", modify: true)
        guard let doc = try PagePicture.drawable(f, producer: producer) else { throw PageToolError.invalid(L("The pages couldn't be drawn.")) }
        let list = (pages ?? Array(0..<f.pageCount)).filter { $0 >= 0 && $0 < f.pageCount }
        let c = PDFComposer.wholeDocument(f, producer: producer)
        let ci = CIContext(options: [.useSoftwareRenderer: true, .cacheIntermediates: false])
        var rng = SeededRandom(seed: o.seed)
        for (k, i) in list.enumerated() {
            if let progress, !progress(k, list.count) { break }
            let angle = o.rotation + (rng.next(in: 0...1) * 2 - 1) * o.rotationVariance
            guard let page = PagePicture.render(doc, page: i, box: f.cropBox(i), dpi: o.dpi ?? o.quality.dpi, colour: .colour, annotations: true),
                  let img = effect(page, o, angle: angle, noiseOffset: rng.next(in: 0...1) * 500, context: ci),
                  let x = PagePicture.xobject(img, colour: o.grey ? .grey : .colour, compression: .jpeg, quality: o.quality.jpeg) else { continue }
            PagePicture.replace(c, f, page: i, image: x)
            c.pages[i].dropAnnotations = true
        }
        c.dropFormFields = true
        return try c.write()
    }

    static func effect(_ src: CGImage, _ o: Options, angle: Double, noiseOffset: Double, context: CIContext) -> CGImage? {
        let extent = CGRect(x: 0, y: 0, width: src.width, height: src.height)
        var img = CIImage(cgImage: src)
        let paper = o.yellowed ? CIColor(red: 0.98, green: 0.95, blue: 0.84) : CIColor(red: 0.985, green: 0.985, blue: 0.975)
        // Scanner response first (so paper keeps its tint), then the paper, then the sheet turned on the glass.
        img = img.applyingFilter("CIColorControls", parameters: [kCIInputBrightnessKey: o.brightness, kCIInputContrastKey: o.contrast,
                                                                 kCIInputSaturationKey: o.grey ? 0 : 0.9])
            .applyingFilter("CIColorClamp", parameters: ["inputMinComponents": CIVector(x: 0, y: 0, z: 0, w: 0), "inputMaxComponents": CIVector(x: 1, y: 1, z: 1, w: 1)])
        if o.blur > 0 { img = img.clampedToExtent().applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: o.blur]).cropped(to: extent) }
        img = img.applyingFilter("CIMultiplyCompositing", parameters: [kCIInputBackgroundImageKey: CIImage(color: paper).cropped(to: extent)])
        let t = CGAffineTransform(translationX: extent.midX, y: extent.midY).rotated(by: angle * .pi / 180).translatedBy(x: -extent.midX, y: -extent.midY)
        img = img.transformed(by: t).composited(over: CIImage(color: paper)).cropped(to: extent)
        if o.noise > 0, let gen = CIFilter(name: "CIRandomGenerator")?.outputImage {
            let grain = gen.transformed(by: CGAffineTransform(translationX: noiseOffset, y: noiseOffset))
                .applyingFilter("CIColorMatrix", parameters: ["inputRVector": CIVector(x: 0, y: 0, z: 0, w: 0), "inputGVector": CIVector(x: 0, y: 0, z: 0, w: 0),
                                                              "inputBVector": CIVector(x: 0, y: 0, z: 0, w: 0), "inputAVector": CIVector(x: 0, y: 0, z: 0, w: o.noise * 0.12),
                                                              "inputBiasVector": CIVector(x: 0, y: 0, z: 0, w: 0)])
                .cropped(to: extent)
            img = grain.composited(over: img)
        }
        if o.border > 0 {
            img = img.applyingFilter("CIVignette", parameters: [kCIInputIntensityKey: o.border, kCIInputRadiusKey: 2.0]).cropped(to: extent)
        }
        return context.createCGImage(img, from: extent, format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
    }
}
