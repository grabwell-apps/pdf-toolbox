import XCTest
import PDFKit
import CoreImage
@testable import PDFToolboxCore

final class PageMarksTests: XCTestCase {
    static func marked(_ data: Data, _ marks: [PageMark], fileName: String = "Report.pdf", rotate: Int = 0,
                       date: Date = Date(timeIntervalSince1970: 1_767_139_200)) throws -> (Data, Int?) {
        let f = try PDFFile(data: data)
        let job = PageJob(producer: "test")
        var pages = (0..<f.pageCount).map { OutPage(f, $0) }
        if rotate != 0 { pages = pages.map { $0.rotated(by: rotate) } }
        let r = try PageMarks.apply(marks, to: pages, file: f, fileName: fileName, job: job, date: date, locale: Locale(identifier: "en_GB"))
        return (try PageTools.rewrite(f, name: fileName, pages: r.pages, producer: "test", job: job), r.nextBates)
    }

    static func text(_ d: Data, _ page: Int) -> String { PDFDocument(data: d)?.page(at: page)?.string ?? "" }

    /// Dark pixels in the top and bottom fifth of the page as shown.
    static func ink(_ d: Data, _ page: Int, below dark: Int = 300) -> (top: Int, bottom: Int, centre: (r: UInt8, g: UInt8, b: UInt8)) {
        guard let p = PDFDocument(data: d)?.page(at: page) else { return (0, 0, (0, 0, 0)) }
        let b = p.bounds(for: .cropBox)
        let turned = p.rotation % 180 != 0
        let w = Int(turned ? b.height : b.width), h = Int(turned ? b.width : b.height)
        let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        ctx.setFillColor(gray: 1, alpha: 1); ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        p.draw(with: .cropBox, to: ctx)
        let px = ctx.data!.assumingMemoryBound(to: UInt8.self)
        var top = 0, bottom = 0
        for y in 0..<h { for x in 0..<w {
            let o = (y * w + x) * 4
            guard Int(px[o]) + Int(px[o + 1]) + Int(px[o + 2]) < dark else { continue }
            if y < h / 5 { top += 1 }          // memory rows start at the top
            if y >= h - h / 5 { bottom += 1 }
        } }
        let c = ((h / 2) * w + w / 2) * 4
        return (top, bottom, (px[c], px[c + 1], px[c + 2]))
    }

    func testTextWatermarkIsRealTextAndCanBeFoundAndRemoved() throws {
        let src = OpenCheckTests.samplePDF(pages: 2)
        var w = Watermark(); w.source = .text("DRAFT COPY")
        let (out, _) = try Self.marked(src, [.watermark(w)])
        XCTAssertTrue(Self.text(out, 0).contains("DRAFT COPY") && Self.text(out, 1).contains("DRAFT COPY"), "the watermark is selectable text on every page")
        XCTAssertTrue(Self.text(out, 0).contains("Page 1 hello"), "the page's own text stays")
        let f = try PDFFile(data: out)
        let found = PageMarks.find(f)
        XCTAssertEqual(found.map(\.kind), [.watermark])
        XCTAssertEqual(found.first?.pages, [0, 1])
        XCTAssertEqual(found.first?.settings, .watermark(w), "our marks keep their settings for editing")
        let job = PageJob(producer: "test")
        let r = PageMarks.remove([.watermark], from: (0..<f.pageCount).map { OutPage(f, $0) }, file: f)
        XCTAssertEqual(r.changed, 2)
        let cleaned = try PageTools.rewrite(f, name: "x", pages: r.pages, producer: "test", job: job)
        XCTAssertFalse(Self.text(cleaned, 0).contains("DRAFT"))
        XCTAssertTrue(Self.text(cleaned, 0).contains("Page 1 hello"))
        XCTAssertTrue(PageMarks.find(try PDFFile(data: cleaned)).isEmpty)
    }

