import Foundation
import CoreGraphics
import CoreImage
import ImageIO
import UniformTypeIdentifiers
import Vision

/// Enhance Camera Pictures (T-A4.56, T-A4.57): pages photographed with a phone or camera are cut to the paper's
/// edges, set square (perspective), given a white background and cleaned of noise. The page becomes the corrected
/// picture; any text layer on it goes (OCR again afterwards).
public enum CameraEnhance {

    public enum Content: String, CaseIterable, Codable, Sendable {
        case automatic, document, whiteboard
    }

    public struct Options: Codable, Equatable, Sendable {
        public var content: Content = .automatic
        /// How strong the clean-up is (0…1).
        public var level: Double = 0.6
        public var perspective = true
        public var removeBackground = true
        public var reduceNoise = true
        public var sharpen = true
        /// Pixels per inch of the corrected page picture.
        public var ppi: Double = 200
        public init() {}
        enum CodingKeys: String, CodingKey { case content, level, perspective, removeBackground, reduceNoise, sharpen, ppi }
        public init(from decoder: Decoder) throws {
            self.init()
            let c = try decoder.container(keyedBy: CodingKeys.self)
            func get<T: Decodable>(_ k: CodingKeys, _ into: inout T) { if let v = try? c.decode(T.self, forKey: k) { into = v } }
            get(.content, &content); get(.level, &level); get(.perspective, &perspective); get(.removeBackground, &removeBackground)
            get(.reduceNoise, &reduceNoise); get(.sharpen, &sharpen); get(.ppi, &ppi)
        }
    }

    public struct Report: Equatable, Sendable {
        public var pagesEnhanced: [Int] = []
        /// Pages where no paper edge was found (kept whole, still cleaned).
        public var noEdges: [Int] = []
        /// Pages that had text (a recognised layer) that the enhanced page no longer has.
        public var textRemoved: [Int] = []
        public init() {}
    }

    // MARK: edges

    /// The paper's corners in normalised picture coordinates (origin bottom left): bottom left, bottom right, top
    /// right, top left. nil when no paper edge stands out.
    public static func corners(_ img: CGImage) -> [CGPoint]? {
        let handler = VNImageRequestHandler(cgImage: img, options: [:])
        var candidates: [[CGPoint]] = []
        let doc = VNDetectDocumentSegmentationRequest()
        if (try? handler.perform([doc])) != nil {
            for r in doc.results ?? [] where r.confidence > 0.3 { candidates.append([r.bottomLeft, r.bottomRight, r.topRight, r.topLeft]) }
        }
        let rect = VNDetectRectanglesRequest()
        rect.minimumSize = 0.3; rect.maximumObservations = 4; rect.minimumConfidence = 0.4; rect.quadratureTolerance = 30
        if (try? handler.perform([rect])) != nil {
            for r in rect.results ?? [] { candidates.append([r.bottomLeft, r.bottomRight, r.topRight, r.topLeft]) }
        }
        // The engines sometimes answer with a loose box; keep the quad that best separates the paper from what is
        // around it (brighter inside than outside, with a clear step).
        guard let thumb = PDFOptimizer.draw(img, width: 96, height: 96, components: 1) else { return candidates.first }
        let scored = candidates.filter { area($0) > 0.05 }.map { ($0, separation($0, thumb)) }
        guard let best = scored.max(by: { $0.1 < $1.1 }), best.1 > 25 else { return nil }
        return best.0
    }

    /// Mean brightness inside the quad minus outside it, on a small grey copy (rows top down).
    static func separation(_ q: [CGPoint], _ p: PDFOptimizer.Pixels) -> Double {
        var inside = 0.0, nIn = 0.0, outside = 0.0, nOut = 0.0
        for y in 0..<p.height {
            for x in 0..<p.width {
                let pt = CGPoint(x: (Double(x) + 0.5) / Double(p.width), y: 1 - (Double(y) + 0.5) / Double(p.height))
                let v = Double(p.bytes[y * p.width + x])
                if contains(q, pt) { inside += v; nIn += 1 } else { outside += v; nOut += 1 }
            }
        }
        guard nIn > 0 else { return 0 }
        // A quad covering the whole picture has nothing outside: no step to measure.
        guard nOut > Double(p.width * p.height) * 0.02 else { return 0 }
        return inside / nIn - outside / nOut
    }

