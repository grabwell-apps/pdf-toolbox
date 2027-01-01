import XCTest
import CoreGraphics
import CoreText
@testable import PDFToolboxCore

final class CameraEnhanceTests: XCTestCase {
    /// A "photo" of a sheet of paper on a dark desk, slightly in perspective, with lines of text.
    static let quad = [CGPoint(x: 0.18, y: 0.10), CGPoint(x: 0.84, y: 0.14), CGPoint(x: 0.78, y: 0.92), CGPoint(x: 0.22, y: 0.88)]
    static func photo() -> CGImage {
        let w = 1000, h = 1300
        let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        ctx.setFillColor(CGColor(red: 0.22, green: 0.18, blue: 0.15, alpha: 1)); ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        let p = quad.map { CGPoint(x: $0.x * CGFloat(w), y: $0.y * CGFloat(h)) }
        ctx.beginPath(); ctx.move(to: p[0]); for q in p.dropFirst() { ctx.addLine(to: q) }; ctx.closePath()
        ctx.setFillColor(CGColor(red: 0.86, green: 0.84, blue: 0.78, alpha: 1)); ctx.fillPath()
        let font = CTFontCreateWithName("Helvetica" as CFString, 34, nil)
        for k in 0..<8 {
            ctx.textPosition = CGPoint(x: 280, y: 1000 - k * 80)
            CTLineDraw(CTLineCreateWithAttributedString(NSAttributedString(string: "Receipt line \(k + 1)", attributes: [.font: font])), ctx)
        }
        return ctx.makeImage()!
    }

    static func pdf(_ img: CGImage) -> Data {
        let out = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: 500, height: 650)
        let c = CGContext(consumer: CGDataConsumer(data: out as CFMutableData)!, mediaBox: &box, nil)!
        c.beginPDFPage(nil); c.draw(img, in: box); c.endPDFPage(); c.closePDF()
        return out as Data
    }

    func testCornersAreFound() throws {
        let q = try XCTUnwrap(CameraEnhance.corners(Self.photo()))
        for (a, b) in zip(q, Self.quad) {
            XCTAssertEqual(a.x, b.x, accuracy: 0.04); XCTAssertEqual(a.y, b.y, accuracy: 0.04)
        }
    }

    func testPageIsCutAndWhitened() throws {
        let data = Self.pdf(Self.photo())
        let f = try PDFFile(data: data)
        let (out, report) = try CameraEnhance.enhancePages(f, data: data, pages: [0], options: CameraEnhance.Options(), producer: "test")
        XCTAssertEqual(report.pagesEnhanced, [0]); XCTAssertTrue(report.noEdges.isEmpty)
        let g = try PDFFile(data: out)
        XCTAssertEqual(g.pageCount, 1)
        let box = g.cropBox(0)
        let aspect = (box[3] - box[1]) / (box[2] - box[0])
        XCTAssertEqual(aspect, (0.9 - 0.12) * 1300 / ((0.81 - 0.20) * 1000), accuracy: 0.25, "the page takes the paper's shape")
        // The desk is gone and the paper is near white.
        let doc = try XCTUnwrap(PageRender.document(out))
        let img = try XCTUnwrap(CameraEnhance.render(doc, page: 0, scale: 0.5))
        let px = try XCTUnwrap(PDFOptimizer.draw(img, width: 50, height: 50, components: 1))
        let corner = Int(px.bytes[2 * 50 + 2]), mean = px.bytes.reduce(0) { $0 + Int($1) } / px.bytes.count
        XCTAssertGreaterThan(corner, 200, "no dark desk left at the corner")
        XCTAssertGreaterThan(mean, 210)
    }

    func testHandPlacedCornersWin() throws {
        let data = Self.pdf(Self.photo())
        var o = CameraEnhance.Options(); o.removeBackground = false
        let half = [CGPoint(x: 0, y: 0), CGPoint(x: 0.5, y: 0), CGPoint(x: 0.5, y: 1), CGPoint(x: 0, y: 1)]
        let (out, _) = try CameraEnhance.enhancePages(try PDFFile(data: data), data: data, pages: [0], options: o, corners: [0: half], producer: "test")
        let box = try PDFFile(data: out).cropBox(0)
        XCTAssertEqual((box[3] - box[1]) / (box[2] - box[0]), 2.6, accuracy: 0.1, "the left half of the photo, as placed")
    }
}

final class PageRenderTests: XCTestCase {
    /// A page with a black square in its bottom-left corner, rendered above 72 ppi, keeps the square in the corner
    /// (the page fills the picture; it isn't drawn at 1:1 in the middle).
    func testRenderFillsThePictureAtAnyScale() throws {
        for rotate in [0, 90] {
            var m = MiniPDF()
            let cat = m.reserve(), pages = m.reserve()
            let content = m.add(MiniPDF.stream("0 g 0 0 50 50 re f"))
            let page = m.add("<< /Type /Page /Parent \(pages) 0 R /MediaBox [0 0 200 300] /Rotate \(rotate) /Contents \(content) 0 R >>")
            m.set(pages, "<< /Type /Pages /Kids [\(page) 0 R] /Count 1 >>")
            m.set(cat, "<< /Type /Catalog /Pages \(pages) 0 R >>")
            let doc = try XCTUnwrap(PageRender.document(m.data(root: cat)))
            let g = try XCTUnwrap(PageRender.gray(doc, page: 0, scale: 4))
            XCTAssertEqual(g.width, rotate == 0 ? 800 : 1200)
            // Unturned: the square is at the bottom left (last rows, first columns). Turned 90° clockwise: top left.
            let row = rotate == 0 ? g.height - 10 : 10
            XCTAssertLessThan(g.pixels[row * g.width + 10], 50, "rotate \(rotate): the corner square is in the corner")
            XCTAssertGreaterThan(g.pixels[(g.height / 2) * g.width + g.width / 2], 200, "rotate \(rotate): the middle is blank")
            let c = try XCTUnwrap(CameraEnhance.render(doc, page: 0, scale: 4))
            XCTAssertEqual(c.width, g.width)
        }
    }
}
