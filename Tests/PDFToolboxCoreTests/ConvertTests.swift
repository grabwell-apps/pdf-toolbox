import XCTest
@testable import PDFToolboxCore
import PDFKit
import AppKit

final class ZipArchiveTests: XCTestCase {
    func testRoundTripWithDeflateAndStoredEntries() throws {
        let long = String(repeating: "The quick brown fox jumps over the lazy dog. ", count: 200)
        let entries = [ZipArchive.Entry("mimetype", "application/epub+zip", store: true),
                       ZipArchive.Entry("OEBPS/chapter one.xhtml", long),
                       ZipArchive.Entry("Bilder/Übersicht – café.txt", "kurz")]
        let zip = ZipArchive.archive(entries)
        XCTAssertLessThan(zip.count, long.utf8.count, "long text is deflated")
        XCTAssertEqual(try ZipArchive.names(zip), entries.map(\.name))
        let back = try ZipArchive.read(zip)
        XCTAssertEqual(back.map(\.data), entries.map(\.data))
        XCTAssertEqual(try ZipArchive.read("Bilder/Übersicht – café.txt", from: zip), Data("kurz".utf8))
        XCTAssertNil(try ZipArchive.read("missing", from: zip))
        // EPUB readers look for the stored "mimetype" right at the start.
        XCTAssertEqual(String(decoding: zip[30..<38], as: UTF8.self), "mimetype")
        // The system's unzip agrees.
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("gpdf-zip-\(UUID().uuidString).zip")
        try zip.write(to: url); defer { try? FileManager.default.removeItem(at: url) }
        let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/unzip"); p.arguments = ["-tq", url.path]
        p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
        try p.run(); p.waitUntilExit()
        XCTAssertEqual(p.terminationStatus, 0)
    }

    func testNotAZipAndDamagedEntries() throws {
        XCTAssertThrowsError(try ZipArchive.read(Data("hello".utf8)))
        var zip = ZipArchive.archive([ZipArchive.Entry("a.txt", String(repeating: "abc", count: 100))])
        zip[40] ^= 0xFF   // inside the packed data
        XCTAssertThrowsError(try ZipArchive.read(zip))
    }
}

/// Test pages drawn with Core Graphics and Core Text, the way many apps write PDFs.
enum ConvertSamples {
    static func page(size: CGSize = CGSize(width: 595, height: 842), rotate: Int = 0, _ draw: (CGContext) -> Void) -> Data {
        let data = NSMutableData()
        var box = CGRect(origin: .zero, size: size)
        let ctx = CGContext(consumer: CGDataConsumer(data: data as CFMutableData)!, mediaBox: &box, nil)!
        ctx.beginPDFPage(rotate == 0 ? nil : [kCGPDFContextMediaBox as String: box] as CFDictionary)
        draw(ctx)
        ctx.endPDFPage(); ctx.closePDF()
        return data as Data
    }
    /// Text with its baseline at (x, y) in PDF coordinates (origin bottom left).
    static func text(_ ctx: CGContext, _ s: String, x: Double, y: Double, font: String = "Helvetica", size: Double = 12, color: NSColor = .black) {
        let a = NSAttributedString(string: s, attributes: [.font: NSFont(name: font, size: size)!, .foregroundColor: color])
        let line = CTLineCreateWithAttributedString(a)
        ctx.textPosition = CGPoint(x: x, y: y)
        CTLineDraw(line, ctx)
    }
    static func image(_ w: Int, _ h: Int) -> CGImage {
        let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        ctx.setFillColor(NSColor.orange.cgColor); ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        ctx.setFillColor(NSColor.blue.cgColor); ctx.fill(CGRect(x: 0, y: 0, width: w / 2, height: h / 2))
        return ctx.makeImage()!
    }
    /// A report page: heading, two body lines, a ruled 2 × 2 table with a shaded header cell, and a picture.
    static func report() -> Data {
        page { ctx in
            text(ctx, "Quarterly Report", x: 72, y: 770, font: "Helvetica-Bold", size: 22, color: .red)
            text(ctx, "Sales went up in every region this quarter.", x: 72, y: 740, font: "Times-Roman", size: 12)
            text(ctx, "The table shows the totals.", x: 72, y: 725, font: "Times-Italic", size: 12, color: .blue)
            ctx.setFillColor(gray: 0.85, alpha: 1); ctx.fill(CGRect(x: 72, y: 680, width: 150, height: 20))
            ctx.setStrokeColor(gray: 0, alpha: 1); ctx.setLineWidth(1)
            for y in [700.0, 680, 660] { ctx.move(to: CGPoint(x: 72, y: y)); ctx.addLine(to: CGPoint(x: 372, y: y)) }
            for x in [72.0, 222, 372] { ctx.move(to: CGPoint(x: x, y: 660)); ctx.addLine(to: CGPoint(x: x, y: 700)) }
            ctx.strokePath()
            text(ctx, "Region", x: 78, y: 686, font: "Helvetica-Bold", size: 11); text(ctx, "Total", x: 228, y: 686, font: "Helvetica-Bold", size: 11)
            text(ctx, "North", x: 78, y: 666, size: 11); text(ctx, "1,200", x: 228, y: 666, size: 11)
            ctx.draw(image(40, 30), in: CGRect(x: 400, y: 600, width: 120, height: 90))
        }
    }
}

