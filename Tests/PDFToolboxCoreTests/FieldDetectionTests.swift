import XCTest
import CoreText
import PDFKit
@testable import PDFToolboxCore

final class FieldDetectionTests: XCTestCase {
    /// A flat form drawn like a printed one (US Letter).
    static func flatForm() -> Data {
        let data = NSMutableData()
        var media = CGRect(x: 0, y: 0, width: 612, height: 792)
        let ctx = CGContext(consumer: CGDataConsumer(data: data as CFMutableData)!, mediaBox: &media, nil)!
        ctx.beginPDFPage(nil)
        let font = CTFontCreateWithName("Helvetica" as CFString, 11, nil)
        func text(_ s: String, _ x: CGFloat, _ y: CGFloat) {
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: s, attributes: [.init(kCTFontAttributeName as String): font]))
            ctx.textPosition = CGPoint(x: x, y: y); CTLineDraw(line, ctx)
        }
        func line(_ x0: CGFloat, _ y0: CGFloat, _ x1: CGFloat, _ y1: CGFloat) { ctx.move(to: CGPoint(x: x0, y: y0)); ctx.addLine(to: CGPoint(x: x1, y: y1)); ctx.strokePath() }
        ctx.setStrokeColor(gray: 0, alpha: 1); ctx.setLineWidth(1)
        // A page frame around everything.
        ctx.stroke(CGRect(x: 30, y: 30, width: 552, height: 732))
        text("Application form", 60, 730)
        // A labelled line.
        text("Full name:", 60, 690); line(120, 688, 400, 688)
        // A box with its label inside.
        ctx.stroke(CGRect(x: 60, y: 600, width: 340, height: 60)); text("Address", 64, 646)
        // Comb boxes.
        text("Phone", 60, 565)
        for i in 0..<8 { ctx.stroke(CGRect(x: 110 + CGFloat(i) * 16, y: 560, width: 16, height: 18)) }
        // A yes/no question.
        text("Do you smoke?", 60, 520)
        ctx.stroke(CGRect(x: 160, y: 518, width: 10, height: 10)); text("Yes", 174, 520)
        ctx.stroke(CGRect(x: 210, y: 518, width: 10, height: 10)); text("No", 224, 520)
        // A lone check box.
        ctx.stroke(CGRect(x: 60, y: 480, width: 10, height: 10)); text("I agree to the terms", 74, 482)
        // A table: header row with text, two empty rows.
        let xs: [CGFloat] = [60, 200, 340, 480], ys: [CGFloat] = [440, 420, 400, 380]
        for x in xs { line(x, ys.last!, x, ys.first!) }
        for y in ys { line(xs.first!, y, xs.last!, y) }
        text("Item", 64, 426); text("Quantity", 204, 426); text("Price", 344, 426)
        // A heading rule with text right above it (not a place).
        text("Office use", 270, 330); line(60, 326, 540, 326)
        text("Signature", 60, 260); line(130, 258, 330, 258)
        ctx.endPDFPage(); ctx.closePDF()
        return data as Data
    }

    func testFindsThePlacesOfAFlatForm() throws {
        let pdf = Self.flatForm()
        let places = FieldDetection.detect(pdf)
        func has(_ k: FieldDetection.Place.Kind, near p: CGPoint, label: String? = nil) -> FieldDetection.Place? {
            places.first { $0.kind == k && $0.rect.insetBy(dx: -3, dy: -3).contains(p) && (label == nil || $0.label == label) }
        }
        let summary = places.map { "\($0.kind) \($0.label ?? "-") \(Int($0.rect.minX)),\(Int($0.rect.minY)) \(Int($0.rect.width))x\(Int($0.rect.height)) comb\($0.comb)" }.joined(separator: "\n")
        XCTAssertNotNil(has(.text, near: CGPoint(x: 260, y: 695), label: "Full name"), summary)
        XCTAssertNotNil(has(.text, near: CGPoint(x: 230, y: 615), label: "Address"), summary)
        let comb = try XCTUnwrap(places.first { $0.comb > 0 }, summary)
        XCTAssertEqual(comb.comb, 8); XCTAssertEqual(comb.label, "Phone")
        let radios = places.filter { $0.kind == .radio }
        XCTAssertEqual(radios.count, 2, summary)
        XCTAssertEqual(Set(radios.compactMap(\.export)), ["Yes", "No"])
        XCTAssertEqual(radios.first?.groupLabel, "Do you smoke?")
        XCTAssertNotNil(has(.checkBox, near: CGPoint(x: 65, y: 485), label: "I agree to the terms"), summary)
        // Six empty table cells, named after their column.
        let cells = places.filter { $0.kind == .text && $0.rect.minY >= 378 && $0.rect.maxY <= 422 }
        XCTAssertEqual(cells.count, 6, summary)
        XCTAssertEqual(Set(cells.compactMap(\.label)), ["Item 1", "Item 2", "Quantity 1", "Quantity 2", "Price 1", "Price 2"], summary)
        XCTAssertNotNil(has(.text, near: CGPoint(x: 230, y: 265), label: "Signature"), summary)
        // Not places: the page frame, the header cells, the heading rule.
        XCTAssertFalse(places.contains { $0.rect.width > 500 }, summary)
        XCTAssertFalse(places.contains { $0.rect.minY >= 419 && $0.rect.maxY <= 441 && $0.kind == .text }, summary)

        // Fields: unique names, one radio group, a comb field.
        let fields = FieldDetection.fields(places, existing: ["Full name"])
        XCTAssertEqual(Set(fields.map(\.name)).count, fields.count)
        XCTAssertTrue(fields.contains { $0.name == "Full name 2" })
        let group = try XCTUnwrap(fields.first { $0.kind == .radio })
        XCTAssertEqual(group.name, "Do you smoke?"); XCTAssertEqual(group.onStates, ["Yes", "No"])
        XCTAssertEqual(fields.first { $0.flags.contains(.comb) }?.maxLength, 8)
        // They write and read back.
        let written = try FormWriter.apply(FormWriter.Changes(upserts: fields), to: PDFFile(data: pdf), producer: "Test")
        XCTAssertEqual(FormReader.read(try PDFFile(data: written)).fields.count, fields.count)

        // Options: without radio grouping the squares stay check boxes; without table cells the table is skipped.
        var o = FieldDetection.Options(); o.findRadioGroups = false; o.useTableCells = false
        let plain = FieldDetection.detect(pdf, options: o)
        XCTAssertFalse(plain.contains { $0.kind == .radio })
        XCTAssertFalse(plain.contains { $0.kind == .text && $0.rect.minY >= 378 && $0.rect.maxY <= 422 })
        // Existing fields are skipped.
        let skipped = FieldDetection.detect(pdf, skip: [0: [CGRect(x: 120, y: 688, width: 280, height: 20)]])
        XCTAssertNil(skipped.first { $0.label == "Full name" })
        XCTAssertTrue(FieldDetection.looksLikeForm(pdf))
        XCTAssertFalse(FieldDetection.looksLikeForm(OpenCheckTests.samplePDF(pages: 1)))
    }

    func testReadsLabelsOnAScan() throws {
        // The same form as a picture only: labels come from text recognition.
        let pdf = Self.flatForm()
        let doc = CGPDFDocument(CGDataProvider(data: pdf as CFData)!)!
        let g = try XCTUnwrap(PageRender.gray(unrotated: doc.page(at: 1)!, scale: 3))
        let scan = PageGenerator.imagePages([g.image!], dpi: [216], page: CGSize(width: 612, height: 792), fit: .fit)
        XCTAssertTrue(PDFDocument(data: scan)!.page(at: 0)!.string?.isEmpty ?? true)
        let places = FieldDetection.detect(scan)
        XCTAssertTrue(places.contains { $0.label == "Full name" }, places.map { $0.label ?? "-" }.joined(separator: ", "))
        XCTAssertEqual(places.first { $0.comb > 0 }?.comb, 8)
    }
}