    func testWatermarkAsShapesHasNoText() throws {
        var w = Watermark(); w.source = .text("SECRET"); w.textAsShapes = true; w.placement.opacity = 1; w.placement.rotation = 0
        let (out, _) = try Self.marked(OpenCheckTests.samplePDF(pages: 1), [.watermark(w)])
        XCTAssertFalse(Self.text(out, 0).contains("SECRET"))
        let ink = Self.ink(out, 0)
        XCTAssertGreaterThan(ink.top + ink.bottom + 1, 0)
        XCTAssertEqual(PageMarks.find(try PDFFile(data: out)).first?.kind, .watermark)
    }

    func testPageNumbersBatesAndMacros() throws {
        let src = OpenCheckTests.samplePDF(pages: 3)
        var numbers = HeaderFooter.pageNumbers("Page {page} of {pages}")
        numbers.startNumber = nil
        var roman = HeaderFooter.pageNumbers("{page}", at: 1)
        roman.numberStyle = .lowerRoman
        roman.pages = MarkPages(range: "2-3")
        roman.startNumber = 1
        let bates = HeaderFooter.batesNumbers(BatesSettings(prefix: "ABC", start: 5, digits: 4))
        var header = HeaderFooter(); header.texts[0] = "{file} {date:yyyy} {x}"; header.left = 10
        let (out, next) = try Self.marked(src, [.headerFooter(numbers), .headerFooter(roman), .headerFooter(bates), .headerFooter(header)])
        XCTAssertTrue(Self.text(out, 1).contains("Page 2 of 3"))
        XCTAssertTrue(Self.text(out, 1).contains("ABC0006") && Self.text(out, 2).contains("ABC0007"))
        XCTAssertEqual(next, 8, "the next Bates number continues the series")
        XCTAssertFalse(Self.text(out, 0).contains("ii"))
        XCTAssertTrue(Self.text(out, 2).contains("ii"), "counting from 1 on the chosen pages, in roman numerals")
        XCTAssertTrue(Self.text(out, 0).contains("Report 2025 {x}") || Self.text(out, 0).contains("Report 2026 {x}"), "unknown macros stay as typed")
        XCTAssertEqual(Set(PageMarks.find(try PDFFile(data: out)).map(\.kind)), [.pageNumbers, .bates, .headerFooter])
    }

    func testHeaderStaysAtTheTopOfARotatedPage() throws {
        var h = HeaderFooter(); h.texts[1] = "HEADER HEADER"; h.font.size = 14; h.top = 10
        let (out, _) = try Self.marked(OpenCheckTests.samplePDF(pages: 1), [.headerFooter(h)], rotate: 90)
        XCTAssertEqual(PDFDocument(data: out)?.page(at: 0)?.rotation, 90)
        let ink = Self.ink(out, 0)
        XCTAssertGreaterThan(ink.top, 20, "the header is drawn at the top of the page as shown")
    }

    func testBackgroundColourBehindThePage() throws {
        var b = Background(); b.source = .color(MarkColor(0, 0, 1))
        let (out, _) = try Self.marked(OpenCheckTests.samplePDF(pages: 1), [.background(b)])
        let c = Self.ink(out, 0).centre
        XCTAssertTrue(c.b > 200 && c.r < 60, "the background shows where the page is empty (\(c))")
        XCTAssertTrue(Self.text(out, 0).contains("Page 1 hello"), "the page's text is drawn over it")
        XCTAssertEqual(PageMarks.find(try PDFFile(data: out)).first?.kind, .background)
    }

