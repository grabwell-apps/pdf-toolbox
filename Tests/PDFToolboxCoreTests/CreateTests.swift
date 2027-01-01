import XCTest
@testable import PDFToolboxCore
import PDFKit
import AppKit
import ImageIO
import UniformTypeIdentifiers

enum CreateSamples {
    static func picture(_ w: Int, _ h: Int, type: UTType = .png, dpi: Double = 72, frames: Int = 1) -> Data {
        let out = NSMutableData()
        let dest = CGImageDestinationCreateWithData(out as CFMutableData, type.identifier as CFString, frames, nil)!
        for _ in 0..<frames {
            CGImageDestinationAddImage(dest, ConvertSamples.image(w, h), [kCGImagePropertyDPIWidth: dpi, kCGImagePropertyDPIHeight: dpi] as CFDictionary)
        }
        CGImageDestinationFinalize(dest)
        return out as Data
    }
    static func eml() -> Data {
        let png = picture(4, 4).base64EncodedString()
        let s = """
        From: =?utf-8?B?Sm9zw6kgUMOpcmV6?= <jose@example.com>\r
        To: team@example.com\r
        Cc: boss@example.com\r
        Subject: =?iso-8859-1?Q?Caf=E9_menu?= for\r
         Friday\r
        Date: Tue, 29 Dec 2026 10:00:00 +0000\r
        MIME-Version: 1.0\r
        Content-Type: multipart/mixed; boundary="OUTER"\r
        \r
        preamble\r
        --OUTER\r
        Content-Type: multipart/related; boundary="INNER"\r
        \r
        --INNER\r
        Content-Type: text/html; charset=utf-8\r
        Content-Transfer-Encoding: quoted-printable\r
        \r
        <html><body><p onclick=3D"x()">Hello <b>team</b>, caf=C3=A9 at noon.</p><img src=3D"cid:logo1"><script>alert(1)</script></body></html>\r
        --INNER\r
        Content-Type: image/png\r
        Content-ID: <logo1>\r
        Content-Transfer-Encoding: base64\r
        \r
        \(png)\r
        --INNER--\r
        --OUTER\r
        Content-Type: text/plain; name="notes.txt"\r
        Content-Disposition: attachment; filename*=utf-8''r%C3%A9sum%C3%A9.txt\r
        Content-Transfer-Encoding: base64\r
        \r
        \(Data("the notes".utf8).base64EncodedString())\r
        --OUTER--\r
        """
        return Data(s.utf8)
    }
}

final class CreateTests: XCTestCase {
    func testBlankDocumentsAndUsualPaper() throws {
        var setup = PageSetup(paper: .a4)
        let doc = try XCTUnwrap(PDFDocument(data: PDFCreate.blank(setup, pages: 3)))
        XCTAssertEqual(doc.pageCount, 3)
        XCTAssertEqual(doc.page(at: 0)?.bounds(for: .mediaBox).width ?? 0, 595.28, accuracy: 0.5)
        setup.landscape = true
        XCTAssertEqual(PDFDocument(data: PDFCreate.blank(setup))?.page(at: 0)?.bounds(for: .mediaBox).width ?? 0, 841.89, accuracy: 0.5)
        XCTAssertEqual(PaperSize.usual(region: "US"), .letter)
        XCTAssertEqual(PaperSize.usual(region: "CO"), .letter)
        XCTAssertEqual(PaperSize.usual(region: "DE"), .a4)
        var info = DocumentInfo(title: "Plan", producer: "Test Producer")
        info.author = "Writer"
        let named = try XCTUnwrap(PDFDocument(data: PDFCreate.blank(info: info)))
        XCTAssertEqual(named.documentAttributes?[PDFDocumentAttribute.titleAttribute] as? String, "Plan")
        XCTAssertEqual(named.documentAttributes?[PDFDocumentAttribute.authorAttribute] as? String, "Writer")
    }

