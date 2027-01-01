import AppKit
import PDFKit
import SwiftUI
import PDFToolboxCore

/// M2 self-tests: page changes in a document (with undo), the page grid, copy and paste through the recording
/// gateway, the Merge and Split tools, and the page dialogs.
extension SelfTest {
    static func text(_ d: PDFFileDocument, _ i: Int) -> String { d.pdf?.page(at: i)?.string ?? "" }

    static func pageTests(_ dir: URL, _ gw: RecordingGateway) throws {
        let url = dir.appendingPathComponent("pages.pdf")
        try richSample(url)
        let (doc, wc) = try makeController(url)
        check(doc.pageCount == 5, "page sample has 5 pages")
        doc.undoManager?.groupsByEvent = false

        // Rotate, undo, redo (T-A2.56).
        doc.rotate([1], by: 90)
        check(doc.pdf?.page(at: 1)?.rotation == 90 && doc.hasContentEdits, "rotate page 2 right")
        check(doc.isDocumentEdited, "a page change marks the document edited")
        doc.undoManager?.undo()
        check(doc.pdf?.page(at: 1)?.rotation == 0, "undo puts the rotation back")
        doc.undoManager?.redo()
        check(doc.pdf?.page(at: 1)?.rotation == 90, "redo turns it again")

        // Delete keeps the outline, links and named destinations of the pages that stay (T-A2.48).
        doc.delete([3])
        check(doc.pageCount == 4 && text(doc, 3).contains("Page 5"), "delete page 4")
        let saved = try doc.data(ofType: "com.adobe.pdf")
        let sdoc = PDFDocument(data: saved)
        check(sdoc?.outlineRoot?.numberOfChildren == 3, "saved file keeps all three bookmarks")
        check(sdoc?.outlineRoot?.child(at: 2)?.destination?.page.map { sdoc!.index(for: $0) } == 3, "the last bookmark follows its page")
        check((try? PDFFile(data: saved))?.namedDestinations.map(\.name).sorted() == ["chapter-2", "summary"], "named destinations kept")
        check(CatalogReader.attachments(sdoc!.documentRef!).map(\.name).contains("notes.txt"), "attached files kept")

        // Move and reorder (T-A2.51, T-A2.53).
        doc.move([3], to: 0)
        check(text(doc, 0).contains("Page 5"), "move the last page to the front")
        doc.reorder(PageOrder.reversed(doc.pageCount), name: "Reverse")
        check(text(doc, 3).contains("Page 5"), "reverse the pages")
        doc.swap(0, 3)
        check(text(doc, 0).contains("Page 5"), "swap two pages")

        // Grid, selection, copy and paste (T-A2.1, T-A2.45).
        wc.showGrid(true)
        check(wc.isGridShown && wc.pageGrid.collection.numberOfItems(inSection: 0) == 4, "page grid shows every page")
        wc.pageGrid.select([1, 2])
        check(wc.selectedPageIndices == [1, 2], "grid selection drives page commands")
        wc.copySelectedPages(nil)
        check((gw.clipboard as? Data).flatMap { PDFDocument(data: $0)?.pageCount } == 2, "copy pages puts a 2-page PDF on the clipboard")
        wc.pastePages(at: 4)
        check(doc.pageCount == 6 && wc.pageGrid.selectedPages == [4, 5], "paste adds the pages and selects them")
        wc.pageGrid.onMove?([5], 0)
        check(doc.pageCount == 6 && wc.pageGrid.selectedPages == [0], "dragging a page moves it and keeps it selected")
        gw.clipboard = "Pasted words for a new page."
        wc.pastePages(at: 0)
        check(text(doc, 0).contains("Pasted words"), "pasting text makes a text page")
        wc.pageGrid.onDelete?([0])
        check(doc.pageCount == 6, "Delete in the grid removes the page")
        wc.deletePages(Array(0..<doc.pageCount))
        check(doc.pageCount == 6 && gw.log.last == "alert A PDF needs at least one page", "deleting every page is refused")

        // Insert blank pages, files and duplicates (T-A2.39, T-A2.40, T-A2.47).
        doc.insertBlank(count: 2, size: .a4, at: 1)
        check(doc.pageCount == 8 && text(doc, 1).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, "insert two blank pages")
        let other = dir.appendingPathComponent("other.pdf")
        try samplePDF(pages: 3).write(to: other)
        wc.insertFiles([other], at: 0)
        check(doc.pageCount == 11 && text(doc, 0).contains("Page 1 of the sample"), "dropping a PDF inserts its pages")
        doc.duplicate([0, 1], copies: 1, collate: true)
        check(doc.pageCount == 13, "duplicate two pages")
        let undoCount = doc.pageCount
        doc.undoManager?.undo()
        check(doc.pageCount == undoCount - 2, "undo the duplicate")

        // Crop, size, labels, contents page, sheet layout (T-A2.60–T-A2.76).
        doc.transform([0], name: "Crop") { _, p in p.cropped(to: PDFRect(0, 0, 300, 400)) }
        check(doc.pdf?.page(at: 0)?.bounds(for: .cropBox).size == CGSize(width: 300, height: 400), "crop a page")
        doc.transform([1], name: "Size") { _, p in p.resized(to: PaperSize.letter.width, PaperSize.letter.height) }
        check(doc.pdf?.page(at: 1)?.bounds(for: .mediaBox).size == CGSize(width: 612, height: 792), "change a page to Letter")
        doc.setLabels([PDFPageLabelRange(start: 0, style: .lowerRoman), PDFPageLabelRange(start: 2, style: .decimal)])
        check(Array(doc.pageLabels.prefix(4)) == ["i", "ii", "1", "2"], "page labels set")
        doc.rebuild("Contents", goTo: 0) { f, cur in try PageTools.contentsFromBookmarks(f, pages: cur, at: 0, depth: 2, title: "Contents") }
        check(text(doc, 0).contains("Contents") && text(doc, 0).contains("Introduction"), "contents page from bookmarks")
        let before = doc.pageCount
        var layout = SheetLayout(); layout.perSheet = 2
        doc.rebuildWithJob("2-up") { _, cur, job in try layout.apply(cur, job: job) }
        check(doc.pageCount == (before + 1) / 2, "two pages per sheet")
        doc.undoManager?.undo()
        check(doc.pageCount == before, "undo pages per sheet")
        wc.viewer.lastSnapshotArea = (0, CGRect(x: 10, y: 10, width: 100, height: 120))
        gw.buttonAnswers = [0]
        wc.cropToSelectedArea(nil)
        check(doc.pdf?.page(at: 0)?.bounds(for: .cropBox).size == CGSize(width: 100, height: 120), "crop to the drawn area")

        // Blank pages are found and removed (T-A2.49).
        doc.insertBlank(count: 1, size: nil, at: 2)
        if let data = doc.currentData, let cg = PageRender.document(data) {
            check(PageRender.blankPages(cg).contains(2), "the inserted blank page is found as blank")
        } else { check(false, "render the document") }

        // Dialogs lay out (no content out of reach) without showing.
        let ctx = PageContext(doc: doc, current: 0, selected: [0, 1])
        let views: [(String, NSView)] = [
            ("insert blank", NSHostingController(rootView: InsertBlankDialog(ctx: ctx, close: {})).view),
            ("delete", NSHostingController(rootView: DeletePagesDialog(ctx: ctx, close: {})).view),
            ("extract", NSHostingController(rootView: ExtractPagesDialog(ctx: ctx, close: {})).view),
            ("duplicate", NSHostingController(rootView: DuplicatePagesDialog(ctx: ctx, close: {})).view),
            ("move", NSHostingController(rootView: MovePagesDialog(ctx: ctx, close: {})).view),
            ("reorganise", NSHostingController(rootView: ReorganiseDialog(ctx: ctx, close: {})).view),
            ("size", NSHostingController(rootView: PageSizeDialog(ctx: ctx, close: {})).view),
            ("crop", NSHostingController(rootView: CropDialog(ctx: ctx, close: {})).view),
            ("labels", NSHostingController(rootView: PageLabelsDialog(ctx: ctx, close: {})).view),
            ("blank", NSHostingController(rootView: FindPagesDialog(ctx: ctx, kind: .blank, close: {})).view),
            ("contents", NSHostingController(rootView: ContentsDialog(ctx: ctx, close: {})).view),
            ("overlay", NSHostingController(rootView: OverlayDialog(ctx: ctx, close: {})).view),
            ("halve", NSHostingController(rootView: HalveDialog(ctx: ctx, close: {})).view),
            ("layout", NSHostingController(rootView: SheetLayoutDialog(ctx: ctx, close: {})).view),
            ("select", NSHostingController(rootView: SelectPagesDialog(ctx: ctx, close: {}, select: { _ in })).view),
        ]
        for (name, v) in views {
            let s = v.fittingSize
            check(s.width >= 400 && s.height > 100 && s.height < 1400, "\(name) dialog fits (\(Int(s.width))×\(Int(s.height)))")
        }

        // Extract to a file (T-A2.37).
        let extracted = dir.appendingPathComponent("extracted.pdf")
        try doc.extractData([0, 1]).write(to: extracted)
        check(PDFDocument(url: extracted)?.pageCount == 2, "extract two pages to a new file")
        doc.close()

        try protectedPageTests(dir, gw)
        try mergeSplitTests(dir, gw)
    }

