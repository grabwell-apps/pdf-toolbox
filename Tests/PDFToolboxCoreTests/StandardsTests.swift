import XCTest
import CoreGraphics
import PDFKit
@testable import PDFToolboxCore

enum StandardSamples {
    /// One 400 × 400 page with the content and resources given, written by hand so device colours stay device colours.
    static func page(_ content: String, resources: String = "<< >>", catalog: String = "", objects: [String] = []) -> Data {
        var m = MiniPDF()
        let cat = m.reserve(), pages = m.reserve()
        for o in objects { m.add(o) }   // numbers 3, 4… for the caller's resources
        let c = m.add(MiniPDF.stream(content))
        let pg = m.add("<< /Type /Page /Parent \(pages) 0 R /MediaBox [0 0 400 400] /Resources \(resources) /Contents \(c) 0 R >>")
        m.set(pages, "<< /Type /Pages /Kids [\(pg) 0 R] /Count 1 >>")
        m.set(cat, "<< /Type /Catalog /Pages \(pages) 0 R \(catalog) >>")
        return m.data(root: cat)
    }
    static let colours = "1 0 0 rg 10 10 100 100 re f 0 0 1 0 k 200 200 50 50 re f 0.5 g 0.1 w 0 0 m 300 300 l S"
    static var transparent: Data { page("/GS1 gs 0 0 1 rg 50 50 200 200 re f", resources: "<< /ExtGState << /GS1 << /Type /ExtGState /ca 0.5 >> >> >>") }
    static var unembeddedText: Data {
        page("BT /F1 24 Tf 40 300 Td (Hello archive) Tj ET", resources: "<< /Font << /F1 3 0 R >> >>",
             objects: ["<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>"])
    }
}

final class StandardsTests: XCTestCase {
    let producer = "Test"

    func file(_ d: Data) throws -> PDFFile { try PDFFile(data: d) }
    func assertMeets(_ r: StandardsConvert.Result, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(r.report.meets, r.report.text(), file: file, line: line)
    }

    func testPlainFileFailsPDFA() throws {
        let r = StandardsCheck.check(try file(StandardSamples.page(StandardSamples.colours)), against: .pdfa2b)
        XCTAssertFalse(r.meets)
        let codes = Set(r.issues.map(\.code))
        XCTAssertTrue(codes.contains("xmp"))
        XCTAssertTrue(codes.contains("intent"))
        XCTAssertTrue(codes.contains("id"))
    }

    func testConvertToPDFA2b() throws {
        let r = try StandardsConvert.convert(StandardSamples.page(StandardSamples.colours), options: .init(standard: .pdfa2b), producer: producer)
        assertMeets(r)
        let f = try file(r.data)
        XCTAssertEqual(StandardClaims.read(f).pdfa, "2B")
        XCTAssertEqual(f.version, "1.7")
        XCTAssertFalse(r.report.fixes.isEmpty)
        XCTAssertTrue(r.rasterised.isEmpty)
        // RGB intent; the CMYK fill gets a default colour space.
        let usage = ContentWalk.usage(f, page: 0)
        XCTAssertTrue(usage.defaultSpaces.contains("DefaultCMYK"))
    }

    func testAutomaticTargetAndCoreGraphicsFile() throws {
        let data = ConvertSamples.report()
        XCTAssertEqual(StandardsConvert.automaticTarget(try file(data)), .pdfa2b)
        let r = try StandardsConvert.convert(data, producer: producer)
        XCTAssertEqual(r.standard, .pdfa2b)
        assertMeets(r)
    }

    func testPDFA1bRasterisesTransparency() throws {
        let r = try StandardsConvert.convert(StandardSamples.transparent, options: .init(standard: .pdfa1b), producer: producer)
        XCTAssertEqual(r.rasterised, [0])
        assertMeets(r)
        XCTAssertEqual(try file(r.data).version, "1.4")
        // Without the fallback the transparency stays and the check says so.
        var o = StandardsConvert.Options(standard: .pdfa1b); o.rasteriseWhenNeeded = false
        let r2 = try StandardsConvert.convert(StandardSamples.transparent, options: o, producer: producer)
        XCTAssertTrue(r2.report.errors.contains { $0.code == "transparency" })
    }

