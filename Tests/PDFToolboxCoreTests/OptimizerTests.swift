import XCTest
import CoreGraphics
import PDFKit
@testable import PDFToolboxCore

final class OptimizerTests: XCTestCase {

    /// A W×H picture as hex (ASCIIHexDecode), so MiniPDF can carry it as text.
    static func hexImage(_ w: Int, _ h: Int, components n: Int, extra: String = "") -> String {
        var s = ""
        s.reserveCapacity(w * h * n * 2 + 2)
        let digits = Array("0123456789abcdef")
        for y in 0..<h {
            for x in 0..<w {
                for c in 0..<n {
                    let v = UInt8(truncatingIfNeeded: (x * 255 / max(1, w - 1) + y * (c + 1)) & 0xFF)
                    s.append(digits[Int(v >> 4)]); s.append(digits[Int(v & 15)])
                }
            }
        }
        s += ">"
        let cs = n == 1 ? "/DeviceGray" : "/DeviceRGB"
        return MiniPDF.stream(s, extra: "/Type /XObject /Subtype /Image /Width \(w) /Height \(h) /ColorSpace \(cs) /BitsPerComponent 8 /Filter /ASCIIHexDecode \(extra)")
    }

    /// One page that draws `Im1` at 100×100 pt and `Im2` at 50×50 pt; with an outline, a JavaScript name tree,
    /// a thumbnail and XMP metadata.
    static func samplePDF(maskOnIm1: Bool = false, colourKeyOnIm2: Bool = false) -> Data {
        var m = MiniPDF()
        let cat = m.reserve(), pages = m.reserve(), page = m.reserve()
        let content = m.add(MiniPDF.stream("q 100 0 0 100 50 50 cm /Im1 Do Q\nq 50 0 0 50 300 300 cm /Im2 Do Q\nBT /F1 12 Tf 20 20 Td (Hello) Tj ET"))
        var smask = ""
        if maskOnIm1 { let s = m.add(hexImage(400, 400, components: 1)); smask = "/SMask \(s) 0 R" }
        let im1 = m.add(hexImage(400, 400, components: 3, extra: smask))
        let im2 = m.add(hexImage(200, 200, components: 1, extra: colourKeyOnIm2 ? "/Mask [0 10]" : ""))
        let font = m.add("<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>")
        let thumb = m.add(hexImage(10, 10, components: 3))
        m.set(page, "<< /Type /Page /Parent \(pages) 0 R /MediaBox [0 0 612 792] /Contents \(content) 0 R /Thumb \(thumb) 0 R /Resources << /XObject << /Im1 \(im1) 0 R /Im2 \(im2) 0 R >> /Font << /F1 \(font) 0 R >> >> >>")
        m.set(pages, "<< /Type /Pages /Kids [\(page) 0 R] /Count 1 >>")
        let outline = m.reserve(), item = m.reserve()
        m.set(outline, "<< /Type /Outlines /First \(item) 0 R /Last \(item) 0 R /Count 1 >>")
        m.set(item, "<< /Title (Start) /Parent \(outline) 0 R /Dest [\(page) 0 R /Fit] >>")
        let js = m.add("<< /S /JavaScript /JS (app.alert\\(1\\)) >>")
        let xmp = m.add(MiniPDF.stream("<x:xmpmeta xmlns:x='adobe:ns:meta/'></x:xmpmeta>", extra: "/Type /Metadata /Subtype /XML"))
        m.set(cat, "<< /Type /Catalog /Pages \(pages) 0 R /Outlines \(outline) 0 R /Metadata \(xmp) 0 R /Names << /JavaScript << /Names [(hi) \(js) 0 R] >> >> /OpenAction \(js) 0 R >>")
        let info = m.add("<< /Title (Sample) /Author (Someone) >>")
        return m.data(root: cat, info: info)
    }

    func imageDict(_ f: PDFFile, _ name: String) -> PDFDict? {
        let res = f.dict(f.pages[0].dict["Resources"])
        return f.dict(f.dict(res?["XObject"])?[name])
    }

    func testTokenizer() {
        let ops = PDFContent.tokenize(Data("q 1 0 0 1 10 20 cm /Im1 Do Q BT [(A) -20 (B)] TJ (it's) ' ET BI /W 2 /H 1 /CS /G /BPC 8 ID \u{1}\u{2} EI 0 0 m".utf8))
        XCTAssertEqual(ops.map(\.name), ["q", "cm", "Do", "Q", "BT", "TJ", "'", "ET", "BI", "m"])
        XCTAssertEqual(ops[1].operands.compactMap(\.numberValue), [1, 0, 0, 1, 10, 20])
        XCTAssertEqual(ops[2].operands.first?.nameValue, "Im1")
        XCTAssertEqual(ops[8].operands.first?.dictValue?.int("W"), 2)
        XCTAssertEqual(ops[8].operands.last?.stringData, Data([1, 2]))
    }