    static func contains(_ q: [CGPoint], _ p: CGPoint) -> Bool {
        var inside = false
        var j = q.count - 1
        for i in 0..<q.count {
            let a = q[i], b = q[j]
            if (a.y > p.y) != (b.y > p.y), p.x < (b.x - a.x) * (p.y - a.y) / (b.y - a.y) + a.x { inside.toggle() }
            j = i
        }
        return inside
    }

    /// Area of a quadrilateral (shoelace), for telling a real page from a speck.
    static func area(_ q: [CGPoint]) -> Double {
        guard q.count == 4 else { return 0 }
        var a = 0.0
        for i in 0..<4 { let p = q[i], n = q[(i + 1) % 4]; a += Double(p.x * n.y - n.x * p.y) }
        return abs(a) / 2
    }

    // MARK: correction

    static let context = CIContext(options: [.useSoftwareRenderer: false])

    /// The corrected picture. `corners` in normalised coordinates (from `corners(_:)` or dragged by hand).
    public static func enhance(_ img: CGImage, corners q: [CGPoint]?, options o: Options) -> CGImage? {
        var ci = CIImage(cgImage: img)
        let w = CGFloat(img.width), h = CGFloat(img.height)
        if o.perspective, let q, q.count == 4 {
            let f = CIFilter(name: "CIPerspectiveCorrection")!
            f.setValue(ci, forKey: kCIInputImageKey)
            f.setValue(CIVector(x: q[0].x * w, y: q[0].y * h), forKey: "inputBottomLeft")
            f.setValue(CIVector(x: q[1].x * w, y: q[1].y * h), forKey: "inputBottomRight")
            f.setValue(CIVector(x: q[2].x * w, y: q[2].y * h), forKey: "inputTopRight")
            f.setValue(CIVector(x: q[3].x * w, y: q[3].y * h), forKey: "inputTopLeft")
            if let out = f.outputImage { ci = out }
        }
        let level = max(0, min(1, o.level))
        if o.reduceNoise, let f = CIFilter(name: "CINoiseReduction") {
            f.setValue(ci, forKey: kCIInputImageKey)
            f.setValue(0.01 + 0.03 * level, forKey: "inputNoiseLevel")
            f.setValue(0.3 + 0.5 * level, forKey: "inputSharpness")
            if let out = f.outputImage { ci = out }
        }
        let extent = ci.extent
        guard var cg = context.createCGImage(ci, from: extent) else { return nil }
        if o.removeBackground, let b = ScanCleanup.backgroundRemoved(cg) { cg = b }
        ci = CIImage(cgImage: cg)
        let whiteboard = o.content == .whiteboard || (o.content == .automatic && looksLikeWhiteboard(cg))
        if let f = CIFilter(name: "CIColorControls") {
            f.setValue(ci, forKey: kCIInputImageKey)
            f.setValue(1 + 0.4 * level, forKey: kCIInputContrastKey)
            f.setValue(whiteboard ? 1 + 0.6 * level : 1.0, forKey: kCIInputSaturationKey)
            f.setValue(0.02 * level, forKey: kCIInputBrightnessKey)
            if let out = f.outputImage { ci = out }
        }
        if o.sharpen, let f = CIFilter(name: "CISharpenLuminance") {
            f.setValue(ci, forKey: kCIInputImageKey)
            f.setValue(0.3 + 0.6 * level, forKey: kCIInputSharpnessKey)
            if let out = f.outputImage { ci = out }
        }
        return context.createCGImage(ci, from: ci.extent.intersection(CGRect(x: 0, y: 0, width: cg.width, height: cg.height)),
                                     format: .RGBA8, colorSpace: CGColorSpaceCreateDeviceRGB())
    }

    /// Bright background with a few strong colours (marker on a board) rather than dark text on paper.
    static func looksLikeWhiteboard(_ img: CGImage) -> Bool {
        let n = 64
        guard let px = PDFOptimizer.draw(img, width: n, height: n, components: 3) else { return false }
        let p = PDFOptimizer.Pixels(width: n, height: n, components: 3, bytes: px.bytes)
        return ScanCompression.colourShare(p) > 0.03
    }