    func testImagesSizedByResolutionJPEGKeptAndBadFilesListed() throws {
        let inputs = [PDFCreate.ImageInput(name: "a.png", data: CreateSamples.picture(144, 72, dpi: 144)),
                      PDFCreate.ImageInput(name: "b.jpg", data: CreateSamples.picture(100, 50, type: .jpeg)),
                      PDFCreate.ImageInput(name: "broken.png", data: Data("nope".utf8)),
                      PDFCreate.ImageInput(name: "scan.tif", data: CreateSamples.picture(30, 40, type: .tiff, frames: 2))]
        let r = try PDFCreate.images(inputs)
        XCTAssertEqual(r.failed, ["broken.png"])
        let doc = try XCTUnwrap(PDFDocument(data: r.data))
        XCTAssertEqual(doc.pageCount, 4, "every page of a multi-page TIFF")
        XCTAssertEqual(doc.page(at: 0)!.bounds(for: .mediaBox).size, CGSize(width: 72, height: 36), "144 ppi → half size")
        XCTAssertEqual(doc.page(at: 1)!.bounds(for: .mediaBox).size, CGSize(width: 100, height: 50))
        XCTAssertTrue(String(decoding: r.data, as: UTF8.self).contains("DCTDecode"), "the JPEG goes in as it is")
        XCTAssertThrowsError(try PDFCreate.images([inputs[2]]))
    }

    func testImagesOnPaperInAGridWithLabelsAndBookmarks() throws {
        var l = PDFCreate.ImageLayout()
        l.sizing = .paper; l.setup = PageSetup(paper: .a4); l.columns = 2; l.rows = 1
        l.label = "{n}: {name}"; l.bookmarks = true
        let inputs = (1...3).map { PDFCreate.ImageInput(name: "photo\($0).png", data: CreateSamples.picture(400, 300)) }
        let doc = try XCTUnwrap(PDFDocument(data: try PDFCreate.images(inputs, layout: l).data))
        XCTAssertEqual(doc.pageCount, 2)
        XCTAssertTrue(doc.page(at: 0)!.string?.contains("1: photo1") == true && doc.page(at: 0)!.string?.contains("2: photo2") == true)
        XCTAssertEqual(doc.outlineRoot?.numberOfChildren, 3)
        XCTAssertEqual(doc.outlineRoot?.child(at: 2)?.label, "3: photo3")
        XCTAssertEqual(doc.outlineRoot?.child(at: 2)?.destination?.page, doc.page(at: 1))
        // One picture per paper page turns the page for wide pictures.
        l.columns = 1; l.label = nil; l.bookmarks = false
        let one = try XCTUnwrap(PDFDocument(data: try PDFCreate.images([inputs[0]], layout: l).data))
        XCTAssertGreaterThan(one.page(at: 0)!.bounds(for: .mediaBox).width, one.page(at: 0)!.bounds(for: .mediaBox).height)
    }

    func testTextDecodingParagraphRulesAndColumns() throws {
        XCTAssertEqual(PDFCreate.decodeText(Data([0xFF, 0xFE]) + "héllo".data(using: .utf16LittleEndian)!), "héllo")
        XCTAssertEqual(PDFCreate.decodeText(Data([0x63, 0x61, 0x66, 0xE9])), "café", "Windows Latin 1 when not UTF-8")
        XCTAssertEqual(PDFCreate.decodeText(Data("naïve".utf8)), "naïve")
        let prose = (1...3).map { _ in "This line of prose is long enough to be wrapped by the converter\nand it carries on here." }.joined(separator: "\n\n")
        XCTAssertEqual(PDFCreate.styledText(prose).string.components(separatedBy: "\n").count, 3, "auto joins the lines of a paragraph")
        var keep = PDFCreate.TextOptions(); keep.rule = .eachNewline
        XCTAssertEqual(PDFCreate.styledText(prose, options: keep).string.components(separatedBy: "\n").count, 8)
        let long = (1...400).map { "Line \($0) of the log file" }.joined(separator: "\n")
        var l = PDFCreate.TextLayout(); l.setup = PageSetup(paper: .a4)
        let one = try XCTUnwrap(PDFDocument(data: PDFCreate.text(long, layout: l)))
        l.columns = 2; l.divider = true
        let two = try XCTUnwrap(PDFDocument(data: PDFCreate.text(long, layout: l)))
        XCTAssertGreaterThan(one.pageCount, 1)
        XCTAssertLessThan(two.pageCount, one.pageCount, "two columns hold more per page")
        XCTAssertTrue(two.string?.contains("Line 400 of the log file") == true)
    }

