import Foundation
import PDFKit
import ImageIO
import UniformTypeIdentifiers

/// Pages as pictures (PNG, JPEG, TIFF, HEIC, JPEG 2000, GIF, BMP), and the pictures already inside a PDF saved as
/// files.
public enum ImageExport {
    public enum Format: String, Codable, CaseIterable, Sendable {
        case png, jpeg, tiff, heic, jpeg2000, gif, bmp
        public var fileExtension: String { switch self { case .png: "png"; case .jpeg: "jpg"; case .tiff: "tif"; case .heic: "heic"; case .jpeg2000: "jp2"; case .gif: "gif"; case .bmp: "bmp" } }
        public var type: UTType { switch self { case .png: .png; case .jpeg: .jpeg; case .tiff: .tiff; case .heic: .heic; case .jpeg2000: UTType("public.jpeg-2000") ?? .image; case .gif: .gif; case .bmp: .bmp } }
        public var title: String { switch self { case .png: "PNG"; case .jpeg: "JPEG"; case .tiff: "TIFF"; case .heic: "HEIC"; case .jpeg2000: "JPEG 2000"; case .gif: "GIF"; case .bmp: "BMP" } }
        /// Formats that hold several pages in one file.
        public var multiPage: Bool { self == .tiff || self == .gif }
        public var lossy: Bool { self == .jpeg || self == .heic || self == .jpeg2000 }
        public var transparency: Bool { self == .png || self == .tiff || self == .heic }
    }

    public enum ColorMode: String, Codable, CaseIterable, Sendable { case colour, grey, blackAndWhite }

    public enum Mode: String, Codable, CaseIterable, Sendable {
        /// One file per page.
        case eachPage
        /// All pages in one multi-page file (TIFF, GIF); other formats fall back to one file per page.
        case oneFile
        /// All pages stitched one under the other into one tall picture.
        case stitched
    }

    public enum TIFFCompression: String, Codable, CaseIterable, Sendable {
        case none, lzw, packBits, jpeg
        var code: Int { switch self { case .none: 1; case .lzw: 5; case .packBits: 32773; case .jpeg: 7 } }
    }

    public struct Options: Codable, Equatable, Sendable {
        public var format: Format = .png
        public var dpi: Double = 150
        /// 0…1 for lossy formats; 1 with JPEG 2000 means lossless.
        public var quality: Double = 0.85
        public var color: ColorMode = .colour
        /// For black and white: grey levels below this become black (0…1).
        public var threshold: Double = 0.5
        /// PNG, TIFF and HEIC keep the page's empty areas transparent instead of filling them.
        public var transparent = false
        /// The fill behind the page, RRGGBB.
        public var background = "FFFFFF"
        public var mode: Mode = .eachPage
        public var tiffCompression: TIFFCompression = .lzw
        /// Comments and form fields drawn on the pictures.
        public var annotations = true
        public init() {}
    }

    /// The longest side a page picture may have; larger requests are reduced to this and reported.
    public static let maxSide = 16_000

    public struct Result {
        public var files: [(page: Int?, data: Data)] = []
        /// Pages drawn at a lower resolution than asked because they would have been too large.
        public var reduced: [Int] = []
        public var failed: [Int] = []
    }

    // MARK: Rendering

