import XCTest
import CoreGraphics
import PDFKit
@testable import PDFToolboxCore

final class PageEffectsTests: XCTestCase {
    let producer = "Test"

    /// A text page (Core Graphics, embedded font) with a sticky note and a link.
    func annotated() throws -> Data {
        let base = ConvertSamples.report()
        let doc = try XCTUnwrap(PDFDocument(data: base))
        let page = try XCTUnwrap(doc.page(at: 0))
        let note = PDFAnnotation(bounds: CGRect(x: 20, y: 20, width: 20, height: 20), forType: .text, withProperties: nil)
        note.contents = "Check"
        page.addAnnotation(note)
        let link = PDFAnnotation(bounds: CGRect(x: 100, y: 20, width: 80, height: 20), forType: .link, withProperties: nil)
        link.url = URL(string: "https://example.com")
        page.addAnnotation(link)
        return try XCTUnwrap(doc.dataRepresentation())
    }
    func kinds(_ d: Data) throws -> [String] {
        let f = try PDFFile(data: d)
        return (f.array(f.pages[0].dict["Annots"]) ?? []).compactMap { f.dict($0)?.name("Subtype") }.sorted()
    }
    func text(_ d: Data) -> String { PDFDocument(data: d)?.string ?? "" }
    func pixel(_ d: Data, x: Double, y: Double) throws -> (Double, Double, Double) {
        let f = try PDFFile(data: d)
        let doc = try XCTUnwrap(PDFDocument(data: d))
        let img = try XCTUnwrap(PagePicture.render(doc, page: 0, box: f.cropBox(0), dpi: 36, colour: .colour, annotations: false))
        let ctx = CGContext(data: nil, width: img.width, height: img.height, bitsPerComponent: 8, bytesPerRow: img.width * 4,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        ctx.draw(img, in: CGRect(x: 0, y: 0, width: img.width, height: img.height))
        let p = ctx.data!.assumingMemoryBound(to: UInt8.self)
        let px = Int(x * Double(img.width)), py = Int((1 - y) * Double(img.height))   // memory rows run top-down
        let o = (min(img.height - 1, py) * img.width + min(img.width - 1, px)) * 4
        return (Double(p[o]) / 255, Double(p[o + 1]) / 255, Double(p[o + 2]) / 255)
    }

    func testRasteriseKeepsCommentsOrBurnsThemIn() throws {
        let src = try annotated()
        XCTAssertFalse(text(src).isEmpty)
        let kept = try Rasterise.apply(try PDFFile(data: src), producer: producer)
        XCTAssertTrue(kept.failed.isEmpty)
        XCTAssertTrue(text(kept.data).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        XCTAssertEqual(try kinds(kept.data), ["Link", "Text"])
        var o = Rasterise.Options(); o.annotations = .burnIn; o.colour = .blackAndWhite; o.compression = .lossless
        let burnt = try Rasterise.apply(try PDFFile(data: src), options: o, producer: producer)
        XCTAssertEqual(try kinds(burnt.data), ["Link"])
        let f = try PDFFile(data: burnt.data)
        let img = try XCTUnwrap(f.dict(f.dict(f.pages[0].dict["Resources"])?["XObject"])?["GwPage"])
        guard case .stream(let d, _) = f.resolve(img) else { return XCTFail("no picture") }
        XCTAssertEqual(d.int("BitsPerComponent"), 1)
    }

    func testInvertKeepsText() throws {
        let src = ConvertSamples.report()
        let r = try Recolour.apply(try PDFFile(data: src), mode: .invert, producer: producer)
        XCTAssertTrue(text(r.data).contains(text(src).split(separator: "\n").first.map(String.init) ?? "x"))
        // Blank paper is now black.
        let corner = try pixel(r.data, x: 0.02, y: 0.02)
        XCTAssertLessThan(corner.0 + corner.1 + corner.2, 0.3)
        // Device colours inverted in the content.
        let colours = try Recolour.apply(try PDFFile(data: StandardSamples.page(StandardSamples.colours)), mode: .invert, producer: producer)
        let f = try PDFFile(data: colours.data)
        let content = String(decoding: try f.pageContent(0), as: UTF8.self)
        XCTAssertTrue(content.contains("0 1 1 rg") || content.contains("0.0 1.0 1.0 rg"), content)
    }

    func testTextOnBackground() throws {
        let src = ConvertSamples.report()
        let r = try Recolour.apply(try PDFFile(data: src), mode: .textOnBackground(text: [1, 1, 0], background: [0, 0, 0]), producer: producer)
        XCTAssertFalse(text(r.data).isEmpty)
        let content = String(decoding: try PDFFile(data: r.data).pageContent(0), as: UTF8.self)
        XCTAssertTrue(content.contains("BT"))
        XCTAssertTrue(content.range(of: #"BT\s+1(\.0+)? 1(\.0+)? 0(\.0+)? rg"#, options: .regularExpression) != nil, String(content.prefix(400)))
    }

    func testScannerEffect() throws {
        let src = ConvertSamples.report()
        var o = ScannerEffect.Options(); o.quality = .low
        let d = try ScannerEffect.apply(try PDFFile(data: src), options: o, producer: producer)
        XCTAssertEqual(PDFDocument(data: d)?.pageCount, 1)
        XCTAssertTrue(text(d).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        // Paper isn't pure white any more.
        let corner = try pixel(d, x: 0.5, y: 0.97)
        XCTAssertLessThan(corner.0, 0.999)
    }

    func testLayeredPDF() throws {
        let a = try PDFFile(data: ConvertSamples.report())
        let b = try PDFFile(data: FlowSamples.twoPages())
        let d = try LayeredPDF.make([.init(file: a, name: "Report"), .init(file: b, name: "Flow")], producer: producer)
        let f = try PDFFile(data: d)
        XCTAssertEqual(f.pageCount, 2)
        let ocgs = f.array(f.dict(f.catalog["OCProperties"])?["OCGs"]) ?? []
        XCTAssertEqual(Set(ocgs.compactMap { f.resolve(f.dict($0)?["Name"]).textValue }), ["Report", "Flow"])
        XCTAssertTrue(String(decoding: try f.pageContent(0), as: UTF8.self).contains("/OC"))
        XCTAssertNotNil(PDFDocument(data: d))
    }

    func testPrinterMarks() throws {
        let src = try PDFFile(data: StandardSamples.page(StandardSamples.colours))
        var o = PrinterMarks.Options(); o.style = .japanese
        let d = try PrinterMarks.apply(src, options: o, documentName: "Proof (1)", producer: producer)
        let f = try PDFFile(data: d)
        XCTAssertEqual(f.box("TrimBox", page: 0), [0, 0, 400, 400])
        XCTAssertEqual(f.box("BleedBox", page: 0), [-9, -9, 409, 409])
        let media = f.mediaBox(0)
        XCTAssertLessThan(media[0], -30); XCTAssertGreaterThan(media[2], 430)
        let ocgs = f.array(f.dict(f.catalog["OCProperties"])?["OCGs"]) ?? []
        XCTAssertEqual(ocgs.count, 1)
        XCTAssertTrue(text(d).contains("Proof (1)"))
    }

    func testRecreate() throws {
        let src = try annotated()
        let d = try XCTUnwrap(Repair.recreate(src, producer: producer))
        XCTAssertEqual(PDFDocument(data: d)?.pageCount, 1)
        XCTAssertFalse(text(d).isEmpty)
        XCTAssertTrue(try kinds(d).contains("Text"))
    }

    func testStructureBrowser() throws {
        let f = try PDFFile(data: ConvertSamples.report())
        let root = StructureBrowser.root(f)
        let cat = try XCTUnwrap(root.first { $0.key == "Root" })
        XCTAssertTrue(cat.summary.contains("Catalog"))
        let kids = StructureBrowser.children(f, of: cat)
        XCTAssertTrue(kids.contains { $0.key == "Pages" })
        let fonts = StructureBrowser.fonts(f)
        XCTAssertFalse(fonts.isEmpty)
        XCTAssertTrue(fonts.allSatisfy(\.embedded))
        // A stream exports both ways.
        let page = try XCTUnwrap(StructureBrowser.children(f, of: try XCTUnwrap(kids.first { $0.key == "Pages" })).first { $0.key == "Kids" })
        let first = try XCTUnwrap(StructureBrowser.children(f, of: page).first)
        let contents = try XCTUnwrap(StructureBrowser.children(f, of: first).first { $0.key == "Contents" })
        if contents.isStream {
            let raw = try StructureBrowser.streamData(f, contents.object, decoded: false)
            let plain = try StructureBrowser.streamData(f, contents.object, decoded: true)
            XCTAssertNotEqual(raw, plain)
        }
    }
}
