import XCTest
import CoreGraphics
import CoreText
import PDFKit
@testable import PDFToolboxCore

/// The OCR workspace (M18): layout analysis, reading order, areas read upright and put back in place, tables,
/// corrected text, the searchable PDF, adding pages, projects and setup files.
final class OCRWorkspaceTests: XCTestCase {
    /// A page picture (grey, 1200 × 1600) with two columns of text under a heading, and a dark box as a picture.
    func twoColumnPage() -> CGImage {
        let w = 1200, h = 1600
        let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)!
        ctx.setFillColor(gray: 1, alpha: 1); ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        func draw(_ s: String, _ x: CGFloat, _ y: CGFloat, _ size: CGFloat) {
            ctx.textPosition = CGPoint(x: x, y: y)
            CTLineDraw(CTLineCreateWithAttributedString(NSAttributedString(string: s, attributes: [.font: CTFontCreateWithName("Helvetica" as CFString, size, nil)])), ctx)
        }
        draw("Annual Report Heading", 100, 1450, 70)
        for (k, t) in ["Left column first", "line of the left", "column ends here"].enumerated() { draw(t, 80, 1250 - CGFloat(k) * 60, 40) }
        for (k, t) in ["Right column text", "goes on down", "to its end"].enumerated() { draw(t, 680, 1250 - CGFloat(k) * 60, 40) }
        ctx.setFillColor(gray: 0.2, alpha: 1); ctx.fill(CGRect(x: 150, y: 200, width: 900, height: 500))
        return ctx.makeImage()!
    }

    func testBlocksJoinLinesOfAParagraph() {
        let lines = [CGRect(x: 0.1, y: 0.80, width: 0.3, height: 0.02), CGRect(x: 0.1, y: 0.77, width: 0.32, height: 0.02),
                     CGRect(x: 0.6, y: 0.80, width: 0.3, height: 0.02), CGRect(x: 0.1, y: 0.40, width: 0.3, height: 0.02)]
        let b = OCRWorkspace.blocks(lines)
        XCTAssertEqual(b.count, 3, "two lines one under the other join; a line far below and one beside stay apart: \(b)")
    }

    func testReadingOrderTakesColumnsInTurn() {
        let heading = OCRArea(kind: .text, rect: CGRect(x: 0.05, y: 0.9, width: 0.9, height: 0.05))
        let l1 = OCRArea(kind: .text, rect: CGRect(x: 0.05, y: 0.6, width: 0.4, height: 0.2))
        let l2 = OCRArea(kind: .text, rect: CGRect(x: 0.05, y: 0.3, width: 0.4, height: 0.2))
        let r1 = OCRArea(kind: .text, rect: CGRect(x: 0.55, y: 0.6, width: 0.4, height: 0.2))
        let r2 = OCRArea(kind: .text, rect: CGRect(x: 0.55, y: 0.3, width: 0.4, height: 0.2))
        let o = OCRWorkspace.readingOrder([r2, l2, heading, r1, l1])
        XCTAssertEqual(o.map(\.id), [heading.id, l1.id, l2.id, r1.id, r2.id])
        let rtl = OCRWorkspace.readingOrder([r2, l2, heading, r1, l1], rightToLeft: true)
        XCTAssertEqual(rtl.map(\.id), [heading.id, r1.id, r2.id, l1.id, l2.id], "right-to-left languages start with the right column")
    }

    func testAnalyseFindsTextBlocksAndAPicture() throws {
        let (areas, warnings) = OCRWorkspace.analyse(twoColumnPage())
        let text = areas.filter { $0.kind == .text }
        XCTAssertGreaterThanOrEqual(text.count, 3, "heading and two columns: \(areas.map { ($0.kind, $0.rect) })")
        XCTAssertTrue(areas.contains { $0.kind == .picture && $0.rect.width > 0.5 }, "the dark box is a picture")
        XCTAssertTrue(warnings.isEmpty, "\(warnings)")
        // The heading comes first, then the left column before the right one.
        let first = try XCTUnwrap(text.first)
        XCTAssertGreaterThan(first.rect.minY, 0.85)
        let lefts = text.filter { $0.rect.maxX < 0.5 }, rights = text.filter { $0.rect.minX > 0.5 }
        if let l = lefts.first, let r = rights.first { XCTAssertLessThan(areas.firstIndex { $0.id == l.id }!, areas.firstIndex { $0.id == r.id }!) }
    }

    func testRecogniseMapsWordsBackIntoTheArea() {
        let page = twoColumnPage()
        var a = OCRArea(kind: .text, rect: CGRect(x: 0.5, y: 0.5, width: 0.4, height: 0.2))
        let word = OCRWord(text: "Word", quad: [CGPoint(x: 0, y: 0), CGPoint(x: 0.5, y: 0), CGPoint(x: 0.5, y: 0.5), CGPoint(x: 0, y: 0.5)], confidence: 0.2)
        let e = FixedEngine(lines: [OCRLine(words: [word])])
        var asked: [String] = []
        a.languages = ["de-DE"]
        let (out, warnings) = OCRWorkspace.recognise(page, areas: [a], languages: ["en-US"]) { l in asked = l; return (e, l) }
        XCTAssertEqual(asked, ["de-DE"], "an area's own languages win")
        let q = out[0].lines[0].words[0].quad
        XCTAssertEqual(q[0].x, 0.5, accuracy: 1e-9); XCTAssertEqual(q[0].y, 0.5, accuracy: 1e-9)
        XCTAssertEqual(q[2].x, 0.7, accuracy: 1e-9); XCTAssertEqual(q[2].y, 0.6, accuracy: 1e-9)
        XCTAssertEqual(out[0].text, "Word")
        XCTAssertTrue(warnings.contains { $0.contains("doubtful") }, "\(warnings)")
        // Turned text: a point at the upright crop's bottom left is at the area's top left when the text runs up.
        XCTAssertEqual(OCRWorkspace.back(CGPoint(x: 0, y: 0), rotation: 90, area: CGRect(x: 0, y: 0, width: 1, height: 1)), CGPoint(x: 0, y: 1))
        XCTAssertEqual(OCRWorkspace.back(CGPoint(x: 0, y: 0), rotation: 180, area: CGRect(x: 0, y: 0, width: 1, height: 1)), CGPoint(x: 1, y: 1))
        // Edited areas are kept unless asked.
        var edited = out[0]; edited.edited = true; edited.text = "Mine"
        XCTAssertEqual(OCRWorkspace.recognise(page, areas: [edited], languages: [], engine: { l in (e, l) }).areas[0].text, "Mine")
    }

    func testTableTextHasCellsAndRows() {
        func w(_ t: String, _ x: CGFloat, _ y: CGFloat) -> OCRWord {
            OCRWord(text: t, quad: [CGPoint(x: x, y: y), CGPoint(x: x + 0.05, y: y), CGPoint(x: x + 0.05, y: y + 0.02), CGPoint(x: x, y: y + 0.02)], confidence: 1)
        }
        let lines = [OCRLine(words: [w("Name", 0.1, 0.9), w("Amount", 0.5, 0.9)]), OCRLine(words: [w("Tea", 0.1, 0.85), w("12", 0.5, 0.85)])]
        XCTAssertEqual(OCRWorkspace.tableText(lines), "Name\tAmount\nTea\t12")
    }

    func testCorrectedTextGoesOverTheRecognisedLines() {
        var a = OCRArea(kind: .text, rect: CGRect(x: 0.1, y: 0.5, width: 0.5, height: 0.1))
        a.lines = [OCRTests.hello]
        let b = OCRWorkspace.applyEditedText(a, "Hello World again")
        XCTAssertTrue(b.edited)
        XCTAssertEqual(b.lines.count, 1)
        XCTAssertEqual(b.lines[0].words.map(\.text), ["Hello", "World", "again"])
        XCTAssertEqual(b.lines[0].words[0].quad[0].x, 0.1, accuracy: 0.001, "the words start where the line did")
        let empty = OCRWorkspace.applyEditedText(OCRArea(kind: .text, rect: CGRect(x: 0, y: 0, width: 1, height: 0.2)), "one\ntwo")
        XCTAssertEqual(empty.lines.count, 2, "text for an area with nothing recognised fills it a line at a time")
    }

    func testSearchablePDFAddingPagesAndProjects() throws {
        let scan = OCRTests.scannedPDF(pages: 2)
        var project = OCRProject()
        project.pages = [OCRProjectPage(index: 0), OCRProjectPage(index: 1)]
        var a = OCRArea(kind: .text, rect: CGRect(x: 0.1, y: 0.5, width: 0.5, height: 0.05))
        a.lines = [OCRTests.hello]; a.text = "Hello Wörld"
        project.pages[1].areas = [a]; project.pages[1].recognised = true
        let out = try OCRWorkspace.searchablePDF(project, pdf: scan, producer: "T")
        let doc = try XCTUnwrap(PDFDocument(data: out))
        XCTAssertTrue(doc.page(at: 1)?.string?.contains("Hello") == true, "the recognised page has its text")
        XCTAssertTrue((doc.page(at: 0)?.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, "a page not recognised stays as it was")
        XCTAssertEqual(OCRWorkspace.text(project), "\n\u{0C}\nHello Wörld\n")
        // Adding a picture and a page of another PDF.
        let png = NSMutableData()
        let img = twoColumnPage()
        let dest = CGImageDestinationCreateWithData(png, "public.png" as CFString, 1, nil)!
        CGImageDestinationAddImage(dest, img, nil); CGImageDestinationFinalize(dest)
        let added = try OCRWorkspace.adding(to: scan, pdfs: [("other.pdf", OCRTests.scannedPDF(pages: 3), [2])], pictures: [("p.png", png as Data)], producer: "T")
        XCTAssertEqual(added.added, 2)
        XCTAssertEqual(try PDFFile(data: added.data).pageCount, 4)
        // Project folder round trip.
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("ocrproject-" + UUID().uuidString + ".gpdfocr")
        defer { try? FileManager.default.removeItem(at: folder) }
        try project.save(to: folder, pdf: scan)
        let (back, pdf) = try OCRProject.open(folder)
        XCTAssertEqual(back, project); XCTAssertEqual(pdf, scan)
        var broken = project; broken.pages.append(OCRProjectPage(index: 9))
        try broken.save(to: folder, pdf: scan)
        XCTAssertThrowsError(try OCRProject.open(folder), "pages that the document lacks are refused")
    }

    func testSetupFileAndTemplates() throws {
        var a = OCRArea(kind: .barcode, rect: CGRect(x: 0.7, y: 0.9, width: 0.2, height: 0.08)); a.text = "x"; a.lines = [OCRTests.hello]
        let t = OCRAreaTemplate(name: "Invoice", areas: [a])
        XCTAssertTrue(t.areas[0].lines.isEmpty && t.areas[0].text.isEmpty && t.areas[0].id != a.id, "a template keeps the layout only")
        let s = OCRSetupFile(languageGroups: [OCRLanguageGroup(name: "Office", languages: ["en-US", "de-DE"])], templates: [t])
        let back = try OCRSetupFile.read(try s.data())
        XCTAssertEqual(back, s)
        XCTAssertThrowsError(try OCRSetupFile.read(Data(#"{"kind":"other","languageGroups":[],"templates":[]}"#.utf8)))
    }
}
