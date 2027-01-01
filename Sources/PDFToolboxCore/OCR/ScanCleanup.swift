import Foundation
import CoreGraphics
import CoreImage
import Vision

/// Cleaning a scan before it is read, our own code on Apple's image frameworks. In "exact" output
/// the cleaned picture is only read, never shown: word outlines are mapped back onto the original scan.
public enum ScanCleanup {
    public struct Options: Codable, Equatable, Sendable {
        /// Straighten pages scanned at a slight angle (up to ±10°).
        public var deskew = true
        /// Turn sideways and upside-down pages upright before reading.
        public var autoRotate = true
        /// Remove specks (isolated dots).
        public var despeckle = false
        /// Even out the background: shadows at the edges and the spine, yellowed or grey paper.
        public var removeBackground = false
        public init() {}
        enum CodingKeys: String, CodingKey { case deskew, autoRotate, despeckle, removeBackground }
        public init(from decoder: Decoder) throws {
            self.init()
            let c = try decoder.container(keyedBy: CodingKeys.self)
            if let v = try? c.decode(Bool.self, forKey: .deskew) { deskew = v }
            if let v = try? c.decode(Bool.self, forKey: .autoRotate) { autoRotate = v }
            if let v = try? c.decode(Bool.self, forKey: .despeckle) { despeckle = v }
            if let v = try? c.decode(Bool.self, forKey: .removeBackground) { removeBackground = v }
        }
    }

    /// A cleaned picture and how to map its normalised points back to the original's.
    public struct Result {
        public var image: CGImage
        /// Degrees the picture was turned clockwise to stand upright (0, 90, 180, 270).
        public var quarterTurns = 0
        /// Degrees of skew removed (positive: the text rose to the right).
        public var skew = 0.0
        public var originalSize: CGSize
        /// Cleaned normalised point → original normalised point.
        public func toOriginal(_ p: CGPoint, undoTurn: Bool = true, undoSkew: Bool = true) -> CGPoint {
            // Undo the skew (rotation about the centre, same canvas).
            let w = Double(image.width), h = Double(image.height)
            var x = Double(p.x), y = Double(p.y)
            if undoSkew {
                let px = x * w - w / 2, py = y * h - h / 2
                let a = skew * .pi / 180
                x = (px * cos(a) - py * sin(a) + w / 2) / w; y = (px * sin(a) + py * cos(a) + h / 2) / h
            }
            guard undoTurn else { return CGPoint(x: x, y: y) }
            // Undo the quarter turns (the picture was turned clockwise by `quarterTurns`).
            switch quarterTurns {
            case 90: return CGPoint(x: 1 - y, y: x)
            case 180: return CGPoint(x: 1 - x, y: 1 - y)
            case 270: return CGPoint(x: y, y: 1 - x)
            default: return CGPoint(x: x, y: y)
            }
        }
        public func mapBack(_ lines: [OCRLine], undoTurn: Bool = true, undoSkew: Bool = true) -> [OCRLine] {
            lines.map { OCRLine(words: $0.words.map { var w = $0; w.quad = w.quad.map { toOriginal($0, undoTurn: undoTurn, undoSkew: undoSkew) }; return w }) }
        }
    }

    // MARK: pixels

    static func gray(_ img: CGImage, maxSide: Int? = nil) -> (px: [UInt8], w: Int, h: Int) {
        var w = img.width, h = img.height
        if let m = maxSide, max(w, h) > m { let s = Double(m) / Double(max(w, h)); w = max(1, Int(Double(w) * s)); h = max(1, Int(Double(h) * s)) }
        var px = [UInt8](repeating: 255, count: w * h)
        px.withUnsafeMutableBytes { buf in
            let ctx = CGContext(data: buf.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)
            ctx?.interpolationQuality = .medium
            ctx?.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
        }
        return (px, w, h)
    }

