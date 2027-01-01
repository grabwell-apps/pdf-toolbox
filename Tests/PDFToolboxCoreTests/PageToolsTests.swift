import XCTest
@testable import PDFToolboxCore

final class PageToolsTests: XCTestCase {
    func testSelectionExpressions() throws {
        XCTAssertEqual(try PageSelection.evaluate("1-3, 5", pageCount: 10), [0, 1, 2, 4])
        XCTAssertEqual(try PageSelection.evaluate("1-6 and odd", pageCount: 10), [0, 2, 4])
        XCTAssertEqual(try PageSelection.evaluate("all and not 2-9", pageCount: 10), [0, 9])
        XCTAssertEqual(try PageSelection.evaluate("last", pageCount: 7), [6])
        XCTAssertEqual(try PageSelection.evaluate("(1-4 | 8) & even", pageCount: 10), [1, 3, 7])
        XCTAssertEqual(try PageSelection.evaluate("current", pageCount: 10, current: 3), [3])
        XCTAssertEqual(try PageSelection.evaluate("selected", pageCount: 10, selected: [2, 5]), [2, 5])
        XCTAssertEqual(try PageSelection.evaluate("3n", pageCount: 10), [2, 5, 8])
        XCTAssertEqual(try PageSelection.evaluate("2n-1", pageCount: 6), [0, 2, 4])
        XCTAssertEqual(try PageSelection.evaluate("8-", pageCount: 10), [7, 8, 9])
        XCTAssertThrowsError(try PageSelection.evaluate("1-3 and (", pageCount: 10))
        XCTAssertThrowsError(try PageSelection.evaluate("banana", pageCount: 10))
        XCTAssertEqual(PageSelection.apply(.even, to: [0, 1, 2, 3]), [1, 3])
    }

    func testOrders() {
        XCTAssertEqual(PageOrder.duplexCollate(6), [0, 5, 1, 4, 2, 3])
        XCTAssertEqual(PageOrder.duplexCollate(5), [0, 4, 1, 3, 2])
        XCTAssertEqual(PageOrder.booklet(8), [7, 0, 1, 6, 5, 2, 3, 4])
        XCTAssertEqual(PageOrder.booklet(6), [-1, 0, 1, -1, 5, 2, 3, 4])
        XCTAssertEqual(PageOrder.booklet(4, rightToLeft: true), [0, 3, 2, 1])
        XCTAssertEqual(PageOrder.oddThenEven(5), [0, 2, 4, 1, 3])
        let z = PageOrder.interleave(counts: [3, 2], paces: [1, 1], reverse: [false, true])
        XCTAssertEqual(z.map { "\($0.file):\($0.page)" }, ["0:0", "1:1", "0:1", "1:0", "0:2"])
        let r = PageOrder.insertRepeatedly(baseCount: 5, every: 2, insertPages: [0], atEnd: false)
        XCTAssertEqual(r.map { "\($0.file):\($0.page)" }, ["0:0", "0:1", "1:0", "0:2", "0:3", "1:0", "0:4"])
    }

    func testSplitPlans() {
        XCTAssertEqual(SplitPlan.everyN(3, pageCount: 7), [[0, 1, 2], [3, 4, 5], [6]])
        XCTAssertEqual(SplitPlan.after([1, 4, 20], pageCount: 6), [[0, 1], [2, 3, 4], [5]])
        XCTAssertEqual(SplitPlan.parts(3, pageCount: 7), [[0, 1, 2], [3, 4], [5, 6]])
        XCTAssertEqual(SplitPlan.afterEveryOdd(true, pageCount: 4), [[0], [1, 2], [3]])
        XCTAssertEqual(SplitPlan.atSeparators([2], pageCount: 5, removeSeparators: true), [[0, 1], [3, 4]])
        XCTAssertEqual(SplitPlan.bySize(maxBytes: 25, pageCount: 5) { $0.count * 10 }, [[0, 1], [2, 3], [4]])
        let outline = [PDFOutlineItem(title: "Intro", target: .page(1, view: []), children: []),
                       PDFOutlineItem(title: "Body", target: .page(3, view: []), children: [
                           PDFOutlineItem(title: "Part A", target: .page(4, view: []), children: [])])]
        let b = SplitPlan.byBookmarks(outline, level: 1, pageCount: 6)
        XCTAssertEqual(b.map(\.title), ["", "Intro", "Body"])
        XCTAssertEqual(b.map(\.pages), [[0], [1, 2], [3, 4, 5]])
        XCTAssertEqual(SplitPlan.byBookmarks(outline, level: 2, pageCount: 6).map(\.pages), [[0, 1, 2, 3], [4, 5]])
        let v = SplitPlan.byValue(["A", nil, "B", "B", "C"])
        XCTAssertEqual(v.map(\.value), ["A", "B", "C"])
        XCTAssertEqual(v.map(\.pages), [[0, 1], [2, 3], [4]])
    }