    func testUnembeddedFontIsEmbeddedElsePicture() throws {
        let r = try StandardsConvert.convert(StandardSamples.unembeddedText, options: .init(standard: .pdfa2u), producer: producer)
        XCTAssertTrue(r.rasterised.isEmpty)
        assertMeets(r)
        XCTAssertTrue(r.report.fixes.contains { $0.contains("Arial") }, r.report.fixes.joined(separator: "\n"))
        var o = StandardsConvert.Options(standard: .pdfa2b); o.embedFonts = false
        let r2 = try StandardsConvert.convert(StandardSamples.unembeddedText, options: o, producer: producer)
        XCTAssertEqual(r2.rasterised, [0])
        assertMeets(r2)
    }

    func testFontEmbedding() throws {
        let src = try file(StandardSamples.unembeddedText)
        let missing = FontEmbedding.missing(src)
        XCTAssertEqual(missing.count, 1)
        XCTAssertEqual(missing.first?.name, "Helvetica")
        XCTAssertNotNil(missing.first?.substitute)
        let out = try FontEmbedding.embed(src, producer: producer)
        XCTAssertEqual(out.embedded.count, 1, "\(out.failed)")
        let f = try file(out.data)
        XCTAssertTrue(FontEmbedding.missing(f).isEmpty)
        // The embedded program is a font Core Graphics can read, small because unused glyphs are empty.
        let font = try XCTUnwrap(f.objectNumbers.lazy.compactMap { f.dict(.ref(PDFRef($0))) }.first { $0.name("Subtype") == "TrueType" })
        let fd = try XCTUnwrap(f.dict(font["FontDescriptor"]))
        let program = try f.streamData(try XCTUnwrap(fd["FontFile2"]))
        XCTAssertNotNil(CGDataProvider(data: program as CFData).flatMap { CGFont($0) })
        XCTAssertLessThan(program.count, 200_000)
        // Text still reads the same.
        let text = PDFDocument(data: out.data)?.string ?? ""
        XCTAssertTrue(text.contains("Hello archive"), text)
    }

    func testFontEmbeddingRefusesWhatWouldGoBlank() throws {
        let data = StandardSamples.page("BT /F1 24 Tf 40 300 Td (abc) Tj ET", resources: "<< /Font << /F1 3 0 R >> >>", objects: ["<< /Type /Font /Subtype /Type1 /BaseFont /ZapfDingbats >>"])
        let out = try FontEmbedding.embed(try file(data), producer: producer)
        XCTAssertTrue(out.embedded.isEmpty)
        XCTAssertEqual(out.failed.count, 1)
    }

    func testStandardEncodingQuotes() throws {
        let u = FontEmbedding.Encoding.unicodes(try file(StandardSamples.unembeddedText), nil, symbolic: false)
        XCTAssertEqual(u[0x27], 0x2019)
        XCTAssertEqual(u[0x41], 0x41)
        XCTAssertEqual(FontEmbedding.Encoding.unicode(forName: "eacute"), 0xE9)
        XCTAssertEqual(FontEmbedding.Encoding.unicode(forName: "uni20AC"), 0x20AC)
    }

    func testPDFX4() throws {
        let r = try StandardsConvert.convert(StandardSamples.page(StandardSamples.colours), options: .init(standard: .pdfx4), producer: producer)
        assertMeets(r)
        let f = try file(r.data)
        XCTAssertNotNil(f.box("TrimBox", page: 0))
        XCTAssertEqual(f.resolve(f.info?["Trapped"]).nameValue, "False")
        XCTAssertEqual(StandardClaims.read(f).pdfx, "PDF/X-4")
        XCTAssertFalse(ContentWalk.usage(f, page: 0).deviceRGB)
    }

    func testPDFX1aWithTransparency() throws {
        let r = try StandardsConvert.convert(StandardSamples.transparent, options: .init(standard: .pdfx1a), producer: producer)
        XCTAssertEqual(r.rasterised, [0])
        assertMeets(r)
        let f = try file(r.data)
        XCTAssertEqual(f.resolve(f.info?["GTS_PDFXVersion"]).textValue, "PDF/X-1a:2003")
    }