final class PageContentsTests: XCTestCase {
    func testReportPageReadsTextRulesFillsAndPictures() throws {
        let data = ConvertSamples.report()
        let f = try PDFFile(data: data)
        let c = PageContentsReader.read(f, page: 0, pdfPage: PDFDocument(data: data)?.page(at: 0))
        XCTAssertEqual(c.width, 595); XCTAssertEqual(c.height, 842)
        let texts = c.lines.map(\.text)
        XCTAssertEqual(texts.first, "Quarterly Report", "\(texts)")
        let heading = try XCTUnwrap(c.lines.first)
        XCTAssertEqual(heading.mainFont.family, "Helvetica"); XCTAssertTrue(heading.mainFont.bold); XCTAssertEqual(heading.mainFont.size, 22, accuracy: 0.5)
        XCTAssertEqual(heading.runs.first?.hexColor, "FF0000")
        XCTAssertEqual(heading.rect.minY, 842 - 770 - 22, accuracy: 6, "top-left coordinates")
        let italic = try XCTUnwrap(c.lines.first { $0.text.hasPrefix("The table") })
        XCTAssertTrue(italic.mainFont.italic); XCTAssertEqual(italic.mainFont.family, "Times")
        XCTAssertTrue(texts.contains { $0.contains("Region") } && texts.contains { $0.contains("1,200") })
        XCTAssertEqual(c.rules.filter(\.horizontal).count, 3); XCTAssertEqual(c.rules.filter(\.vertical).count, 3)
        XCTAssertEqual(c.fills.count, 1)
        XCTAssertEqual(c.fills.first?.rect.minY ?? 0, 842 - 700, accuracy: 0.5)
        XCTAssertEqual(c.images.count, 1)
        let img = try XCTUnwrap(c.images.first)
        XCTAssertEqual(img.rect.width, 120, accuracy: 0.5); XCTAssertEqual(img.rect.minY, 842 - 690, accuracy: 0.5)
        XCTAssertNotNil(img.data.flatMap { NSImage(data: $0) }, "the picture comes out as a file")
    }

    func testFontNames() {
        XCTAssertEqual(FontNames.family(postScriptName: "ABCDEF+TimesNewRomanPS-BoldMT"), "Times New Roman")
        XCTAssertEqual(FontNames.family(postScriptName: "QWERTY+Calibri-Bold", familyHint: nil).hasPrefix("Calibri"), true)
        XCTAssertEqual(FontNames.family(postScriptName: "Helvetica-Bold"), "Helvetica")
        XCTAssertEqual(FontNames.family(postScriptName: "CourierNewPSMT"), "Courier New")
    }
}

final class WordExportTests: XCTestCase {
    /// Reads a .docx back with AppKit's own Office reader.
    static func read(_ docx: Data) throws -> NSAttributedString {
        try NSAttributedString(data: docx, options: [.documentType: NSAttributedString.DocumentType.officeOpenXML], documentAttributes: nil)
    }