    /// The page as a picture at `dpi`, with its rotation and crop.
    public static func render(_ page: PDFPage, options o: Options, reduced: inout Bool) -> CGImage? {
        let box = page.bounds(for: .cropBox)
        let turned = page.rotation % 180 != 0
        let wPt = turned ? box.height : box.width, hPt = turned ? box.width : box.height
        var scale = o.dpi / 72
        if max(wPt, hPt) * scale > Double(maxSide) { scale = Double(maxSide) / max(wPt, hPt); reduced = true }
        let w = max(1, Int((wPt * scale).rounded())), h = max(1, Int((hPt * scale).rounded()))
        let grey = o.color != .colour
        let alpha = o.transparent && o.format.transparency && o.color != .blackAndWhite
        let space = grey ? CGColorSpaceCreateDeviceGray() : (CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB())
        let info: UInt32 = grey ? (alpha ? CGImageAlphaInfo.premultipliedLast.rawValue : CGImageAlphaInfo.none.rawValue)
                                : (alpha ? CGImageAlphaInfo.premultipliedLast.rawValue : CGImageAlphaInfo.noneSkipLast.rawValue)
        let comps = grey ? (alpha ? 2 : 1) : 4
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: space, bitmapInfo: info) else { return nil }
        if !alpha {
            let v = UInt32(o.background, radix: 16) ?? 0xFFFFFF
            ctx.setFillColor(CGColor(srgbRed: CGFloat((v >> 16) & 255) / 255, green: CGFloat((v >> 8) & 255) / 255, blue: CGFloat(v & 255) / 255, alpha: 1))
            ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        }
        _ = comps
        ctx.interpolationQuality = .high
        ctx.scaleBy(x: scale, y: scale)
        let drawn: PDFPage
        if !o.annotations, let copy = page.copy() as? PDFPage {
            for a in copy.annotations { copy.removeAnnotation(a) }
            drawn = copy
        } else { drawn = page }
        drawn.draw(with: .cropBox, to: ctx)
        guard let img = ctx.makeImage() else { return nil }
        return o.color == .blackAndWhite ? blackAndWhite(img, threshold: o.threshold) : img
    }

    /// One bit per pixel: grey levels under the threshold become black.
    static func blackAndWhite(_ img: CGImage, threshold: Double) -> CGImage? {
        let w = img.width, h = img.height
        guard let g = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return nil }
        g.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
        guard let src = g.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
        let row = (w + 7) / 8
        var bits = [UInt8](repeating: 0, count: row * h)
        let t = UInt8(max(0, min(255, (threshold * 255).rounded())))
        for y in 0..<h {
            for x in 0..<w where src[y * w + x] >= t { bits[y * row + x / 8] |= 0x80 >> (x % 8) }
        }
        guard let provider = CGDataProvider(data: Data(bits) as CFData) else { return nil }
        return CGImage(width: w, height: h, bitsPerComponent: 1, bitsPerPixel: 1, bytesPerRow: row, space: CGColorSpaceCreateDeviceGray(),
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue), provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }

    /// Pictures one under the other, centred, on the background colour.
    public static func stitch(_ images: [CGImage], background: String = "FFFFFF", gap: Int = 0) -> CGImage? {
        guard !images.isEmpty else { return nil }
        let w = images.map(\.width).max()!, h = images.map(\.height).reduce(0, +) + gap * (images.count - 1)
        guard h <= maxSide * 8, let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                                     bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        let v = UInt32(background, radix: 16) ?? 0xFFFFFF
        ctx.setFillColor(CGColor(srgbRed: CGFloat((v >> 16) & 255) / 255, green: CGFloat((v >> 8) & 255) / 255, blue: CGFloat(v & 255) / 255, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        var top = h
        for img in images {
            top -= img.height
            ctx.draw(img, in: CGRect(x: (w - img.width) / 2, y: top, width: img.width, height: img.height))
            top -= gap
        }
        return ctx.makeImage()
    }

    /// Pictures written in the chosen format: several pages in one file when the format holds them.
    public static func encode(_ images: [CGImage], options o: Options) -> Data? {
        let out = NSMutableData()
        guard !images.isEmpty, let dest = CGImageDestinationCreateWithData(out as CFMutableData, o.format.type.identifier as CFString, images.count, nil) else { return nil }
        for img in images {
            var props: [CFString: Any] = [kCGImagePropertyDPIWidth: o.dpi, kCGImagePropertyDPIHeight: o.dpi]
            if o.format.lossy { props[kCGImageDestinationLossyCompressionQuality] = o.quality }
            if o.format == .tiff {
                var compression = o.tiffCompression
                if compression == .jpeg, img.bitsPerComponent == 1 { compression = .lzw }
                props[kCGImagePropertyTIFFDictionary] = [kCGImagePropertyTIFFCompression: compression.code]
            }
            CGImageDestinationAddImage(dest, img, props as CFDictionary)
        }
        return CGImageDestinationFinalize(dest) ? out as Data : nil
    }

    /// Exports the chosen pages (all when nil). `progress` returns false to stop.
    public static func export(_ data: Data, password: String? = nil, pages: [Int]? = nil, options o: Options,
                              progress: ((Int, Int) -> Bool)? = nil) throws -> Result {
        guard let doc = PDFDocument(data: data) else { throw PageToolError.invalid(L("No pages could be read.")) }
        if doc.isLocked { guard let pw = password, doc.unlock(withPassword: pw) else { throw PageToolError.invalid(L("The password is needed to read this document.")) } }
        let list = (pages ?? Array(0..<doc.pageCount)).filter { $0 >= 0 && $0 < doc.pageCount }
        var result = Result()
        var collected: [(Int, CGImage)] = []
        for (k, i) in list.enumerated() {
            if let progress, !progress(k, list.count) { throw PageToolError.invalid(L("Stopped.")) }
            var reduced = false
            guard let page = doc.page(at: i), let img = autoreleasepool(invoking: { render(page, options: o, reduced: &reduced) }) else { result.failed.append(i); continue }
            if reduced { result.reduced.append(i) }
            switch o.mode {
            case .eachPage: if let d = encode([img], options: o) { result.files.append((i, d)) } else { result.failed.append(i) }
            case .oneFile:
                if o.format.multiPage { collected.append((i, img)) }
                else if let d = encode([img], options: o) { result.files.append((i, d)) } else { result.failed.append(i) }
            case .stitched: collected.append((i, img))
            }
        }
        if !collected.isEmpty {
            if o.mode == .stitched {
                var so = o; so.mode = .eachPage
                guard let tall = stitch(collected.map(\.1), background: o.background), let d = encode([tall], options: so) else {
                    throw PageToolError.invalid(L("The pages are too large to be joined into one picture. Choose a lower resolution or fewer pages."))
                }
                result.files.append((nil, d))
            } else if let d = encode(collected.map(\.1), options: o) { result.files.append((nil, d)) }
        }
        return result
    }

    // MARK: Pictures inside the PDF

    public struct EmbeddedImage {
        public var page: Int
        public var data: Data
        public var fileExtension: String
        public var pixelWidth: Int, pixelHeight: Int
    }

    /// Every picture used on the chosen pages, once each (a picture used on several pages is saved once unless
    /// `keepDuplicates`). JPEG and JPEG 2000 pictures are saved as they are; others become PNG. Pictures smaller than
    /// `minimumSide` pixels (rules, dots) are left out.
    public static func embeddedImages(_ f: PDFFile, pages: [Int]? = nil, keepDuplicates: Bool = false, minimumSide: Int = 8) -> [EmbeddedImage] {
        var out: [EmbeddedImage] = []
        var seen = Set<Int>()
        let list = (pages ?? Array(0..<f.pageCount)).filter { $0 >= 0 && $0 < f.pageCount }
        func visit(_ resources: PDFDict?, page: Int, depth: Int, path: Set<Int>) {
            guard depth < 12, let xo = f.dict(resources?["XObject"]) else { return }
            for (_, v) in xo.pairs {
                guard let ref = v.refValue, !path.contains(ref.num), case .stream(let d, let raw) = f.object(ref) else { continue }
                switch d.name("Subtype") {
                case "Image":
                    if !keepDuplicates, seen.contains(ref.num) { continue }
                    seen.insert(ref.num)
                    if d["ImageMask"]?.boolValue == true { continue }
                    let w = d.int("Width") ?? 0, h = d.int("Height") ?? 0
                    guard min(w, h) >= minimumSide else { continue }
                    let filters = f.resolve(d["Filter"])
                    let names: [String] = filters.nameValue.map { [$0] } ?? (filters.arrayValue ?? []).compactMap(\.nameValue)
                    if names == ["JPXDecode"] { out.append(EmbeddedImage(page: page, data: raw, fileExtension: "jp2", pixelWidth: w, pixelHeight: h)); continue }
                    if let (data, jpeg, pw, ph) = PageContentsReader.imageFile(f, d, raw), let data {
                        out.append(EmbeddedImage(page: page, data: data, fileExtension: jpeg ? "jpg" : "png", pixelWidth: pw, pixelHeight: ph))
                    }
                case "Form":
                    visit(f.dict(d["Resources"]), page: page, depth: depth + 1, path: path.union([ref.num]))
                default: break
                }
            }
        }
        for i in list { visit(f.dict(f.pages[i].dict["Resources"]), page: i, depth: 0, path: []) }
        return out
    }
}