    func testCSVParsingAndTableWithRepeatedHeader() throws {
        XCTAssertEqual(PDFCreate.parseCSV("a;b;c\n1;\"x;y\";\"say \"\"hi\"\"\"\n"), [["a", "b", "c"], ["1", "x;y", "say \"hi\""]])
        XCTAssertEqual(PDFCreate.parseCSV("name,note\r\nAnn,\"two\nlines\"\r\n"), [["name", "note"], ["Ann", "two\nlines"]])
        let rows = ["Region,Total,Comment"] + (1...120).map { "Region \($0),\($0 * 100),Fine" }
        let doc = try XCTUnwrap(PDFDocument(data: try PDFCreate.csv(rows.joined(separator: "\n"), setup: PageSetup(paper: .a4))))
        XCTAssertGreaterThan(doc.pageCount, 1)
        XCTAssertTrue(doc.page(at: 1)!.string!.hasPrefix("Region") && doc.page(at: 1)!.string!.contains("Total"), "the header repeats")
        XCTAssertTrue(doc.string!.contains("Region 120"))
        XCTAssertThrowsError(try PDFCreate.csv(""))
    }

    func testMarkdownToHTML() {
        let md = """
        # Title

        Some *emphasis*, **strong**, ~~gone~~, `code <b>` and a [link](https://example.com "Ex").
        Visit https://example.org now.

        - one
        - two
            - nested
        - [x] done

        3. three
        4. four

        > quoted **text**

        | Left | Right |
        |:-----|------:|
        | a    | 1     |

        ![logo](https://example.com/logo.png) ![local](pic.png)

        Note[^1].

        [^1]: The footnote.

        ```swift
        let x = 1 < 2
        ```

        <script>alert(1)</script><div onclick="x()">raw</div>
        """
        let h = Markdown.html(md)
        XCTAssertTrue(h.contains("<h1 id=\"title\">Title</h1>"), h)
        XCTAssertTrue(h.contains("<em>emphasis</em>") && h.contains("<strong>strong</strong>") && h.contains("<del>gone</del>"))
        XCTAssertTrue(h.contains("<code>code &lt;b&gt;</code>"))
        XCTAssertTrue(h.contains("<a href=\"https://example.com\" title=\"Ex\">link</a>"))
        XCTAssertTrue(h.contains("<a href=\"https://example.org\">https://example.org</a>"))
        XCTAssertTrue(h.contains("<ul>\n<li>one</li>\n<li>two\n<ul>\n<li>nested</li>\n</ul></li>\n<li>\u{2611} done</li>\n</ul>"), h)
        XCTAssertTrue(h.contains("<ol start=\"3\">"))
        XCTAssertTrue(h.contains("<blockquote>\n<p>quoted <strong>text</strong></p>\n</blockquote>"))
        XCTAssertTrue(h.contains("<th style=\"text-align:left\">Left</th><th style=\"text-align:right\">Right</th>"))
        XCTAssertTrue(h.contains("[logo]") && !h.contains("logo.png"), "remote pictures are off by default")
        XCTAssertTrue(h.contains("<img src=\"pic.png\" alt=\"local\">"))
        XCTAssertTrue(h.contains("<sup id=\"fnref-1\"><a href=\"#fn-1\">1</a></sup>") && h.contains("<li id=\"fn-1\">The footnote."))
        XCTAssertTrue(h.contains("<pre><code class=\"language-swift\">let x = 1 &lt; 2</code></pre>"))
        var o = Markdown.Options(); o.allowRemoteContent = true
        XCTAssertTrue(Markdown.html(md, options: o).contains("<img src=\"https://example.com/logo.png\""))
        let doc = Markdown.document(md)
        XCTAssertFalse(doc.contains("<script") || doc.contains("onclick"), "scripts and handlers are removed")
        XCTAssertTrue(doc.contains("<title>Title</title>"))
    }

