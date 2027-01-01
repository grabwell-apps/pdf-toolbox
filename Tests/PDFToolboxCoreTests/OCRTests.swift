import XCTest
import CoreGraphics
import CoreText
import PDFKit
@testable import PDFToolboxCore

/// An engine that returns fixed words, so the text layer can be checked without real recognition.
struct FixedEngine: OCREngine {
    var name: String { "Fixed" }
    var lines: [OCRLine]
    func recognize(_ image: CGImage, languages: [String]) throws -> [OCRLine] { lines }
}

final class OCRTests: XCTestCase {

    /// A page that is only a picture of `text` (no text objects), optionally turned.
    static func scannedPDF(text: String = "", rotate: Int = 0, pages: Int = 1) -> Data {
        let w = 1200, h = 1600
        let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)!
        ctx.setFillColor(gray: 1, alpha: 1); ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        if !text.isEmpty {
            let s = NSAttributedString(string: text, attributes: [.font: CTFontCreateWithName("Helvetica" as CFString, 90, nil)])
            ctx.textPosition = CGPoint(x: 100, y: 1300)
            CTLineDraw(CTLineCreateWithAttributedString(s), ctx)
        }
        let img = ctx.makeImage()!
        let data = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: 600, height: 800)
        let pdf = CGContext(consumer: CGDataConsumer(data: data)!, mediaBox: &box, nil)!
        for _ in 0..<pages {
            pdf.beginPDFPage([kCGPDFContextMediaBox: NSData(bytes: &box, length: MemoryLayout<CGRect>.size)] as CFDictionary)
            pdf.draw(img, in: box)
            pdf.endPDFPage()
        }
        pdf.closePDF()
        guard rotate != 0 else { return data as Data }
        let doc = PDFDocument(data: data as Data)!
        for i in 0..<doc.pageCount { doc.page(at: i)?.rotation = rotate }
        return doc.dataRepresentation()!
    }

    static let hello = OCRLine(words: [
        OCRWord(text: "Hello", quad: [CGPoint(x: 0.1, y: 0.5), CGPoint(x: 0.3, y: 0.5), CGPoint(x: 0.3, y: 0.55), CGPoint(x: 0.1, y: 0.55)], confidence: 0.9),
        OCRWord(text: "Wörld", quad: [CGPoint(x: 0.35, y: 0.5), CGPoint(x: 0.6, y: 0.5), CGPoint(x: 0.6, y: 0.55), CGPoint(x: 0.35, y: 0.55)], confidence: 0.3),
    ])

    func testGlyphlessFontLoads() throws {
        let d = GlyphlessFont.data()
        XCTAssertLessThan(d.count, 2000)
        let desc = try XCTUnwrap(CTFontManagerCreateFontDescriptorFromData(d as CFData))
        let font = CTFontCreateWithFontDescriptor(desc, 12, nil)
        XCTAssertEqual(CTFontCopyPostScriptName(font) as String, "GPDFGlyphless")
        XCTAssertEqual(GlyphlessFont.checksum([UInt8](d)), 0xB1B0_AFBA)
    }

    func testTextLayerIsFoundWhereTheWordsAre() throws {
        let data = Self.scannedPDF()
        let f = try PDFFile(data: data)
        let (out, report) = try OCRProcessor.makeSearchable(f, data: data, options: .init(), engine: FixedEngine(lines: [Self.hello]), producer: "Test")
        XCTAssertEqual(report.pagesRead, [0])
        XCTAssertEqual(report.words, 2)
        XCTAssertEqual(report.suspects.count, 1)
        let doc = try XCTUnwrap(PDFDocument(data: out))
        let page = try XCTUnwrap(doc.page(at: 0))
        let text = page.string ?? ""
        XCTAssertTrue(text.contains("Hello Wörld"), text)
        let sel = try XCTUnwrap(doc.findString("Hello", withOptions: []).first)
        let b = sel.bounds(for: page)
        XCTAssertEqual(b.minX, 60, accuracy: 4)       // 0.1 × 600
        XCTAssertEqual(b.midY, 420, accuracy: 6)      // between 0.5 and 0.55 × 800
        // The picture is unchanged and the text can't be seen: the page renders the same.
        let before = PageRender.gray(PageRender.document(data)!, page: 0, scale: 0.25)!.pixels
        let after = PageRender.gray(PageRender.document(out)!, page: 0, scale: 0.25)!.pixels
        XCTAssertEqual(before, after)
    }

    func testTurnedPage() throws {
        let data = Self.scannedPDF(rotate: 90)
        let f = try PDFFile(data: data)
        XCTAssertEqual(f.rotation(0), 90)
        let (out, _) = try OCRProcessor.makeSearchable(f, data: data, options: .init(), engine: FixedEngine(lines: [Self.hello]), producer: "Test")
        let doc = try XCTUnwrap(PDFDocument(data: out))
        let page = try XCTUnwrap(doc.page(at: 0))
        let sel = try XCTUnwrap(doc.findString("Hello", withOptions: []).first)
        let b = sel.bounds(for: page)
        // Shown 800 wide × 600 high; shown (0.1×800, 0.5×600) → page (600 − 300, 80).
        XCTAssertEqual(b.minY, 80, accuracy: 6)
        XCTAssertEqual(b.midX, 600 - 0.525 * 600, accuracy: 6)
    }

    func testPagesWithTextAreSkippedOrStop() throws {
        let data = OpenCheckTests.samplePDF(pages: 2)
        let f = try PDFFile(data: data)
        let (_, r1) = try OCRProcessor.makeSearchable(f, data: data, options: .init(), engine: FixedEngine(lines: [Self.hello]), producer: "Test")
        XCTAssertEqual(r1.pagesRead, [])
        XCTAssertEqual(r1.pagesWithText, [0, 1])
        var o = OCRProcessor.Options(); o.mode = .stopIfText
        let (same, r2) = try OCRProcessor.makeSearchable(f, data: data, options: o, engine: FixedEngine(lines: [Self.hello]), producer: "Test")
        XCTAssertTrue(r2.stoppedBecauseOfText)
        XCTAssertEqual(same, data)
    }

    func testRedoReplacesEarlierLayer() throws {
        let data = Self.scannedPDF()
        let (once, _) = try OCRProcessor.makeSearchable(try PDFFile(data: data), data: data, options: .init(), engine: FixedEngine(lines: [Self.hello]), producer: "Test")
        var o = OCRProcessor.Options(); o.mode = .redoAll
        let other = OCRLine(words: [OCRWord(text: "Again", quad: Self.hello.words[0].quad, confidence: 1)])
        let (twice, r) = try OCRProcessor.makeSearchable(try PDFFile(data: once), data: once, options: o, engine: FixedEngine(lines: [other]), producer: "Test")
        XCTAssertEqual(r.pagesRead, [0])
        let text = PDFDocument(data: twice)?.page(at: 0)?.string ?? ""
        XCTAssertTrue(text.contains("Again"))
        XCTAssertFalse(text.contains("Hello"), text)
    }

    func testRemovingInvisibleTextKeepsVisible() {
        let c = Data("BT /F1 12 Tf 3 Tr (hidden) Tj 0 Tr (shown) Tj ET q 1 0 0 1 0 0 cm Q".utf8)
        let out = String(decoding: PDFContent.removingInvisibleText(c) ?? Data(), as: UTF8.self)
        XCTAssertFalse(out.contains("hidden"))
        XCTAssertTrue(out.contains("(shown) Tj"))
        XCTAssertNil(PDFContent.removingInvisibleText(Data("BT (a) Tj ET".utf8)))
    }

    func testSplitEvenly() {
        let w = OCRLayout.splitEvenly(["ab", "cd"], lineQuad: [CGPoint(x: 0, y: 0), CGPoint(x: 5, y: 0), CGPoint(x: 5, y: 1), CGPoint(x: 0, y: 1)], confidence: 1)
        XCTAssertEqual(w[0].quad[1].x, 2, accuracy: 0.001)
        XCTAssertEqual(w[1].quad[0].x, 3, accuracy: 0.001)
    }

    func testVisionReadsAScan() throws {
        let data = Self.scannedPDF(text: "Searchable Scan 2026")
        let f = try PDFFile(data: data)
        var o = OCRProcessor.Options(); o.languages = ["en-US"]; o.dpi = 150
        let (out, report) = try OCRProcessor.makeSearchable(f, data: data, options: o, engine: VisionOCREngine(), producer: "Test")
        XCTAssertGreaterThanOrEqual(report.words, 3)
        let text = PDFDocument(data: out)?.page(at: 0)?.string ?? ""
        XCTAssertTrue(text.contains("Searchable"), text)
        XCTAssertNotNil(PDFDocument(data: out)?.findString("Scan", withOptions: .caseInsensitive).first)
    }
}

