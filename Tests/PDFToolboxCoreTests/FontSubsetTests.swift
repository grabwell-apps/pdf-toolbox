import XCTest
import CoreText
import CoreGraphics
@testable import PDFToolboxCore

final class FontSubsetTests: XCTestCase {
    static let fontPath = "/System/Library/Fonts/Supplemental/Arial.ttf"

    /// One page showing `text` in the whole embedded font as a Type 0 / Identity-H font; optionally also listed as a
    /// form-field default font.
    static func pdf(text: String, inFormDefaults: Bool = false) throws -> Data {
        let fontData = try Data(contentsOf: URL(fileURLWithPath: fontPath))
        let ct = CTFontCreateWithName("ArialMT" as CFString, 24, nil)
        let chars = Array(text.utf16)
        var glyphs = [CGGlyph](repeating: 0, count: chars.count)
        XCTAssertTrue(CTFontGetGlyphsForCharacters(ct, chars, &glyphs, chars.count))
        let hex = glyphs.map { String(format: "%04X", $0) }.joined()
        var m = MiniPDF()
        let cat = m.reserve(), pages = m.reserve()
        let ff = m.add(MiniPDF.stream(fontData.map { String(format: "%02x", $0) }.joined() + ">", extra: "/Filter /ASCIIHexDecode /Length1 \(fontData.count)"))
        let fd = m.add("<< /Type /FontDescriptor /FontName /ArialMT /Flags 32 /FontBBox [-665 -325 2000 1006] /ItalicAngle 0 /Ascent 905 /Descent -212 /CapHeight 716 /StemV 80 /FontFile2 \(ff) 0 R >>")
        let cid = m.add("<< /Type /Font /Subtype /CIDFontType2 /BaseFont /ArialMT /CIDSystemInfo << /Registry (Adobe) /Ordering (Identity) /Supplement 0 >> /FontDescriptor \(fd) 0 R /DW 600 /CIDToGIDMap /Identity >>")
        let font = m.add("<< /Type /Font /Subtype /Type0 /BaseFont /ArialMT /Encoding /Identity-H /DescendantFonts [\(cid) 0 R] >>")
        let content = m.add(MiniPDF.stream("BT /F1 24 Tf 40 700 Td <\(hex)> Tj ET"))
        let page = m.add("<< /Type /Page /Parent \(pages) 0 R /MediaBox [0 0 400 800] /Contents \(content) 0 R /Resources << /Font << /F1 \(font) 0 R >> >> >>")
        m.set(pages, "<< /Type /Pages /Kids [\(page) 0 R] /Count 1 >>")
        let acro = inFormDefaults ? " /AcroForm << /Fields [] /DR << /Font << /Helv \(font) 0 R >> >> >>" : ""
        m.set(cat, "<< /Type /Catalog /Pages \(pages) 0 R\(acro) >>")
        return m.data(root: cat)
    }

    static func render(_ data: Data) -> [UInt8] {
        let doc = CGPDFDocument(CGDataProvider(data: data as CFData)!)!
        let w = 400, h = 800
        let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0)!
        ctx.setFillColor(gray: 1, alpha: 1); ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        ctx.drawPDFPage(doc.page(at: 1)!)
        return Array(UnsafeBufferPointer(start: ctx.data!.bindMemory(to: UInt8.self, capacity: w * h), count: w * h))
    }

    func testEmbeddedFontIsSubset() throws {
        try XCTSkipUnless(FileManager.default.fileExists(atPath: Self.fontPath))
        let src = try Self.pdf(text: "Hello, subset fonts!")
        let f = try PDFFile(data: src)
        var o = PDFOptimizer.Options(preset: .lossless)
        let (out, report) = try PDFOptimizer.optimize(f, data: src, options: o, producer: "test")
        XCTAssertEqual(report.fontsSubset, 1)
        XCTAssertLessThan(out.count, src.count / 4, "a whole font becomes a small one")
        XCTAssertEqual(Self.render(src), Self.render(out), "the page looks exactly the same")
        // The subset is still a font macOS loads.
        let g = try PDFFile(data: out)
        let ffRef = try XCTUnwrap(g.objectNumbers.first { if case .stream(let d, _) = g.object(PDFRef($0)) { return d["Length1"] != nil }; return false })
        let sub = try g.streamData(ref: PDFRef(ffRef))
        XCTAssertNotNil(CTFontManagerCreateFontDescriptorFromData(sub as CFData))
        XCTAssertNil(TrueTypeFont.tables(sub)?["GSUB"])
        // Off: the font stays whole.
        o.subsetFonts = false
        XCTAssertEqual(try PDFOptimizer.optimize(f, data: src, options: o, producer: "test").report.fontsSubset, 0)
    }

    func testFormDefaultFontsStayWhole() throws {
        try XCTSkipUnless(FileManager.default.fileExists(atPath: Self.fontPath))
        let src = try Self.pdf(text: "Fill me", inFormDefaults: true)
        let (_, report) = try PDFOptimizer.optimize(try PDFFile(data: src), data: src, options: PDFOptimizer.Options(preset: .lossless), producer: "test")
        XCTAssertEqual(report.fontsSubset, 0, "a font fields type with keeps every glyph")
    }

    func testGlyphZeroAndNumbersStay() throws {
        try XCTSkipUnless(FileManager.default.fileExists(atPath: Self.fontPath))
        let data = try Data(contentsOf: URL(fileURLWithPath: Self.fontPath))
        let sub = try XCTUnwrap(TrueTypeFont.subset(data, keep: [36]))
        let t = try XCTUnwrap(TrueTypeFont.tables(sub)), orig = try XCTUnwrap(TrueTypeFont.tables(data))
        XCTAssertEqual(TrueTypeFont.u16(t["maxp"]!, 4), TrueTypeFont.u16(orig["maxp"]!, 4), "glyph count unchanged")
        XCTAssertEqual(t["hmtx"], orig["hmtx"], "widths unchanged")
        XCTAssertLessThan(t["glyf"]!.count, 2000)
    }
}