    static func image(_ px: [UInt8], _ w: Int, _ h: Int) -> CGImage? {
        guard let p = CGDataProvider(data: Data(px) as CFData) else { return nil }
        return CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: w, space: CGColorSpaceCreateDeviceGray(),
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue), provider: p, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }

    // MARK: skew

    /// The skew of the text lines in degrees (positive when lines rise to the right), from how sharply the rows of
    /// dark pixels line up at each trial angle; 0 when there's too little text to tell.
    public static func estimateSkew(_ img: CGImage, range: Double = 10) -> Double {
        let g = gray(img, maxSide: 1000)
        // Dark pixels (below the mid level between the darkest ink and the paper).
        var dark: [(Double, Double)] = []
        dark.reserveCapacity(g.w * g.h / 10)
        let threshold: UInt8 = 128
        for y in stride(from: 0, to: g.h, by: 1) {
            for x in stride(from: 0, to: g.w, by: 1) where g.px[y * g.w + x] < threshold { dark.append((Double(x), Double(g.h - 1 - y))) }
        }
        guard dark.count > 200, dark.count < g.w * g.h / 2 else { return 0 }
        func score(_ deg: Double) -> Double {
            let a = deg * .pi / 180, s = sin(a), c = cos(a)
            let n = g.h + g.w
            var bins = [Int](repeating: 0, count: n * 2)
            for (x, y) in dark {
                let r = Int(y * c - x * s) + n
                if r >= 0 && r < bins.count { bins[r] += 1 }
            }
            return bins.reduce(0.0) { $0 + Double($1) * Double($1) }
        }
        var best = 0.0, bestScore = score(0)
        var step = 1.0
        var lo = -range, hi = range
        while step >= 0.05 {
            var a = lo
            while a <= hi + 1e-9 {
                let sc = score(a)
                if sc > bestScore { bestScore = sc; best = a }
                a += step
            }
            lo = best - step; hi = best + step; step /= 4
        }
        return abs(best) < 0.1 ? 0 : best
    }

    /// The picture turned by `degrees` counter-clockwise about its centre, on white, same size.
    public static func rotated(_ img: CGImage, degrees: Double) -> CGImage? {
        let w = img.width, h = img.height
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return nil }
        ctx.setFillColor(gray: 1, alpha: 1); ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        ctx.interpolationQuality = .high
        ctx.translateBy(x: CGFloat(w) / 2, y: CGFloat(h) / 2)
        ctx.rotate(by: CGFloat(degrees * .pi / 180))
        ctx.translateBy(x: -CGFloat(w) / 2, y: -CGFloat(h) / 2)
        ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
        return ctx.makeImage()
    }

    /// The picture turned clockwise by a multiple of 90°.
    public static func quarterTurned(_ img: CGImage, clockwise deg: Int) -> CGImage? {
        let turns = ((deg / 90) % 4 + 4) % 4
        guard turns != 0 else { return img }
        let w = img.width, h = img.height
        let nw = turns % 2 == 0 ? w : h, nh = turns % 2 == 0 ? h : w
        guard let ctx = CGContext(data: nil, width: nw, height: nh, bitsPerComponent: 8, bytesPerRow: nw, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return nil }
        ctx.translateBy(x: CGFloat(nw) / 2, y: CGFloat(nh) / 2)
        ctx.rotate(by: -CGFloat(Double(turns) * .pi / 2))
        ctx.translateBy(x: -CGFloat(w) / 2, y: -CGFloat(h) / 2)
        ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
        return ctx.makeImage()
    }

    // MARK: orientation

    /// Which clockwise turn makes the page upright, from the direction Vision's text lines run in (Vision finds
    /// lines at any angle and reports their outlines); 0 when there's no text to tell.
    public static func uprightTurn(_ img: CGImage) -> Int {
        let small = gray(img, maxSide: 1400)
        guard let base = image(small.px, small.w, small.h) else { return 0 }
        let req = VNRecognizeTextRequest()
        req.recognitionLevel = .accurate
        req.usesLanguageCorrection = false
        guard (try? VNImageRequestHandler(cgImage: base, options: [:]).perform([req])) != nil else { return 0 }
        // Votes by text length for each quarter of the circle the baselines point to.
        var votes = [0.0, 0.0, 0.0, 0.0]
        let w = Double(small.w), h = Double(small.h)
        for o in req.results ?? [] {
            let n = Double(o.topCandidates(1).first?.string.count ?? 0)
            let dx = (Double(o.bottomRight.x) - Double(o.bottomLeft.x)) * w, dy = (Double(o.bottomRight.y) - Double(o.bottomLeft.y)) * h
            guard dx * dx + dy * dy > 1 else { continue }
            let deg = (atan2(dy, dx) * 180 / .pi + 360).truncatingRemainder(dividingBy: 360)
            votes[Int(((deg + 45) / 90).rounded(.down)) % 4] += n
        }
        guard let best = votes.indices.max(by: { votes[$0] < votes[$1] }), votes[best] > 0 else { return 0 }
        // Baselines pointing up (90°) mean the page was turned anticlockwise: a clockwise quarter turn rights it.
        return [0, 90, 180, 270][best]
    }

    // MARK: despeckle and background

    static let context = CIContext(options: [.useSoftwareRenderer: false, .cacheIntermediates: false])

    public static func despeckled(_ img: CGImage) -> CGImage? {
        let ci = CIImage(cgImage: img)
        guard let f = CIFilter(name: "CIMedianFilter") else { return nil }
        f.setValue(ci, forKey: kCIInputImageKey)
        guard let out = f.outputImage else { return nil }
        return context.createCGImage(out, from: ci.extent, format: .L8, colorSpace: CGColorSpaceCreateDeviceGray())
    }

    /// Divides the picture by an estimate of its paper (text removed by a large maximum filter, then blurred), so
    /// shadows and tinted paper become white and the ink keeps its contrast.
    public static func backgroundRemoved(_ img: CGImage) -> CGImage? {
        let ci = CIImage(cgImage: img)
        let radius = max(8.0, Double(min(img.width, img.height)) / 80)
        guard let maxF = CIFilter(name: "CIMorphologyMaximum", parameters: [kCIInputImageKey: ci, kCIInputRadiusKey: radius]),
              let paper0 = maxF.outputImage,
              let blur = CIFilter(name: "CIGaussianBlur", parameters: [kCIInputImageKey: paper0.clampedToExtent(), kCIInputRadiusKey: radius * 2]),
              let paper = blur.outputImage?.cropped(to: ci.extent),
              let div = CIFilter(name: "CIDivideBlendMode", parameters: [kCIInputImageKey: ci, kCIInputBackgroundImageKey: paper]),
              let out = div.outputImage else { return nil }
        return context.createCGImage(out, from: ci.extent, format: .L8, colorSpace: CGColorSpaceCreateDeviceGray())
    }

    // MARK: all together

    public static func clean(_ img: CGImage, options o: Options) -> Result {
        var r = Result(image: img, originalSize: CGSize(width: img.width, height: img.height))
        if o.autoRotate {
            let t = uprightTurn(img)
            if t != 0, let turned = quarterTurned(img, clockwise: t) { r.image = turned; r.quarterTurns = t }
        }
        if o.removeBackground, let b = backgroundRemoved(r.image) { r.image = b }
        if o.despeckle, let d = despeckled(r.image) { r.image = d }
        if o.deskew {
            let s = estimateSkew(r.image)
            if s != 0, let d = rotated(r.image, degrees: -s) { r.image = d; r.skew = s }
        }
        return r
    }
}
