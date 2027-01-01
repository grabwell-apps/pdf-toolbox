import XCTest
@testable import PDFToolboxCore
import PDFKit
import AppKit
import ImageIO

/// Two pages: a heading, two lists, and a paragraph that runs over the page break.
enum FlowSamples {
    static func twoPages() -> Data {
        let doc = PDFDocument()
        let first = ConvertSamples.page { ctx in
            ConvertSamples.text(ctx, "Getting Started", x: 72, y: 780, font: "Helvetica-Bold", size: 20)
            ConvertSamples.text(ctx, "\u{2022} First point", x: 72, y: 740, size: 11)
            ConvertSamples.text(ctx, "\u{2022} Second point", x: 72, y: 725, size: 11)
            ConvertSamples.text(ctx, "1. Step one", x: 72, y: 700, size: 11)
            ConvertSamples.text(ctx, "2. Step two", x: 72, y: 685, size: 11)
            ConvertSamples.text(ctx, "This paragraph is long and it keeps going down the page until", x: 72, y: 655, size: 11)
            ConvertSamples.text(ctx, "it reaches the very bottom where the page ends without a full", x: 72, y: 641, size: 11)
        }
        let second = ConvertSamples.page { ctx in
            ConvertSamples.text(ctx, "stop, so the reader carries on here on the next page.", x: 72, y: 780, size: 11)
            ConvertSamples.text(ctx, "Next Steps", x: 72, y: 740, font: "Helvetica-Bold", size: 20)
            ConvertSamples.text(ctx, "Read the *manual* and [notes] before use.", x: 72, y: 710, size: 11)
        }
        for d in [first, second] { doc.insert(PDFDocument(data: d)!.page(at: 0)!, at: doc.pageCount) }
        return doc.dataRepresentation()!
    }
}

final class FlowExportTests: XCTestCase {
    func testPlainTextWithSeparatorsAndLineEndings() throws {
        let t = String(decoding: try PDFExport.text(ConvertSamples.report()), as: UTF8.self)
        XCTAssertTrue(t.hasPrefix("--- Page 1 ---\n\nQuarterly Report\n\nSales went up"), t)
        XCTAssertTrue(t.contains("Region\tTotal\nNorth\t1,200"), "tables as tab-separated rows: \(t)")
        var o = FlowExport.TextOptions(); o.pageSeparators = false; o.lineEnding = .crlf
        let crlf = String(decoding: try PDFExport.text(FlowSamples.twoPages(), options: o), as: UTF8.self)
        XCTAssertFalse(crlf.contains("--- Page"))
        XCTAssertTrue(crlf.contains("\r\n") && !crlf.replacingOccurrences(of: "\r\n", with: "").contains("\n"))
        XCTAssertTrue(crlf.contains("• First point") && crlf.contains("1. Step one"), crlf)
        var lines = FlowExport.TextOptions(); lines.keepLineBreaks = true
        let kept = String(decoding: try PDFExport.text(FlowSamples.twoPages(), options: lines), as: UTF8.self)
        XCTAssertTrue(kept.contains("going down the page until\nit reaches"), "lines kept as on the page")
    }

    func testParagraphOverPageBreakJoinsInFlowingFormats() throws {
        let (flow, _) = try PDFExport.flow(FlowSamples.twoPages())
        let blocks = FlowExport.flowing(flow)
        let texts = blocks.compactMap { b -> String? in if case .paragraph(let p) = b { return p.text }; return nil }
        XCTAssertTrue(texts.contains { $0.contains("without a full stop, so the reader") }, "\(texts)")
        XCTAssertFalse(texts.contains { $0.hasPrefix("stop,") })
    }