    func testReportBecomesHeadingParagraphsTableAndPicture() throws {
        let docx = try PDFExport.word(ConvertSamples.report())
        let names = try ZipArchive.names(docx)
        XCTAssertTrue(names.contains("word/document.xml") && names.contains("word/styles.xml") && names.contains { $0.hasPrefix("word/media/image1") })
        let xml = String(decoding: try ZipArchive.read("word/document.xml", from: docx)!, as: UTF8.self)
        XCTAssertTrue(xml.contains("<w:pStyle w:val=\"Heading1\"/>"), "the big bold line is a heading")
        XCTAssertTrue(xml.contains("<w:tbl>") && xml.contains("w:fill=\"D9D9D9\""), "the ruled grid is a table with its shaded cell")
        XCTAssertTrue(xml.contains("<w:drawing>"))
        let back = try Self.read(docx)
        let text = back.string
        XCTAssertTrue(text.contains("Quarterly Report"))
        XCTAssertTrue(text.contains("Sales went up in every region this quarter. The table shows the totals."), "two lines of one paragraph join: \(text.debugDescription)")
        XCTAssertTrue(text.contains("Region") && text.contains("1,200"))
        // The heading keeps its look.
        let r = (text as NSString).range(of: "Quarterly")
        let font = back.attribute(.font, at: r.location, effectiveRange: nil) as? NSFont
        XCTAssertEqual(font?.pointSize ?? 0, 22, accuracy: 0.6)
        XCTAssertTrue(font?.fontDescriptor.symbolicTraits.contains(.bold) == true)
        let colour = (back.attribute(.foregroundColor, at: r.location, effectiveRange: nil) as? NSColor)?.usingColorSpace(.sRGB)
        XCTAssertEqual(colour?.redComponent ?? 0, 1, accuracy: 0.02)
    }

    func testTwoColumnsReadLeftThenRightAndListsAndRunningFooter() throws {
        func page(_ n: Int) -> (CGContext) -> Void {
            { ctx in
                ConvertSamples.text(ctx, "Two Column Title", x: 72, y: 780, font: "Helvetica-Bold", size: 18)
                for k in 0..<6 {
                    ConvertSamples.text(ctx, "Left column line \(k + 1) of prose text here", x: 72, y: 740 - Double(k) * 14, size: 10)
                    ConvertSamples.text(ctx, "Right column line \(k + 1) more prose words", x: 320, y: 740 - Double(k) * 14, size: 10)
                }
                ConvertSamples.text(ctx, "\u{2022} First point", x: 72, y: 600, size: 10)
                ConvertSamples.text(ctx, "\u{2022} Second point", x: 72, y: 586, size: 10)
                ConvertSamples.text(ctx, "1. Step one", x: 72, y: 560, size: 10)
                ConvertSamples.text(ctx, "2. Step two", x: 72, y: 546, size: 10)
                ConvertSamples.text(ctx, "Company Ltd \u{2014} page \(n)", x: 250, y: 30, size: 9)
            }
        }
        let doc = PDFDocument()
        for n in 1...2 { doc.insert(PDFDocument(data: ConvertSamples.page(page(n)))!.page(at: 0)!, at: doc.pageCount) }
        let data = try XCTUnwrap(doc.dataRepresentation())
        let c = try PDFExport.contents(data)
        let flow = DocumentRebuilder.rebuild(c)
        let texts = flow.pages[0].blocks.compactMap { b -> String? in if case .paragraph(let p) = b { return p.text }; return nil }
        let left = try XCTUnwrap(texts.firstIndex { $0.contains("Left column line 1") }), right = try XCTUnwrap(texts.firstIndex { $0.contains("Right column line 1") })
        XCTAssertLessThan(left, right, "the left column is read before the right: \(texts)")
        XCTAssertTrue(texts[left].contains("Left column line 6"), "a column's lines form one paragraph")
        XCTAssertFalse(texts[left].contains("Right"), "columns don't mix")
        let kinds = flow.pages[0].blocks.compactMap { b -> FlowParagraph.Kind? in if case .paragraph(let p) = b { return p.kind }; return nil }
        XCTAssertEqual(kinds.filter { if case .listItem(_, false, _) = $0 { return true }; return false }.count, 2)
        XCTAssertEqual(kinds.filter { if case .listItem(_, true, _) = $0 { return true }; return false }.count, 2)
        XCTAssertEqual(flow.pages[0].footer.first?.text, "Company Ltd \u{2014} page 1", "the running footer leaves the flow")
        let docx = DOCXWriter.write(flow)
        let footer = String(decoding: try ZipArchive.read("word/footer1.xml", from: docx)!, as: UTF8.self)
        XCTAssertTrue(footer.contains("PAGE"), "its page number becomes Word's page field")
        let text = try Self.read(docx).string
        XCTAssertTrue(text.contains("First point") && !text.contains("\u{2022} First"), "list markers become Word lists")
    }
}

final class OfficeExportTests: XCTestCase {
    static func xml(_ zip: Data, _ name: String) throws -> XMLDocument {
        try XMLDocument(data: try XCTUnwrap(ZipArchive.read(name, from: zip)), options: [])
    }
    /// Every XML part of a package is well-formed.
    static func checkParts(_ zip: Data) throws {
        for e in try ZipArchive.read(zip) where e.name.hasSuffix(".xml") || e.name.hasSuffix(".rels") {
            XCTAssertNoThrow(try XMLDocument(data: e.data, options: []), e.name)
        }
    }

