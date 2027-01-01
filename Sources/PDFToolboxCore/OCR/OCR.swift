import Foundation
import CoreGraphics
import Vision

/// A recognised word. `quad` is its outline as bottom-left, bottom-right, top-right, top-left, in the picture's
/// normalised coordinates (0…1, origin at the bottom left), so turned text keeps its angle.
public struct OCRWord: Codable, Equatable, Sendable {
    public var text: String
    public var quad: [CGPoint]
    public var confidence: Float
    /// The spelling dictionary of the page's languages doesn't know the word (checked when one is available).
    public var notInDictionary = false
    public init(text: String, quad: [CGPoint], confidence: Float, notInDictionary: Bool = false) {
        self.text = text; self.quad = quad; self.confidence = confidence; self.notInDictionary = notInDictionary
    }
    enum CodingKeys: String, CodingKey { case text, quad, confidence, notInDictionary }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        text = try c.decode(String.self, forKey: .text)
        quad = try c.decode([CGPoint].self, forKey: .quad)
        confidence = try c.decode(Float.self, forKey: .confidence)
        notInDictionary = (try? c.decode(Bool.self, forKey: .notInDictionary)) ?? false
    }
}

/// A spelling dictionary for checking recognised words. `knows` answers nil for a language it lacks.
public protocol OCRDictionary {
    func knows(_ word: String, language: String) -> Bool?
    func guesses(for word: String, language: String) -> [String]
}

public enum OCRSpelling {
    /// The part of a recognised word to look up: without surrounding punctuation; nil for numbers, single letters
    /// and anything without letters.
    public static func lookupForm(_ text: String) -> String? {
        let t = text.trimmingCharacters(in: CharacterSet.punctuationCharacters.union(.symbols).union(.whitespaces))
        guard t.count >= 2, t.unicodeScalars.contains(where: CharacterSet.letters.contains),
              !t.unicodeScalars.contains(where: CharacterSet.decimalDigits.contains) else { return nil }
        return t
    }

    /// Marks words no dictionary of `languages` knows. Languages the dictionary lacks are ignored; when it lacks them
    /// all, nothing is marked.
    public static func mark(_ lines: [OCRLine], languages: [String], dictionary: OCRDictionary) -> [OCRLine] {
        lines.map { line in
            OCRLine(words: line.words.map { w in
                var w = w
                guard let form = lookupForm(w.text) else { return w }
                let answers = languages.compactMap { dictionary.knows(form, language: $0) }
                if !answers.isEmpty && !answers.contains(true) { w.notInDictionary = true }
                return w
            })
        }
    }
}

public struct OCRLine: Codable, Equatable, Sendable {
    public var words: [OCRWord]
    public init(words: [OCRWord]) { self.words = words }
    public var text: String { words.map(\.text).joined(separator: " ") }
}

/// Something that reads text in a picture: Apple's Vision, or Tesseract for the languages Vision lacks.
public protocol OCREngine {
    var name: String { get }
    func recognize(_ image: CGImage, languages: [String]) throws -> [OCRLine]
}

/// Apple's on-device text recognition.
public struct VisionOCREngine: OCREngine {
    public var name: String { "Vision" }
    public var fast = false
    public var languageCorrection = true
    public init() {}

    public static func supportedLanguages() -> [String] {
        let r = VNRecognizeTextRequest()
        r.recognitionLevel = .accurate
        return (try? r.supportedRecognitionLanguages()) ?? []
    }