    func testRTFOpensWithStylesTableAndPicture() throws {
        let rtf = try PDFExport.rtf(ConvertSamples.report())
        XCTAssertTrue(String(decoding: rtf, as: UTF8.self).hasPrefix("{\\rtf1"))
        let a = try NSAttributedString(data: rtf, options: [.documentType: NSAttributedString.DocumentType.rtf], documentAttributes: nil)
        XCTAssertTrue(a.string.contains("Quarterly Report") && a.string.contains("Region") && a.string.contains("1,200"), a.string)
        let r = (a.string as NSString).range(of: "Quarterly")
        let font = try XCTUnwrap(a.attribute(.font, at: r.location, effectiveRange: nil) as? NSFont)
        XCTAssertTrue(font.fontDescriptor.symbolicTraits.contains(.bold))
        XCTAssertEqual(font.pointSize, 22, accuracy: 0.6)
        let color = try XCTUnwrap(a.attribute(.foregroundColor, at: r.location, effectiveRange: nil) as? NSColor)
        XCTAssertGreaterThan(color.usingColorSpace(.sRGB)!.redComponent, 0.9)
        // The picture goes in as a PNG picture group (Word and LibreOffice show it; the Mac's own RTF reader skips it).
        XCTAssertEqual(String(decoding: rtf, as: UTF8.self).components(separatedBy: "{\\pict\\pngblip").count, 2)
        // Non-ASCII text survives as Unicode escapes.
        var flow = FlowDocument(); var page = FlowPage(width: 595, height: 842)
        page.blocks = [.paragraph(FlowParagraph(runs: [PageContents.Run(text: "Café – ½ {x}", rect: .zero, font: .init(family: "Helvetica", size: 11, bold: false, italic: false, monospaced: false), color: (0, 0, 0))]))]
        flow.pages = [page]
        let back = try NSAttributedString(data: FlowExport.rtf(flow), options: [.documentType: NSAttributedString.DocumentType.rtf], documentAttributes: nil)
        XCTAssertEqual(back.string.trimmingCharacters(in: .newlines), "Café – ½ {x}")
    }

    func testHTMLCompleteTextOnlyAndPictureFiles() throws {
        let full = try PDFExport.html(ConvertSamples.report())
        XCTAssertTrue(full.html.contains("<h1><span style=\"color:#FF0000\">Quarterly Report</span></h1>") || full.html.contains("<h1>"), full.html)
        XCTAssertTrue(full.html.contains("<table class=\"ruled\">") && full.html.contains("<th style=\"background:#D9D9D9\">") && full.html.contains("Region</span></th>"), full.html)
        XCTAssertTrue(full.html.contains("<img src=\"data:image/png;base64,"))
        XCTAssertTrue(full.html.contains("<em><span style=\"color:#0000FF\">") || full.html.contains("<em>"))
        XCTAssertTrue(full.files.isEmpty)
        var o = FlowExport.HTMLOptions(); o.textOnly = true; o.pictures = .files
        let plain = try PDFExport.html(ConvertSamples.report(), options: o, imageBase: "report image")
        XCTAssertFalse(plain.html.contains("color:"))
        XCTAssertEqual(plain.files.map(\.name), ["report image-1.png"])
        XCTAssertTrue(plain.html.contains("<img src=\"report image-1.png\""))
        XCTAssertNotNil(NSImage(data: plain.files[0].data))
        let lists = try PDFExport.html(FlowSamples.twoPages()).html
        XCTAssertTrue(lists.contains("<ul>\n<li>First point</li>\n<li>Second point</li>\n</ul>"), lists)
        XCTAssertTrue(lists.contains("<ol>\n<li>Step one</li>"), lists)
        XCTAssertTrue(lists.contains("<h1>Next Steps</h1>") || lists.contains(">Next Steps</h1>"))
        // The browser engine reads it back as the same text.
        let a = try NSAttributedString(data: Data(lists.utf8), options: [.documentType: NSAttributedString.DocumentType.html, .characterEncoding: String.Encoding.utf8.rawValue], documentAttributes: nil)
        XCTAssertTrue(a.string.contains("Step two") && a.string.contains("Read the *manual*"))
    }

    func testMarkdownHeadingsListsTablesEscapesAndPictures() throws {
        let md = try PDFExport.markdown(FlowSamples.twoPages()).markdown
        XCTAssertTrue(md.hasPrefix("# Getting Started\n"), md)
        XCTAssertTrue(md.contains("- First point\n- Second point\n1. Step one\n2. Step two\n"), md)
        XCTAssertTrue(md.contains("Read the \\*manual\\* and \\[notes\\] before use."), md)
        let report = try PDFExport.markdown(ConvertSamples.report(), imageBase: "pic")
        XCTAssertTrue(report.markdown.contains("| **Region** | **Total** |\n| --- | --- |\n| North | 1,200 |"), report.markdown)
        XCTAssertTrue(report.markdown.contains("![](pic-1.png)"))
        XCTAssertEqual(report.files.count, 1)
        XCTAssertTrue(report.markdown.contains("**Quarterly Report**") == false, "headings carry no bold marks")
        XCTAssertTrue(report.markdown.contains("*The table shows the totals.*"))
        let none = try PDFExport.markdown(ConvertSamples.report(), pictures: .none)
        XCTAssertFalse(none.markdown.contains("!["))
    }

