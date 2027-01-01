import XCTest
import PDFKit
import CoreGraphics
@testable import PDFToolboxCore

/// The page engine and page tools, checked by reading outputs back with our reader and with PDFKit.
final class PageEngineTests: XCTestCase {
    func file(_ n: Int) throws -> PDFFile { try PDFFile(data: PDFCoreTests.sample(pages: n)) }
    func texts(_ d: Data) -> [String] { PDFTextReader.pages(d).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) } }

    func testMergeOptions() throws {
        let a = try file(3), b = try file(2)
        var o = MergeOptions()
        o.blankAfterOddFiles = true
        o.bookmarks = .perFileWithInner
        let out = try PageTools.merge([PageInput(file: a, name: "First.pdf"), PageInput(file: b, name: "Second.pdf", pages: [1, 0])],
                                      options: o, producer: "test")
        XCTAssertEqual(texts(out), ["Page 1", "Page 2", "Page 3", "", "Page 2", "Page 1"])
        let r = try PDFFile(data: out)
        XCTAssertEqual(r.outline.map(\.title), ["First", "Second"])
        XCTAssertEqual(r.outline[0].children.map(\.title), ["Chapter 1", "Chapter 2", "Chapter 3"])
        guard case .page(let p, _) = r.outline[1].target else { return XCTFail() }
        XCTAssertEqual(p, 4, "the second file starts after the blank page")
        XCTAssertEqual(r.outline[1].children.map(\.title), ["Chapter 1", "Chapter 2"])
        guard case .page(let c1, _) = r.outline[1].children[0].target else { return XCTFail() }
        XCTAssertEqual(c1, 5, "bookmarks follow their pages when the order changes")
        // Labels kept: i ii 1 (blank → 2) then the second file's ii i.
        XCTAssertEqual(PDFPageLabelRange.labels(r.pageLabelRanges, pageCount: r.pageCount), ["i", "ii", "1", "2", "ii", "i"])
    }

    func testMergeContentsPageAndSameWidth() throws {
        let a = try file(2)
        // A second file with small pages.
        let small = PDFDocument(data: PDFCoreTests.sample(pages: 1))!
        small.page(at: 0)!.setBounds(CGRect(x: 0, y: 396, width: 306, height: 396), for: .mediaBox)
        let b = try PDFFile(data: small.dataRepresentation()!)
        var o = MergeOptions()
        o.contentsPage = true
        o.sameWidth = true
        o.labels = .continuous
        let out = try PageTools.merge([PageInput(file: a, name: "Alpha.pdf"), PageInput(file: b, name: "Beta.pdf")], options: o, producer: "test")
        let doc = try XCTUnwrap(PDFDocument(data: out))
        XCTAssertEqual(doc.pageCount, 4)
        let toc = doc.page(at: 0)!.string ?? ""
        XCTAssertTrue(toc.contains("Contents") && toc.contains("Alpha") && toc.contains("Beta"), toc)
        let links = doc.page(at: 0)!.annotations.filter { $0.type == "Link" }
        XCTAssertEqual(links.count, 2)
        XCTAssertEqual(links.compactMap { $0.destination?.page }.map { doc.index(for: $0) }.sorted(), [1, 3])
        XCTAssertEqual(doc.page(at: 3)!.bounds(for: .cropBox).width, 612, accuracy: 0.5, "scaled to the first page's width")
        XCTAssertEqual(doc.page(at: 3)!.bounds(for: .cropBox).height, 792, accuracy: 0.5)
        XCTAssertEqual(doc.page(at: 3)!.string?.contains("Page 1"), true)
    }

    func testExtractKeepsWhatBelongsToThePages() throws {
        let a = try file(4)
        let out = try PageTools.extract(PageInput(file: a, name: "a.pdf", pages: [3, 1]), producer: "test")
        let r = try PDFFile(data: out)
        XCTAssertEqual(texts(out), ["Page 4", "Page 2"])
        XCTAssertEqual(r.outline.map(\.title), ["Chapter 2", "Chapter 4"], "bookmarks of removed pages are gone")
        XCTAssertEqual(r.outline[0].children.map(\.title), ["Section 2.1"])
        XCTAssertEqual(PDFPageLabelRange.labels(r.pageLabelRanges, pageCount: 2), ["2", "ii"])
        XCTAssertEqual(r.namedDestinations.map(\.name), ["last"])
        XCTAssertNil(r.dict(r.catalog["AcroForm"]), "the field was on page 1, which isn't in the output")
    }

    func testSplitPartsAndSizes() throws {
        let a = try file(5)
        let parts = try PageTools.split(PageInput(file: a, name: "a.pdf"), parts: SplitPlan.everyN(2, pageCount: 5), producer: "test")
        XCTAssertEqual(parts.map(\.pages), [[0, 1], [2, 3], [4]])
        XCTAssertEqual(parts.map { texts($0.data) }, [["Page 1", "Page 2"], ["Page 3", "Page 4"], ["Page 5"]])
        let meter = PageSizeMeter(a)
        let one = meter.bytes([0]), two = meter.bytes([0, 1])
        XCTAssertGreaterThan(two, one)
        XCTAssertLessThan(two, one * 2, "the shared font is counted once")
        let plan = SplitPlan.bySize(maxBytes: two, pageCount: 5) { meter.bytes($0) }
        XCTAssertGreaterThan(plan.count, 1)
        XCTAssertTrue(plan.allSatisfy { $0.count == 1 || meter.bytes($0) <= two })
        XCTAssertEqual(plan.flatMap { $0 }, Array(0..<5))
    }

    func testPageChanges() throws {
        let a = try file(1)
        let base = OutPage(a, 0)
        XCTAssertEqual(base.rotated(by: 90).rotated(by: -180).rotation, 270)
        // Resize to A4 landscape, then check the text still shows and the size is right.
        let a4 = PaperSize.a4.landscape
        let resized = base.resized(to: a4.width, a4.height)
        let margins = base.withMargins(left: 10, bottom: 20, right: 30, top: 40)
        XCTAssertEqual(margins.mediaBox, [-10, -20, 642, 832])
        let turned = base.rotated(by: 90).withMargins(left: 10, bottom: 0, right: 0, top: 0)
        XCTAssertEqual(turned.mediaBox, [0, -10, 612, 792], "left as shown is the bottom of a page turned 90°")
        let cropped = base.cropped(to: PDFRect(0, 0, 306, 396))
        let flipped = base.flipped(horizontally: true)
        let job = PageJob(producer: "test")
        let out = try job.write([resized, margins, cropped, flipped, base.scaledContent(0.5)])
        let doc = try XCTUnwrap(PDFDocument(data: out))
        XCTAssertEqual(doc.page(at: 0)!.bounds(for: .mediaBox).size, CGSize(width: a4.width, height: a4.height))
        XCTAssertEqual(doc.page(at: 0)!.string?.contains("Page 1"), true)
        XCTAssertEqual(doc.page(at: 2)!.bounds(for: .cropBox), CGRect(x: 0, y: 0, width: 306, height: 396))
        // The link annotation moves with the content when the page is scaled.
        let r = try PDFFile(data: out)
        let rect0 = r.dict(r.array(r.pages[0].dict["Annots"])?.first)?["Rect"]?.arrayValue?.compactMap(\.numberValue) ?? []
        XCTAssertEqual(rect0.count, 4)
        let s = a4.height / 792
        XCTAssertEqual(rect0[2] - rect0[0], 50 * s, accuracy: 0.01)
        let rect3 = r.dict(r.array(r.pages[3].dict["Annots"])?.first)?["Rect"]?.arrayValue?.compactMap(\.numberValue) ?? []
        XCTAssertEqual(rect3, [562, 0, 612, 50], "a flipped page's link moves to the other side")
    }

    func testNUpBookletPosterTilesStack() throws {
        let a = try file(4)
        let pages = (0..<4).map { OutPage(a, $0) }
        let job = PageJob(producer: "test")
        let sheets = try job.nUp(pages, sheet: PaperSize.a4.landscape, rows: 1, cols: 2, style: .init(frame: true))
        XCTAssertEqual(sheets.count, 2)
        let booklet = try job.booklet(pages, sheet: PaperSize.a4)
        let poster = try job.poster(pages[0], scale: 2, tile: PaperSize.letter)
        XCTAssertEqual(poster.count, 4)
        let halves = PageJob.tiles(pages[1], verticalCuts: [306], horizontalCuts: [])
        let tall = try job.stack(Array(pages.prefix(2)))
        let out = try job.write(sheets + booklet + poster + halves + [tall])
        let doc = try XCTUnwrap(PDFDocument(data: out))
        XCTAssertEqual(doc.pageCount, 2 + 2 + 4 + 2 + 1)
        let t0 = doc.page(at: 0)!.string ?? ""
        XCTAssertTrue(t0.contains("Page 1") && t0.contains("Page 2"), t0)
        let b0 = doc.page(at: 2)!.string ?? ""
        XCTAssertTrue(b0.contains("Page 4") && b0.contains("Page 1"), "booklet front: last and first page, \(b0)")
        XCTAssertEqual(doc.page(at: 10)!.bounds(for: .mediaBox).height, 1584, accuracy: 0.5)
        XCTAssertEqual(doc.page(at: 8)!.bounds(for: .cropBox).width, 306, accuracy: 0.5)
        // Bookmarks follow pages onto sheets.
        let r = try PDFFile(data: out)
        guard case .page(let p, _) = r.outline[2].target else { return XCTFail() }
        XCTAssertEqual(p, 1, "page 3 is on the second sheet")
        // Page labels are left out once sheets show several pages… (the first output page showing a page wins)
        _ = r
    }

    func testLayersAndContentsFromBookmarks() throws {
        let a = try file(3)
        let stamp = try PDFFile(data: PageGenerator.textPages("CONFIDENTIAL", style: .init(size: 40), size: CGSize(width: 612, height: 792)))
        let job = PageJob(producer: "test")
        let over = try job.layered(OutPage(a, 0).rotated(by: 90), with: OutPage(stamp, 0), under: false)
        let under = try job.layered(OutPage(a, 1), with: OutPage(stamp, 0), under: true)
        let withTOC = try PageTools.contentsFromBookmarks(a, pages: [over, under, OutPage(a, 2)], at: 0, depth: 2, title: "Contents")
        XCTAssertEqual(withTOC.count, 4)
        let out = try job.write(withTOC)
        let doc = try XCTUnwrap(PDFDocument(data: out))
        let toc = doc.page(at: 0)!.string ?? ""
        XCTAssertTrue(toc.contains("Chapter 1") && toc.contains("Section 2.1"), toc)
        XCTAssertEqual(doc.page(at: 0)!.annotations.filter { $0.type == "Link" }.count, 4)
        XCTAssertTrue((doc.page(at: 1)!.string ?? "").contains("CONFIDENTIAL"))
        XCTAssertTrue((doc.page(at: 2)!.string ?? "").contains("CONFIDENTIAL"))
        XCTAssertEqual(doc.page(at: 1)!.rotation, 90)
    }

    func testProtectedInputs() throws {
        let enc = PDFCoreTests.encrypted(PDFCoreTests.sample(pages: 2), user: "open", owner: "boss")
        let f = try PDFFile(data: enc)
        XCTAssertThrowsError(try PageTools.extract(PageInput(file: f, name: "locked.pdf", pages: [0]), producer: "t")) {
            XCTAssertEqual($0 as? PageToolError, .needsPassword("locked.pdf"))
        }
        XCTAssertTrue(f.authenticate(password: "open"))
        // With the user password: extracting keeps the protection.
        let part = try PageTools.extract(PageInput(file: f, name: "locked.pdf", pages: [1]), producer: "t")
        XCTAssertTrue(PDFDocument(data: part)!.isLocked)
        // …but removing it, or merging it behind another file, needs the owner password.
        XCTAssertThrowsError(try PageTools.extract(PageInput(file: f, name: "locked.pdf"), producer: "t", keepProtection: false))
        let plain = try file(1)
        XCTAssertThrowsError(try PageTools.merge([PageInput(file: plain, name: "plain.pdf"), PageInput(file: f, name: "locked.pdf")], producer: "t")) {
            XCTAssertEqual($0 as? PageToolError, .notAllowed("locked.pdf", "copying its pages into another file"))
        }
        // As the first file its protection carries over to the merged file.
        let merged = try PageTools.merge([PageInput(file: f, name: "locked.pdf"), PageInput(file: plain, name: "plain.pdf")], producer: "t")
        let md = PDFDocument(data: merged)!
        XCTAssertTrue(md.isLocked)
        XCTAssertTrue(md.unlock(withPassword: "open"))
        XCTAssertEqual(md.pageCount, 3)
        // Owner password: allowed.
        let g = try PDFFile(data: enc)
        XCTAssertTrue(g.authenticate(password: "boss"))
        let open = try PageTools.merge([PageInput(file: plain, name: "plain.pdf"), PageInput(file: g, name: "locked.pdf")], producer: "t")
        XCTAssertFalse(PDFDocument(data: open)!.isLocked)
    }

    func testBlankAndDuplicateDetection() throws {
        let data = PageGenerator.pdf([
            (size: CGSize(width: 200, height: 200), draw: { ctx, _ in ctx.fill(CGRect(x: 50, y: 60, width: 40, height: 30)) }),
            (size: CGSize(width: 200, height: 200), draw: { _, _ in }),
            (size: CGSize(width: 200, height: 200), draw: { ctx, _ in ctx.fill(CGRect(x: 50, y: 60, width: 40, height: 30)) }),
            (size: CGSize(width: 200, height: 200), draw: { ctx, _ in ctx.setFillColor(gray: 0, alpha: 1); ctx.fill(CGRect(x: 120, y: 120, width: 1, height: 1)) }),
        ])
        let doc = try XCTUnwrap(PageRender.document(data))
        XCTAssertEqual(PageRender.blankPages(doc), [1, 3], "a single speck still counts as blank")
        XCTAssertEqual(PageRender.blankPages(doc, tolerance: 0), [1])
        let prints = (0..<4).map { PageRender.fingerprint(doc, page: $0) }
        XCTAssertEqual(PageRender.duplicateGroups(prints).first, [0, 2])
        let b = try XCTUnwrap(PageRender.contentBounds(doc, page: 0))
        XCTAssertEqual(b.x, 50, accuracy: 1.5); XCTAssertEqual(b.y, 60, accuracy: 1.5)
        XCTAssertEqual(b.w, 40, accuracy: 1.5); XCTAssertEqual(b.h, 30, accuracy: 1.5)
        XCTAssertNil(PageRender.contentBounds(doc, page: 1))
    }

    func testLabelCompression() {
        let parts: [(PDFPageLabelRange.Style?, String, Int)] = [(.lowerRoman, "", 1), (.lowerRoman, "", 2), (.decimal, "", 1), (.decimal, "", 2), (.decimal, "A-", 1)]
        let r = PageJob.compressLabels(parts)
        XCTAssertEqual(r.map(\.start), [0, 2, 4])
        XCTAssertEqual(PDFPageLabelRange.labels(r, pageCount: 5), ["i", "ii", "1", "2", "A-1"])
        XCTAssertEqual(PageJob.compressLabels([(.decimal, "", 1), (.decimal, "", 2)]), [], "plain numbers need no labels")
    }
}