final class OCRLanguageTests: XCTestCase {
    static var testData: URL { URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Vendor/tessdata-test") }

    func testEngineChoice() {
        let vision: Set<String> = ["en-US", "fr-FR", "ar-SA"]
        XCTAssertEqual(OCRLanguages.choose(["eng", "fra"], visionSupported: vision, tesseractBuilt: true, tesseractInstalled: []), .vision(["en-US", "fr-FR"]))
        XCTAssertEqual(OCRLanguages.choose(["urd", "eng"], visionSupported: vision, tesseractBuilt: true, tesseractInstalled: ["eng"]), .needsTesseract(missing: ["urd"]))
        XCTAssertEqual(OCRLanguages.choose(["urd", "eng"], visionSupported: vision, tesseractBuilt: true, tesseractInstalled: ["eng", "urd"]), .tesseract(["urd", "eng"]))
        XCTAssertEqual(OCRLanguages.choose(["heb"], visionSupported: vision, tesseractBuilt: false, tesseractInstalled: []), .needsTesseract(missing: ["heb"]))
        XCTAssertEqual(OCRLanguages.choose([], visionSupported: vision, tesseractBuilt: false, tesseractInstalled: []), .vision([]))
        XCTAssertEqual(Set(OCRLanguages.all.map(\.id)).count, OCRLanguages.all.count)
        XCTAssertEqual(TessdataStore.downloadURL("urd", pack: .fast).absoluteString, "https://raw.githubusercontent.com/tesseract-ocr/tessdata_fast/main/urd.traineddata")
    }

    func testArabicFormsAndBestOf() throws {
        XCTAssertEqual(ArabicScriptForms.normalise("ايك ملك ١٢", language: "urd"), "ایک ملک ۱۲")
        XCTAssertEqual(ArabicScriptForms.normalise("كه", language: "fas"), "که")
        let weak = FixedEngine(lines: [OCRLine(words: [OCRWord(text: "س", quad: OCRTests.hello.words[0].quad, confidence: 0.4)])])
        let strong = FixedEngine(lines: [OCRTests.hello])
        let img = CGContext(data: nil, width: 4, height: 4, bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0)!.makeImage()!
        XCTAssertEqual(try BestOfEngine([weak, strong]).recognize(img, languages: []), [OCRTests.hello])
    }

    func testStoreRejectsWebPages() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("gpdf-tess-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let s = TessdataStore(directory: dir)
        XCTAssertThrowsError(try s.install("eng", data: Data("<html>not found</html>".utf8)))
        try s.install("xyz", data: Data(repeating: 1, count: 200_000))
        XCTAssertEqual(s.installed(), ["xyz"])
    }

    #if canImport(CTesseract)
    func testTesseractReadsEnglish() throws {
        let store = TessdataStore(directory: Self.testData)
        try XCTSkipUnless(store.installed().contains("eng"), "no test language data (Vendor/tessdata-test)")
        let data = OCRTests.scannedPDF(text: "Tesseract reads this")
        let f = try PDFFile(data: data)
        var o = OCRProcessor.Options(); o.languages = ["eng"]; o.dpi = 150
        let (out, report) = try OCRProcessor.makeSearchable(f, data: data, options: o, engine: TesseractOCREngine(store: store, ppi: 150), producer: "Test")
        XCTAssertGreaterThanOrEqual(report.words, 3)
        let text = PDFDocument(data: out)?.page(at: 0)?.string ?? ""
        XCTAssertTrue(text.contains("Tesseract"), text)
    }

    /// Urdu in Nastaliq and Naskh. Reports accuracy (printed); fails only if nothing is read at all.
    func testUrduCheck() throws {
        let store = TessdataStore(directory: Self.testData)
        try XCTSkipUnless(store.installed().contains("urd"), "no Urdu data")
        let sample = "پاکستان ایک خوبصورت ملک ہے"
        for fontName in ["NotoNastaliqUrdu", "GeezaPro"] {
            let font = CTFontCreateWithName(fontName as CFString, 80, nil)
            guard (CTFontCopyPostScriptName(font) as String).hasPrefix(fontName.prefix(5)) else { print("Urdu check: \(fontName) not on this Mac"); continue }
            let w = 1800, h = 400
            let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)!
            ctx.setFillColor(gray: 1, alpha: 1); ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: sample, attributes: [.font: font]))
            ctx.textPosition = CGPoint(x: 60, y: 150)
            CTLineDraw(line, ctx)
            let lines = try TesseractOCREngine(store: store, ppi: 300).recognize(ctx.makeImage()!, languages: ["urd"])
            let read = lines.flatMap(\.words).map(\.text)
            let expected = Set(sample.split(separator: " ").map(String.init))
            let hits = read.filter { expected.contains($0) }.count
            print("Urdu check (\(fontName), Tesseract): \(hits)/\(expected.count) words exact; read: \(read.joined(separator: " "))")
            let vread = try VisionArabicScriptEngine(language: "urd").recognize(ctx.makeImage()!, languages: []).flatMap(\.words).map(\.text)
            print("Urdu check (\(fontName), Vision Arabic + Urdu letters): \(vread.filter { expected.contains($0) }.count)/\(expected.count) words exact; read: \(vread.joined(separator: " "))")
            // Tesseract reads Naskh well; Nastaliq is its known weak spot, so that is reported, not failed.
            if fontName == "GeezaPro" { XCTAssertGreaterThanOrEqual(hits, 4) }
        }
    }
    #endif
}