    func testPartNames() {
        let d = Date(timeIntervalSince1970: 0)
        XCTAssertEqual(PartNaming.name("[BASENAME]-[FILENUMBER]", base: "report", number: 3, total: 12, firstPage: 4, lastPage: 6, date: d), "report-03")
        XCTAssertEqual(PartNaming.name("[BOOKMARK_NAME] p[PAGES]", base: "x", number: 1, total: 1, firstPage: 4, lastPage: 6, bookmark: "A/B"), "A-B p5-7")
        XCTAssertEqual(PartNaming.name("", base: "x", number: 2, total: 3, firstPage: 0, lastPage: 0), "x-2")
    }

    func testLayoutMath() {
        // A portrait A4 page placed on a landscape A4 sheet: scaled to the sheet's height, centred.
        let a4 = PaperSize.a4
        let m = PageLayoutMath.placement(box: [0, 0, a4.width, a4.height], rotation: 0,
                                         into: PDFRect(0, 0, a4.height, a4.width))
        let s = a4.width / a4.height
        XCTAssertEqual(m[0], s, accuracy: 1e-9)
        XCTAssertEqual(m[4], (a4.height - a4.width * s) / 2, accuracy: 1e-6)
        XCTAssertEqual(m[5], 0, accuracy: 1e-6)
        // A page turned 90°: its top-left corner (0, h) lands at the target's top-right.
        let r = PageLayoutMath.placement(box: [0, 0, 100, 200], rotation: 90, into: PDFRect(0, 0, 200, 100))
        func apply(_ x: Double, _ y: Double) -> (Double, Double) { (r[0] * x + r[2] * y + r[4], r[1] * x + r[3] * y + r[5]) }
        let tl = apply(0, 200), br = apply(100, 0)
        XCTAssertEqual(tl.0, 200, accuracy: 1e-9); XCTAssertEqual(tl.1, 100, accuracy: 1e-9)
        XCTAssertEqual(br.0, 0, accuracy: 1e-9); XCTAssertEqual(br.1, 0, accuracy: 1e-9)
        for rot in [180, 270] {
            let q = PageLayoutMath.placement(box: [10, 20, 110, 220], rotation: rot, into: PDFRect(0, 0, 400, 400))
            let pts = [(10.0, 20.0), (110.0, 220.0)].map { (q[0] * $0.0 + q[2] * $0.1 + q[4], q[1] * $0.0 + q[3] * $0.1 + q[5]) }
            let xs = pts.map(\.0).sorted(), ys = pts.map(\.1).sorted()
            let (w, h) = PageLayoutMath.displayedSize(box: [10, 20, 110, 220], rotation: rot)
            XCTAssertEqual(xs[1] - xs[0], w * min(400 / w, 400 / h), accuracy: 1e-6)
            XCTAssertEqual((xs[0] + xs[1]) / 2, 200, accuracy: 1e-6)
            XCTAssertEqual((ys[0] + ys[1]) / 2, 200, accuracy: 1e-6)
        }
        // Crop rectangle drawn on a page shown turned 90° maps back to the page's own coordinates.
        XCTAssertEqual(PageLayoutMath.unrotate(PDFRect(0, 0, 50, 20), box: [0, 0, 100, 200], rotation: 90), [80, 0, 100, 50])

        let cells = PageLayoutMath.cells(sheet: PaperSize("t", 200, 100), rows: 1, cols: 2, margin: 0, gap: 0, order: .rows, rightToLeft: false)
        XCTAssertEqual(cells, [PDFRect(0, 0, 100, 100), PDFRect(100, 0, 100, 100)])
        let rtl = PageLayoutMath.cells(sheet: PaperSize("t", 200, 100), rows: 1, cols: 2, margin: 0, gap: 0, order: .rows, rightToLeft: true)
        XCTAssertEqual(rtl[0].x, 100)
        let cols = PageLayoutMath.cells(sheet: PaperSize("t", 200, 200), rows: 2, cols: 2, margin: 0, gap: 0, order: .columns, rightToLeft: false)
        XCTAssertEqual(cols[1], PDFRect(0, 0, 100, 100))
        XCTAssertTrue(PageLayoutMath.grid(for: 2, landscape: true) == (1, 2))
        XCTAssertTrue(PageLayoutMath.grid(for: 6, landscape: false) == (3, 2))

        let sides = PageLayoutMath.bookletSides(pageCount: 8, sheetsPerSignature: 1)
        XCTAssertEqual(sides.map { [$0.left, $0.right] }, [[3, 0], [1, 2], [7, 4], [5, 6]])
        let tiles = PageLayoutMath.posterTiles(w: 100, h: 100, scale: 2, tile: (w: 100, h: 100), overlap: 0)
        XCTAssertEqual(tiles.count, 4)
        XCTAssertEqual(tiles[0], PDFRect(0, 100, 100, 100))
        let cut = PageLayoutMath.tiles(w: 100, h: 200, verticalCuts: [], horizontalCuts: [100])
        XCTAssertEqual(cut, [PDFRect(0, 100, 100, 100), PDFRect(0, 0, 100, 100)])
        XCTAssertEqual(PaperSize.a4.width, 595.28, accuracy: 0.01)
    }
}