    /// A protected document stays protected after page changes; its pages go elsewhere only with the owner password.
    static func protectedPageTests(_ dir: URL, _ gw: RecordingGateway) throws {
        let url = dir.appendingPathComponent("locked-pages.pdf")
        let plain = PDFDocument(data: samplePDF(pages: 3))!
        try plain.dataRepresentation(options: [PDFDocumentWriteOption.userPasswordOption: "open", PDFDocumentWriteOption.ownerPasswordOption: "boss"])!.write(to: url)
        let (doc, wc) = try makeController(url)
        doc.undoManager?.groupsByEvent = false
        gw.answers = ["open"]
        check(wc.askPasswordIfNeeded(), "open the protected document with its user password")
        doc.rotate([0], by: 90)
        check(doc.pdf?.page(at: 0)?.rotation == 90, "rotate a page of a protected document")
        let saved = try doc.data(ofType: "com.adobe.pdf")
        let sd = PDFDocument(data: saved)
        check(sd?.isLocked == true && sd?.unlock(withPassword: "open") == true, "saved file keeps its password")
        // Its pages pasted into another document need the owner password.
        wc.copySelectedPages(nil)
        let otherURL = dir.appendingPathComponent("target.pdf")
        try samplePDF(pages: 1).write(to: otherURL)
        let (od, owc) = try makeController(otherURL)
        gw.answers = ["open", nil]
        owc.pastePages(at: 1)
        check(od.pageCount == 1, "the user password isn’t enough to paste protected pages elsewhere")
        gw.answers = ["boss"]
        owc.pastePages(at: 1)
        check(od.pageCount == 2, "the owner password allows it")
        // Pasting back into the same document needs no extra password.
        let n = doc.pageCount
        wc.pastePages(at: n)
        check(doc.pageCount == n + 1, "pages copied from a protected document paste back into it")
        od.close(); doc.close()
    }