    func testXMLAndCSV() throws {
        let x = try XMLDocument(xmlString: try PDFExport.xml(ConvertSamples.report()), options: [])
        XCTAssertEqual(try x.nodes(forXPath: "//page").count, 1)
        XCTAssertEqual(try x.nodes(forXPath: "//heading[@level='1']/run").first?.stringValue, "Quarterly Report")
        XCTAssertEqual(try x.nodes(forXPath: "//table/row").count, 2)
        XCTAssertEqual(try x.nodes(forXPath: "//picture").count, 1)
        XCTAssertEqual(try PDFExport.csv(ConvertSamples.report()), ["Region,Total\r\nNorth,\"1,200\"\r\n"])
        XCTAssertEqual(FlowExport.csv([["a;b", "say \"hi\""]], separator: ";"), "\"a;b\";\"say \"\"hi\"\"\"\r\n")
        XCTAssertThrowsError(try PDFExport.csv(FlowSamples.twoPages()), "no tables")
    }

    func testEPUBChaptersNavigationAndWellFormedParts() throws {
        var o = FlowExport.EPUBOptions(); o.author = "Writer"
        let epub = try PDFExport.epub(FlowSamples.twoPages(), options: o)
        let names = try ZipArchive.names(epub)
        XCTAssertEqual(names.first, "mimetype")
        XCTAssertTrue(names.contains("META-INF/container.xml") && names.contains("OEBPS/content.opf") && names.contains("OEBPS/nav.xhtml"))
        XCTAssertEqual(names.filter { $0.hasPrefix("OEBPS/chapter") }.count, 2, "each top heading starts a chapter: \(names)")
        for n in names where n.hasSuffix(".xhtml") || n.hasSuffix(".opf") || n.hasSuffix(".ncx") || n.hasSuffix(".xml") {
            XCTAssertNoThrow(try XMLDocument(data: try XCTUnwrap(ZipArchive.read(n, from: epub)), options: []), n)
        }
        let nav = String(decoding: try XCTUnwrap(ZipArchive.read("OEBPS/nav.xhtml", from: epub)), as: UTF8.self)
        XCTAssertTrue(nav.contains(">Getting Started</a>") && nav.contains(">Next Steps</a>"))
        let opf = String(decoding: try XCTUnwrap(ZipArchive.read("OEBPS/content.opf", from: epub)), as: UTF8.self)
        XCTAssertTrue(opf.contains("<dc:creator>Writer</dc:creator>"))
        var one = FlowExport.EPUBOptions(); one.detectChapters = false
        XCTAssertEqual(try ZipArchive.names(PDFExport.epub(FlowSamples.twoPages(), options: one)).filter { $0.hasPrefix("OEBPS/chapter") }.count, 1)
        let pictures = try ZipArchive.names(PDFExport.epub(ConvertSamples.report()))
        XCTAssertTrue(pictures.contains { $0.hasSuffix(".png") })
    }
}

final class ImageExportTests: XCTestCase {
    static func source(_ d: Data) throws -> CGImageSource { try XCTUnwrap(CGImageSourceCreateWithData(d as CFData, nil)) }