    func testSanitizerBlocksRemoteContent() {
        let h = "<link rel=stylesheet href=\"https://x.test/a.css\"><img src=\"http://x.test/a.png\"><img src='b.png'><a href=\"javascript:evil()\">x</a><style>@import url(https://x.test/b.css); body{background:url('http://x.test/c.png')}</style>"
        let c = Sanitizer.clean(h, allowRemote: false)
        XCTAssertFalse(c.contains("x.test"), c)
        XCTAssertTrue(c.contains("<img src='b.png'>"))
        XCTAssertFalse(c.contains("javascript:"))
        XCTAssertTrue(Sanitizer.clean(h, allowRemote: true).contains("http://x.test/a.png"))
    }

    func testMarkdownAndHTMLToPDFWithBookmarksLinksAndPageBreaks() throws {
        let md = "# First\n\nText with a [link](https://example.com).\n\n## Detail\n\nMore.\n\n<div style=\"page-break-after: always\"></div>\n\n# Second\n\nEnd."
        let doc = try XCTUnwrap(PDFDocument(data: try PDFCreate.markdown(md)))
        XCTAssertEqual(doc.pageCount, 2, "the page break starts a new page")
        XCTAssertTrue(doc.page(at: 1)!.string!.contains("Second"))
        XCTAssertEqual(doc.outlineRoot?.numberOfChildren, 2)
        XCTAssertEqual(doc.outlineRoot?.child(at: 0)?.label, "First")
        XCTAssertEqual(doc.outlineRoot?.child(at: 0)?.child(at: 0)?.label, "Detail")
        XCTAssertEqual(doc.outlineRoot?.child(at: 1)?.destination?.page, doc.page(at: 1))
        let link = doc.page(at: 0)!.annotations.first { $0.type == "Link" }
        XCTAssertTrue(link?.url?.absoluteString.hasPrefix("https://example.com") == true)
        XCTAssertEqual(doc.documentAttributes?[PDFDocumentAttribute.titleAttribute] as? String, "First")
        let html = try XCTUnwrap(PDFDocument(data: try PDFCreate.html("<html><head><title>Caf&eacute;</title></head><body><h1>Hi</h1><table border=1><tr><td>A</td><td>B</td></tr></table></body></html>")))
        XCTAssertTrue(html.string!.contains("Hi") && html.string!.contains("A"))
        XCTAssertEqual(html.documentAttributes?[PDFDocumentAttribute.titleAttribute] as? String, "Café")
    }