    public func recognize(_ image: CGImage, languages: [String]) throws -> [OCRLine] {
        let req = VNRecognizeTextRequest()
        req.recognitionLevel = fast ? .fast : .accurate
        req.usesLanguageCorrection = languageCorrection
        let supported = Set(Self.supportedLanguages())
        let langs = languages.filter { supported.contains($0) }
        if !langs.isEmpty { req.recognitionLanguages = langs }
        req.automaticallyDetectsLanguage = langs.isEmpty
        try VNImageRequestHandler(cgImage: image, options: [:]).perform([req])
        var lines: [OCRLine] = []
        for obs in req.results ?? [] {
            guard let cand = obs.topCandidates(1).first else { continue }
            let s = cand.string
            let lineQuad = [obs.bottomLeft, obs.bottomRight, obs.topRight, obs.topLeft]
            var words: [OCRWord] = []
            var ranges: [Range<String.Index>] = []
            var i = s.startIndex
            while i < s.endIndex {
                while i < s.endIndex, s[i].isWhitespace { i = s.index(after: i) }
                guard i < s.endIndex else { break }
                var j = i
                while j < s.endIndex, !s[j].isWhitespace { j = s.index(after: j) }
                ranges.append(i..<j)
                i = j
            }
            for r in ranges {
                let q: [CGPoint]
                if let b = try? cand.boundingBox(for: r) { q = [b.bottomLeft, b.bottomRight, b.topRight, b.topLeft] } else { q = lineQuad }
                words.append(OCRWord(text: String(s[r]), quad: q, confidence: cand.confidence))
            }
            // Some systems give every word the whole line's box: share the line out by characters instead.
            if words.count > 1, Set(words.map { "\($0.quad)" }).count == 1 {
                words = OCRLayout.splitEvenly(words.map(\.text), lineQuad: lineQuad, confidence: cand.confidence)
            }
            if !words.isEmpty { lines.append(OCRLine(words: words)) }
        }
        return lines
    }
}

public enum OCRLayout {
    /// Words laid along a line's outline in proportion to their characters (a space counts as one).
    public static func splitEvenly(_ texts: [String], lineQuad q: [CGPoint], confidence: Float) -> [OCRWord] {
        let total = Double(texts.reduce(0) { $0 + $1.count } + max(0, texts.count - 1))
        guard total > 0 else { return [] }
        func lerp(_ a: CGPoint, _ b: CGPoint, _ t: Double) -> CGPoint { CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t) }
        var at = 0.0
        return texts.map { t in
            let t0 = at / total, t1 = (at + Double(t.count)) / total
            at += Double(t.count) + 1
            return OCRWord(text: t, quad: [lerp(q[0], q[1], t0), lerp(q[0], q[1], t1), lerp(q[3], q[2], t1), lerp(q[3], q[2], t0)], confidence: confidence)
        }
    }
}

/// Writes recognised words as invisible text over a page.
public enum OCRTextLayer {
    public static let fontName = "GPDFOCR"

    /// Content (in the page's own coordinates) drawing `lines` invisibly. `displayed` is the page's shown size in
    /// points and `toPage` maps shown points to page coordinates.
    public static func content(_ lines: [OCRLine], displayed: (w: Double, h: Double), toPage: PDFContent.Matrix) -> Data {
        var s = "BT\n3 Tr\n"
        func pt(_ p: CGPoint) -> (Double, Double) { (Double(p.x) * displayed.w, Double(p.y) * displayed.h) }
        for line in lines {
            let words = line.words.filter { $0.quad.count == 4 && !$0.text.isEmpty }
            guard let first = words.first, let last = words.last else { continue }
            // One baseline and one size per line, so readers keep the line's words together and in order.
            let o0 = pt(first.quad[0]), e = pt(last.quad[1])
            var o = o0
            var dx = e.0 - o0.0, dy = e.1 - o0.1
            var len = (dx * dx + dy * dy).squareRoot()
            if len < 0.01 { let b = pt(first.quad[1]); dx = b.0 - o.0; dy = b.1 - o.1; len = (dx * dx + dy * dy).squareRoot() }
            guard len > 0.01 else { continue }
            dx /= len; dy /= len
            // Nearly level lines are laid exactly level on their average baseline: readers split a line whose
            // words differ in height at all.
            if abs(atan2(dy, dx)) < 1.5 * .pi / 180 {
                dx = 1; dy = 0
                let bottoms = words.map { (pt($0.quad[0]).1 + pt($0.quad[1]).1) / 2 }
                o = (o.0, bottoms.reduce(0, +) / Double(bottoms.count))
            }
            let heights = words.map { w -> Double in
                let bl = pt(w.quad[0]), tl = pt(w.quad[3])
                return abs((tl.0 - bl.0) * -dy + (tl.1 - bl.1) * dx)
            }.sorted()
            let size = heights[heights.count / 2]
            guard size > 0.1 else { continue }
            // Each word's start and end along the baseline.
            let spans = words.map { w -> (Double, Double) in
                let a = pt(w.quad[0]), b = pt(w.quad[1])
                return ((a.0 - o.0) * dx + (a.1 - o.1) * dy, (b.0 - o.0) * dx + (b.1 - o.1) * dy)
            }
            // One text position per line, words moving along it (readers keep a line's words together only on one baseline).
            let ox = o.0 - dy * size * 0.2, oy = o.1 + dx * size * 0.2
            let m = PDFContent.concat([dx, dy, -dy, dx, ox, oy], toPage)
            s += "/\(fontName) \(PDFSerializer.number(size)) Tf\n"
            s += m.map { PDFSerializer.number($0) }.joined(separator: " ") + " Tm\n"
            var at = 0.0
            for (k, w) in words.enumerated() {
                let (start, end) = spans[k]
                var text = w.text
                var reach = max(0.5, end - start)
                // The word plus a space reaches the next word, so copied text has its spaces.
                if k + 1 < words.count, spans[k + 1].0 > end { text += " "; reach = spans[k + 1].0 - start }
                let units = text.utf16.count
                let hz = reach / (Double(units) * size) * 100
                s += "\(PDFSerializer.number(start - at)) 0 Td\n"
                at = start
                s += "\(PDFSerializer.number(hz)) Tz\n"
                s += "<" + text.utf16.map { String(format: "%04X", $0) }.joined() + "> Tj\n"
            }
        }
        s += "ET"
        return Data(s.utf8)
    }