    func testPNGAtResolutionGreyAndBlackAndWhite() throws {
        var o = ImageExport.Options(); o.dpi = 144
        let r = try ImageExport.export(ConvertSamples.report(), options: o)
        XCTAssertEqual(r.files.count, 1); XCTAssertEqual(r.files[0].page, 0)
        let img = try XCTUnwrap(CGImageSourceCreateImageAtIndex(try Self.source(r.files[0].data), 0, nil))
        XCTAssertEqual(img.width, 1190); XCTAssertEqual(img.height, 1684)
        let props = try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(try Self.source(r.files[0].data), 0, nil) as? [CFString: Any])
        XCTAssertEqual((props[kCGImagePropertyDPIWidth] as? NSNumber)?.doubleValue ?? 0, 144, accuracy: 1)
        o.color = .grey; o.dpi = 72
        let grey = try XCTUnwrap(CGImageSourceCreateImageAtIndex(try Self.source(ImageExport.export(ConvertSamples.report(), options: o).files[0].data), 0, nil))
        XCTAssertEqual(grey.colorSpace?.model, .monochrome)
        o.color = .blackAndWhite
        let bw = try XCTUnwrap(CGImageSourceCreateImageAtIndex(try Self.source(ImageExport.export(ConvertSamples.report(), options: o).files[0].data), 0, nil))
        let px = try XCTUnwrap(CGContext(data: nil, width: bw.width, height: bw.height, bitsPerComponent: 8, bytesPerRow: bw.width, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0))
        px.draw(bw, in: CGRect(x: 0, y: 0, width: bw.width, height: bw.height))
        let bytes = UnsafeBufferPointer(start: px.data!.assumingMemoryBound(to: UInt8.self), count: bw.width * bw.height)
        XCTAssertEqual(Set(bytes), [0, 255], "only black and white")
    }

    func testMultiPageTIFFStitchedAndFormats() throws {
        let two = FlowSamples.twoPages()
        var o = ImageExport.Options(); o.format = .tiff; o.mode = .oneFile; o.dpi = 50
        let tiff = try ImageExport.export(two, options: o)
        XCTAssertEqual(tiff.files.count, 1); XCTAssertNil(tiff.files[0].page)
        XCTAssertEqual(CGImageSourceGetCount(try Self.source(tiff.files[0].data)), 2)
        o.format = .png
        XCTAssertEqual(try ImageExport.export(two, options: o).files.count, 2, "PNG holds one page per file")
        o.mode = .stitched
        let tall = try ImageExport.export(two, options: o)
        let img = try XCTUnwrap(CGImageSourceCreateImageAtIndex(try Self.source(tall.files[0].data), 0, nil))
        XCTAssertEqual(img.height, 2 * Int((842.0 * 50 / 72).rounded()))
        o.mode = .eachPage
        for f in [ImageExport.Format.jpeg, .heic, .jpeg2000, .gif, .bmp] {
            o.format = f
            let r = try ImageExport.export(two, pages: [1], options: o)
            XCTAssertEqual(r.files.count, 1, f.title)
            XCTAssertNotNil(CGImageSourceCreateImageAtIndex(try Self.source(r.files[0].data), 0, nil), f.title)
        }
        o.format = .png; o.transparent = true
        let clear = try XCTUnwrap(CGImageSourceCreateImageAtIndex(try Self.source(ImageExport.export(two, pages: [0], options: o).files[0].data), 0, nil))
        XCTAssertNotEqual(clear.alphaInfo, .none)
        XCTAssertNotEqual(clear.alphaInfo, .noneSkipLast)
    }

    func testVeryLargePagesAreReducedAndReported() throws {
        let big = ConvertSamples.page(size: CGSize(width: 14_400, height: 300)) { ctx in ConvertSamples.text(ctx, "wide", x: 20, y: 100) }
        var o = ImageExport.Options(); o.dpi = 300
        let r = try ImageExport.export(big, options: o)
        XCTAssertEqual(r.reduced, [0])
        let img = try XCTUnwrap(CGImageSourceCreateImageAtIndex(try Self.source(r.files[0].data), 0, nil))
        XCTAssertEqual(img.width, ImageExport.maxSide)
    }

    func testEmbeddedPicturesAreSavedOnce() throws {
        let data = ConvertSamples.page { ctx in
            ctx.draw(ConvertSamples.image(40, 30), in: CGRect(x: 100, y: 100, width: 120, height: 90))
            ctx.draw(ConvertSamples.image(2, 2), in: CGRect(x: 300, y: 100, width: 5, height: 5))
        }
        let doc = PDFDocument(data: data)!
        doc.insert(PDFDocument(data: data)!.page(at: 0)!, at: 1)
        let f = try PDFFile(data: try XCTUnwrap(doc.dataRepresentation()))
        let once = ImageExport.embeddedImages(f)
        XCTAssertEqual(once.count, 1, "the tiny picture is left out")
        XCTAssertEqual(once.first?.pixelWidth, 40)
        XCTAssertNotNil(once.first.flatMap { NSImage(data: $0.data) })
        XCTAssertGreaterThanOrEqual(ImageExport.embeddedImages(f, keepDuplicates: true, minimumSide: 1).count, 2)
    }
}
