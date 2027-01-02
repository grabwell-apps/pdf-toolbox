import XCTest
import PDFKit
@testable import PDFToolboxCore

/// The one-file jobs behind the Shortcuts and Siri actions (M21).
final class QuickJobsTests: XCTestCase {
    var dir: URL!
    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("quickjobs-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: dir) }

    func pdf(_ name: String, _ pages: [String]) throws -> URL {
        let data = NSMutableData()
        var media = CGRect(x: 0, y: 0, width: 300, height: 400)
        let ctx = CGContext(consumer: CGDataConsumer(data: data)!, mediaBox: &media, nil)!
        for t in pages {
            ctx.beginPDFPage(nil)
            ctx.textPosition = CGPoint(x: 20, y: 300)
            CTLineDraw(CTLineCreateWithAttributedString(NSAttributedString(string: t, attributes: [.font: CTFontCreateWithName("Helvetica" as CFString, 14, nil)])), ctx)
            ctx.endPDFPage()
        }
        ctx.closePDF()
        let u = dir.appendingPathComponent(name)
        try (data as Data).write(to: u)
        return u
    }
    func texts(_ u: URL) -> [String] {
        guard let d = PDFDocument(url: u) else { return [] }
        return (0..<d.pageCount).map { d.page(at: $0)?.string ?? "" }
    }

    func testCombineInsertAndSteps() throws {
        let a = try pdf("a.pdf", ["A1", "A2", "A3"]), b = try pdf("b.pdf", ["B1"])
        let out = dir.appendingPathComponent("out")
        let joined = try QuickJobs.combine([b, a], folder: out, name: "Both.pdf", producer: "T")
        XCTAssertEqual(joined.lastPathComponent, "Both.pdf")
        XCTAssertEqual(texts(joined), ["B1", "A1", "A2", "A3"])
        let ins = try QuickJobs.insert([b], into: a, after: 1, folder: out, producer: "T")
        XCTAssertEqual(texts(ins), ["A1", "B1", "A2", "A3"])
        XCTAssertEqual(texts(try QuickJobs.insert([b], into: a, after: 99, folder: out, producer: "T")).last, "B1", "past the end puts them at the end")
        let ctx = BatchContext(producer: "T")
        XCTAssertEqual(texts(try QuickJobs.run(a, steps: [.deletePages("2")], folder: out, context: ctx)[0]), ["A1", "A3"])
        XCTAssertEqual(texts(try QuickJobs.run(a, steps: [.keepPages("2-3")], folder: out, context: ctx)[0]), ["A2", "A3"])
        let parts = try QuickJobs.run(a, steps: [.split(everyPages: 1)], folder: out, context: ctx)
        XCTAssertEqual(parts.count, 3)
        XCTAssertEqual(PDFDocument(url: try QuickJobs.run(a, steps: [.rotate(degrees: 90, pages: "")], folder: out, context: ctx)[0])?.page(at: 2)?.rotation, 90)
        var e = BatchExport(.png); e.dpi = 36
        let pics = try QuickJobs.run(a, steps: [.export(e)], folder: out, context: ctx)
        XCTAssertEqual(pics.count, 3)
        XCTAssertTrue(pics.allSatisfy { $0.pathExtension == "png" })
    }

    func testTextFindAndPasswords() throws {
        let a = try pdf("a.pdf", ["Alpha page", "Beta page", "alpha again"])
        XCTAssertEqual(try QuickJobs.text(a, pages: "2"), "Beta page")
        XCTAssertEqual(try QuickJobs.find("ALPHA", in: a), [1, 3])
        let locked = dir.appendingPathComponent("locked.pdf")
        try Protection.protect(try PDFFile(data: Data(contentsOf: a)), name: "x", settings: Protection.Settings(), userPassword: "pw", ownerPassword: "owner", producer: "T").write(to: locked)
        XCTAssertThrowsError(try QuickJobs.text(locked, pages: ""))
        XCTAssertEqual(try QuickJobs.find("beta", in: locked, password: "pw"), [2])
        var ctx = BatchContext(producer: "T")
        XCTAssertThrowsError(try QuickJobs.run(locked, steps: [.deletePages("1")], folder: dir, context: ctx)) { e in
            XCTAssertTrue("\(e)".contains("password"), "\(e)")
        }
        ctx.password = { _ in "pw" }
        XCTAssertNoThrow(try QuickJobs.run(locked, steps: [.deletePages("1")], folder: dir, context: ctx))
    }
}
