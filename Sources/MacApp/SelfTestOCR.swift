import AppKit
import PDFKit
import CoreText
import PDFToolboxCore

/// An OCR engine that returns fixed words (the self-test never depends on recognition quality).
struct SelfTestEngine: OCREngine {
    var name: String { "Self-test" }
    func recognize(_ image: CGImage, languages: [String]) throws -> [OCRLine] {
        [OCRLine(words: [
            OCRWord(text: "Scanned", quad: [CGPoint(x: 0.1, y: 0.5), CGPoint(x: 0.3, y: 0.5), CGPoint(x: 0.3, y: 0.55), CGPoint(x: 0.1, y: 0.55)], confidence: 0.95),
            OCRWord(text: "Letter", quad: [CGPoint(x: 0.35, y: 0.5), CGPoint(x: 0.55, y: 0.5), CGPoint(x: 0.55, y: 0.55), CGPoint(x: 0.35, y: 0.55)], confidence: 0.3),
        ])]
    }
}

/// Self-tests for M7: Make Searchable and Reduce File Size in the document window. Language downloads are answered
/// by the recording gateway; nothing goes to the network.
extension SelfTest {
    static func ocrTests(_ dir: URL, _ gw: RecordingGateway) throws {
        try makeSearchableTests(dir, gw)
        try reduceSizeTests(dir, gw)
        try optimizeScannedTests(dir, gw)
        try spellingReviewTests(dir)
        try pageErrorTests(dir, gw)
        try readTextTests(dir, gw)
        try scanImportTests(dir)
        try cameraTests(dir, gw)
        try ocrWorkspaceTests(dir, gw)
        check(ToolCatalog.available.contains { $0.id == "ocr" } && ToolCatalog.available.contains { $0.id == "compress" }, "the Tools window offers OCR and Compress")
    }