final class PageTargetTests: XCTestCase {
    func testTargets() throws {
        XCTAssertEqual(try PageTarget(choice: .selected).resolve(pageCount: 5, current: 2, selected: []), [2], "nothing selected: the current page")
        XCTAssertEqual(try PageTarget(choice: .selected).resolve(pageCount: 5, current: 2, selected: [4, 1]), [1, 4])
        XCTAssertEqual(try PageTarget(choice: .all, subset: .even).resolve(pageCount: 5, current: 0, selected: []), [1, 3])
        XCTAssertEqual(try PageTarget(choice: .typed, text: "2-5", subset: .odd).resolve(pageCount: 6, current: 0, selected: []), [2, 4])
        XCTAssertThrowsError(try PageTarget(choice: .typed, text: "x").resolve(pageCount: 6, current: 0, selected: []))
    }

    func testContentQueries() throws {
        let f = try PDFFile(data: PDFCoreTests.sample(pages: 3))
        XCTAssertEqual(PageContentQuery.pages(f, kind: .links), [0])
        XCTAssertEqual(PageContentQuery.pages(f, kind: .formFields), [0])
        XCTAssertEqual(PageContentQuery.pages(f, kind: .comments), [])
        XCTAssertEqual(PageContentQuery.pages(f, kind: .bookmarks), [0, 1, 2])
        XCTAssertEqual(PageContentQuery.pages(f, kind: .noText, texts: ["a", " ", "b"]), [1])
        let o = f.outline
        XCTAssertEqual(PageContentQuery.pages(of: [o[0]], wholeSections: true, outline: o, pageCount: 3), [0])
        XCTAssertEqual(PageContentQuery.pages(of: [o[1]], wholeSections: false, outline: o, pageCount: 3), [1])
    }
}

final class PresetTests: XCTestCase {
    func testPresets() {
        let suite = "presets.test.\(UUID().uuidString)"
        let d = UserDefaults(suiteName: suite)!
        defer { d.removePersistentDomain(forName: suite) }
        let p = PresetStore(defaults: d)
        var s = SplitSettings(); s.method = .size; s.maxMB = 5
        p.save(s, name: "Email size", tool: "split")
        XCTAssertEqual(p.names("split"), ["Email size"])
        XCTAssertEqual(PresetStore(defaults: d).load(SplitSettings.self, name: "Email size", tool: "split")?.maxMB, 5, "kept across launches")
        XCTAssertEqual(p.duplicate("Email size", tool: "split"), "Email size copy")
        p.rename("Email size copy", to: "Small", tool: "split")
        XCTAssertEqual(p.names("split"), ["Email size", "Small"])
        p.remove("Small", tool: "split")
        XCTAssertEqual(p.names("split"), ["Email size"])
        XCTAssertEqual(p.names("merge"), [])
    }
}