    func testMarksFromOtherAppsAreFoundAndRemovable() throws {
        var m = MiniPDF()
        let font = m.add("<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>")
        let content = m.add(MiniPDF.stream("BT /F1 12 Tf 20 250 Td (Body text) Tj ET\n/Artifact <</Type /Pagination /Subtype /Watermark>> BDC BT /F1 40 Tf 20 100 Td (OTHER MARK) Tj ET EMC\n/Artifact <</Type /Pagination /Subtype /Footer>> BDC BT /F1 8 Tf 20 10 Td (Footer text) Tj ET EMC"))
        let page = m.reserve(), pages = m.reserve(), cat = m.reserve()
        m.set(page, "<< /Type /Page /Parent \(pages) 0 R /MediaBox [0 0 200 300] /Resources << /Font << /F1 \(font) 0 R >> >> /Contents \(content) 0 R >>")
        m.set(pages, "<< /Type /Pages /Kids [\(page) 0 R] /Count 1 >>")
        m.set(cat, "<< /Type /Catalog /Pages \(pages) 0 R >>")
        let f = try PDFFile(data: m.data(root: cat))
        let found = PageMarks.find(f)
        XCTAssertEqual(found.map(\.kind), [.watermark, .headerFooter])
        XCTAssertNil(found.first?.settings, "another app's mark has no settings to edit")
        let r = PageMarks.remove([.watermark], from: [OutPage(f, 0)], file: f)
        let out = try PageTools.rewrite(f, name: "x", pages: r.pages, producer: "test", job: PageJob(producer: "test"))
        XCTAssertFalse(Self.text(out, 0).contains("OTHER MARK"))
        XCTAssertTrue(Self.text(out, 0).contains("Body text") && Self.text(out, 0).contains("Footer text"))
    }

    func testMacroExpansion() {
        var c = MarkContext()
        c.number = 4; c.pageCount = 12; c.numberStyle = .upperRoman; c.fileName = "Contract v2.pdf"; c.info = ["Title": "Lease"]
        c.date = Date(timeIntervalSince1970: 1_000_000_000); c.locale = Locale(identifier: "en_US_POSIX")
        XCTAssertEqual(MarkMacros.expand("{page}/{pages} {file} {filename} {title} {date:yyyy} {", c), "IV/XII Contract v2 Contract v2.pdf Lease 2001 {")
        XCTAssertEqual(BatesSettings(prefix: "X-", suffix: "-Y", start: 1, digits: 3).format(42), "X-042-Y")
    }

    /// Two separate runs: each job names its resources differently, so the second never redraws the first's marks.
    func testMarksFromSeparateRunsKeepTheirOwnDrawings() throws {
        var w = Watermark(); w.source = .text("FIRST RUN")
        let (one, _) = try Self.marked(OpenCheckTests.samplePDF(pages: 1), [.watermark(w)])
        let (two, _) = try Self.marked(one, [.headerFooter(HeaderFooter.pageNumbers("SECOND {page}"))])
        XCTAssertTrue(Self.text(two, 0).contains("FIRST RUN") && Self.text(two, 0).contains("SECOND 1"))
        let f = try PDFFile(data: two)
        let r = PageMarks.remove([.pageNumbers], from: [OutPage(f, 0)], file: f)
        let out = try PageTools.rewrite(f, name: "x", pages: r.pages, producer: "test", job: PageJob(producer: "test"))
        XCTAssertTrue(Self.text(out, 0).contains("FIRST RUN") && !Self.text(out, 0).contains("SECOND"))
    }

    func testQRCodeMarkReadsBack() throws {
        var w = Watermark(); w.source = .qrCode("{file} page {page}"); w.placement.rotation = 0; w.placement.opacity = 1
        w.placement.scale = 0.6; w.font.color = .black
        let (out, _) = try Self.marked(OpenCheckTests.samplePDF(pages: 2), [.watermark(w)])
        let page = PDFDocument(data: out)!.page(at: 1)!
        let img = page.thumbnail(of: NSSize(width: 600, height: 900), for: .cropBox)
        let ci = CIImage(data: img.tiffRepresentation!)!
        let found = CIDetector(ofType: CIDetectorTypeQRCode, context: nil, options: nil)?.features(in: ci).compactMap { ($0 as? CIQRCodeFeature)?.messageString }
        XCTAssertEqual(found, ["Report page 2"], "each page's code holds its own text")
    }