    // MARK: pages

    /// Renders page `i` in colour at `scale` (the picture a camera page holds).
    public static func render(_ doc: CGPDFDocument, page i: Int, scale: Double) -> CGImage? {
        guard let page = doc.page(at: i + 1) else { return nil }
        let box = page.getBoxRect(.cropBox)
        let turned = page.rotationAngle % 180 != 0
        let w = max(1, Int((turned ? box.height : box.width) * scale)), h = max(1, Int((turned ? box.width : box.height) * scale))
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1)); ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        // The page's own transform never enlarges, so it is taken at 1:1 and scaled here.
        ctx.scaleBy(x: CGFloat(w) / (turned ? box.height : box.width), y: CGFloat(h) / (turned ? box.width : box.height))
        ctx.concatenate(page.getDrawingTransform(.cropBox, rect: CGRect(x: 0, y: 0, width: turned ? box.height : box.width, height: turned ? box.width : box.height),
                                                 rotate: 0, preserveAspectRatio: true))
        ctx.drawPDFPage(page)
        return ctx.makeImage()
    }

    /// One page holding `img` (JPEG) at `ppi`.
    static func pagePDF(_ img: CGImage, ppi: Double) -> Data? {
        let jpeg = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(jpeg as CFMutableData, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, img, [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary)
        guard CGImageDestinationFinalize(dest), let src = CGImageSourceCreateWithData(jpeg as CFData, nil),
              let decoded = CGImageSourceCreateImageAtIndex(src, 0, nil) else { return nil }
        let out = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: Double(img.width) * 72 / ppi, height: Double(img.height) * 72 / ppi)
        guard let consumer = CGDataConsumer(data: out as CFMutableData), let pdf = CGContext(consumer: consumer, mediaBox: &box, nil) else { return nil }
        pdf.beginPDFPage(nil); pdf.draw(decoded, in: box); pdf.endPDFPage(); pdf.closePDF()
        return out as Data
    }

    /// Replaces `pages` with their enhanced pictures. `corners` gives hand-placed corners per page; other pages
    /// use the detected edges.
    public static func enhancePages(_ f: PDFFile, data: Data, password: String? = nil, pages: [Int], options o: Options,
                                    corners given: [Int: [CGPoint]] = [:], producer: String, name: String = "",
                                    progress: (Int, Int) -> Bool = { _, _ in true }) throws -> (data: Data, report: Report) {
        try PageJob.check(f, name: name, assemble: true)
        guard let doc = PageRender.document(data, password: password) else { throw OCRProcessor.Failure.cannotRender(page: 0) }
        let withText = Set(OCRProcessor.pagesWithText(data, password: password))
        var report = Report()
        var out = (0..<f.pageCount).map { OutPage(f, $0) }
        var made: [PDFFile] = []   // kept alive until written
        let wanted = pages.filter { $0 >= 0 && $0 < f.pageCount }
        for (n, i) in wanted.enumerated() {
            guard progress(n, wanted.count) else { throw OCRProcessor.Failure.cancelled }
            guard let img = render(doc, page: i, scale: o.ppi / 72) else { throw OCRProcessor.Failure.cannotRender(page: i) }
            let q = given[i] ?? (o.perspective ? corners(img) : nil)
            if q == nil { report.noEdges.append(i) }
            guard let fixed = enhance(img, corners: q, options: o), let pdf = pagePDF(fixed, ppi: o.ppi) else { throw OCRProcessor.Failure.cannotRender(page: i) }
            let g = try PDFFile(data: pdf)
            made.append(g)
            var page = OutPage(g, 0)
            page.page.rotate = 0
            out[i] = page
            report.pagesEnhanced.append(i)
            if withText.contains(i) { report.textRemoved.append(i) }
        }
        _ = progress(wanted.count, wanted.count)
        let result = try PageTools.rewrite(f, name: name, pages: out, producer: producer)
        withExtendedLifetime(made) {}
        return (result, report)
    }
}