    func testImageUses() throws {
        let f = try PDFFile(data: Self.samplePDF())
        let uses = PDFOptimizer.imageUses(f)
        let res = f.dict(f.pages[0].dict["Resources"])
        let im1 = try XCTUnwrap(f.dict(res?["XObject"])?["Im1"]?.refValue)
        XCTAssertEqual(uses[im1.num]?.widthPt ?? 0, 100, accuracy: 0.01)
        XCTAssertEqual(uses.count, 2)
    }

    func testFormMatrixIsFollowed() throws {
        var m = MiniPDF()
        let cat = m.reserve(), pages = m.reserve(), page = m.reserve()
        let im = m.add(Self.hexImage(20, 20, components: 1))
        let form = m.add(MiniPDF.stream("q 10 0 0 10 0 0 cm /I Do Q", extra: "/Type /XObject /Subtype /Form /BBox [0 0 100 100] /Matrix [3 0 0 3 0 0] /Resources << /XObject << /I \(im) 0 R >> >>"))
        let content = m.add(MiniPDF.stream("q 2 0 0 2 0 0 cm /Fm Do Q"))
        m.set(page, "<< /Type /Page /Parent \(pages) 0 R /MediaBox [0 0 612 792] /Contents \(content) 0 R /Resources << /XObject << /Fm \(form) 0 R >> >> >>")
        m.set(pages, "<< /Type /Pages /Kids [\(page) 0 R] /Count 1 >>")
        m.set(cat, "<< /Type /Catalog /Pages \(pages) 0 R >>")
        let f = try PDFFile(data: m.data(root: cat))
        XCTAssertEqual(PDFOptimizer.imageUses(f)[im]?.widthPt ?? 0, 60, accuracy: 0.01)   // 10 × 3 × 2
    }

    func testLowPresetDownsamplesAndKeepsTheRest() throws {
        let data = Self.samplePDF()
        let f = try PDFFile(data: data)
        let (out, report) = try PDFOptimizer.optimize(f, data: data, options: .init(preset: .low), producer: "Test")
        XCTAssertLessThan(out.count, data.count)
        XCTAssertEqual(report.imagesDownsampled, 2)
        let g = try PDFFile(data: out)
        XCTAssertEqual(g.pageCount, 1)
        let im1 = try XCTUnwrap(imageDict(g, "Im1"))
        XCTAssertEqual(im1.int("Width"), 100)     // 400 px over 100 pt = 288 ppi → 72 ppi
        XCTAssertEqual(im1.name("Filter"), "DCTDecode")
        let im2 = try XCTUnwrap(imageDict(g, "Im2"))
        XCTAssertEqual(im2.int("Width"), 50)
        XCTAssertEqual(g.outline.first?.title, "Start")
        XCTAssertNil(g.pages[0].dict["Thumb"])                         // thumbnails go by default
        XCTAssertNotNil(g.catalog["Metadata"])                         // metadata stays unless asked
        XCTAssertEqual(g.info?["Author"]?.textValue, "Someone")
        XCTAssertTrue(String(decoding: try g.pageContent(0), as: UTF8.self).contains("/Im1 Do"))
        XCTAssertNotNil(PDFDocumentCheck.opens(out))
    }

    func testLosslessKeepsPixels() throws {
        let data = Self.samplePDF()
        let f = try PDFFile(data: data)
        let (out, report) = try PDFOptimizer.optimize(f, data: data, options: .init(preset: .lossless), producer: "Test")
        XCTAssertEqual(report.imagesDownsampled, 0)
        let g = try PDFFile(data: out)
        let im1 = try XCTUnwrap(imageDict(g, "Im1"))
        XCTAssertEqual(im1.int("Width"), 400)
        XCTAssertEqual(im1.name("Filter"), "FlateDecode")
        let res = g.dict(g.pages[0].dict["Resources"])
        let ref = try XCTUnwrap(g.dict(res?["XObject"])?["Im1"]?.refValue)
        let px = try g.streamData(ref: ref)
        let orig = try f.streamData(ref: try XCTUnwrap(f.dict(f.dict(f.pages[0].dict["Resources"])?["XObject"])?["Im1"]?.refValue))
        XCTAssertEqual(px, orig)
        // The page content had no compression: it has now.
        if case .stream(let cd, _) = g.resolve(g.pages[0].dict["Contents"]) { XCTAssertEqual(cd.name("Filter"), "FlateDecode") } else { XCTFail() }
        XCTAssertLessThan(out.count, data.count / 2)
    }