final class PageToolWindowsTests: XCTestCase {
    func testAlternateAndInsertRepeatedly() throws {
        let a = try PDFFile(data: PDFCoreTests.sample(pages: 3)), b = try PDFFile(data: PDFCoreTests.sample(pages: 2))
        let z = try PageTools.alternate([PageInput(file: a, name: "a"), PageInput(file: b, name: "b")], paces: [1, 1], reverse: [false, true], producer: "t")
        XCTAssertEqual(PDFTextReader.pages(z).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }, ["Page 1", "Page 2", "Page 2", "Page 1", "Page 3"])
        let r = try PageTools.insertRepeatedly(base: PageInput(file: a, name: "a"), insert: PageInput(file: b, name: "b", pages: [0]), every: 1, atEnd: false, producer: "t")
        XCTAssertEqual(PDFDocument(data: r)?.pageCount, 6, "A1 B A2 B A3 B: every full group gets the insert")
    }

    func testSplitSettings() throws {
        let f = try PDFFile(data: PDFCoreTests.sample(pages: 6))
        var s = SplitSettings()
        s.method = .afterPages; s.afterPages = "2, 4"
        XCTAssertEqual(try s.plan(f).map(\.pages), [[0, 1], [2, 3], [4, 5]])
        s.method = .bookmarks; s.bookmarkPattern = "Chapter [24]"
        XCTAssertEqual(try s.plan(f).map(\.title), ["", "Chapter 2", "Chapter 4"])
        s.bookmarkPattern = "(unclosed"
        XCTAssertThrowsError(try s.plan(f))
        s.method = .textChanges; s.textPattern = #"Invoice (\d+)"#
        let texts = ["Invoice 7", "more", "Invoice 9", "Invoice 9", "x", "Invoice 3"]
        let plan = try s.plan(f, inputs: .init(texts: { texts }))
        XCTAssertEqual(plan.map(\.title), ["7", "9", "3"])
        XCTAssertEqual(plan.map(\.pages), [[0, 1], [2, 3, 4], [5]])
        s.method = .textMatches; s.textPattern = "Page \\d of"
        XCTAssertEqual(try s.plan(f, inputs: .init(texts: { ["a", "Page 2 of 2", "b", "c", "Page 3 of 3", "d"] })).map(\.pages), [[0, 1], [2, 3, 4], [5]])
        s.method = .blankPages; s.removeSeparators = true
        XCTAssertEqual(try s.plan(f, inputs: .init(blankPages: { [2] })).map(\.pages), [[0, 1], [3, 4, 5]])
    }
}
