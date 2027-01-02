import XCTest
import PDFKit
@testable import PDFToolboxCore

/// Batch compare (M17): matching by name, order and page keys, the run with every result, protected files left
/// out, the summary, setup files and the command line.
final class BatchCompareTests: XCTestCase {
    var dir: URL!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("batchcompare-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: dir) }

    func pdf(_ pages: [[String]], labels: [String]? = nil) -> Data {
        let data = NSMutableData()
        var media = CGRect(x: 0, y: 0, width: 400, height: 500)
        let ctx = CGContext(consumer: CGDataConsumer(data: data)!, mediaBox: &media, nil)!
        for lines in pages {
            ctx.beginPDFPage(nil)
            for (n, line) in lines.enumerated() {
                let s = NSAttributedString(string: line, attributes: [.font: CTFontCreateWithName("Helvetica" as CFString, 14, nil)])
                ctx.textPosition = CGPoint(x: 40, y: 430 - CGFloat(n) * 30)
                CTLineDraw(CTLineCreateWithAttributedString(s), ctx)
            }
            ctx.endPDFPage()
        }
        ctx.closePDF()
        guard let labels else { return data as Data }
        // Page labels written by hand: /PageLabels with one range per page.
        let f = try! PDFFile(data: data as Data)
        let c = PDFComposer.wholeDocument(f, producer: "T")
        let nums: [PDFObject] = labels.enumerated().flatMap { i, l -> [PDFObject] in [.int(i), .dict(PDFDict([("P", .text(l))]))] }
        c.catalogExtras["PageLabels"] = .dict(PDFDict([("Nums", .array(nums))]))
        return try! c.write()
    }

    func write(_ d: Data, _ name: String, in sub: String) throws -> String {
        let folder = dir.appendingPathComponent(sub)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let u = folder.appendingPathComponent(name)
        try d.write(to: u)
        return u.path
    }

    func testNameFilterAndMatchingByName() throws {
        let f = BatchCompare.NameFilter.regex("_v#; -rev?")
        XCTAssertEqual(BatchCompare.NameFilter.key("/x/Plan_v1.pdf", filter: f), "plan")
        XCTAssertEqual(BatchCompare.NameFilter.key("/y/plan_v12.pdf", filter: f), "plan")
        XCTAssertEqual(BatchCompare.NameFilter.key("/y/Spec-revB.pdf", filter: f), "spec")
        XCTAssertEqual(BatchCompare.NameFilter.key("/y/a#b.pdf", filter: BatchCompare.NameFilter.regex("\\#")), "ab", "\\ makes # stand for itself")
        var s = BatchCompare.Setup(); s.ignoreInNames = "_v#"
        let m = BatchCompare.match(old: ["/o/plan_v1.pdf", "/o/spec.pdf", "/o/a_v1.pdf", "/o/a_v2.pdf"],
                                   new: ["/n/plan_v2.pdf", "/n/spec.pdf", "/n/extra.pdf", "/n/a.pdf"], setup: s) { _ in nil }
        XCTAssertEqual(m.pairs.map { ($0.oldFile as NSString).lastPathComponent + ">" + ($0.newFile as NSString).lastPathComponent }, ["plan_v1.pdf>plan_v2.pdf", "spec.pdf>spec.pdf"])
        XCTAssertEqual(m.unmatchedNew.map { ($0 as NSString).lastPathComponent }.sorted(), ["a.pdf", "extra.pdf"])
        XCTAssertEqual(m.problems.count, 1, "two old files with the same name once filtered: \(m.problems)")
        XCTAssertEqual(m.unmatchedOld.count, 2)
    }

    func testListOrderAndPageKeys() {
        var s = BatchCompare.Setup(); s.matching = .listOrder
        let m = BatchCompare.match(old: ["a", "b", "c"], new: ["x", "y"], setup: s) { _ in nil }
        XCTAssertEqual(m.pairs.count, 2); XCTAssertEqual(m.unmatchedOld, ["c"])
        s.matching = .pageLabel
        let keys: [String: [String?]] = ["old1": ["A-101", "A-102"], "old2": ["A-103"], "new": ["A-103", "A-101", nil, "A-104"]]
        let p = BatchCompare.match(old: ["old1", "old2"], new: ["new"], setup: s) { keys[$0] ?? nil }
        XCTAssertEqual(p.pairs, [BatchCompare.Pair(oldFile: "old2", newFile: "new", oldPages: [0], newPages: [0]),
                                 BatchCompare.Pair(oldFile: "old1", newFile: "new", oldPages: [0], newPages: [1])])
        XCTAssertEqual(p.unmatchedNew.count, 2, "a page without a label and a label only in the new set: \(p.unmatchedNew)")
        XCTAssertEqual(p.unmatchedOld.count, 1, "A-102 has no new page")
    }

    func testPageLabelsAndRegionTextAreRead() throws {
        let d = pdf([["Sheet A-101", "Body text"], ["Sheet A-102"]], labels: ["A-101", "A-102"])
        let doc = try XCTUnwrap(PDFDocument(data: d))
        XCTAssertEqual(BatchCompare.pageKey(doc.page(at: 1)!, matching: .pageLabel, region: nil), "A-102")
        XCTAssertEqual(BatchCompare.pageKey(doc.page(at: 0)!, matching: .regionText, region: CGRect(x: 30, y: 420, width: 200, height: 30)), "Sheet A-101")
        XCTAssertNil(BatchCompare.pageKey(doc.page(at: 0)!, matching: .regionText, region: CGRect(x: 300, y: 10, width: 50, height: 20)))
    }

    func testRunMakesEveryResultAndASummary() throws {
        let o1 = try write(pdf([["The quick brown fox.", "Same line."]]), "report_v1.pdf", in: "old")
        let n1 = try write(pdf([["The slow brown fox.", "Same line."]]), "report_v2.pdf", in: "new")
        let o2 = try write(pdf([["Unchanged text."]]), "notes.pdf", in: "old")
        let n2 = try write(pdf([["Unchanged text."]]), "notes.pdf", in: "new")
        _ = try write(pdf([["Only new."]]), "lonely.pdf", in: "new")
        var s = BatchCompare.Setup()
        s.oldItems = [dir.appendingPathComponent("old").path]; s.newItems = [dir.appendingPathComponent("new").path]
        s.ignoreInNames = "_v#"
        s.outputs.markedOld = true; s.outputs.overlay = true; s.outputs.sideBySide = true; s.outputs.consolidated = true
        s.summary = .pdf; s.outputFolder = dir.appendingPathComponent("out").path
        let m = BatchCompare.match(old: BatchCompare.files(s.oldItems, subfolders: false), new: BatchCompare.files(s.newItems, subfolders: false), setup: s) { _ in nil }
        XCTAssertEqual(m.pairs.count, 2); XCTAssertEqual(m.unmatchedNew.map { ($0 as NSString).lastPathComponent }, ["lonely.pdf"])
        let r = BatchCompare.run(m.pairs, matched: m, setup: s, context: BatchCompare.Context(producer: "T", author: "Tester"))
        XCTAssertEqual(r.failed, 0, "\(r.results.map { $0.error ?? "" })")
        func name(_ p: String) -> String { (p as NSString).lastPathComponent }
        let report = try XCTUnwrap(r.results.first { name($0.pair.oldFile) == name(o1) })
        XCTAssertGreaterThan(report.differences, 0)
        XCTAssertEqual(r.results.first { name($0.pair.oldFile) == name(o2) }?.differences, 0)
        let names = Set(r.written.map { ($0 as NSString).lastPathComponent })
        for n in ["report_v2 (compared).pdf", "report_v1 (compared).pdf", "report_v2 (consolidated).pdf", "report_v2 (overlay).pdf", "Compare result report_v2.pdf"] {
            XCTAssertTrue(names.contains(n), "\(n) in \(names)")
        }
        XCTAssertTrue(report.outputs.contains { $0.hasSuffix("report_v2 (compared).pdf") }, "the pair lists its marked copy")
        let marked = try PDFFile(data: Data(contentsOf: URL(fileURLWithPath: s.outputFolder).appendingPathComponent("report_v2 (compared).pdf")))
        XCTAssertTrue(AnnotationReader.read(marked).contains { $0.id.hasPrefix(CompareReport.markPrefix) }, "differences are comments")
        let cons = try PDFFile(data: Data(contentsOf: URL(fileURLWithPath: s.outputFolder).appendingPathComponent("report_v2 (consolidated).pdf")))
        XCTAssertTrue(AnnotationReader.read(cons).contains { $0.kind == .note && $0.page == 0 && $0.contents.contains(L("Comparison summary")) }, "the consolidated report has its summary note")
        let summary = try XCTUnwrap(r.summaryFile)
        let sf = try PDFFile(data: Data(contentsOf: URL(fileURLWithPath: summary)))
        let links = LinkTools.list(sf)
        XCTAssertTrue(links.contains { if case .file(let f, _) = $0.action { return f.hasSuffix("report_v2.pdf") }; return false }, "the summary links to the compared files")
        let text = PDFDocument(url: URL(fileURLWithPath: summary))?.string ?? ""
        XCTAssertTrue(text.contains("lonely.pdf") && text.contains("notes.pdf"), text)
        XCTAssertTrue(FileManager.default.fileExists(atPath: n1) && FileManager.default.fileExists(atPath: n2), "the originals are untouched")
        // CSV too.
        let csv = BatchCompare.csv(r)
        XCTAssertTrue(csv.hasPrefix(L("Old file")) && csv.contains("lonely.pdf") && csv.contains(L("No old version")))
    }

    func testProtectedFileNeedsItsPassword() throws {
        let plain = pdf([["Secret text here."]])
        let f = try PDFFile(data: plain)
        let locked = try Protection.protect(f, name: "locked", settings: Protection.Settings(), userPassword: "pw", ownerPassword: "owner", producer: "T")
        let o = try write(locked, "locked.pdf", in: "old"), n = try write(plain, "locked.pdf", in: "new")
        var s = BatchCompare.Setup(); s.summary = .none; s.outputFolder = dir.appendingPathComponent("out").path
        let pair = [BatchCompare.Pair(oldFile: o, newFile: n)]
        let r = BatchCompare.run(pair, matched: .init(), setup: s, context: BatchCompare.Context(producer: "T", author: "T"))
        XCTAssertNotNil(r.results.first?.error, "without its password the file is left out")
        var ctx = BatchCompare.Context(producer: "T", author: "T"); ctx.password = { _ in "pw" }
        let r2 = BatchCompare.run(pair, matched: .init(), setup: s, context: ctx)
        XCTAssertNil(r2.results.first?.error, "\(r2.results.first?.error ?? "")")
        XCTAssertEqual(r2.results.first?.differences, 0)
    }

    func testSetupFileAndCommandLine() throws {
        var s = BatchCompare.Setup(); s.oldItems = ["/a"]; s.newItems = ["/b"]; s.matching = .regionText; s.region = CGRect(x: 1, y: 2, width: 30, height: 40)
        s.pairs = [BatchCompare.Pair(oldFile: "/a/x.pdf", newFile: "/b/y.pdf", oldPages: [2], newPages: [0])]
        let back = try BatchCompare.Setup.read(try s.fileData())
        XCTAssertEqual(back.region, s.region); XCTAssertEqual(back.pairs, s.pairs); XCTAssertEqual(back.matching, .regionText)
        XCTAssertThrowsError(try BatchCompare.Setup.read(Data(#"{"oldItems":[]}"#.utf8)), "other JSON is refused")
        let o = try write(pdf([["x"]]), "one.pdf", in: "cl"), n = try write(pdf([["y"]]), "two.pdf", in: "cl")
        guard case .run(let c, let v) = try CompareCommandLine.parse(["--compare", o, n, "--make", "marked,overlay", "--visual", "--password-env", "PW"]) else { return XCTFail() }
        XCTAssertEqual(c.matching, .listOrder, "two single files pair whatever their names")
        XCTAssertEqual(c.compare.mode, .visual); XCTAssertTrue(c.outputs.overlay && c.outputs.markedNew && !c.outputs.consolidated)
        XCTAssertEqual(c.outputFolder, dir.appendingPathComponent("cl").path); XCTAssertEqual(v, "PW"); XCTAssertEqual(c.summary, .csv)
        XCTAssertThrowsError(try CompareCommandLine.parse(["--compare", o]))
        XCTAssertThrowsError(try CompareCommandLine.parse(["--compare", o, n, "--make", "nonsense"]))
        XCTAssertEqual(try CompareCommandLine.parse(["--compare-help"]), .help)
    }
}