    func testSoftMaskFollowsAndColourKeyStays() throws {
        let data = Self.samplePDF(maskOnIm1: true, colourKeyOnIm2: true)
        let f = try PDFFile(data: data)
        let (out, _) = try PDFOptimizer.optimize(f, data: data, options: .init(preset: .low), producer: "Test")
        let g = try PDFFile(data: out)
        let im1 = try XCTUnwrap(imageDict(g, "Im1"))
        XCTAssertEqual(im1.int("Width"), 100)
        let sm = try XCTUnwrap(g.dict(im1["SMask"]))
        XCTAssertEqual(sm.int("Width"), 100)
        XCTAssertEqual(sm.name("Filter"), "FlateDecode")              // masks stay lossless
        let im2 = try XCTUnwrap(imageDict(g, "Im2"))
        XCTAssertEqual(im2.int("Width"), 200)                         // colour-key masked: not resampled
        XCTAssertEqual(im2.name("Filter"), "FlateDecode")
    }

    func testCleanUpOptions() throws {
        let data = Self.samplePDF()
        let f = try PDFFile(data: data)
        var o = PDFOptimizer.Options(preset: .medium)
        o.removeMetadata = true; o.removeJavaScript = true
        let (out, _) = try PDFOptimizer.optimize(f, data: data, options: o, producer: "Test")
        let g = try PDFFile(data: out)
        XCTAssertNil(g.catalog["Metadata"])
        XCTAssertNil(g.catalog["OpenAction"])
        XCTAssertNil(g.dict(g.catalog["Names"])?["JavaScript"])
        XCTAssertNil(g.info?["Author"])
        XCTAssertFalse(String(decoding: out, as: UTF8.self).contains("app.alert"))
    }

    func testObjectStreamsReadBackAndShrink() throws {
        // Many small objects: an outline of 200 items.
        var m = MiniPDF()
        let cat = m.reserve(), pages = m.reserve(), page = m.reserve(), outline = m.reserve()
        var items: [Int] = []
        for _ in 0..<200 { items.append(m.reserve()) }
        for (k, it) in items.enumerated() {
            let prev = k > 0 ? "/Prev \(items[k - 1]) 0 R " : "", next = k + 1 < items.count ? "/Next \(items[k + 1]) 0 R " : ""
            m.set(it, "<< /Title (Chapter \(k + 1)) /Parent \(outline) 0 R \(prev)\(next)/Dest [\(page) 0 R /XYZ 0 792 0] >>")
        }
        m.set(outline, "<< /Type /Outlines /First \(items[0]) 0 R /Last \(items.last!) 0 R /Count 200 >>")
        let content = m.add(MiniPDF.stream("BT /F1 12 Tf 20 20 Td (Hi) Tj ET"))
        m.set(page, "<< /Type /Page /Parent \(pages) 0 R /MediaBox [0 0 612 792] /Contents \(content) 0 R >>")
        m.set(pages, "<< /Type /Pages /Kids [\(page) 0 R] /Count 1 >>")
        m.set(cat, "<< /Type /Catalog /Pages \(pages) 0 R /Outlines \(outline) 0 R >>")
        let data = m.data(root: cat)
        let f = try PDFFile(data: data)
        var plain = PDFOptimizer.Options(preset: .lossless); plain.objectStreams = false
        let a = try PDFOptimizer.optimize(f, data: data, options: plain, producer: "Test").data
        let b = try PDFOptimizer.optimize(f, data: data, options: .init(preset: .lossless), producer: "Test").data
        XCTAssertLessThan(b.count, a.count * 6 / 10)
        let g = try PDFFile(data: b)
        XCTAssertEqual(g.outline.count, 200)
        XCTAssertEqual(g.outline[199].title, "Chapter 200")
        XCTAssertEqual(PDFDocument(data: b)?.outlineRoot?.numberOfChildren, 200)
        XCTAssertTrue(String(decoding: b.prefix(9), as: UTF8.self).hasPrefix("%PDF-1."))
        // Protected files stay with a classic table (their strings are encrypted one by one).
        let locked = OpenCheckTests.samplePDF(pages: 1, password: "pw")
        let lf = try PDFFile(data: locked); _ = lf.authenticate(password: "pw")
        let lo = try PDFOptimizer.optimize(lf, data: locked, options: .init(), producer: "Test").data
        XCTAssertFalse(String(decoding: lo, as: UTF8.self).contains("/ObjStm"))
    }

    func testProtectionNeedsPasswordAndIsKept() throws {
        let data = OpenCheckTests.samplePDF(pages: 2, password: "secret")
        let f = try PDFFile(data: data)
        XCTAssertThrowsError(try PDFOptimizer.optimize(f, data: data, options: .init(), producer: "Test"))
        XCTAssertTrue(f.authenticate(password: "secret"))
        let (out, _) = try PDFOptimizer.optimize(f, data: data, options: .init(), producer: "Test")
        let g = try PDFFile(data: out)
        XCTAssertTrue(g.needsPassword)
        XCTAssertTrue(g.authenticate(password: "secret"))
        XCTAssertEqual(g.pageCount, 2)
    }
}

/// Opens data with PDFKit (the app's renderer) to check the output is readable.
enum PDFDocumentCheck {
    static func opens(_ d: Data) -> PDFDocument? { PDFDocument(data: d) }
}
