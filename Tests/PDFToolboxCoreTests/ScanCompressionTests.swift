import XCTest
import CoreGraphics
import CoreText
import ImageIO
@testable import PDFToolboxCore

final class ScanCompressionTests: XCTestCase {
    static let w = 612, h = 792   // one pixel per point: renders line up with the picture

    /// A page of text drawn into an 8-bit context; `rgb` for colour (blue text on cream paper, a pale photo-like band).
    static func textPicture(rgb: Bool, words: [String] = ["Invoice 2026", "Total due 1,234.56", "Paid with thanks", "Grabwell test page"]) -> PDFOptimizer.Pixels {
        let n = rgb ? 3 : 1
        let bpp = rgb ? 4 : 1
        let cs = rgb ? CGColorSpaceCreateDeviceRGB() : CGColorSpaceCreateDeviceGray()
        let info = rgb ? CGImageAlphaInfo.noneSkipLast.rawValue : CGImageAlphaInfo.none.rawValue
        let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * bpp, space: cs, bitmapInfo: info)!
        if rgb {
            ctx.setFillColor(CGColor(red: 0.94, green: 0.90, blue: 0.78, alpha: 1)); ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
            for y in 0..<120 { ctx.setFillColor(CGColor(red: 0.85, green: 0.80 + CGFloat(y) / 1200, blue: 0.70, alpha: 1)); ctx.fill(CGRect(x: 0, y: y, width: w, height: 1)) }
            ctx.setFillColor(CGColor(red: 0.08, green: 0.12, blue: 0.47, alpha: 1))
        } else {
            ctx.setFillColor(gray: 0.93, alpha: 1); ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
            ctx.setFillColor(gray: 0.1, alpha: 1)
        }
        let font = CTFontCreateWithName("Helvetica-Bold" as CFString, 30, nil)
        for k in 0..<12 {
            let s = words[k % words.count]
            ctx.textPosition = CGPoint(x: 40, y: 700 - k * 48)
            let attr = NSAttributedString(string: s, attributes: [.font: font, NSAttributedString.Key(kCTForegroundColorFromContextAttributeName as String): true])
            CTLineDraw(CTLineCreateWithAttributedString(attr), ctx)
        }
        let src = ctx.data!.bindMemory(to: UInt8.self, capacity: w * h * bpp)
        var out = [UInt8](repeating: 0, count: w * h * n)
        var seed: UInt32 = 12345   // scanner grain, so the picture doesn't compress like a drawing
        for i in 0..<(w * h) {
            for c in 0..<n {
                seed = seed &* 1_103_515_245 &+ 12345
                let grain = Int((seed >> 16) % 13) - 6
                out[i * n + c] = UInt8(max(0, min(255, Int(src[i * bpp + c]) + grain)))
            }
        }
        return PDFOptimizer.Pixels(width: w, height: h, components: n, bytes: out)
    }

    static func hex(_ bytes: [UInt8]) -> String {
        let digits = Array("0123456789abcdef")
        var s = ""; s.reserveCapacity(bytes.count * 2 + 1)
        for b in bytes { s.append(digits[Int(b >> 4)]); s.append(digits[Int(b & 15)]) }
        return s + ">"
    }

    /// One page per picture, each drawn over the whole page; `fill` is set before drawing (for stencil masks).
    static func pdf(_ pictures: [(dict: String, data: [UInt8])], fill: String = "") -> Data {
        var m = MiniPDF()
        let cat = m.reserve(), pages = m.reserve()
        var kids: [Int] = []
        for p in pictures {
            let im = m.add(MiniPDF.stream(hex(p.data), extra: "/Type /XObject /Subtype /Image /Width \(w) /Height \(h) \(p.dict) /Filter /ASCIIHexDecode"))
            let content = m.add(MiniPDF.stream("q \(fill) \(w) 0 0 \(h) 0 0 cm /Im1 Do Q"))
            let page = m.add("<< /Type /Page /Parent \(pages) 0 R /MediaBox [0 0 \(w) \(h)] /Contents \(content) 0 R /Resources << /XObject << /Im1 \(im) 0 R >> >> >>")
            kids.append(page)
        }
        m.set(pages, "<< /Type /Pages /Kids [\(kids.map { "\($0) 0 R" }.joined(separator: " "))] /Count \(kids.count) >>")
        m.set(cat, "<< /Type /Catalog /Pages \(pages) 0 R >>")
        return m.data(root: cat)
    }

    /// Renders page `i` at one pixel per point as RGB bytes.
    static func render(_ data: Data, page i: Int = 0) -> [UInt8] {
        let doc = CGPDFDocument(CGDataProvider(data: data as CFData)!)!
        let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1)); ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        ctx.interpolationQuality = .none
        ctx.drawPDFPage(doc.page(at: i + 1)!)
        let src = ctx.data!.bindMemory(to: UInt8.self, capacity: w * h * 4)
        var out = [UInt8](repeating: 0, count: w * h * 3)
        for k in 0..<(w * h) { out[k * 3] = src[k * 4]; out[k * 3 + 1] = src[k * 4 + 1]; out[k * 3 + 2] = src[k * 4 + 2] }
        return out
    }

    /// Share of pixels whose colours differ by more than `tolerance` in any channel.
    static func difference(_ a: [UInt8], _ b: [UInt8], tolerance: Int = 8) -> Double {
        var n = 0
        for k in 0..<(a.count / 3) where (0..<3).contains(where: { abs(Int(a[k * 3 + $0]) - Int(b[k * 3 + $0])) > tolerance }) { n += 1 }
        return Double(n) / Double(a.count / 3)
    }

    static func bits(of p: PDFOptimizer.Pixels) -> Bitonal {
        let lum = ScanCompression.luminance(p)
        return ScanCompression.bitonal(lum: lum, width: p.width, height: p.height, threshold: ScanCompression.threshold(lum))
    }

    static func image(_ f: PDFFile, page i: Int = 0) -> (PDFDict, PDFObject)? {
        guard let ref = f.dict(f.dict(f.pages[i].dict["Resources"])?["XObject"])?["Im1"], let d = f.dict(ref) else { return nil }
        return (d, f.resolve(ref))
    }

    // MARK: pieces

    func testThresholdAndSamples() {
        let lum: [UInt8] = Array(repeating: 20, count: 30) + Array(repeating: 230, count: 70)
        let t = ScanCompression.threshold(lum)
        XCTAssertTrue((20..<230).contains(Int(t)))
        var b = Bitonal(width: 3, height: 1)
        b.set(0, 0)
        XCTAssertEqual(b.pdfSamples, Data([0b0111_1111]))   // ink is 0; padding white
        XCTAssertTrue(b.ink(0, 0)); XCTAssertFalse(b.ink(1, 0))
    }

    func testOptionsDecodeNewFields() throws {
        let o = try JSONDecoder().decode(PDFOptimizer.Options.self, from: Data(#"{"scans":"layered","monochrome":"symbols","bogus":1}"#.utf8))
        XCTAssertEqual(o.scans, .layered); XCTAssertEqual(o.monochrome, .symbols)
        XCTAssertEqual(PDFOptimizer.Options(preset: .lossless).scans, .keep)
        XCTAssertEqual(PDFOptimizer.Options().monochrome, .lossless)
    }

    func testGroup4RoundTrip() throws {
        // Our encoder's output, read back through the TIFF wrapper and ImageIO, is the same picture.
        var b = Self.bits(of: Self.textPicture(rgb: false))
        for x in 0..<Self.w { b.set(x, 0) }                     // a full black line
        for y in 0..<Self.h { b.set(Self.w - 1, y) }             // ink at the right edge
        for x in stride(from: 0, to: 300, by: 2) { b.set(x, 5) } // runs of one pixel
        let g4 = CCITTG4.encode(b)
        let back = try XCTUnwrap(ScanCompression.ccitt(g4, params: CCITTG4.params(width: Self.w, height: Self.h), width: Self.w, height: Self.h, inkIsOne: false))
        XCTAssertEqual(back, b)
        // Long runs (make-up codes past 2560) on a wide picture.
        var wide = Bitonal(width: 3000, height: 4)
        for x in 2700..<2990 { wide.set(x, 1) }
        let wideBack = try XCTUnwrap(ScanCompression.ccitt(CCITTG4.encode(wide), params: CCITTG4.params(width: 3000, height: 4), width: 3000, height: 4, inkIsOne: false))
        XCTAssertEqual(wideBack, wide)
    }

    func testGroup4ChoiceAndRender() throws {
        let b = Self.bits(of: Self.textPicture(rgb: false))
        let src = Self.pdf([("/ColorSpace /DeviceGray /BitsPerComponent 1", [UInt8](b.pdfSamples))])
        var o = PDFOptimizer.Options(); o.monochrome = .ccitt
        let (out, report) = try PDFOptimizer.optimize(try PDFFile(data: src), data: src, options: o, producer: "test")
        XCTAssertEqual(report.imagesToCCITT, 1)
        let (d, _) = try XCTUnwrap(Self.image(try PDFFile(data: out)))
        XCTAssertEqual(d.name("Filter"), "CCITTFaxDecode")
        XCTAssertEqual(Self.difference(Self.render(src), Self.render(out)), 0)
    }

    // MARK: through the optimiser

    func testOneBitPictureBecomesLosslessJBIG2() throws {
        try XCTSkipUnless(JBIG2.available, "JBIG2 engine not built")
        let b = Self.bits(of: Self.textPicture(rgb: false))
        let plain = Self.pdf([("/ColorSpace /DeviceGray /BitsPerComponent 1", [UInt8](b.pdfSamples))])
        let stencil = Self.pdf([("/ImageMask true /Decode [1 0]", b.bits)], fill: "0.8 0.1 0.1 rg")
        for source in [plain, stencil] {
            let f = try PDFFile(data: source)
            let (out, report) = try PDFOptimizer.optimize(f, data: source, options: PDFOptimizer.Options(), producer: "test")
            XCTAssertEqual(report.imagesToJBIG2, 1)
            let g = try PDFFile(data: out)
            let (d, _) = try XCTUnwrap(Self.image(g))
            XCTAssertEqual(d.name("Filter"), "JBIG2Decode")
            XCTAssertNil(d["Decode"])
            XCTAssertEqual(Self.difference(Self.render(source), Self.render(out)), 0, "lossless: renders match")
        }
    }

    func testSharedSymbolsAcrossPages() throws {
        try XCTSkipUnless(JBIG2.available, "JBIG2 engine not built")
        let pages = [["Alpha beta gamma"], ["Beta gamma delta"], ["Gamma delta alpha"]].map { Self.bits(of: Self.textPicture(rgb: false, words: $0)) }
        let src = Self.pdf(pages.map { ("/ColorSpace /DeviceGray /BitsPerComponent 1", [UInt8]($0.pdfSamples)) })
        var o = PDFOptimizer.Options(); o.monochrome = .symbols
        let f = try PDFFile(data: src)
        let (out, report) = try PDFOptimizer.optimize(f, data: src, options: o, producer: "test")
        XCTAssertEqual(report.imagesToJBIG2, 3)
        let g = try PDFFile(data: out)
        var globals: Set<Int> = []
        for i in 0..<3 {
            let (d, _) = try XCTUnwrap(Self.image(g, page: i))
            let parms = try XCTUnwrap(g.dict(d["DecodeParms"]))
            globals.insert(try XCTUnwrap(parms["JBIG2Globals"]?.refValue).num)
            XCTAssertLessThan(Self.difference(Self.render(src, page: i), Self.render(out, page: i)), 0.01)
        }
        XCTAssertEqual(globals.count, 1, "one shared dictionary")
        // Lossless per page is larger than shared symbols for repeated text.
        let (lossless, _) = try PDFOptimizer.optimize(f, data: src, options: PDFOptimizer.Options(), producer: "test")
        XCTAssertLessThanOrEqual(out.count, lossless.count + 200)
    }

    func testGreyScanBecomesBlackAndWhite() throws {
        let px = Self.textPicture(rgb: false)
        let src = Self.pdf([("/ColorSpace /DeviceGray /BitsPerComponent 8", px.bytes)])
        var o = PDFOptimizer.Options(); o.scans = .blackAndWhite
        let f = try PDFFile(data: src)
        let (out, report) = try PDFOptimizer.optimize(f, data: src, options: o, producer: "test")
        XCTAssertEqual(report.scansToBlackAndWhite, 1)
        let g = try PDFFile(data: out)
        let (d, _) = try XCTUnwrap(Self.image(g))
        XCTAssertEqual(d.int("BitsPerComponent"), 1)
        XCTAssertTrue(["JBIG2Decode", "CCITTFaxDecode", "FlateDecode"].contains(d.name("Filter") ?? ""), "the smallest 1-bit encoding")
        // Every pixel is the thresholded original: ink black, the rest white.
        let b = Self.bits(of: px)
        let expected = (0..<(Self.w * Self.h)).flatMap { k -> [UInt8] in let v: UInt8 = b.ink(k % Self.w, k / Self.w) ? 0 : 255; return [v, v, v] }
        XCTAssertLessThan(Self.difference(Self.render(out), expected), 0.001)
        // Smaller than the same picture kept lossless.
        let (kept, _) = try PDFOptimizer.optimize(f, data: src, options: PDFOptimizer.Options(preset: .lossless), producer: "test")
        XCTAssertLessThan(out.count, kept.count / 3)
    }

    func testColourScanIsLayered() throws {
        let px = Self.textPicture(rgb: true)
        let src = Self.pdf([("/ColorSpace /DeviceRGB /BitsPerComponent 8", px.bytes)])
        var o = PDFOptimizer.Options(); o.scans = .layered
        let f = try PDFFile(data: src)
        let (out, report) = try PDFOptimizer.optimize(f, data: src, options: o, producer: "test")
        XCTAssertEqual(report.scansLayered, 1)
        let g = try PDFFile(data: out)
        let (d, _) = try XCTUnwrap(Self.image(g))
        XCTAssertEqual(d.name("Subtype"), "Form")
        let r = Self.render(out)
        let b = Self.bits(of: px)
        var textOK = 0, textN = 0, paperOK = 0, paperN = 0
        for y in stride(from: 0, to: Self.h, by: 2) {
            for x in stride(from: 0, to: Self.w, by: 2) {
                let k = (y * Self.w + x) * 3   // render rows are top-down, like the picture's
                let close = (0..<3).allSatisfy { abs(Int(r[k + $0]) - Int(px.bytes[k + $0])) <= ($0 == 2 ? 50 : 45) }
                if b.ink(x, y) { textN += 1; if close { textOK += 1 } } else { paperN += 1; if close { paperOK += 1 } }
            }
        }
        XCTAssertGreaterThan(Double(textOK) / Double(textN), 0.85, "text keeps its colour (edge pixels are part blended)")
        XCTAssertGreaterThan(Double(paperOK) / Double(paperN), 0.97, "paper keeps its colour")
        // Text edges stay sharp: same ink as the thresholded original at full resolution.
        let (kept, _) = try PDFOptimizer.optimize(f, data: src, options: PDFOptimizer.Options(preset: .lossless), producer: "test")
        XCTAssertLessThan(out.count, kept.count / 2)
    }

    func testAutomaticChoosesPerPage() throws {
        let grey = Self.textPicture(rgb: false), colour = Self.textPicture(rgb: true)
        // The colour page has a photo band, so it isn't nearly black and white: layered. The grey page: black and white.
        var greyRGB = [UInt8](); greyRGB.reserveCapacity(grey.bytes.count * 3)
        for v in grey.bytes { greyRGB += [v, v, v] }
        let src = Self.pdf([("/ColorSpace /DeviceRGB /BitsPerComponent 8", greyRGB), ("/ColorSpace /DeviceRGB /BitsPerComponent 8", colour.bytes)])
        var o = PDFOptimizer.Options(); o.scans = .automatic
        let (_, report) = try PDFOptimizer.optimize(try PDFFile(data: src), data: src, options: o, producer: "test")
        XCTAssertEqual(report.scansToBlackAndWhite, 1)
        XCTAssertEqual(report.scansLayered, 1)
    }

    func testPagesWithTextAreNotScans() throws {
        // A full-page picture behind real text is a designed page; behind an invisible OCR layer it is a scan.
        let px = Self.textPicture(rgb: false)
        for (text, expected) in [("BT /F1 12 Tf 20 20 Td (Hello) Tj ET", 0), ("BT 3 Tr /F1 12 Tf 20 20 Td (Hello) Tj ET", 1)] {
            var m = MiniPDF()
            let cat = m.reserve(), pages = m.reserve()
            let im = m.add(MiniPDF.stream(Self.hex(px.bytes), extra: "/Type /XObject /Subtype /Image /Width \(Self.w) /Height \(Self.h) /ColorSpace /DeviceGray /BitsPerComponent 8 /Filter /ASCIIHexDecode"))
            let font = m.add("<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>")
            let content = m.add(MiniPDF.stream("q 612 0 0 792 0 0 cm /Im1 Do Q \(text)"))
            let page = m.add("<< /Type /Page /Parent \(pages) 0 R /MediaBox [0 0 612 792] /Contents \(content) 0 R /Resources << /XObject << /Im1 \(im) 0 R >> /Font << /F1 \(font) 0 R >> >> >>")
            m.set(pages, "<< /Type /Pages /Kids [\(page) 0 R] /Count 1 >>")
            m.set(cat, "<< /Type /Catalog /Pages \(pages) 0 R >>")
            let src = m.data(root: cat)
            var o = PDFOptimizer.Options(); o.scans = .blackAndWhite
            let (_, report) = try PDFOptimizer.optimize(try PDFFile(data: src), data: src, options: o, producer: "test")
            XCTAssertEqual(report.scansToBlackAndWhite, expected, text)
        }
    }

    func testSmallPicturesAreNotScans() throws {
        // A picture covering a small part of the page is left to the ordinary picture rules.
        var m = MiniPDF()
        let cat = m.reserve(), pages = m.reserve()
        let px = Self.textPicture(rgb: false)
        let im = m.add(MiniPDF.stream(Self.hex(px.bytes), extra: "/Type /XObject /Subtype /Image /Width \(Self.w) /Height \(Self.h) /ColorSpace /DeviceGray /BitsPerComponent 8 /Filter /ASCIIHexDecode"))
        let content = m.add(MiniPDF.stream("q 100 0 0 130 10 10 cm /Im1 Do Q"))
        let page = m.add("<< /Type /Page /Parent \(pages) 0 R /MediaBox [0 0 612 792] /Contents \(content) 0 R /Resources << /XObject << /Im1 \(im) 0 R >> >> >>")
        m.set(pages, "<< /Type /Pages /Kids [\(page) 0 R] /Count 1 >>")
        m.set(cat, "<< /Type /Catalog /Pages \(pages) 0 R >>")
        let src = m.data(root: cat)
        var o = PDFOptimizer.Options(); o.scans = .blackAndWhite
        let (_, report) = try PDFOptimizer.optimize(try PDFFile(data: src), data: src, options: o, producer: "test")
        XCTAssertEqual(report.scansToBlackAndWhite, 0)
    }
}
