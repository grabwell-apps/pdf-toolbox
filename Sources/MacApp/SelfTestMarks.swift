import AppKit
import PDFKit
import PDFToolboxCore

/// Self-tests for M8: page marks in the document window. Dialogs are driven through their models; prompts and file
/// panels are answered by the recording gateway, and files are written only into the self-test's folder.
extension SelfTest {
    static func pageMarkTests(_ dir: URL, _ gw: RecordingGateway) throws {
        let url = dir.appendingPathComponent("marks.pdf")
        try samplePDF(pages: 4).write(to: url)
        let (doc, wc) = try makeController(url)
        doc.undoManager?.groupsByEvent = false
        func text(_ p: Int) -> String { doc.pdf?.page(at: p)?.string ?? "" }
        func found() -> [FoundMark] { (try? doc.pdfFile()).map(PageMarks.find) ?? [] }

        // Watermark: preview, add, real text, one undo step.
        let w = PageMarkModel(doc: doc, kind: .watermark, current: 0, selected: [], window: wc.window)
        check(w.title == "Add Watermark" && w.preview != nil, "Add Watermark opens with a preview of the page")
        var wm = Watermark(); wm.source = .text("SELFTEST MARK")
        w.mark = .watermark(wm)
        w.refreshPreview()
        check(w.preview != nil && w.error.isEmpty, "the preview follows the settings")
        check(w.apply() && text(0).contains("SELFTEST MARK") && text(3).contains("SELFTEST MARK"), "the watermark is added to every page as text")
        check(doc.undoManager?.undoActionName == "Add Watermark", "adding a watermark is one undo step")
        check(AppModel.shared.settings.settings.pageMarks.watermark.source == .text("SELFTEST MARK"), "the last watermark settings are remembered")

        // Adding again asks: Replace / Add Another / Cancel.
        let w2 = PageMarkModel(doc: doc, kind: .watermark, current: 0, selected: [], window: wc.window)
        var wm2 = Watermark(); wm2.source = .text("SECOND MARK")
        w2.mark = .watermark(wm2)
        let b = gw.log.count
        gw.buttonAnswers = [2]
        check(!w2.apply() && gw.log.dropFirst(b).contains("alert This document already has a watermark") && !text(0).contains("SECOND"),
              "adding a second watermark asks first; Cancel leaves the document as it was")
        gw.buttonAnswers = [0]
        check(w2.apply() && text(0).contains("SECOND MARK") && !text(0).contains("SELFTEST MARK"), "Replace swaps the old watermark for the new one")

        // Header and footer with macros, on chosen pages.
        let hf = PageMarkModel(doc: doc, kind: .headerFooter, current: 0, selected: [], window: wc.window)
        var h = HeaderFooter(); h.texts[0] = "{file}"; h.texts[5] = "Page {page} of {pages}"
        hf.mark = .headerFooter(h)
        hf.target = PageTarget(choice: .typed, text: "2-3")
        check(hf.apply() && text(1).contains("Page 2 of 4") && text(2).contains("marks") && !text(0).contains("Page 1 of 4"),
              "header and footer text with macros goes on the chosen pages only")

        // Page numbers with their own start, and Bates numbers that remember where the series stopped.
        let pn = PageMarkModel(doc: doc, kind: .pageNumbers, current: 0, selected: [], window: wc.window)
        var n = HeaderFooter.pageNumbers("- {page} -"); n.startNumber = 10
        pn.mark = .headerFooter(n)
        check(pn.apply() && text(0).contains("- 10 -") && text(3).contains("- 13 -"), "page numbers can count from a number of their own")
        let bt = PageMarkModel(doc: doc, kind: .bates, current: 0, selected: [], window: wc.window)
        bt.mark = .headerFooter(HeaderFooter.batesNumbers(BatesSettings(prefix: "ST", start: 1, digits: 5)))
        check(bt.apply() && text(0).contains("ST00001") && text(3).contains("ST00004"), "Bates numbers are added")
        check(AppModel.shared.settings.settings.pageMarks.batesNext["ST"] == 5, "the next Bates number of the series is remembered")
        let bt2 = PageMarkModel(doc: doc, kind: .bates, current: 0, selected: [], window: wc.window)
        if case .headerFooter(let hh) = bt2.mark { check(hh.bates.start == 5, "a new Bates run continues the series") }

        // Background: only one per page.
        let bg = PageMarkModel(doc: doc, kind: .background, current: 0, selected: [], window: wc.window)
        check(bg.apply(), "a background is added")
        let bg2 = PageMarkModel(doc: doc, kind: .background, current: 0, selected: [], window: wc.window)
        let b2 = gw.log.count
        gw.buttonAnswers = [0]
        check(bg2.apply() && gw.log.dropFirst(b2).contains("alert This document already has a background")
              && found().first { $0.kind == .background }?.pages == [0, 1, 2, 3], "a second background replaces the first")

        // The manager lists the marks, edits ours, removes them.
        let mm = PageMarksManagerModel(doc: doc, controller: wc)
        check(Set(mm.found.map(\.kind)) == [.watermark, .headerFooter, .pageNumbers, .bates, .background], "the manager lists every kind of mark")
        check(mm.pagesText(mm.found.first { $0.kind == .headerFooter }!) == "pages 2-3", "and the pages each is on")
        if let s = mm.found.first(where: { $0.kind == .watermark })?.settings {
            let edit = PageMarkModel(doc: doc, kind: .watermark, mark: s, updating: true, current: 0, selected: [], window: wc.window)
            var e = Watermark(); e.source = .text("EDITED MARK")
            edit.mark = .watermark(e)
            let b3 = gw.log.count
            check(edit.title == "Edit Watermark" && edit.apply() && text(0).contains("EDITED MARK") && !text(0).contains("SECOND MARK")
                  && !gw.log.dropFirst(b3).contains { $0.hasPrefix("alert") }, "Edit replaces the watermark without asking")
        } else { check(false, "our watermark carries its settings") }
        gw.buttonAnswers = [0]
        check(mm.remove([.watermark]) && !text(0).contains("EDITED MARK") && text(0).contains("- 10 -") && text(0).contains("ST00001"),
              "Remove takes away one kind and leaves the others")
        check(doc.undoManager?.undoActionName == "Remove Watermark", "removing is one undo step")
        doc.undoManager?.undo()
        check(text(0).contains("EDITED MARK"), "and can be undone")

        // Refresh after pages change: numbers and totals follow the document.
        mm.reload()
        mm.controller?.selectPages(mm.found.first { $0.kind == .headerFooter }?.pages ?? [])
        check(wc.selectedPageIndices == [1, 2], "Select Pages selects the pages that carry a mark")
        wc.showGrid(false)
        doc.delete([0])
        check(text(0).contains("- 11 -") && doc.pageCount == 3, "deleting a page leaves the old numbers in place until refreshed")
        let rm = PageMarksManagerModel(doc: doc, controller: wc)
        check(rm.refresh() && text(1).contains("Page 2 of 3") && text(0).contains("- 10 -") && text(2).contains("ST00003"),
              "Refresh draws numbers, totals and Bates numbers again for the document as it is now")
        check(doc.undoManager?.undoActionName == "Refresh Page Marks", "refreshing is one undo step")

        // Saved settings.
        let sv = PageMarkModel(doc: doc, kind: .watermark, current: 0, selected: [], window: wc.window)
        check(AppModel.shared.settings.settings.pageMarks.saved(.watermark).map(\.name).prefix(2) == ["Draft", "Confidential"], "Draft and Confidential are always offered")
        var mine = Watermark(); mine.source = .text("MINE")
        sv.mark = .watermark(mine); sv.savedName = "Mine"; sv.saveSettings()
        let saved = AppModel.shared.settings.settings.pageMarks.saved(.watermark)
        check(saved.contains { $0.name == "Mine" }, "settings can be saved under a name")
        sv.use(saved[0])
        if case .watermark(let used) = sv.mark { check(used.source == .text("DRAFT"), "saved settings can be used again") }
        sv.deleteSaved(saved.first { $0.name == "Mine" }!)
        check(!AppModel.shared.settings.settings.pageMarks.saved(.watermark).contains { $0.name == "Mine" }, "and deleted")

        // Apply to Files: Bates runs on across files, with a list of first and last numbers.
        let inA = dir.appendingPathComponent("in-a.pdf"), inB = dir.appendingPathComponent("in-b.pdf")
        try samplePDF(pages: 2).write(to: inA); try samplePDF(pages: 3).write(to: inB)
        let outDir = dir.appendingPathComponent("marked-out")
        try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
        let many = PageMarkModel(doc: doc, kind: .bates, current: 0, selected: [], window: wc.window)
        many.mark = .headerFooter(HeaderFooter.batesNumbers(BatesSettings(prefix: "RUN", start: 100, digits: 4)))
        gw.chooseAnswers = [[inA, inB], [outDir]]
        check(many.applyToFiles() && many.filesResult == "2 files marked.", "Apply to Files marks every chosen file (\(many.filesResult))")
        let outB = PDFDocument(url: outDir.appendingPathComponent("in-b.pdf"))
        check(outB?.page(at: 0)?.string?.contains("RUN0102") == true && outB?.page(at: 2)?.string?.contains("RUN0104") == true,
              "the Bates series runs on from one file to the next")
        let csv = (try? String(contentsOf: outDir.appendingPathComponent("Bates numbers.csv"), encoding: .utf8)) ?? ""
        check(csv.contains("\"in-a.pdf\",\"RUN0100\",\"RUN0101\"") && csv.contains("\"in-b.pdf\",\"RUN0102\",\"RUN0104\""), "and a list gives each file's first and last number")
        check(PDFDocument(url: inA)?.page(at: 0)?.string?.contains("RUN") == false, "the original files are left as they were")
        // A Bates run checks every file first: one that can't be read means none is numbered.
        let broken = dir.appendingPathComponent("broken.pdf")
        try Data("%PDF-1.4 not really".utf8).write(to: broken)
        let gapDir = dir.appendingPathComponent("bates-gap")
        try FileManager.default.createDirectory(at: gapDir, withIntermediateDirectories: true)
        gw.chooseAnswers = [[inA, broken, inB], [gapDir]]
        check(!many.applyToFiles() && (try? FileManager.default.contentsOfDirectory(atPath: gapDir.path))?.isEmpty == true
              && many.filesResult.hasPrefix("No file was numbered") && many.filesResult.contains("broken.pdf"),
              "a Bates run with a file that can’t be read numbers none, so the series has no gaps")
        // Copies named by their numbers.
        let byNumDir = dir.appendingPathComponent("bates-names")
        try FileManager.default.createDirectory(at: byNumDir, withIntermediateDirectories: true)
        many.mark = .headerFooter(HeaderFooter.batesNumbers(BatesSettings(prefix: "NB/", start: 1, digits: 3)))
        many.nameByBates = true; many.writeBatesLog = false
        gw.chooseAnswers = [[inA, inB], [byNumDir]]
        let names = many.applyToFiles() ? ((try? FileManager.default.contentsOfDirectory(atPath: byNumDir.path)) ?? []).sorted() : []
        check(names == ["NB_001–NB_002.pdf", "NB_003–NB_005.pdf"], "copies can be named by their first and last numbers, made safe for file names (\(names))")
        many.nameByBates = false; many.writeBatesLog = true
        // Menu titles follow the document: its page numbers are edited, not added again.
        let pnItem = NSMenuItem(title: "", action: #selector(DocumentWindowController.addPageNumbers(_:)), keyEquivalent: "")
        _ = wc.validateMenuItem(pnItem)
        check(pnItem.title == "Edit Page Numbers…" && wc.openAddOrEdit(.pageNumbers)?.updating == true, "with page numbers there, the menu edits them")
        check(!many.finishFiles(PageMarkModel.FilesRun(done: ["in-a.pdf"], stopped: true)) && many.filesResult == "1 file marked. Stopped before the rest." && !many.running,
              "Stop ends a long run after the current file and says how far it got")

        // Line numbers count the document's own lines, not the marks' text.
        let lnm = PageMarkModel(doc: doc, kind: .lineNumbers, current: 0, selected: [], window: wc.window)
        lnm.target = PageTarget(choice: .typed, text: "1")
        check(lnm.apply() && found().contains { $0.kind == .lineNumbers && $0.pages == [0] }, "line numbers are added to the chosen page")
        let nums = Set(text(0).split(whereSeparator: { !$0.isNumber }).compactMap { Int($0) })
        check(nums.isSuperset(of: [1, 2, 3]) && !nums.contains(9), "one number per line of the page's own text (\(nums.sorted()))")

        // The menu.
        let menu = MainMenu.build(target: AppDelegate())
        let marks = menu.items.compactMap(\.submenu).flatMap(\.items).first { $0.title == "Page Marks" }?.submenu
        check(marks?.items.map(\.title).contains("Add Bates Numbers…") == true && marks?.items.contains { $0.title == "Edit or Remove Page Marks…" } == true,
              "the Pages menu has a Page Marks submenu")
        doc.close()
        try pageMarkGuardTests(dir, gw)
    }

    /// Protected and signed files (T-A10.43): marks need the permission to change the document, and a signed file
    /// says the signatures will stop being valid before the first change.
    static func pageMarkGuardTests(_ dir: URL, _ gw: RecordingGateway) throws {
        let src = try PDFFile(data: samplePDF(pages: 1))
        var s = Protection.Settings(level: .aes256)
        s.permissions = PDFPermissions(printing: .highResolution, changes: .none, copying: true)
        let locked = dir.appendingPathComponent("marks-locked.pdf")
        try Protection.protect(src, name: "m", settings: s, userPassword: "u", ownerPassword: "o", producer: AppInfo.producer).write(to: locked)
        var (doc, wc) = try makeController(locked)
        gw.answers = ["u"]
        check(wc.askPasswordIfNeeded(), "open the protected file with its password")
        var w = PageMarkModel(doc: doc, kind: .watermark, current: 0, selected: [], window: wc.window)
        var gm = Watermark(); gm.source = .text("GUARD MARK"); w.mark = .watermark(gm)
        gw.answers = [nil]
        check(!w.apply() && doc.pdf?.page(at: 0)?.string?.contains("GUARD MARK") != true, "no mark on a file that doesn’t allow changes without its owner password")
        gw.answers = ["o"]
        check(w.apply() && doc.pdf?.page(at: 0)?.string?.contains("GUARD MARK") == true, "the owner password allows it")
        doc.close()

        let id = try DigitalID.makeSelfSigned(DigitalID.Request(name: "Marks Signer", email: "m@example.test"))
        let signedURL = dir.appendingPathComponent("marks-signed.pdf")
        try PDFSigner.sign(src, with: id, SignatureRequest(placement: .invisible)).write(to: signedURL)
        (doc, wc) = try makeController(signedURL)
        doc.undoManager?.groupsByEvent = false
        w = PageMarkModel(doc: doc, kind: .watermark, current: 0, selected: [], window: wc.window)
        var sm = Watermark(); sm.source = .text("SIGNED MARK"); w.mark = .watermark(sm)
        gw.buttonAnswers = [1]
        var b = gw.log.count
        check(!w.apply() && gw.log.dropFirst(b).contains("alert “marks-signed.pdf” is signed") && doc.pdf?.page(at: 0)?.string?.contains("SIGNED MARK") != true,
              "a signed file warns that its signatures will stop being valid, and Cancel leaves it as it was")
        gw.buttonAnswers = [0]
        check(w.apply() && doc.pdf?.page(at: 0)?.string?.contains("SIGNED MARK") == true, "Change Anyway adds the mark")
        b = gw.log.count
        doc.rotate([0], by: 90)
        check(!gw.log.dropFirst(b).contains { $0.hasPrefix("alert") }, "and the window doesn’t ask again")
        doc.close()
    }
}