    /// Shown points → page coordinates for a page with this crop box and rotation (as the page engine places them).
    public static func toPage(cropBox c: [Double], rotation: Int) -> PDFContent.Matrix {
        switch ((rotation % 360) + 360) % 360 {
        case 90: return [0, 1, -1, 0, c[2], c[1]]
        case 180: return [-1, 0, 0, -1, c[2], c[3]]
        case 270: return [0, -1, 1, 0, c[0], c[3]]
        default: return [1, 0, 0, 1, c[0], c[1]]
        }
    }
}

/// An engine that reads nothing: for passes that only clean and straighten pages.
public struct NoTextEngine: OCREngine {
    public var name: String { "None" }
    public init() {}
    public func recognize(_ image: CGImage, languages: [String]) throws -> [OCRLine] { [] }
}

/// Making scanned pages searchable (T-A4 rows): each page is rendered, read, and given an invisible text layer;
/// the scan itself isn't changed.
public enum OCRProcessor {
    public enum PageMode: String, Codable, CaseIterable, Sendable {
        /// Pages that already have text are left as they are.
        case skipText
        /// Earlier invisible text (an earlier OCR) is removed and every page is read again.
        case redoAll
        /// Nothing is done when any page already has text.
        case stopIfText
    }

    public struct Options: Codable, Equatable, Sendable {
        public var languages: [String] = []
        public var dpi: Double = 300
        public var mode: PageMode = .skipText
        /// Pages to read (0-based); nil for all.
        public var pages: [Int]?
        /// Words below this confidence are counted as suspects for review.
        public var suspectBelow: Float = 0.5
        /// Go on with the other pages when one can't be read (they are listed in the report).
        public var continueOnErrors = true
        /// Words to use instead of reading (corrections from the review): page → lines, in output coordinates.
        public var replacementLines: [Int: [OCRLine]]?
        /// Cleaning before reading.
        public var cleanup = ScanCleanup.Options()
        /// Straighten askew pages by turning their content (nothing is resampled) and set sideways or upside-down
        /// pages upright, so the text layer lies level ("searchable image"). Off keeps every page exactly as it is
        /// and lays the text along the tilted lines ("searchable image, exact").
        public var straightenPages = true
        /// Read the text and add the invisible layer; off only cleans and straightens (Optimize Scanned Pages
        /// without text recognition).
        public var addTextLayer = true
        /// Words the spelling dictionary doesn't know are doubtful too (when the languages have one).
        public var checkSpelling = true
        /// Seconds a page may take to read; past that it counts as failed (0 = no limit).
        public var pageTimeLimit: Double = 120
        public init() {}