    func testScreenOnlyMarkStartsHiddenForPrintAndShowsOnScreen() throws {
        var w = Watermark(); w.source = .text("SCREEN ONLY"); w.visibility = .printOnly
        let (out, _) = try Self.marked(OpenCheckTests.samplePDF(pages: 1), [.watermark(w)])
        let f = try PDFFile(data: out)
        let ocp = f.dict(f.catalog["OCProperties"])
        XCTAssertEqual(f.array(ocp?["OCGs"])?.count, 1)
        let d = f.dict(ocp?["D"])
        XCTAssertEqual(f.array(d?["OFF"])?.count, 1, "a mark for printing only starts hidden on screen")
        XCTAssertEqual(f.array(d?["AS"])?.count, 2, "viewers are told what to show when viewing and when printing")
        XCTAssertEqual(PageMarks.find(f).first?.settings?.visibility, .printOnly)
    }

    func testGridAndHandStamp() throws {
        var g = Watermark(); g.source = .grid(spacing: 20, color: .black); g.placement.opacity = 1
        let (grid, _) = try Self.marked(OpenCheckTests.samplePDF(pages: 1), [.watermark(g)])
        let ink = Self.ink(grid, 0, below: 700)
        XCTAssertGreaterThan(ink.top, 200, "grid lines cover the page")
        XCTAssertGreaterThan(ink.bottom, 200)
        var w = Watermark(); w.source = .text("PAID"); w.placement.handStamp = true
        let (stamped, _) = try Self.marked(OpenCheckTests.samplePDF(pages: 3), [.watermark(w)])
        let f = try PDFFile(data: stamped)
        let forms = Set((0..<3).compactMap { p in f.dict(f.dict(f.pages[p].dict["Resources"])?["XObject"])?.pairs.map { $0.1.refValue?.num ?? 0 }.max() })
        XCTAssertEqual(forms.count, 3, "each page gets its own slightly moved stamp")
        let (again, _) = try Self.marked(OpenCheckTests.samplePDF(pages: 3), [.watermark(w)])
        XCTAssertEqual(Self.ink(stamped, 1).top + Self.ink(stamped, 1).bottom, Self.ink(again, 1).top + Self.ink(again, 1).bottom, "and the same each time")
    }

    func testSettingsFromOlderVersionsStillOpen() throws {
        let old = #"{"watermark":{"_0":{"source":{"text":{"_0":"OLD"}},"pages":{"range":"","subset":"all"}}}}"#
        let m = try JSONDecoder().decode(PageMark.self, from: Data(old.utf8))
        guard case .watermark(let w) = m else { return XCTFail("not a watermark") }
        XCTAssertEqual(w.source, .text("OLD"))
        XCTAssertEqual(w.visibility, .always)
        XCTAssertEqual(w.placement, Watermark().placement, "missing fields take their defaults")
        var c = MarkContext(); c.userName = "Sam"; c.computerName = "Desk"
        XCTAssertEqual(MarkMacros.expand("{user}@{computer}", c), "Sam@Desk")
    }

    func testMergePrintsEachFilesName() throws {
        let a = try PDFFile(data: OpenCheckTests.samplePDF(pages: 1)), b = try PDFFile(data: OpenCheckTests.samplePDF(pages: 2))
        var o = MergeOptions(); o.fileNameStamp = FileNameStamp(box: 3, size: 9); o.blankAfterOddFiles = true
        let out = try PageTools.merge([PageInput(file: a, name: "Alpha.pdf", pages: [0]), PageInput(file: b, name: "Beta.pdf", pages: [0, 1])],
                                      options: o, producer: "test")
        XCTAssertTrue(Self.text(out, 0).contains("Alpha"))
        XCTAssertFalse(Self.text(out, 1).contains("Alpha"), "the blank page added after an odd file stays blank")
        XCTAssertTrue(Self.text(out, 2).contains("Beta") && Self.text(out, 3).contains("Beta"))
        XCTAssertEqual(PageMarks.find(try PDFFile(data: out)).first?.kind, .headerFooter)
    }