final class ScanCleanupTests: XCTestCase {
    /// A page picture of a few lines of text, turned `degrees` counter-clockwise.
    static func page(degrees: Double = 0, shadow: Bool = false) -> CGImage {
        let w = 1200, h = 1600
        let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)!
        ctx.setFillColor(gray: 1, alpha: 1); ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        if shadow {
            for x in 0..<200 { ctx.setFillColor(gray: 0.55 + 0.45 * CGFloat(x) / 200, alpha: 1); ctx.fill(CGRect(x: x, y: 0, width: 1, height: h)) }
        }
        ctx.translateBy(x: CGFloat(w) / 2, y: CGFloat(h) / 2)
        ctx.rotate(by: CGFloat(degrees * .pi / 180))
        ctx.translateBy(x: -CGFloat(w) / 2, y: -CGFloat(h) / 2)
        let font = CTFontCreateWithName("Helvetica" as CFString, 44, nil)
        for (k, line) in ["The quick brown fox jumps over", "the lazy dog near the river bank", "while seven wizards quietly box", "and judges watch the jumping fox"].enumerated() {
            ctx.textPosition = CGPoint(x: 120, y: 1200 - k * 90)
            CTLineDraw(CTLineCreateWithAttributedString(NSAttributedString(string: line, attributes: [.font: font])), ctx)
        }
        return ctx.makeImage()!
    }

    func testSkewIsMeasured() {
        XCTAssertEqual(ScanCleanup.estimateSkew(Self.page(degrees: 3)), 3, accuracy: 0.3)
        XCTAssertEqual(ScanCleanup.estimateSkew(Self.page(degrees: -2)), -2, accuracy: 0.3)
        XCTAssertEqual(ScanCleanup.estimateSkew(Self.page()), 0, accuracy: 0.15)
    }

    func testUpsideDownPageIsTurned() {
        XCTAssertEqual(ScanCleanup.uprightTurn(Self.page(degrees: 180)), 180)
        XCTAssertEqual(ScanCleanup.uprightTurn(Self.page()), 0)
        XCTAssertEqual(ScanCleanup.uprightTurn(Self.page(degrees: 90)), 90)   // turned 90° anticlockwise: a clockwise quarter turn rights it
    }

    func testPointsMapBack() {
        let img = Self.page()
        var r = ScanCleanup.Result(image: ScanCleanup.quarterTurned(img, clockwise: 90)!, originalSize: CGSize(width: img.width, height: img.height))
        r.quarterTurns = 90
        // Turned clockwise: the original's top-left corner ends at the top-right.
        let p = r.toOriginal(CGPoint(x: 1, y: 1))
        XCTAssertEqual(p.x, 0, accuracy: 0.001); XCTAssertEqual(p.y, 1, accuracy: 0.001)
        var s = ScanCleanup.Result(image: img, originalSize: CGSize(width: img.width, height: img.height))
        s.skew = 90
        let q = s.toOriginal(CGPoint(x: 0.5, y: 0.5))
        XCTAssertEqual(q.x, 0.5, accuracy: 0.001)
    }

    func testBackgroundRemovalWhitensShadow() throws {
        let img = Self.page(shadow: true)
        let out = try XCTUnwrap(ScanCleanup.backgroundRemoved(img))
        let g = ScanCleanup.gray(out)
        XCTAssertGreaterThan(g.px[800 * g.w + 20], 235)                 // the shadow at the left edge is gone
        let before = ScanCleanup.gray(img)
        XCTAssertLessThan(before.px[800 * before.w + 20], 160)
    }

    func testSkewedScanReadsAndLandsOnTheText() throws {
        // A page picture tilted 4°: words are read after straightening and placed back on the tilted text.
        let img = Self.page(degrees: 4)
        let data = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: 600, height: 800)
        let pdf = CGContext(consumer: CGDataConsumer(data: data)!, mediaBox: &box, nil)!
        pdf.beginPDFPage(nil); pdf.draw(img, in: box); pdf.endPDFPage(); pdf.closePDF()
        let f = try PDFFile(data: data as Data)
        var o = OCRProcessor.Options(); o.dpi = 150; o.cleanup.autoRotate = false
        let (out, report) = try OCRProcessor.makeSearchable(f, data: data as Data, options: o, engine: VisionOCREngine(), producer: "Test")
        XCTAssertEqual(report.deskewedPages, [0])
        XCTAssertEqual(report.straightenedPages, [0])
        let doc = try XCTUnwrap(PDFDocument(data: out))
        let text = doc.page(at: 0)?.string ?? ""
        for line in ["The quick brown fox jumps over", "the lazy dog near the river bank", "while seven wizards quietly box"] {
            XCTAssertTrue(text.contains(line), "\(line) in [\(text.replacingOccurrences(of: "\n", with: "⏎"))]")
        }
        // The straightened page now shows level text: reading it again finds no skew.
        let g = PageRender.gray(PageRender.document(out)!, page: 0, scale: 2)!
        XCTAssertEqual(ScanCleanup.estimateSkew(OCRProcessor.cgGray(g)!), 0, accuracy: 0.3)
        // Exact mode leaves the page alone.
        o.straightenPages = false
        let (exact, r2) = try OCRProcessor.makeSearchable(f, data: data as Data, options: o, engine: VisionOCREngine(), producer: "Test")
        XCTAssertEqual(r2.straightenedPages, [])
        XCTAssertTrue((PDFDocument(data: exact)?.page(at: 0)?.string ?? "").contains("quick"))

    }

    func testSidewaysPageIsSetUpright() throws {
        let img = ScanCleanup.quarterTurned(Self.page(), clockwise: 270)!   // text runs bottom to top
        let data = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: 800, height: 600)
        let pdf = CGContext(consumer: CGDataConsumer(data: data)!, mediaBox: &box, nil)!
        pdf.beginPDFPage(nil); pdf.draw(img, in: box); pdf.endPDFPage(); pdf.closePDF()
        let f = try PDFFile(data: data as Data)
        var o = OCRProcessor.Options(); o.dpi = 100
        let (out, report) = try OCRProcessor.makeSearchable(f, data: data as Data, options: o, engine: VisionOCREngine(), producer: "Test")
        XCTAssertEqual(report.turnedPages, [0])
        let g = try PDFFile(data: out)
        XCTAssertEqual(g.rotation(0), 90)
        XCTAssertTrue((PDFDocument(data: out)?.page(at: 0)?.string ?? "").contains("quick brown fox"))
    }
}