        enum CodingKeys: String, CodingKey {
            case languages, dpi, mode, pages, suspectBelow, continueOnErrors, cleanup, straightenPages, addTextLayer, checkSpelling, pageTimeLimit
        }
        /// Field by field, so settings saved by an older version keep what they have (corrections aren't saved).
        public init(from decoder: Decoder) throws {
            self.init()
            let c = try decoder.container(keyedBy: CodingKeys.self)
            func get<T: Decodable>(_ k: CodingKeys, _ into: inout T) { if let v = try? c.decode(T.self, forKey: k) { into = v } }
            get(.languages, &languages); get(.dpi, &dpi); get(.mode, &mode); get(.suspectBelow, &suspectBelow)
            get(.continueOnErrors, &continueOnErrors); get(.cleanup, &cleanup); get(.straightenPages, &straightenPages)
            get(.addTextLayer, &addTextLayer); get(.checkSpelling, &checkSpelling); get(.pageTimeLimit, &pageTimeLimit)
            pages = try? c.decode([Int].self, forKey: .pages)
        }
        public func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(languages, forKey: .languages); try c.encode(dpi, forKey: .dpi); try c.encode(mode, forKey: .mode)
            try c.encodeIfPresent(pages, forKey: .pages); try c.encode(suspectBelow, forKey: .suspectBelow)
            try c.encode(continueOnErrors, forKey: .continueOnErrors); try c.encode(cleanup, forKey: .cleanup)
            try c.encode(straightenPages, forKey: .straightenPages); try c.encode(addTextLayer, forKey: .addTextLayer)
            try c.encode(checkSpelling, forKey: .checkSpelling); try c.encode(pageTimeLimit, forKey: .pageTimeLimit)
        }
    }

    public struct Report: Equatable, Sendable {
        public var pagesRead: [Int] = []
        public var pagesWithText: [Int] = []
        public var words = 0
        public var suspects: [(page: Int, word: OCRWord)] = []
        /// Pages too large to read at the chosen resolution, read at a lower one.
        public var readAtLowerResolution: [Int] = []
        /// Words the spelling dictionary didn't know (counted among the suspects).
        public var notInDictionary = 0
        public var stoppedBecauseOfText = false
        /// Pages read after turning them upright, and pages read after straightening.
        public var turnedPages: [Int] = []
        public var deskewedPages: [Int] = []
        /// Pages whose content was turned level (with `straightenPages`).
        public var straightenedPages: [Int] = []
        /// The file was signed: the searchable copy no longer has valid signatures.
        public var signaturesInvalidated = false
        /// Each read page's words as laid on the output page (shown page, normalised), for review and correction.
        public var lines: [Int: [OCRLine]] = [:]
        /// Pages that couldn't be read, with why (the rest of the run went on).
        public var failedPages: [(page: Int, reason: String)] = []
        public static func == (a: Report, b: Report) -> Bool { a.pagesRead == b.pagesRead && a.words == b.words && a.pagesWithText == b.pagesWithText }
        public init() {}
    }

    public enum Failure: Error, Equatable, CustomStringConvertible {
        case cancelled, cannotRender(page: Int), timedOut(page: Int, seconds: Int), stoppedAfterError(page: Int)
        public var description: String {
            switch self {
            case .cancelled: return "Stopped."
            case .cannotRender(let p): return "Page \(p + 1) couldn’t be drawn."
            case .timedOut(let p, let s): return "Reading page \(p + 1) took longer than \(s) seconds."
            case .stoppedAfterError(let p): return "Stopped at page \(p + 1)."
            }
        }
    }

    /// What to do when a page can't be read: skip it, skip it and any later failing page without asking, or stop
    /// (nothing is changed).
    public enum PageErrorChoice: Sendable { case skip, skipAll, stop }

    /// The longest side a page is rendered at for reading; very large pages are read at a lower resolution.
    public static let maxRenderSide = 12_000.0

    /// Runs `engine` with a time limit; past it the page counts as failed (the engine finishes on its own).
    static func recognize(_ engine: OCREngine, _ image: CGImage, languages: [String], limit: Double, page: Int) throws -> [OCRLine] {
        guard limit > 0 else { return try engine.recognize(image, languages: languages) }
        final class Box: @unchecked Sendable { var result: Result<[OCRLine], Error>? }
        let box = Box()
        let done = DispatchSemaphore(value: 0)
        DispatchQueue.global(qos: .userInitiated).async {
            box.result = Result { try engine.recognize(image, languages: languages) }
            done.signal()
        }
        guard done.wait(timeout: .now() + limit) == .success, let r = box.result else {
            throw Failure.timedOut(page: page, seconds: Int(limit.rounded()))
        }
        return try r.get()
    }

    /// Pages whose text a reader can already find (any text, visible or not).
    public static func pagesWithText(_ data: Data, password: String?) -> [Int] {
        PDFTextReader.pages(data, password: password).enumerated().compactMap { $0.element.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0.offset }
    }

    /// A searchable copy of the file. `progress(done, total)` returns false to stop.
    public static func makeSearchable(_ f: PDFFile, data: Data, password: String? = nil, options: Options, engine: OCREngine,
                                      dictionary: OCRDictionary? = nil,
                                      onPageError: ((Int, Error) -> PageErrorChoice)? = nil,
                                      producer: String, name: String = "", progress: (Int, Int) -> Bool = { _, _ in true }) throws -> (data: Data, report: Report) {
        try PageJob.check(f, name: name, modify: true)
        var report = Report()
        let wanted = (options.pages ?? Array(0..<f.pageCount)).filter { $0 >= 0 && $0 < f.pageCount }
        let withText = Set(pagesWithText(data, password: password))
        report.pagesWithText = wanted.filter { withText.contains($0) }
        if options.mode == .stopIfText, !report.pagesWithText.isEmpty {
            report.stoppedBecauseOfText = true
            return (data, report)
        }
        let toRead = options.mode == .skipText ? wanted.filter { !withText.contains($0) } : wanted
        guard let doc = PageRender.document(data, password: password) else { throw Failure.cannotRender(page: 0) }
        let job = PageJob(producer: producer)
        var pages = (0..<f.pageCount).map { OutPage(f, $0) }
        var fontRef: PDFRef?
        var ignoreErrors = false
        for (n, i) in toRead.enumerated() {
            guard progress(n, toRead.count) else { throw Failure.cancelled }
            var scale = options.dpi / 72
            // Very large pages (posters, drawings) are read at a lower resolution instead of being refused.
            if let page = doc.page(at: i + 1) {
                let b = page.getBoxRect(.cropBox)
                let side = max(b.width, b.height) * scale
                if side > maxRenderSide { scale *= maxRenderSide / side; report.readAtLowerResolution.append(i) }
            }
            let cleaned: ScanCleanup.Result
            var lines: [OCRLine]
            let straighten: Bool
            if let given = options.replacementLines?[i] {
                // Corrected words: no reading, no cleanup; they are already where they go on the page.
                let blank = CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 1, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0)!.makeImage()!
                cleaned = ScanCleanup.Result(image: blank, originalSize: .zero)
                lines = given
                straighten = false
            } else {
                do {
                    guard let g = PageRender.gray(doc, page: i, scale: scale), let img = cgGray(g) else { throw Failure.cannotRender(page: i) }
                    cleaned = ScanCleanup.clean(img, options: options.cleanup)
                    straighten = options.straightenPages
                    lines = options.addTextLayer
                        ? cleaned.mapBack(try recognize(engine, cleaned.image, languages: options.languages, limit: options.pageTimeLimit, page: i),
                                          undoTurn: !straighten, undoSkew: !straighten)
                        : []
                } catch {
                    if let ask = onPageError, !ignoreErrors {
                        switch ask(i, error) {
                        case .stop: throw Failure.stoppedAfterError(page: i)
                        case .skipAll: ignoreErrors = true
                        case .skip: break
                        }
                    } else if onPageError == nil, !options.continueOnErrors {
                        throw error
                    }
                    report.failedPages.append((i, "\(error)"))
                    continue
                }
            }
            if cleaned.quarterTurns != 0 { report.turnedPages.append(i) }
            if cleaned.skew != 0 { report.deskewedPages.append(i) }
            if options.mode == .redoAll, let content = try? f.pageContent(i), let cleaned = PDFContent.removingInvisibleText(content) {
                pages[i].page.replacementContent = cleaned
            }
            if options.checkSpelling, options.replacementLines?[i] == nil, let dict = dictionary {
                lines = OCRSpelling.mark(lines, languages: options.languages, dictionary: dict)
            }
            report.pagesRead.append(i)
            report.lines[i] = lines
            let words = lines.flatMap(\.words)
            report.words += words.count
            for w in words where w.confidence < options.suspectBelow || w.notInDictionary {
                report.suspects.append((i, w))
                if w.notInDictionary { report.notInDictionary += 1 }
            }
            var rot = f.rotation(i)
            let crop = f.cropBox(i)
            if straighten {
                if cleaned.quarterTurns != 0 { rot = (rot + cleaned.quarterTurns) % 360; pages[i].page.rotate = rot }
                if cleaned.skew != 0 {
                    // Turn the content about the crop box's centre by the skew, clockwise as seen on screen; a page
                    // rotation turns the same way, so the angle is the same in page coordinates.
                    let a = -cleaned.skew * .pi / 180
                    let cx = (crop[0] + crop[2]) / 2, cy = (crop[1] + crop[3]) / 2
                    let m: PDFContent.Matrix = [cos(a), sin(a), -sin(a), cos(a), cx - cos(a) * cx + sin(a) * cy, cy - sin(a) * cx - cos(a) * cy]
                    let cm = m.map { PDFSerializer.number($0) }.joined(separator: " ") + " cm"
                    pages[i].page.wrapPrefix = Data(cm.utf8) + (pages[i].page.wrapPrefix.map { Data("\n".utf8) + $0 } ?? Data())
                    pages[i].page.annotTransform = m
                    report.straightenedPages.append(i)
                }
            }
            guard !words.isEmpty else { continue }
            let font = fontRef ?? GlyphlessFont.addFont(to: job.composer)
            fontRef = font
            let shown = rot % 180 == 0 ? (w: crop[2] - crop[0], h: crop[3] - crop[1]) : (w: crop[3] - crop[1], h: crop[2] - crop[0])
            let layer = OCRTextLayer.content(lines, displayed: shown, toPage: OCRTextLayer.toPage(cropBox: crop, rotation: rot))
            var p = pages[i]
            p.page.overlay = (p.page.overlay.map { $0 + Data("\n".utf8) } ?? Data()) + layer
            var fonts = p.page.extraResources?["Font"]?.dictValue ?? PDFDict()
            fonts[OCRTextLayer.fontName] = .ref(font)
            var er = p.page.extraResources ?? PDFDict()
            er["Font"] = .dict(fonts)
            p.page.extraResources = er
            pages[i] = p
        }
        _ = progress(toRead.count, toRead.count)
        var jo = PageJob.Options()
        jo.primary = f
        report.signaturesInvalidated = !report.pagesRead.isEmpty && PDFOptimizer.isSigned(f)
        let out = try job.write(pages, options: jo)
        return (out, report)
    }

    static func cgGray(_ g: (pixels: [UInt8], width: Int, height: Int)) -> CGImage? {
        guard let provider = CGDataProvider(data: Data(g.pixels) as CFData) else { return nil }
        return CGImage(width: g.width, height: g.height, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: g.width,
                       space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }
}