    func testAttachmentsMoveAutoToPDFA3() throws {
        let base = StandardSamples.page(StandardSamples.colours)
        let withFile = try PDFCreate.attach([PDFComposer.NewAttachment(name: "data.csv", data: Data("a,b\n1,2\n".utf8))], to: base, producer: producer)
        XCTAssertEqual(StandardsConvert.automaticTarget(try file(withFile)), .pdfa3b)
        let r = try StandardsConvert.convert(withFile, producer: producer)
        XCTAssertEqual(r.standard, .pdfa3b)
        assertMeets(r)
        let f = try file(r.data)
        XCTAssertNotNil(f.catalog["AF"])
        // PDF/A-1b drops it.
        let r1 = try StandardsConvert.convert(withFile, options: .init(standard: .pdfa1b), producer: producer)
        assertMeets(r1)
        XCTAssertTrue(try file(r1.data).nameTreeEntries(try file(r1.data).dict(try file(r1.data).dict(try file(r1.data).catalog["Names"])?["EmbeddedFiles"])).isEmpty)
    }

    func testPDFA4() throws {
        let r = try StandardsConvert.convert(StandardSamples.page(StandardSamples.colours), options: .init(standard: .pdfa4), producer: producer)
        assertMeets(r)
        XCTAssertEqual(try file(r.data).version, "2.0")
    }

    func testScriptsAndActionsRemoved() throws {
        let data = StandardSamples.page(StandardSamples.colours, catalog: "/OpenAction << /S /JavaScript /JS (app.alert\\(1\\)) >> /AA << /WC << /S /JavaScript /JS (1) >> >>")
        XCTAssertTrue(StandardsCheck.check(try file(data), against: .pdfa2b).issues.contains { $0.code == "javascript" || $0.code == "aa" })
        let r = try StandardsConvert.convert(data, options: .init(standard: .pdfa2b), producer: producer)
        assertMeets(r)
        let f = try file(r.data)
        XCTAssertNil(f.catalog["OpenAction"]); XCTAssertNil(f.catalog["AA"])
    }

    func testRemoveClaims() throws {
        let r = try StandardsConvert.convert(StandardSamples.page(StandardSamples.colours), options: .init(standard: .pdfx4), producer: producer)
        let cleared = try StandardsConvert.removeClaims(try file(r.data), producer: producer)
        let f = try file(cleared)
        XCTAssertTrue(StandardClaims.read(f).isEmpty, StandardClaims.read(f).summary)
        XCTAssertNotNil(f.catalog["OutputIntents"])
    }

    func testSetVersion() throws {
        let (d, warnings) = try StandardsConvert.setVersion(try file(StandardSamples.transparent), to: "1.3", producer: producer)
        XCTAssertEqual(try file(d).version, "1.3")
        XCTAssertEqual(warnings.count, 1)
    }

    func testColourConversionToGreyAndCMYK() throws {
        let src = try file(StandardSamples.page(StandardSamples.colours))
        let grey = try ColourConversion.convert(src, to: .grey, producer: producer)
        let gu = ContentWalk.usage(try file(grey.data), page: 0)
        XCTAssertFalse(gu.deviceRGB); XCTAssertFalse(gu.deviceCMYK); XCTAssertTrue(gu.deviceGray)
        let cmyk = try ColourConversion.convert(src, to: .cmyk, producer: producer)
        let cu = ContentWalk.usage(try file(cmyk.data), page: 0)
        XCTAssertFalse(cu.deviceRGB); XCTAssertTrue(cu.deviceCMYK)
    }

    func testHairlines() throws {
        let src = try file(StandardSamples.page(StandardSamples.colours))
        XCTAssertEqual(ContentWalk.usage(src, page: 0).hairlines, 1)
        let (d, changed) = try Hairlines.fix(src, producer: producer)
        XCTAssertEqual(changed, 1)
        let u = ContentWalk.usage(try file(d), page: 0)
        XCTAssertEqual(u.hairlines, 0)
        XCTAssertEqual(u.thinnestLine ?? 0, 0.25, accuracy: 0.001)
    }

    func testPrintCheck() throws {
        let issues = StandardsCheck.printCheck(try file(StandardSamples.page(StandardSamples.colours)))
        XCTAssertFalse(issues.isEmpty)
    }

    func testReportFormats() throws {
        let r = try StandardsConvert.convert(StandardSamples.page(StandardSamples.colours), options: .init(standard: .pdfa2b), producer: producer)
        XCTAssertTrue(r.report.text().contains("PDF/A-2b"))
        XCTAssertTrue(r.report.html().contains("<"))
        XCTAssertTrue(r.report.xml().hasPrefix("<?xml"))
    }
}