final class OCRSpellingTests: XCTestCase {
    struct Words: OCRDictionary {
        var known: Set<String>
        var language = "eng"
        func knows(_ word: String, language: String) -> Bool? { language == self.language ? known.contains(word.lowercased()) : nil }
        func guesses(for word: String, language: String) -> [String] { [] }
    }

    func testLookupForm() {
        XCTAssertEqual(OCRSpelling.lookupForm("“Hello,”"), "Hello")
        XCTAssertNil(OCRSpelling.lookupForm("2026"))
        XCTAssertNil(OCRSpelling.lookupForm("A4"))
        XCTAssertNil(OCRSpelling.lookupForm("a"))
        XCTAssertNil(OCRSpelling.lookupForm("—"))
    }

    func testMarking() {
        let q = [CGPoint.zero, .zero, .zero, .zero]
        let lines = [OCRLine(words: [OCRWord(text: "Helo", quad: q, confidence: 0.9), OCRWord(text: "world.", quad: q, confidence: 0.9), OCRWord(text: "42", quad: q, confidence: 0.9)])]
        let marked = OCRSpelling.mark(lines, languages: ["eng"], dictionary: Words(known: ["world"]))
        XCTAssertEqual(marked[0].words.map(\.notInDictionary), [true, false, false])
        // A language the dictionary lacks marks nothing; a word known in any chosen language isn't marked.
        XCTAssertFalse(OCRSpelling.mark(lines, languages: ["urd"], dictionary: Words(known: [])).flatMap(\.words).contains(where: \.notInDictionary))
        XCTAssertEqual(OCRSpelling.mark(lines, languages: ["urd", "eng"], dictionary: Words(known: ["helo"]))[0].words[0].notInDictionary, false)
    }

