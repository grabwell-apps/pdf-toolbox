import AppKit
import PDFKit
import PDFToolboxCore

/// Self-tests for M11: choosing the two versions (files, open documents, saved versions, other kinds of file,
/// protected files), the checks before a run, text and visual comparison, scanned pages, the differences list
/// (navigation, filters, dismissing, copying), saving annotated copies, the report and the overlay, remembered choices,
/// and the entry points. Prompts and save panels are answered by the recording gateway.
extension SelfTest {
    /// A PDF whose pages hold these lines (Helvetica 16), optionally with a grey box on a page.
    static func comparePDF(_ pages: [[String]], box: (page: Int, rect: CGRect)? = nil, ownerOnlyNoCopy: Bool = false) -> Data {
        let data = NSMutableData()
        var media = CGRect(x: 0, y: 0, width: 500, height: 600)
        var info: [CFString: Any] = [kCGPDFContextTitle: "Compare sample"]
        if ownerOnlyNoCopy { info[kCGPDFContextOwnerPassword] = "owner"; info[kCGPDFContextUserPassword] = ""; info[kCGPDFContextAllowsCopying] = false }
        let ctx = CGContext(consumer: CGDataConsumer(data: data)!, mediaBox: &media, info as CFDictionary)!
        for (i, lines) in pages.enumerated() {
            ctx.beginPDFPage(nil)
            for (n, line) in lines.enumerated() {
                let s = NSAttributedString(string: line, attributes: [.font: CTFontCreateWithName("Helvetica" as CFString, 16, nil)])
                ctx.textPosition = CGPoint(x: 50, y: 500 - CGFloat(n) * 30)
                CTLineDraw(CTLineCreateWithAttributedString(s), ctx)
            }
            if let b = box, b.page == i { ctx.setFillColor(gray: 0.3, alpha: 1); ctx.fill(b.rect) }
            ctx.endPDFPage()
        }
        ctx.closePDF()
        return data as Data
    }