    static func mergeSplitTests(_ dir: URL, _ gw: RecordingGateway) throws {
        let a = dir.appendingPathComponent("A report.pdf"), b = dir.appendingPathComponent("B notes.pdf")
        try richSample(a)
        try samplePDF(pages: 3).write(to: b)
        let m = MergeModel()
        check(m.add([b, a]) == 2 && m.items.count == 2, "merge list adds files")
        m.sort(by: .name, ascending: true)
        check(m.items.first?.url == a, "sort the list by name")
        m.items[1].range = "1-2"
        m.options.contentsPage = true
        m.options.bookmarks = .perFileWithInner
        let merged = try m.build()
        let md = PDFDocument(data: merged)
        check(md?.pageCount == 1 + 5 + 2, "merge 5 + 2 pages after a contents page")
        check(md?.outlineRoot?.numberOfChildren == 2 && md?.outlineRoot?.child(at: 0)?.numberOfChildren == 3, "one bookmark per file, with its own inside")
        let out = dir.appendingPathComponent("merged.pdf")
        gw.saveAnswers = [out]
        check(m.run() == out && FileManager.default.fileExists(atPath: out.path), "merge writes the file")
        check(gw.log.last?.hasPrefix("after-saving open") == true, "the merged file opens after saving")
        // Presets (T-A15.25).
        AppModel.shared.presets.save(m.options, name: "With contents", tool: "merge")
        check(AppModel.shared.presets.load(MergeOptions.self, name: "With contents", tool: "merge")?.contentsPage == true, "save and load a merge preset")
        // List files (T-A2.12).
        let text = m.listText() + dir.appendingPathComponent("missing.pdf").path + "\nnotes.txt\n"
        let m2 = MergeModel()
        let problems = m2.loadList(text)
        check(m2.items.count == 2 && m2.items[1].range == "1-2" && problems.count == 2, "load a list: ranges kept, missing and wrong files reported")
        m2.mode = .alternate
        check(PDFDocument(data: try m2.build())?.pageCount == 7, "alternate pages from two files")
        m2.mode = .insertRepeatedly; m2.every = 2
        check(PDFDocument(data: try m2.build())?.pageCount == 5 + 2 * 3, "insert two pages after every two pages")

        // Split (T-A2.26–T-A2.31, T-A2.79).
        let s = SplitModel()
        s.choose(a)
        s.settings.method = .everyN; s.settings.n = 2
        s.refreshPreview()
        check(s.preview.hasPrefix("3 files"), "split preview counts the parts")
        let parts = s.run()
        check(parts.map(\.lastPathComponent) == ["A report-1.pdf", "A report-2.pdf", "A report-3.pdf"], "split every 2 pages names the files \(parts.map(\.lastPathComponent))")
        check(PDFDocument(url: parts[2])?.pageCount == 1, "the last part has the last page")
        s.settings.method = .bookmarks; s.settings.naming = "[BOOKMARK_NAME]"
        let byBookmark = s.run()
        check(byBookmark.map(\.lastPathComponent) == ["Introduction.pdf", "Results.pdf", "Appendix.pdf"], "split by bookmarks names files after them")
        check(PageRender.document(s.separatorSheet()).map { PageRender.barcodes($0, page: 0) }?.contains(SplitModel.separatorCode) == true,
              "the divider sheet carries a code the splitter reads")

        // Tools open their windows without showing them in the test.
        let app = AppDelegate()
        app.runTool("merge"); app.runTool("split")
        check(ToolWindow.open["merge"] != nil && ToolWindow.open["split"] != nil, "Merge and Split tools open")
        let mv = NSHostingController(rootView: MergeView(model: m)).view.fittingSize
        check(mv.width >= 560 && mv.height < 1400, "merge window fits (\(Int(mv.width))×\(Int(mv.height)))")
        let sv = NSHostingController(rootView: SplitView(model: s)).view.fittingSize
        check(sv.width >= 560 && sv.height < 1400, "split window fits (\(Int(sv.width))×\(Int(sv.height)))")
        ToolWindow.open.values.forEach { $0.close() }
    }
}