    /// A page that is only a picture (a scan), `pages` times.
    static func scannedSample(pages: Int = 1, noise: Bool = false) -> Data {
        let w = 1200, h = 1600
        let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        ctx.setFillColor(CGColor(red: 0.98, green: 0.97, blue: 0.94, alpha: 1)); ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        if noise {
            var g = SystemRandomNumberGenerator()
            for y in stride(from: 0, to: h, by: 8) { for x in stride(from: 0, to: w, by: 8) {
                ctx.setFillColor(CGColor(red: .random(in: 0...1, using: &g), green: .random(in: 0...1, using: &g), blue: .random(in: 0...1, using: &g), alpha: 1))
                ctx.fill(CGRect(x: x, y: y, width: 8, height: 8))
            } }
        }
        let s = NSAttributedString(string: "Scanned Letter", attributes: [.font: CTFontCreateWithName("Helvetica" as CFString, 90, nil)])
        ctx.textPosition = CGPoint(x: 100, y: 1300)
        CTLineDraw(CTLineCreateWithAttributedString(s), ctx)
        let img = ctx.makeImage()!
        let data = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: 600, height: 800)
        let pdf = CGContext(consumer: CGDataConsumer(data: data)!, mediaBox: &box, nil)!
        for _ in 0..<pages { pdf.beginPDFPage(nil); pdf.draw(img, in: box); pdf.endPDFPage() }
        pdf.closePDF()
        return data as Data
    }

    static func makeSearchableTests(_ dir: URL, _ gw: RecordingGateway) throws {
        let url = dir.appendingPathComponent("scan.pdf")
        try scannedSample(pages: 2).write(to: url)
        let (doc, wc) = try makeController(url)
        check((doc.pdf?.page(at: 0)?.string ?? "").isEmpty, "the scan has no text before OCR")
        wc.refreshNotices()
        let scanBar = L("This document looks scanned. Make it searchable to find, select and copy its text.")
        check(wc.viewer.infoStack.arrangedSubviews.compactMap { $0.accessibilityLabel() }.contains(scanBar), "a scan without text brings the “looks scanned” bar")
        gw.buttonAnswers = [1]
        let bf = gw.log.count
        wc.findNow("invoice")
        wc.finishFind()
        check(gw.log.dropFirst(bf).contains("alert This document looks scanned"), "finding nothing in a scan offers to make it searchable")
        let m = OCRModel(doc: doc, window: wc.window)
        m.engineOverride = SelfTestEngine()
        m.cleanup.autoRotate = false; m.cleanup.deskew = false
        m.saveTextFile = true
        m.start(close: {})
        check((doc.pdf?.page(at: 1)?.string ?? "").contains("Scanned Letter"), "Make Searchable adds the recognised words as text")
        check(doc.pdf?.findString("Letter", withOptions: []).isEmpty == false, "the document can be searched afterwards")
        check(m.result?.contains("2 pages") == true && m.result?.contains("1 words may be wrong") == false, "the result line counts pages and words")
        check(AppModel.shared.lastOCRReport?.suspects.count == 2, "low-confidence words are kept for review (one per page)")
        check(AppModel.shared.settings.settings.ocr.options.cleanup.autoRotate == false, "the last choices become the next defaults")
        let txt = url.deletingPathExtension().appendingPathExtension("txt")
        check(FileManager.default.fileExists(atPath: txt.path) && ((try? String(contentsOf: txt, encoding: .utf8)) ?? "").hasPrefix("Scanned Letter\n\nScanned Letter"),
              "with “Also save the text”, the recognised text is saved next to the document, page by page")
        check(OCRSettings.freeURL(next: url, ext: "txt").lastPathComponent == "scan 2.txt", "a second text file doesn't replace the first")
        wc.refreshNotices()
        check(!wc.viewer.infoStack.arrangedSubviews.compactMap { $0.accessibilityLabel() }.contains(scanBar), "once searchable, the bar goes away")
        doc.undoManager?.undo()
        check((doc.pdf?.page(at: 0)?.string ?? "").isEmpty, "Undo takes the text layer away again")
        doc.undoManager?.redo()
        // Doubtful words can be corrected; the text layer of that page is rebuilt.
        let review = OCRReviewModel(doc: doc)
        check(review.items.count == 2 && review.picture(review.items[0]) != nil, "the review lists each doubtful word with a picture of it")
        review.edit = "Letters"
        review.accept()
        check(review.items.count == 1 && review.changedPages == [0], "a corrected word leaves the list")
        review.notText()
        check(review.items.isEmpty, "“Not text” takes a word out")
        check(review.apply(), "Apply writes the corrections")
        let p0 = doc.pdf?.page(at: 0)?.string ?? "", p1 = doc.pdf?.page(at: 1)?.string ?? ""
        check(p0.contains("Scanned Letters") && !p1.contains("Letter") && p1.contains("Scanned"), "corrected and removed words show in the text layer")
        doc.undoManager?.undo()
        check((doc.pdf?.page(at: 0)?.string ?? "").contains("Scanned Letter") && !(doc.pdf?.page(at: 0)?.string ?? "").contains("Letters"), "corrections are one undo step")
        doc.undoManager?.redo()
        // Running again skips pages that now have text.
        gw.buttonAnswers = [0]
        let b = gw.log.count
        m.start(close: {})
        check(gw.log.dropFirst(b).contains("alert Every chosen page already has text"), "pages that already have text are skipped, and the user is told")
        m.mode = .stopIfText
        gw.buttonAnswers = [0]
        m.start(close: {})
        check(gw.log.last == "alert This document already has text", "“stop if any page has text” stops and says why")
        // Read again: the earlier text layer is replaced, not stacked.
        m.mode = .redoAll
        m.start(close: {})
        let text = doc.pdf?.page(at: 0)?.string ?? ""
        check(text.components(separatedBy: "Scanned").count == 2, "reading all pages again replaces the earlier text instead of adding a second layer")

        // A language Vision can't read needs Tesseract's data: the download is offered, and a failed download is reported.
        if TesseractBuild.available {
            let m2 = OCRModel(doc: doc, window: wc.window)
            m2.languages = ["heb"]
            gw.buttonAnswers = [1]
            let b2 = gw.log.count
            m2.start(close: {})
            check(gw.log.dropFirst(b2).contains { $0.hasPrefix("alert Download Hebrew") } && !gw.log.dropFirst(b2).contains { $0.hasPrefix("post") },
                  "languages that need downloading are offered first; Cancel downloads nothing")
            gw.buttonAnswers = [0, 0]
            gw.postAnswers = [.failure(SigningError.timestampFailed("offline"))]
            m2.start(close: {})
            check(gw.log.contains("post raw.githubusercontent.com") && gw.log.last == "alert The language data couldn’t be downloaded",
                  "the download goes to Tesseract's own data, and a failure is reported")
            check(!AppModel.shared.ocrLanguages.installed.contains("heb"), "nothing is kept from a failed download")
        }
        doc.close()
    }

    static func reduceSizeTests(_ dir: URL, _ gw: RecordingGateway) throws {
        let url = dir.appendingPathComponent("big.pdf")
        try scannedSample(pages: 1, noise: true).write(to: url)
        let (doc, wc) = try makeController(url)
        let before = doc.currentData?.count ?? 0
        let m = CompressModel(doc: doc, window: wc.window)
        m.settings.preset = .low
        m.calculate()
        check(m.estimate?.hasPrefix("About") == true, "Calculate Size shows the size the settings give, only when asked")
        m.start()
        let after = doc.currentData?.count ?? 0
        check(after > 0 && after < before / 2, "Reduce File Size makes a large scan much smaller (\(before) → \(after) bytes)")
        check(m.result?.contains("smaller") == true, "the result line gives the sizes before and after")
        check(doc.pdf?.pageCount == 1, "the pages are kept")
        doc.undoManager?.undo()
        check(doc.currentData?.count == before, "Undo brings the original back")
        check(m.progress == 1, "the progress bar ends full")
        // Stop: nothing changes.
        m.result = nil
        m.cancelled = true
        m.tickForTest()
        check(m.result == "Stopped. Nothing was changed." && doc.currentData?.count == before, "Stop leaves the document as it was")
        // After reducing a large file, the app offers to reduce large files on every save; agreeing turns it on.
        gw.buttonAnswers = [0]
        let bo = gw.log.count
        m.offerReduceOnSave(originalSize: 50_000_000)
        check(gw.log.dropFirst(bo).contains("alert Always reduce size while saving files larger than 10 MB?")
              && AppModel.shared.settings.settings.compress.reduceOnSaveAboveMB == 10, "after reducing a large file, “Always reduce size while saving” can be turned on")
        m.offerReduceOnSave(originalSize: 50_000_000)
        check(gw.log.count == bo + 1, "the offer isn't repeated once answered")
        AppModel.shared.settings.update { $0.compress.reduceOnSaveAboveMB = 0.01 }   // this sample is smaller than 10 MB
        let saved = try doc.data(ofType: "com.adobe.pdf")
        check(saved.count < before && doc.lastSaveReduction?.0 == before, "with it on, a large file is saved reduced (\(before) → \(saved.count) bytes)")
        AppModel.shared.settings.update { $0.compress.reduceOnSaveAboveMB = nil; $0.compress.reduceOnSaveDeclined = false }
        check(try doc.data(ofType: "com.adobe.pdf").count == before, "with it off, the file is saved as it is")
        doc.close()

        // Scanned pages turned black and white from the Reduce File Size window.
        let urlBW = dir.appendingPathComponent("bw.pdf")
        try scannedSample(pages: 1).write(to: urlBW)
        let (docBW, wcBW) = try makeController(urlBW)
        let mBW = CompressModel(doc: docBW, window: wcBW.window)
        mBW.settings.preset = .medium
        mBW.settings.options.scans = .blackAndWhite
        check(mBW.settings.effectiveOptions.scans == .blackAndWhite && mBW.settings.effectiveOptions.removeThumbnails == mBW.settings.options.removeThumbnails,
              "a preset keeps the scanned-page choice and the “Also remove” list")
        mBW.start()
        check(mBW.result?.contains("1 black and white") == true, "Reduce File Size can turn scanned pages black and white (\(mBW.result ?? "no result"))")
        let fBW = try PDFFile(data: docBW.currentData ?? Data())
        let imBW = fBW.dict(fBW.dict(fBW.dict(fBW.pages[0].dict["Resources"])?["XObject"])?.pairs.first?.1)
        check(imBW?.int("BitsPerComponent") == 1, "the scan is now a 1-bit picture")
        var lossless = CompressSettings(); lossless.preset = .lossless; lossless.options.scans = .blackAndWhite
        check(lossless.effectiveOptions.scans == .keep, "the Lossless preset never turns scans black and white")
        docBW.close()

        // A file that is already as small as these settings make it is left as it is.
        let url2 = dir.appendingPathComponent("small.pdf")
        let once = try PDFOptimizer.optimize(try PDFFile(data: samplePDF(pages: 1)), data: samplePDF(pages: 1), options: .init(preset: .lossless), producer: AppInfo.producer).data
        try once.write(to: url2)
        let (doc2, wc2) = try makeController(url2)
        let original = doc2.currentData
        let m2 = CompressModel(doc: doc2, window: wc2.window)
        m2.settings.preset = .lossless
        m2.start()
        check(doc2.currentData == original && m2.result?.contains("can’t be made smaller") == true, "a file that can't get smaller is left unchanged, with a note (\(m2.result ?? "no result"))")
        doc2.close()
    }

    static func optimizeScannedTests(_ dir: URL, _ gw: RecordingGateway) throws {
        let url = dir.appendingPathComponent("optimize-scan.pdf")
        try scannedSample(pages: 2).write(to: url)
        let (doc, wc) = try makeController(url)
        let before = doc.currentData?.count ?? 0
        let m = OCRModel(doc: doc, window: wc.window, optimizeScans: true)
        check(m.mode == .skipText && m.straighten && m.scanSettings.scans == .automatic, "Optimize Scanned Pages starts from its own defaults (skip pages with text, automatic compression)")
        m.engineOverride = SelfTestEngine()
        m.cleanup.autoRotate = false; m.cleanup.deskew = false
        m.scanSettings.recognizeText = true
        m.start(close: {})
        let after = doc.currentData?.count ?? 0
        check(after > 0 && after < before, "Optimize Scanned Pages makes the scan smaller (\(before) → \(after) bytes)")
        check((doc.pdf?.page(at: 0)?.string ?? "").contains("Scanned Letter"), "with Recognise text on, the pages become searchable too")
        check(m.result?.contains("scanned pages compressed (1 black and white") == true, "black text on white paper becomes black and white (both pages draw one shared picture) (\(m.result ?? "no result"))")
        check(AppModel.shared.settings.settings.scanOptimize.cleanup.deskew == false, "the last choices become the next defaults")
        doc.undoManager?.undo()
        check(doc.currentData?.count == before && (doc.pdf?.page(at: 0)?.string ?? "").isEmpty, "Undo takes text and compression back in one step")

        // Without text recognition or clean-up nothing is rendered; only the compression runs.
        let m2 = OCRModel(doc: doc, window: wc.window, optimizeScans: true)
        m2.scanSettings.recognizeText = false
        m2.cleanup = ScanCleanup.Options(); m2.cleanup.deskew = false; m2.cleanup.autoRotate = false
        m2.scanSettings.scans = .layered
        let logStart = gw.log.count
        m2.start(close: {})
        check(m2.result?.contains("1 layered") == true && (doc.pdf?.page(at: 0)?.string ?? "").isEmpty, "compression alone: layered pages, no text added (\(m2.result ?? "no result"))")
        check(!gw.log.dropFirst(logStart).contains { $0.hasPrefix("alert Download") }, "no language download is asked for when text isn't read")
        doc.close()

        // A document with real text has nothing to optimize.
        let url2 = dir.appendingPathComponent("optimize-text.pdf")
        try samplePDF(pages: 1).write(to: url2)
        let (doc2, wc2) = try makeController(url2)
        let original = doc2.currentData
        let m3 = OCRModel(doc: doc2, window: wc2.window, optimizeScans: true)
        m3.engineOverride = SelfTestEngine()
        m3.start(close: {})
        check(doc2.currentData == original && m3.result?.contains("No scanned pages needed optimizing") == true, "pages with text are skipped and the document is left as it is (\(m3.result ?? "no result"))")
        doc2.close()
    }

    static func spellingReviewTests(_ dir: URL) throws {
        let url = dir.appendingPathComponent("spelling.pdf")
        try scannedSample(pages: 1).write(to: url)
        let (doc, _) = try makeController(url)
        let q = [CGPoint(x: 0.1, y: 0.5), CGPoint(x: 0.3, y: 0.5), CGPoint(x: 0.3, y: 0.55), CGPoint(x: 0.1, y: 0.55)]
        doc.ocrLines[0] = [OCRLine(words: [OCRWord(text: "Leter,", quad: q, confidence: 0.99, notInDictionary: true),
                                          OCRWord(text: "Scanned", quad: q, confidence: 0.99)])]
        let review = OCRReviewModel(doc: doc)
        check(review.items.count == 1, "a confident word the dictionary doesn't know is still listed for review")
        check(review.suggestions == ["letter,", "letters,"], "the review offers the dictionary's suggestions, keeping the punctuation (\(review.suggestions))")
        review.edit = review.suggestions[0]
        review.accept()
        check(review.items.isEmpty && review.lines[0]?[0].words[0].notInDictionary == false, "choosing a suggestion settles the word")
        check(OCRSpelling.mark(doc.ocrLines[0] ?? [], languages: ["eng"], dictionary: SelfTestDictionary()).flatMap(\.words).filter(\.notInDictionary).count == 1,
              "marking uses the chosen languages' dictionary")
        doc.close()
    }

    /// Reads the first page it is given, then fails.
    final class FailAfterFirst: OCREngine {
        struct Failed: Error, CustomStringConvertible { var description: String { "The engine failed." } }
        var calls = 0
        var name: String { "Self-test (failing)" }
        func recognize(_ image: CGImage, languages: [String]) throws -> [OCRLine] {
            calls += 1
            if calls > 1 { throw Failed() }
            return try SelfTestEngine().recognize(image, languages: languages)
        }
    }

    static func pageErrorTests(_ dir: URL, _ gw: RecordingGateway) throws {
        let url = dir.appendingPathComponent("errors.pdf")
        try scannedSample(pages: 3).write(to: url)
        let (doc, wc) = try makeController(url)
        let before = doc.currentData
        let m = OCRModel(doc: doc, window: wc.window)
        m.engineOverride = FailAfterFirst()
        m.cleanup.autoRotate = false; m.cleanup.deskew = false
        gw.buttonAnswers = [1]
        let b = gw.log.count
        m.start(close: {})
        check(gw.log.dropFirst(b).filter { $0.hasPrefix("alert Page") } == ["alert Page 2 couldn’t be read"], "a failing page asks once; Ignore Future Errors skips the rest silently")
        check(m.result?.contains("Not read: page 2, 3") == true && (doc.pdf?.page(at: 0)?.string ?? "").contains("Scanned"), "the pages that were read become searchable and the others are listed (\(m.result ?? "no result"))")
        doc.undoManager?.undo()
        let m2 = OCRModel(doc: doc, window: wc.window)
        m2.engineOverride = FailAfterFirst()
        m2.cleanup.autoRotate = false; m2.cleanup.deskew = false
        gw.buttonAnswers = [2]
        m2.start(close: {})
        check(m2.result == "Stopped. Nothing was changed." && doc.currentData == before, "Stop at a failing page leaves the document as it was")
        doc.close()
    }

    static func readTextTests(_ dir: URL, _ gw: RecordingGateway) throws {
        let url = dir.appendingPathComponent("read-area.pdf")
        try scannedSample(pages: 1).write(to: url)
        let (doc, wc) = try makeController(url)
        wc.setTool(.readText)
        check(wc.viewer.pdfView.tool == .readText && wc.viewer.tipText.contains("copy it as text"), "Read Text in Area is a viewer tool with a tip")
        AppModel.shared.readTextEngineOverride = SelfTestEngine()
        defer { AppModel.shared.readTextEngineOverride = nil }
        guard let page = doc.pdf?.page(at: 0) else { check(false, "the sample has a page"); return }
        let b = gw.log.count
        wc.viewer.readText(page, CGRect(x: 50, y: 500, width: 400, height: 100))
        check(gw.log.dropFirst(b).contains("copy text") && wc.viewer.lastReadText == "Scanned Letter", "the area's text is recognised and copied")
        check(wc.viewer.tipText == "Text copied (2 words).", "a tip says how much was copied (\(wc.viewer.tipText))")
        AppModel.shared.readTextEngineOverride = NoTextEngine()
        let b2 = gw.log.count
        wc.viewer.readText(page, CGRect(x: 50, y: 50, width: 40, height: 40))
        check(!gw.log.dropFirst(b2).contains("copy text") && wc.viewer.tipText == "No text found in that area.", "an area without text copies nothing and says so")
        check(doc.pdf?.page(at: 0)?.string?.isEmpty ?? true, "reading an area doesn't change the document")
        wc.setTool(.select)
        doc.close()
    }

    /// Scanner and Continuity Camera pages (no scanner or phone is touched: finished scan files are handed in directly).
    static func scanImportTests(_ dir: URL) throws {
        let url = dir.appendingPathComponent("scan-import.pdf")
        try scannedSample(pages: 1).write(to: url)
        let (doc, wc) = try makeController(url)
        doc.undoManager?.groupsByEvent = false
        check(wc.validRequestor(forSendType: nil, returnType: .png) as AnyObject? === wc
              && wc.validRequestor(forSendType: nil, returnType: .pdf) as AnyObject? === wc,
              "the document window takes pictures and PDFs from an iPhone or iPad")
        check(MainMenu.build(target: AppDelegate()).items.contains { $0.submenu?.items.contains { $0.identifier == NSMenuItem.importFromDeviceIdentifier } ?? false },
              "the Pages menu has Import from iPhone or iPad")
        // A 600×300 picture at 150 ppi becomes a 288×144 pt page after the chosen page.
        let ictx = CGContext(data: nil, width: 600, height: 300, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0)!
        ictx.setFillColor(gray: 1, alpha: 1); ictx.fill(CGRect(x: 0, y: 0, width: 600, height: 300))
        ictx.setFillColor(gray: 0, alpha: 1); ictx.fill(CGRect(x: 50, y: 120, width: 500, height: 40))
        let img = ictx.makeImage()!
        check(wc.insertCaptured([.image(img, dpi: 150)], name: "Import from iPhone or iPad") && doc.pdf?.pageCount == 2,
              "a photo from the phone is added as a page")
        let b = doc.pdf?.page(at: 1)?.bounds(for: .mediaBox) ?? .zero
        check(abs(b.width - 288) < 1 && abs(b.height - 144) < 1, "the page takes the picture's own size (\(b.size))")
        check(wc.insertCaptured([.pdf(try scannedSample(pages: 2))], name: "Import from iPhone or iPad") && doc.pdf?.pageCount == 4,
              "Scan Documents on the phone adds every page it scanned")
        check(!wc.insertCaptured([], name: "x") && doc.pdf?.pageCount == 4, "nothing readable adds nothing")
        doc.undoManager?.undo()
        check(doc.pdf?.pageCount == 2, "each import is one undo step")
        doc.undoManager?.redo()
        // Scanner: each finished scan file is added, and the file is removed.
        let c = ScanCollector(target: wc)
        let png = dir.appendingPathComponent("scan.png")
        let dest = CGImageDestinationCreateWithURL(png as CFURL, "public.png" as CFString, 1, nil)!
        CGImageDestinationAddImage(dest, img, [kCGImagePropertyDPIWidth: 300, kCGImagePropertyDPIHeight: 300] as CFDictionary)
        CGImageDestinationFinalize(dest)
        let line = c.add(png)
        check(doc.pdf?.pageCount == 5 && c.pagesAdded == 1 && line.hasPrefix("1 pages added") && !FileManager.default.fileExists(atPath: png.path),
              "a finished scan is added at once, the window says so, and the scan file is removed (\(line))")
        try Data("not a picture".utf8).write(to: png)
        check(c.add(png) == "The scan couldn’t be read as a picture." && doc.pdf?.pageCount == 5, "a scan that can't be read adds nothing and says so")
        // New from Scanner: the first scan opens a new document, later scans go into it.
        let n = ScanCollector(target: nil)
        var made: PDFFileDocument?
        n.openNew = { f in
            let d = PDFFileDocument()
            try? d.read(from: Data(f.bytes), ofType: "com.adobe.pdf")
            d.makeWindowControllers()
            made = d
            return d
        }
        let p1 = dir.appendingPathComponent("scan1.pdf"), p2 = dir.appendingPathComponent("scan2.png")
        try scannedSample(pages: 1).write(to: p1)
        _ = n.add(p1)
        try FileManager.default.copyItem(at: url, to: p2) // a PDF under a picture name can't be read as a picture
        _ = n.add(p2)
        let dest2 = CGImageDestinationCreateWithURL(p2 as CFURL, "public.png" as CFString, 1, nil)!
        CGImageDestinationAddImage(dest2, img, nil)
        CGImageDestinationFinalize(dest2)
        _ = n.add(p2)
        check(made != nil && made?.pdf?.pageCount == 2 && n.pagesAdded == 2, "New from Scanner opens the first scan as a new document and adds the next ones to it")
        made?.close()
        doc.close()
        // Help › Acknowledgements lists each library with its licence text.
        let lic = dir.appendingPathComponent("Licenses")
        try FileManager.default.createDirectory(at: lic, withIntermediateDirectories: true)
        try "Tesseract 5.5.3 (Apache-2.0) — https://example.org\njbig2enc 0.32 (Apache-2.0) — https://example.org\n".write(to: lic.appendingPathComponent("versions.txt"), atomically: true, encoding: .utf8)
        try "Apache License".write(to: lic.appendingPathComponent("LICENSE-tesseract.txt"), atomically: true, encoding: .utf8)
        let ack = Acknowledgements.entries(in: lic)
        check(ack.count == 2 && ack[0].line.hasPrefix("Tesseract 5.5.3") && ack[0].licence == "Apache License" && ack[1].licence.isEmpty,
              "Acknowledgements list each library with its licence")
    }

    /// A phone photo of a sheet of paper on a dark desk.
    static func cameraSample() -> Data {
        let w = 900, h = 1200
        let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        ctx.setFillColor(CGColor(red: 0.2, green: 0.17, blue: 0.14, alpha: 1)); ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        let q = [CGPoint(x: 160, y: 120), CGPoint(x: 760, y: 160), CGPoint(x: 700, y: 1100), CGPoint(x: 200, y: 1060)]
        ctx.beginPath(); ctx.move(to: q[0]); for p in q.dropFirst() { ctx.addLine(to: p) }; ctx.closePath()
        ctx.setFillColor(CGColor(red: 0.85, green: 0.83, blue: 0.78, alpha: 1)); ctx.fillPath()
        let font = CTFontCreateWithName("Helvetica" as CFString, 32, nil)
        for k in 0..<6 {
            ctx.textPosition = CGPoint(x: 260, y: 900 - k * 90)
            CTLineDraw(CTLineCreateWithAttributedString(NSAttributedString(string: "Receipt line \(k + 1)", attributes: [.font: font])), ctx)
        }
        let img = ctx.makeImage()!
        let data = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: 450, height: 600)
        let pdf = CGContext(consumer: CGDataConsumer(data: data)!, mediaBox: &box, nil)!
        for _ in 0..<2 { pdf.beginPDFPage(nil); pdf.draw(img, in: box); pdf.endPDFPage() }
        pdf.closePDF()
        return data as Data
    }

    static func cameraTests(_ dir: URL, _ gw: RecordingGateway) throws {
        let url = dir.appendingPathComponent("camera.pdf")
        try cameraSample().write(to: url)
        let (doc, wc) = try makeController(url)
        let m = CameraEnhanceModel(doc: doc, window: wc.window)
        check(m.preview != nil && m.edgesFound, "the dialog shows the page with the paper's edges found")
        check(m.corners[0].x > 0.1 && m.corners[0].x < 0.25 && m.corners[2].y > 0.85, "the corners sit on the paper (\(m.corners.map { String(format: "%.2f,%.2f", $0.x, $0.y) }))")
        let before = doc.currentData
        m.pages = .all
        m.start()
        check(m.result?.hasPrefix("2 pages enhanced") == true && doc.pdf?.pageCount == 2, "Enhance replaces the chosen pages with their corrected pictures (\(m.result ?? "no result"))")
        let b = doc.pdf?.page(at: 0)?.bounds(for: .cropBox) ?? .zero
        check(b.height / max(1, b.width) > 1.4, "the page takes the paper's shape (\(Int(b.width))×\(Int(b.height)))")
        check(AppModel.shared.settings.settings.cameraEnhance.perspective, "the last choices become the next defaults")
        doc.undoManager?.undo()
        check(doc.currentData == before, "Undo brings the photos back")
        // A page with recognised text: the user is warned first; Cancel leaves it.
        let o = OCRModel(doc: doc, window: wc.window)
        o.engineOverride = SelfTestEngine(); o.cleanup.autoRotate = false; o.cleanup.deskew = false
        o.start(close: {})
        let withText = doc.currentData
        gw.buttonAnswers = [1]
        let m2 = CameraEnhanceModel(doc: doc, window: wc.window)
        m2.start()
        check(gw.log.last == "alert Enhancing removes recognised text" && doc.currentData == withText, "pages with recognised text ask first; Cancel leaves them")
        doc.close()
    }
}