    func testNumbersAreRecognised() {
        XCTAssertEqual(SheetBuilder.value("1,200.50"), .number(1200.5, format: "#,##0.00"))
        XCTAssertEqual(SheetBuilder.value("(300)"), .number(-300, format: nil))
        XCTAssertEqual(SheetBuilder.value("12%"), .number(0.12, format: "0%"))
        XCTAssertEqual(SheetBuilder.value("€ 9.99"), .number(9.99, format: "\"€\"0.00"))
        XCTAssertEqual(SheetBuilder.value("00123"), .text("00123"), "leading zeros stay as typed")
        XCTAssertEqual(SheetBuilder.value("North"), .text("North"))
        XCTAssertEqual(SheetBuilder.value("2026"), .number(2026, format: nil))
    }

    func testReportTableBecomesCellsWithNumbersBoldAndFill() throws {
        let xlsx = try PDFExport.excel(ConvertSamples.report())
        try Self.checkParts(xlsx)
        let sheet = try Self.xml(xlsx, "xl/worksheets/sheet1.xml")
        let cells = try sheet.nodes(forXPath: "//*[local-name()='c']").compactMap { $0 as? XMLElement }
        func cell(_ text: String) -> XMLElement? { cells.first { $0.stringValue == text } }
        let region = try XCTUnwrap(cell("Region")), total = try XCTUnwrap(cell("Total"))
        let north = try XCTUnwrap(cell("North")), number = try XCTUnwrap(cells.first { $0.stringValue == "1200" })
        func ref(_ e: XMLElement) -> String { e.attribute(forName: "r")?.stringValue ?? "" }
        XCTAssertEqual(ref(region).filter(\.isNumber), ref(total).filter(\.isNumber), "header cells share a row")
        XCTAssertEqual(ref(north).filter(\.isLetter), ref(region).filter(\.isLetter), "North sits under Region")
        XCTAssertEqual(ref(number).filter(\.isLetter), ref(total).filter(\.isLetter), "1,200 sits under Total, as a number")
        XCTAssertNil(number.attribute(forName: "t"), "a number cell, not text")
        let styles = String(decoding: try XCTUnwrap(ZipArchive.read("xl/styles.xml", from: xlsx)), as: UTF8.self)
        XCTAssertTrue(styles.contains("#,##0") && styles.contains("<b/>") && styles.contains("FFD9D9D9"), "number format, bold header, shaded cell")
        XCTAssertTrue(cells.contains { $0.stringValue == "Quarterly Report" }, "text outside tables comes along")
    }

    func testSheetPerTableAndOneSheet() throws {
        let one = try PDFExport.excel(ConvertSamples.report(), layout: .sheetPerTable)
        let wb = String(decoding: try XCTUnwrap(ZipArchive.read("xl/workbook.xml", from: one)), as: UTF8.self)
        XCTAssertTrue(wb.contains("Table 1"))
        let sheet = String(decoding: try XCTUnwrap(ZipArchive.read("xl/worksheets/sheet1.xml", from: one)), as: UTF8.self)
        XCTAssertTrue(sheet.contains("Region") && !sheet.contains("Quarterly"), "only the table")
    }

    func testSlidesKeepTextPicturesAndTables() throws {
        let pptx = try PDFExport.powerPoint(ConvertSamples.report())
        try Self.checkParts(pptx)
        let names = try ZipArchive.names(pptx)
        XCTAssertTrue(names.contains("ppt/slides/slide1.xml") && names.contains("ppt/theme/theme1.xml") && names.contains { $0.hasPrefix("ppt/media/image1") })
        let slide = String(decoding: try XCTUnwrap(ZipArchive.read("ppt/slides/slide1.xml", from: pptx)), as: UTF8.self)
        XCTAssertTrue(slide.contains("Quarterly Report") && slide.contains("<a:tbl>") && slide.contains("<p:pic>"))
        XCTAssertTrue(slide.contains("sz=\"2200\" b=\"1\""), "the heading keeps its size and weight")
        let pres = String(decoding: try XCTUnwrap(ZipArchive.read("ppt/presentation.xml", from: pptx)), as: UTF8.self)
        XCTAssertTrue(pres.contains("cx=\"\(595 * 12700)\" cy=\"\(842 * 12700)\""), "slides are the page's size")
    }
}