/// Vision has no Urdu or Persian, but its Arabic model reads Nastaliq and Naskh shapes far better than Tesseract
/// reads Nastaliq (measured 31 Dec 2026). It answers in Arabic letter forms; this maps them to the language's own.
public enum ArabicScriptForms {
    public static func normalise(_ s: String, language: String) -> String {
        var map: [Character: Character] = ["ك": "ک", "ي": "ی", "ى": "ی"]
        if ["urd", "pus", "snd"].contains(language) { map["ه"] = "ہ" }
        if ["urd", "fas", "pus", "snd", "uig"].contains(language) {
            for (a, p) in zip("٠١٢٣٤٥٦٧٨٩", "۰۱۲۳۴۵۶۷۸۹") { map[a] = p }
        }
        return String(s.map { map[$0] ?? $0 })
    }
}

/// Vision's Arabic reading of an Arabic-script language, mapped to that language's letters.
public struct VisionArabicScriptEngine: OCREngine {
    public var language: String
    public var name: String { "Vision (Arabic script)" }
    public init(language: String) { self.language = language }
    public func recognize(_ image: CGImage, languages: [String]) throws -> [OCRLine] {
        try VisionOCREngine().recognize(image, languages: ["ar-SA"]).map { line in
            OCRLine(words: line.words.map { var w = $0; w.text = ArabicScriptForms.normalise(w.text, language: language); return w })
        }
    }
}

/// Runs several engines and keeps the reading with the most confident text (characters × confidence).
public struct BestOfEngine: OCREngine {
    public var engines: [OCREngine]
    public var name: String { engines.map(\.name).joined(separator: " + ") }
    public init(_ engines: [OCREngine]) { self.engines = engines }
    public static func score(_ lines: [OCRLine]) -> Double {
        lines.flatMap(\.words).reduce(0) { $0 + Double($1.text.count) * Double($1.confidence) }
    }
    public func recognize(_ image: CGImage, languages: [String]) throws -> [OCRLine] {
        var best: [OCRLine] = [], bestScore = -1.0
        var lastError: Error?
        for e in engines {
            do {
                let r = try e.recognize(image, languages: languages)
                let s = Self.score(r)
                if s > bestScore { best = r; bestScore = s }
            } catch { lastError = error }
        }
        if bestScore < 0, let e = lastError { throw e }
        return best
    }
}