    func testEmailMessageParsingAndPDF() throws {
        let m = try MailMessage.parse(CreateSamples.eml())
        XCTAssertEqual(m.header("From"), "José Pérez <jose@example.com>")
        XCTAssertEqual(m.subject, "Café menu for Friday")
        XCTAssertTrue(m.html?.contains("café at noon") == true)
        XCTAssertEqual(m.attachments.map(\.name), ["attachment-1", "résumé.txt"])
        XCTAssertEqual(m.attachments[0].contentID, "logo1"); XCTAssertTrue(m.attachments[0].inline)
        XCTAssertEqual(m.attachments[1].data, Data("the notes".utf8))
        let page = m.htmlDocument()
        XCTAssertTrue(page.contains("data:image/png;base64,"), "pictures referred to by cid: show in place")
        XCTAssertFalse(page.contains("<script") || page.contains("onclick"))
        XCTAssertTrue(page.contains("résumé.txt (") && !page.contains("attachment-1 ("), "only real attachments are listed")
        let pdf = try PDFCreate.email(CreateSamples.eml())
        let doc = try XCTUnwrap(PDFDocument(data: pdf))
        XCTAssertTrue(doc.string!.contains("Café menu for Friday") && doc.string!.contains("Hello team"))
        let att = CatalogReader.attachments(doc.documentRef!, withData: true)
        XCTAssertEqual(att.map(\.name), ["résumé.txt"])
        XCTAssertEqual(att.first?.data, Data("the notes".utf8))
        XCTAssertThrowsError(try PDFCreate.email(Data("just text".utf8)))
        // Apple Mail's .emlx: the length line comes first.
        let emlx = Data("\(CreateSamples.eml().count)\n".utf8) + CreateSamples.eml() + Data("<?xml plist?>".utf8)
        XCTAssertEqual(try MailMessage.parse(emlx).subject, "Café menu for Friday")
    }

    func testEPUBBackToPDF() throws {
        let epub = try PDFExport.epub(FlowSamples.twoPages())
        let book = try EPUBReader.read(epub)
        XCTAssertEqual(book.chapters.count, 2)
        XCTAssertTrue(book.html.contains("Getting Started") && book.html.contains("Next Steps"))
        let doc = try XCTUnwrap(PDFDocument(data: try PDFCreate.epub(epub)))
        XCTAssertGreaterThanOrEqual(doc.pageCount, 2, "each chapter starts a new page")
        XCTAssertThrowsError(try EPUBReader.read(ZipArchive.archive([ZipArchive.Entry("x.txt", "x")])))
    }

    func testSVGZipAttachmentsAndKinds() throws {
        let svg = "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"200\" height=\"100\"><rect width=\"200\" height=\"100\" fill=\"red\"/><text x=\"10\" y=\"50\">Hi</text></svg>"
        let page = try XCTUnwrap(PDFDocument(data: try PDFCreate.svg(Data(svg.utf8))))
        XCTAssertEqual(page.page(at: 0)!.bounds(for: .mediaBox).size, CGSize(width: 200, height: 100))
        let zip = ZipArchive.archive([ZipArchive.Entry("docs/a.txt", "alpha text"), ZipArchive.Entry("b.md", "# Bee"), ZipArchive.Entry("c.docx", "x"),
                                      ZipArchive.Entry("__MACOSX/._a.txt", "junk")])
        let made = try PDFCreate.convert(name: "bundle.zip", data: zip)
        XCTAssertEqual(made.map(\.name), ["a.pdf", "b.pdf"])
        let blank = PDFCreate.blank()
        let withFile = try PDFCreate.attach([PDFComposer.NewAttachment(name: "source.docx", data: Data("src".utf8), mimeType: "application/vnd.openxmlformats-officedocument.wordprocessingml.document", relationship: "Source")], to: blank, producer: "P")
        let doc = try XCTUnwrap(PDFDocument(data: withFile))
        XCTAssertEqual(CatalogReader.attachments(doc.documentRef!, withData: true).first?.data, Data("src".utf8))
        let f = try PDFFile(data: withFile)
        XCTAssertEqual(f.resolve(f.catalog["AF"]).arrayValue?.count, 1)
        XCTAssertEqual(PDFCreate.kind(forExtension: "DOCX"), .office)
        XCTAssertEqual(PDFCreate.kind(forExtension: "heic"), .image)
        XCTAssertEqual(PDFCreate.kind(forExtension: "eml"), .email)
        XCTAssertEqual(PDFCreate.kind(forExtension: "exe"), .unsupported)
        XCTAssertThrowsError(try PDFCreate.convert(name: "a.exe", data: Data()))
        XCTAssertThrowsError(try PDFCreate.convert(name: "a.msg", data: Data()))
    }
}