    func testLineNumbersBesideEachLine() throws {
        let data = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: 400, height: 500)
        let ctx = CGContext(consumer: CGDataConsumer(data: data)!, mediaBox: &box, nil)!
        for _ in 0..<2 {
            ctx.beginPDFPage(nil)
            for (k, word) in ["Whereas", "the parties", "agree", "as follows"].enumerated() {
                ctx.textPosition = CGPoint(x: 80, y: 400 - Double(k) * 40)
                CTLineDraw(CTLineCreateWithAttributedString(NSAttributedString(string: word, attributes: [.font: CTFontCreateWithName("Helvetica" as CFString, 14, nil)])), ctx)
            }
            ctx.endPDFPage()
        }
        ctx.closePDF()
        var l = LineNumbers(); l.restartEachPage = false
        let (out, _) = try Self.marked(data as Data, [.lineNumbers(l)])
        let numbers = { (p: Int) in Set(Self.text(out, p).split(whereSeparator: { !$0.isNumber }).compactMap { Int($0) }) }
        XCTAssertEqual(numbers(0), [1, 2, 3, 4])
        XCTAssertEqual(numbers(1), [5, 6, 7, 8], "numbers run on through the pages")
        XCTAssertEqual(PageMarks.find(try PDFFile(data: out)).first?.kind, .lineNumbers)
        var every = LineNumbers(); every.every = 2
        let (out2, _) = try Self.marked(data as Data, [.lineNumbers(every)])
        XCTAssertEqual(Set(Self.text(out2, 1).split(whereSeparator: { !$0.isNumber }).compactMap { Int($0) }), [2, 4], "every second line, from 1 on each page")
    }
}

final class PageMarkLayerTests: XCTestCase {
    func testHeaderAndFooterAreTaggedApartAndEachKindHasItsLayer() throws {
        var h = HeaderFooter(); h.texts = ["TOP LEFT", "", "", "", "BOTTOM", ""]
        var w = Watermark(); w.source = .text("LAYERED")
        let (out, _) = try PageMarksTests.marked(OpenCheckTests.samplePDF(pages: 1), [.headerFooter(h), .watermark(w)])
        let f = try PDFFile(data: out)
        let content = String(decoding: try f.pageContent(0), as: UTF8.self)
        XCTAssertTrue(content.contains("/Subtype /Header") && content.contains("/Subtype /Footer"), "top boxes are a Header, bottom boxes a Footer")
        let found = PageMarks.find(f)
        XCTAssertEqual(found.filter { $0.kind == .headerFooter }.count, 1, "and they are still one header & footer")
        let ocp = f.dict(f.catalog["OCProperties"])
        let names = (f.array(ocp?["OCGs"]) ?? []).compactMap { f.dict($0).flatMap { f.resolve($0["Name"]).textValue } }
        XCTAssertEqual(Set(names), ["Headers/Footers", "Watermark"], "each kind in a layer named as other apps name it")
        XCTAssertNil(f.dict(ocp?["D"])?["AS"], "marks shown everywhere need no automatic states")
    }

    func testRemovingMarksTakesTheirLayersAndDrawingsAway() throws {
        var w = Watermark(); w.source = .text("GONE SOON"); w.visibility = .screenOnly
        var pn = HeaderFooter.pageNumbers()
        pn.texts[4] = "{page}"
        let (marked, _) = try PageMarksTests.marked(OpenCheckTests.samplePDF(pages: 2), [.watermark(w), .headerFooter(pn)])
        let f = try PDFFile(data: marked)
        let job = PageJob(producer: "test")
        let pages = PageMarks.remove([.watermark], from: (0..<f.pageCount).map { OutPage(f, $0) }, file: f).pages
        let out = try PageTools.rewrite(f, name: "x", pages: pages, producer: "test", job: job)
        let g = try PDFFile(data: out)
        XCTAssertEqual(PageMarks.find(g).map(\.kind), [.pageNumbers])
        let ocp = g.dict(g.catalog["OCProperties"])
        let names = (g.array(ocp?["OCGs"]) ?? []).compactMap { g.dict($0).flatMap { g.resolve($0["Name"]).textValue } }
        XCTAssertEqual(names, ["Headers/Footers"], "the watermark's layer went with it")
        XCTAssertNil(g.dict(ocp?["D"])?["AS"], "and its automatic states")
        XCTAssertFalse(String(decoding: out, as: UTF8.self).contains("GONE SOON"))
        XCTAssertLessThan(out.count, marked.count, "the removed drawings are not kept in the file")
        // Everything removed: no layers left at all.
        let all = PageMarks.remove([.pageNumbers], from: (0..<g.pageCount).map { OutPage(g, $0) }, file: g).pages
        let bare = try PDFFile(data: try PageTools.rewrite(g, name: "x", pages: all, producer: "test", job: PageJob(producer: "test")))
        XCTAssertNil(bare.catalog["OCProperties"])
    }