    static func compareTests(_ dir: URL, _ gw: RecordingGateway) throws {
        let oldURL = dir.appendingPathComponent("contract-v1.pdf"), newURL = dir.appendingPathComponent("contract-v2.pdf")
        try comparePDF([["The tenant pays rent monthly.", "Pets are not allowed."], ["Signed by both parties."], ["Annex with old terms only."]]).write(to: oldURL)
        try comparePDF([["The tenant pays rent weekly.", "Pets are not allowed in the flat."], ["Signed by both parties."]]).write(to: newURL)

        // The checks before a run, in order.
        let m = CompareModel()
        check(m.problemBeforeRun() == L("Choose the old version first."), "Compare asks for the old version first")
        check(m.load(m.old, url: oldURL) && m.old.pageCount == 3, "a file goes into the old side with its page count")
        check(m.problemBeforeRun() == L("Choose the new version to compare it with."), "then for the new version")
        m.load(m.new, url: oldURL)
        check(m.problemBeforeRun()?.contains(L("Both sides are the same document")) == true, "the same document twice is refused")
        m.new.range = "2-3"
        check(m.problemBeforeRun() == nil, "two parts of one file may be compared")
        m.new.range = "9"
        check(m.problemBeforeRun() != nil, "a page range past the end is refused with its message")
        m.new.clear()
        m.load(m.new, url: newURL)

        // Swap exchanges the sides before a run.
        m.swap()
        check(m.old.name == "contract-v2.pdf" && m.new.name == "contract-v1.pdf", "Swap exchanges the old and new versions")
        m.swap()

        // A text comparison.
        m.run()
        guard let r = m.result else { check(false, "the comparison has a result"); return }
        check(m.screen == .results && !m.running, "the results show after the run")
        check(r.changes.contains { $0.kind == .replaced && $0.oldText == "monthly" && $0.newText == "weekly" }, "a replaced word is found")
        check(r.changes.contains { $0.kind == .inserted && $0.newText.contains("in the flat") }, "inserted words are found")
        check(r.changes.contains { $0.kind == .pageDeleted && $0.oldPage == 2 }, "a removed page is reported as a page")
        check(r.documentDifferences.contains { $0.field == L("Pages") }, "the page counts are listed as a document difference")
        check(m.summaryLines().contains { $0.hasPrefix(L("Replaced")) } && m.summaryLines().contains(L("Text only: formatting changes weren’t looked for.")), "the summary counts kinds and says it was text only")

        // Remembered: files, ranges, recent pairs.
        let saved = AppModel.shared.settings.settings.compare
        check(saved.lastOld == oldURL.path && saved.lastNew == newURL.path && saved.recentPairs.first?.new == newURL.path, "the files and the pair are remembered")
        let again = CompareModel()
        check(again.old.name == "contract-v1.pdf" && again.new.name == "contract-v2.pdf", "the next Compare starts with the last files")

        // Navigation and the counter.
        m.go(.first)
        check(m.selected == m.visible.first?.id && m.position == String(format: L("%d of %d"), 1, m.visible.count), "First Difference selects the first and the counter says 1 of N")
        m.go(.next)
        check(m.position.hasPrefix("2 "), "Next Difference moves on")
        m.go(.last); m.go(.next)
        check(m.selected == m.visible.last?.id, "Next at the last difference stays there")
        m.go(.previous)
        check(m.selected == m.visible[m.visible.count - 2].id, "Previous Difference moves back")

        // Filters (remembered), search, dismiss, copy.
        let all = m.visible.count
        m.setHidden(.pages, true)
        check(m.visible.count == all - 1 && AppModel.shared.settings.settings.compare.hiddenFilters == ["pages"], "hiding whole pages filters the list and is remembered")
        check(m.shownResult?.changes.contains { $0.kind == .pageDeleted } == true, "a hidden kind stays in what is saved")
        m.setHidden(.pages, false)
        m.search = "weekly"
        check(m.visible.count == 1, "the search narrows the list")
        m.search = ""
        let first = m.visible[0]
        m.ignore([first.id])
        check(m.visible.count == all - 1 && m.summaryLines().contains(String(format: L("%d differences dismissed"), 1)), "a dismissed difference leaves the list and the summary says so")
        check(m.shownResult?.changes.contains { $0.id == first.id } == false, "a dismissed difference is left out of what is saved")
        m.restoreIgnored()
        check(m.visible.count == all, "Bring Back restores dismissed differences")
        var b = gw.log.count
        m.copy(first)
        check(gw.log.dropFirst(b).contains("copy text") && (gw.clipboard as? String)?.contains(first.summary) == true, "Copy puts the difference on the clipboard")
        check(!m.marks(newSide: true).isEmpty && !m.marks(newSide: false).isEmpty, "both sides have marks to draw")
        m.settings.showMarks = false
        check(m.marks(newSide: true).isEmpty, "Show Differences off hides the marks")
        m.settings.showMarks = true

        // Saving: annotated copies, the report, the overlay.
        let annotated = dir.appendingPathComponent("contract-v2 (compared).pdf")
        gw.saveAnswers = [annotated]
        let written = m.saveAnnotated()
        check(written.count == 2 && written.allSatisfy { FileManager.default.fileExists(atPath: $0.path) }, "both annotated copies are written")
        if let d = try? Data(contentsOf: annotated), let f = try? PDFFile(data: d) {
            let marks = AnnotationReader.read(f)
            check(!marks.isEmpty && marks.allSatisfy { $0.subject.hasPrefix(m.settings.markupSubject) }, "the marks carry the run’s subject")
            check(marks.contains { $0.kind == .note && $0.page == 0 && $0.contents.hasPrefix(L("Changes on this page:")) }, "each changed page gets a note saying what changed")
            check(CompareReport.isComparisonResult(f), "an annotated copy is known as a comparison result")
        } else { check(false, "the annotated copy can be read") }
        let report = dir.appendingPathComponent("report.pdf")
        gw.saveAnswers = [report]
        check(m.saveReport() == report && (PDFDocument(url: report)?.pageCount ?? 0) >= 2, "the side-by-side report is written with a summary page")
        let overlay = dir.appendingPathComponent("overlay.pdf")
        gw.saveAnswers = [overlay]
        check(m.saveOverlay() == overlay && PDFDocument(url: overlay)?.pageCount == m.pairs.count, "the overlay has one page per page pair")

        // Swap after a result asks, then compares again the other way round.
        b = gw.log.count
        gw.buttonAnswers = [0]
        m.swap()
        check(gw.log.dropFirst(b).contains("alert " + L("Swap and compare again?")) && m.old.name == "contract-v2.pdf"
              && m.result?.changes.contains { $0.kind == .pageInserted } == true, "Swap after a result asks and compares again the other way round")
        gw.buttonAnswers = [0]
        m.swap()

        // A saved result as an input is pointed out.
        let m2 = CompareModel()
        m2.load(m2.old, url: annotated); m2.load(m2.new, url: newURL)
        b = gw.log.count
        gw.buttonAnswers = [1]
        m2.run()
        check(gw.log.dropFirst(b).contains { $0.hasPrefix("alert “contract-v2 (compared).pdf” is a comparison result") } && m2.result == nil, "a comparison result as input asks first, and Cancel stops")

        // Saved versions inside one file.
        var note = Annotation(kind: .note, page: 0, rect: CGRect(x: 20, y: 20, width: 20, height: 20)); note.contents = "Reviewed"
        let revised = try AnnotationWriter.apply(.init(upserts: [note]), to: try PDFFile(data: try Data(contentsOf: newURL)), producer: AppInfo.producer)
        let revURL = dir.appendingPathComponent("revised.pdf"); try revised.write(to: revURL)
        let m3 = CompareModel()
        m3.load(m3.old, url: revURL); m3.load(m3.new, url: revURL)
        check(m3.old.revisions.count == 2 && m3.old.isCurrentVersion, "a file saved twice lists two versions, the current one chosen")
        m3.old.revision = 0
        check(m3.old.displayName.contains("1") && m3.problemBeforeRun() == nil, "an earlier version of the same file can be compared")
        m3.run()
        check(m3.result?.changes.map(\.kind) == [.comment], "the earlier version differs by the added comment")

        // What pages look like.
        let boxA = dir.appendingPathComponent("plan-a.pdf"), boxB = dir.appendingPathComponent("plan-b.pdf")
        try comparePDF([["Floor plan"]]).write(to: boxA)
        try comparePDF([["Floor plan"]], box: (0, CGRect(x: 300, y: 100, width: 80, height: 60))).write(to: boxB)
        let m4 = CompareModel()
        m4.load(m4.old, url: boxA); m4.load(m4.new, url: boxB)
        m4.settings.mode = .text
        m4.run()
        check(m4.result?.isEmpty == true, "the text alone finds no difference")
        m4.settings.mode = .visual
        m4.run()
        let look = m4.result?.changes.first { $0.kind == .appearance }
        check(look != nil && look?.newRects[0]?.first.map { $0.intersects(CGRect(x: 300, y: 100, width: 80, height: 60)) } == true, "comparing looks finds the changed area")
        check(m4.marks(newSide: true).contains { !$0.whole }, "the changed area is marked on the page")

        // Scanned pages: the files have no text; recognition gives them some.
        let scanA = dir.appendingPathComponent("scan-a.pdf"), scanB = dir.appendingPathComponent("scan-b.pdf")
        try scannedSample(pages: 1).write(to: scanA); try scannedSample(pages: 1, noise: true).write(to: scanB)
        let m5 = CompareModel()
        m5.load(m5.old, url: scanA); m5.load(m5.new, url: scanB)
        m5.settings.mode = .text; m5.settings.scanText = .fileOnly
        m5.run()
        check(m5.result?.textless == true, "two scans without text say so")
        AppModel.shared.readTextEngineOverride = SelfTestEngine()
        m5.settings.scanText = .automatic
        m5.run()
        AppModel.shared.readTextEngineOverride = nil
        check(m5.result?.textless == false && m5.result?.changes.filter { [.replaced, .inserted, .deleted].contains($0.kind) }.isEmpty == true,
              "with recognition the scans have text, and the same words match")

        // Unrelated files.
        let other = dir.appendingPathComponent("other.pdf")
        try comparePDF([["Zebra xylophone quartz"]]).write(to: other)
        let m6 = CompareModel()
        m6.load(m6.old, url: oldURL); m6.load(m6.new, url: other)
        m6.run()
        check(m6.result?.noResemblance == true, "files with nothing in common are reported as such")

        // Protected files: the password, and permissions that forbid reading the text.
        let locked = dir.appendingPathComponent("locked.pdf")
        try samplePDF(pages: 1, password: "pw").write(to: locked)
        let m7 = CompareModel()
        gw.answers = ["wrong", "pw"]
        check(m7.load(m7.old, url: locked) && m7.old.pageCount == 1, "a protected file opens with its password")
        let noCopy = dir.appendingPathComponent("no-copy.pdf")
        try comparePDF([["Secret words"]], ownerOnlyNoCopy: true).write(to: noCopy)
        gw.answers = []
        check(!m7.load(m7.new, url: noCopy) && m7.error.contains(L("don’t allow it to be compared")), "a file that forbids reading its text is refused without the owner password")
        gw.answers = ["owner"]
        check(m7.load(m7.new, url: noCopy), "the owner password lets it be compared")

        // Another kind of file is made into a PDF first.
        let txt = dir.appendingPathComponent("notes.txt")
        try "The tenant pays rent weekly.".write(to: txt, atomically: true, encoding: .utf8)
        let m8 = CompareModel()
        check(m8.load(m8.new, url: txt) && m8.new.converted && m8.new.pageCount == 1, "a text file is made into a PDF to compare")

        // Stop keeps both files.
        let m9 = CompareModel()
        m9.load(m9.old, url: oldURL); m9.load(m9.new, url: newURL)
        m9.stop()
        check(!m9.old.isEmpty && !m9.new.isEmpty, "Stop keeps both files chosen")

        // Entry points.
        let menu = MainMenu.build(target: AppDelegate())
        func find(_ title: String, in m: NSMenu) -> NSMenuItem? {
            for i in m.items { if i.title == title { return i }; if let s = i.submenu, let f = find(title, in: s) { return f } }
            return nil
        }
        check(find(L("Compare Documents…"), in: menu) != nil && find(L("Compare With…"), in: menu) != nil, "Tools › Compare Documents and File › Compare With are in the menus")
        check(ToolCatalog.available.contains { $0.id == "compare" }, "Compare is among the tools")
        let (doc, wc) = try makeController(oldURL)
        gw.chooseAnswers = [[newURL]]
        wc.compareWithThis(nil)
        let shared = AppDelegate.compareModel
        check(shared.old.url == oldURL && shared.new.url == newURL && ToolWindow.open["compare"] != nil,
              "File › Compare With puts this document on the old side and asks for the new one")
        ToolWindow.open["compare"]?.window?.close()
        gw.chooseAnswers = []
        doc.close()

        // Batch compare (M17).
        let bdir = dir.appendingPathComponent("batch-compare")
        for sub in ["old", "new", "out"] { try FileManager.default.createDirectory(at: bdir.appendingPathComponent(sub), withIntermediateDirectories: true) }
        try comparePDF([["The quick brown fox.", "Kept line."]]).write(to: bdir.appendingPathComponent("old/plan_v1.pdf"))
        try comparePDF([["The slow brown fox.", "Kept line."]]).write(to: bdir.appendingPathComponent("new/plan_v2.pdf"))
        try comparePDF([["Same words."]]).write(to: bdir.appendingPathComponent("old/notes.pdf"))
        try comparePDF([["Same words."]]).write(to: bdir.appendingPathComponent("new/notes.pdf"))
        let bm = BatchCompareModel()
        bm.setup = BatchCompare.Setup()
        check(bm.problem() == L("Add the old versions."), "batch compare asks for the old versions first")
        gw.chooseAnswers = [[bdir.appendingPathComponent("old")], [bdir.appendingPathComponent("new")]]
        bm.addFolderAsk(new: false); bm.addFolderAsk(new: true)
        check(bm.oldFiles.count == 2 && bm.newFiles.count == 2, "folders add their PDFs to each list")
        bm.setup.ignoreInNames = "_v#"
        bm.showPairs()
        check(bm.showingPairs && bm.pairs.count == 2, "Show Pairs matches files by name, ignoring the version number")
        if bm.pairs.count == 2 {
            let before = bm.pairs
            bm.movePairOld(from: 0, to: 1)
            check(bm.pairs[0].oldFile == before[1].oldFile && bm.pairs[1].oldFile == before[0].oldFile, "dragging an old version onto another row swaps them")
            bm.movePairOld(from: 0, to: 1)
            bm.usePairs()
            check(bm.setup.pairs?.count == 2 && !bm.showingPairs, "the pairs are kept with the setup")
        }
        bm.setup.outputFolder = bdir.appendingPathComponent("out").path
        bm.setup.outputs.consolidated = true
        bm.setup.summary = .pdf
        b = gw.log.count
        bm.run()
        let br = bm.report
        check(br?.results.count == 2 && br?.failed == 0, "batch compare runs every pair")
        check((br?.results.first { ($0.pair.newFile as NSString).lastPathComponent == "plan_v2.pdf" }?.differences ?? 0) > 0, "the changed pair has differences")
        check(br?.summaryFile.map { FileManager.default.fileExists(atPath: $0) } == true && gw.log.dropFirst(b).contains { $0.hasPrefix("after-saving open Batch compare summary") },
              "the summary is written and opened")
        check(FileManager.default.fileExists(atPath: bdir.appendingPathComponent("out/plan_v2 (consolidated).pdf").path), "a consolidated report is made per new version")
        let setupURL = bdir.appendingPathComponent("setup.gpdfcompare")
        gw.saveAnswers = [setupURL]
        bm.saveSetup()
        let reopened = BatchCompareModel()
        gw.chooseAnswers = [[setupURL]]
        reopened.openSetup()
        check(reopened.setup.oldItems == bm.setup.oldItems && reopened.setup.pairs == bm.setup.pairs && reopened.setup.outputs.consolidated,
              "a saved setup opens with its lists, pairs and results")
        let bar2 = MainMenu.build(target: AppDelegate())
        let toolsMenu = bar2.items.first { $0.title == L("Tools") }?.submenu
        check(toolsMenu?.items.contains { $0.title == L("Batch Compare…") } == true || toolsMenu?.items.contains { $0.submenu?.items.contains { $0.title == L("Batch Compare…") } == true } == true,
              "Tools holds Batch Compare")
        AppDelegate().showBatchCompare(nil)
        check(ToolWindow.open["batch-compare"] != nil, "Batch Compare opens its window")
        ToolWindow.open["batch-compare"]?.close()
        gw.chooseAnswers = []; gw.saveAnswers = []
        if let m0 = Optional(m), m0.result != nil {
            let cURL = dir.appendingPathComponent("consolidated.pdf")
            gw.saveAnswers = [cURL]
            check(m0.saveConsolidated() == cURL && (try? PDFFile(data: Data(contentsOf: cURL))).map { AnnotationReader.read($0).contains { $0.kind == .note && $0.contents.contains(L("Comparison summary")) } } == true,
                  "the Compare window saves a consolidated report with its summary note")
        }
    }
}