    func testUnknownWordsBecomeSuspects() throws {
        let data = OCRTests.scannedPDF()
        let engine = FixedEngine(lines: [OCRLine(words: [
            OCRWord(text: "Helo", quad: [CGPoint(x: 0.1, y: 0.5), CGPoint(x: 0.3, y: 0.5), CGPoint(x: 0.3, y: 0.55), CGPoint(x: 0.1, y: 0.55)], confidence: 0.95),
            OCRWord(text: "world", quad: [CGPoint(x: 0.35, y: 0.5), CGPoint(x: 0.55, y: 0.5), CGPoint(x: 0.55, y: 0.55), CGPoint(x: 0.35, y: 0.55)], confidence: 0.95),
        ])])
        var o = OCRProcessor.Options(); o.languages = ["eng"]
        o.cleanup.deskew = false; o.cleanup.autoRotate = false
        let r = try OCRProcessor.makeSearchable(try PDFFile(data: data), data: data, options: o, engine: engine, dictionary: Words(known: ["world"]), producer: "test").report
        XCTAssertEqual(r.suspects.map(\.word.text), ["Helo"])
        XCTAssertEqual(r.notInDictionary, 1)
        o.checkSpelling = false
        let r2 = try OCRProcessor.makeSearchable(try PDFFile(data: data), data: data, options: o, engine: engine, dictionary: Words(known: ["world"]), producer: "test").report
        XCTAssertTrue(r2.suspects.isEmpty)
        // Settings saved before this option keep their other choices.
        let old = try JSONDecoder().decode(OCRProcessor.Options.self, from: Data(#"{"languages":["fra"],"dpi":200}"#.utf8))
        XCTAssertEqual(old.languages, ["fra"]); XCTAssertEqual(old.dpi, 200); XCTAssertTrue(old.checkSpelling)
    }
}

final class OCRFailureTests: XCTestCase {
    struct SlowEngine: OCREngine {
        var name: String { "Slow" }
        func recognize(_ image: CGImage, languages: [String]) throws -> [OCRLine] { Thread.sleep(forTimeInterval: 0.6); return [] }
    }
    struct BrokenEngine: OCREngine {
        struct Broken: Error {}
        var name: String { "Broken" }
        func recognize(_ image: CGImage, languages: [String]) throws -> [OCRLine] { throw Broken() }
    }

    func options() -> OCRProcessor.Options {
        var o = OCRProcessor.Options()
        o.cleanup.deskew = false; o.cleanup.autoRotate = false
        return o
    }

    func testTimeLimitPerPage() throws {
        let data = OCRTests.scannedPDF()
        var o = options(); o.pageTimeLimit = 0.1
        let r = try OCRProcessor.makeSearchable(try PDFFile(data: data), data: data, options: o, engine: SlowEngine(), producer: "test").report
        XCTAssertEqual(r.failedPages.map(\.page), [0])
        XCTAssertTrue(r.failedPages[0].1.contains("took longer"))
    }

    func testAskingPerPage() throws {
        let data = OCRTests.scannedPDF(pages: 3)
        var asked: [Int] = []
        // Ignore future errors: asked once, every failing page listed.
        let r = try OCRProcessor.makeSearchable(try PDFFile(data: data), data: data, options: options(), engine: BrokenEngine(),
                                                onPageError: { p, _ in asked.append(p); return .skipAll }, producer: "test").report
        XCTAssertEqual(asked, [0]); XCTAssertEqual(r.failedPages.map(\.page), [0, 1, 2])
        // Stop: nothing comes back.
        XCTAssertThrowsError(try OCRProcessor.makeSearchable(try PDFFile(data: data), data: data, options: options(), engine: BrokenEngine(),
                                                             onPageError: { _, _ in .stop }, producer: "test")) { e in
            XCTAssertEqual(e as? OCRProcessor.Failure, .stoppedAfterError(page: 0))
        }
    }
}

final class OCRVisionPlacementTests: XCTestCase {
    /// With the real Vision reader, the text layer sits on the scanned words (the page is read at full size).
    func testTextLayerLandsOnTheWords() throws {
        let data = OCRTests.scannedPDF(text: "Hello World")
        var o = OCRProcessor.Options(); o.languages = ["en-US"]
        o.cleanup.deskew = false; o.cleanup.autoRotate = false
        let (out, report) = try OCRProcessor.makeSearchable(try PDFFile(data: data), data: data, options: o, engine: VisionOCREngine(), producer: "test")
        XCTAssertGreaterThanOrEqual(report.words, 2)
        let pdf = try XCTUnwrap(PDFDocument(data: out))
        let page = try XCTUnwrap(pdf.page(at: 0))
        let sel = try XCTUnwrap(pdf.findString("Hello", withOptions: .caseInsensitive).first, "found text: \(page.string ?? "")")
        let b = sel.bounds(for: page)
        // Drawn with its baseline at (50, 650) pt, 45 pt type.
        XCTAssertEqual(b.minX, 50, accuracy: 12)
        XCTAssertEqual(b.minY, 650, accuracy: 15)
        XCTAssertGreaterThan(b.width, 80)
    }
}