    func testWatermarkAnnotationsOfOtherAppsAreFoundAndRemoved() throws {
        var m = MiniPDF()
        let cat = m.reserve(), pagesRef = m.reserve()
        let content = m.add(MiniPDF.stream("0 g 72 700 50 20 re f"))
        let annot = m.add("<< /Type /Annot /Subtype /Watermark /Rect [0 0 100 100] /F 4 >>")
        let text = m.add("<< /Type /Annot /Subtype /Text /Rect [0 0 20 20] >>")
        let page = m.add("<< /Type /Page /Parent \(pagesRef) 0 R /MediaBox [0 0 612 792] /Contents \(content) 0 R /Annots [\(annot) 0 R \(text) 0 R] >>")
        m.set(pagesRef, "<< /Type /Pages /Kids [\(page) 0 R] /Count 1 >>")
        m.set(cat, "<< /Type /Catalog /Pages \(pagesRef) 0 R >>")
        let data = m.data(root: cat)
        let f = try PDFFile(data: data)
        XCTAssertEqual(PageMarks.find(f).map(\.kind), [.watermark])
        XCTAssertNil(PageMarks.find(f).first?.settings, "made by another app: remove only")
        let pages = PageMarks.remove([.watermark], from: [OutPage(f, 0)], file: f).pages
        let g = try PDFFile(data: try PageTools.rewrite(f, name: "x", pages: pages, producer: "test", job: PageJob(producer: "test")))
        let kinds = (g.array(g.pages[0].dict["Annots"]) ?? []).compactMap { g.dict($0)?.name("Subtype") }
        XCTAssertEqual(kinds, ["Text"], "the watermark annotation goes; comments stay")
        XCTAssertTrue(PageMarks.find(g).isEmpty)
    }
}

final class PageMarkQRLimitTests: XCTestCase {
    func testEmptyAndTooLongCodesAreRefused() throws {
        var w = Watermark(); w.source = .qrCode("{title}")
        XCTAssertThrowsError(try PageMarksTests.marked(OpenCheckTests.samplePDF(pages: 1), [.watermark(w)])) { e in
            XCTAssertTrue("\(e)".contains("no text on page 1"), "\(e)")
        }
        w.source = .qrCode(String(repeating: "x", count: 2400))
        XCTAssertThrowsError(try PageMarksTests.marked(OpenCheckTests.samplePDF(pages: 1), [.watermark(w)])) { e in
            XCTAssertTrue("\(e)".contains("Too long to fit in a QR code"), "\(e)")
        }
        w.source = .qrCode(String(repeating: "x", count: 2000))
        XCTAssertNoThrow(try PageMarksTests.marked(OpenCheckTests.samplePDF(pages: 1), [.watermark(w)]))
    }
}

final class PageMarkBatesStepTests: XCTestCase {
    func testBatesStepAndOlderSettings() throws {
        let h = HeaderFooter.batesNumbers(BatesSettings(prefix: "S", start: 10, digits: 3, step: 5))
        let (out, next) = try PageMarksTests.marked(OpenCheckTests.samplePDF(pages: 3), [.headerFooter(h)])
        XCTAssertTrue(PageMarksTests.text(out, 0).contains("S010") && PageMarksTests.text(out, 2).contains("S020"))
        XCTAssertEqual(next, 25)
        XCTAssertEqual(h.bates.last(beforeNext: 25), 20)
        let old = try JSONDecoder().decode(BatesSettings.self, from: Data(#"{"prefix":"A","suffix":"","start":7,"digits":4}"#.utf8))
        XCTAssertEqual(old.step, 1, "settings saved before steps existed count up by one")
        XCTAssertEqual(old.start, 7)
    }
}
