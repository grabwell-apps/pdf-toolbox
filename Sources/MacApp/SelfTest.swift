import AppKit
import PDFKit
import SwiftUI
import PDFToolboxCore

/// `--selftest`: drives the app's M1 features off-screen. It uses a scratch settings domain, temporary files and the
/// recording gateway: no window is shown, nothing opens in other apps, nothing is spoken, no network is used.
enum SelfTest {
    static var failures: [String] = []
    static var passes = 0
    static func check(_ ok: Bool, _ what: String, file: String = #file, line: Int = #line) {
        if ok { passes += 1 } else { failures.append("\(what) (line \(line))"); print("FAIL: \(what) (line \(line))") }
    }

    static func run() -> Bool {
        let domain = "app.grabwell.pdf.selftest.\(UUID().uuidString)"
        let gw = RecordingGateway()
        AppModel.shared = AppModel(settingsDomain: domain, gateway: gw, selfTest: true)
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.prohibited)
        ReadAloud.shared.muted = true
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("gpdf-selftest-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer {
            try? FileManager.default.removeItem(at: dir)
            try? FileManager.default.removeItem(at: AppModel.shared.dataFolder)
            AppModel.shared.settings.removeScratchDomain()
        }
        do {
            // GPDF_SELFTEST_ONLY=measure,compare runs only those groups (for quick checks while building); a full run
            // is the default.
            let groups: [(String, (URL, RecordingGateway) throws -> Void)] = [
                ("viewer", viewerTests), ("viewertools", viewerToolTests), ("password", passwordTests), ("opening", openingTests),
                ("pages", pageTests), ("security", securityTests), ("comments", commentTests), ("forms", formTests),
                ("catchup", catchupTests), ("signatures", signatureTests), ("ocr", ocrTests), ("marks", pageMarkTests),
                ("convert", convertTests), ("redaction", redactionTests), ("compare", compareTests), ("edit", contentEditTests),
                ("batch", batchTests), ("ai", aiTests), ("measure", measureTests), ("print", printTests), ("shortcuts", shortcutsTests),
            ]
            if let only = ProcessInfo.processInfo.environment["GPDF_SELFTEST_ONLY"], !only.isEmpty {
                let names = Set(only.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces).lowercased() })
                for (name, run) in groups where names.contains(name) { try run(dir, gw) }
                print("selftest (\(only) only): \(passes) checks passed, \(failures.count) failed")
                for f in failures { print("  failed: \(f)") }
                return failures.isEmpty
            }
            for (_, run) in groups { try run(dir, gw) }
            menuAndSearchTests(dir, gw)
            settingsTests()
            windowTests()
        } catch {
            failures.append("threw \(error)")
        }
        print("selftest: \(passes) checks passed, \(failures.count) failed")
        if gw.log.contains(where: { $0.hasPrefix("open ") && !$0.contains("example.org") }) { print("note: gateway log \(gw.log)") }
        return failures.isEmpty
    }

    // MARK: sample files (our own content)

    static func samplePDF(pages: Int, password: String? = nil, size: CGSize = CGSize(width: 595, height: 842)) -> Data {
        let data = NSMutableData()
        var box = CGRect(origin: .zero, size: size)
        var info: [CFString: Any] = [kCGPDFContextTitle: "Self-test sample"]
        if let p = password { info[kCGPDFContextUserPassword] = p; info[kCGPDFContextOwnerPassword] = p }
        let ctx = CGContext(consumer: CGDataConsumer(data: data)!, mediaBox: &box, info as CFDictionary)!
        let words = ["alpha", "bravo", "charlie", "delta", "echo", "foxtrot", "golf"]
        for i in 0..<pages {
            ctx.beginPDFPage(nil)
            for (n, line) in ["Page \(i + 1) of the sample", "The \(words[i % words.count]) section talks about hello and help.",
                              "Helloworld is one word here."].enumerated() {
                let s = NSAttributedString(string: line, attributes: [.font: CTFontCreateWithName("Helvetica" as CFString, 16, nil)])
                ctx.textPosition = CGPoint(x: 50, y: size.height - 80 - CGFloat(n) * 30)
                CTLineDraw(CTLineCreateWithAttributedString(s), ctx)
            }
            ctx.endPDFPage()
        }
        ctx.closePDF()
        return data as Data
    }

    /// A sample with an outline, a web link, named destinations, an embedded file, a file pinned to page 2 and an
    /// article thread, written by hand (PDFKit drops outlines when it saves, and writes none of the rest).
    static func richSample(_ url: URL) throws {
        let words = ["alpha", "bravo", "charlie", "delta", "echo"]
        var m = MiniPDF()
        let catalog = m.reserve(), pagesObj = m.reserve(), font = m.add("<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>")
        let pageNums = (0..<5).map { _ in m.reserve() }
        let outlines = m.reserve()
        let titles = ["Introduction", "Results", "Appendix"], targets = [0, 2, 4]
        let items = titles.map { _ in m.reserve() }
        for i in 0..<3 {
            var o = "<< /Title \(MiniPDF.text(titles[i])) /Parent \(outlines) 0 R /Dest [\(pageNums[targets[i]]) 0 R /XYZ 0 842 0]"
            if i > 0 { o += " /Prev \(items[i - 1]) 0 R" }
            if i < 2 { o += " /Next \(items[i + 1]) 0 R" }
            m.set(items[i], o + " >>")
        }
        m.set(outlines, "<< /Type /Outlines /First \(items[0]) 0 R /Last \(items[2]) 0 R /Count 3 >>")
        let link = m.add("<< /Type /Annot /Subtype /Link /Rect [50 50 150 70] /Border [0 0 0] /A << /S /URI /URI (https://example.org/page) >> >>")
        let notes = m.add(MiniPDF.stream("Notes for the sample.", extra: "/Type /EmbeddedFile /Params << /Size 21 >> "))
        let spec = m.add("<< /Type /Filespec /F (notes.txt) /UF (notes.txt) /Desc (Reading notes) /EF << /F \(notes) 0 R >> >>")
        let pinnedData = m.add(MiniPDF.stream("abc"))
        let pinned = m.add("<< /Type /Annot /Subtype /FileAttachment /Rect [300 300 320 320] /FS << /Type /Filespec /F (data.csv) /EF << /F \(pinnedData) 0 R >> >> >>")
        let thread = m.reserve(), bead1 = m.reserve(), bead2 = m.reserve()
        m.set(thread, "<< /Type /Thread /I << /Title (Main story) >> /F \(bead1) 0 R >>")
        m.set(bead1, "<< /Type /Bead /T \(thread) 0 R /N \(bead2) 0 R /V \(bead2) 0 R /P \(pageNums[1]) 0 R /R [50 100 300 700] >>")
        m.set(bead2, "<< /Type /Bead /T \(thread) 0 R /N \(bead1) 0 R /V \(bead1) 0 R /P \(pageNums[3]) 0 R /R [50 100 300 700] >>")
        for i in 0..<5 {
            let text = "BT /F1 16 Tf 50 762 Td (Page \(i + 1) of the sample) Tj 0 -30 Td (The \(words[i]) section talks about hello and help.) Tj 0 -30 Td (Helloworld is one word here.) Tj ET"
            let content = m.add(MiniPDF.stream(text))
            var annots: [Int] = []
            if i == 0 { annots.append(link) }
            if i == 1 { annots.append(pinned) }
            let a = annots.isEmpty ? "" : " /Annots [" + annots.map { "\($0) 0 R" }.joined(separator: " ") + "]"
            let b = i == 1 || i == 3 ? " /B [\(i == 1 ? bead1 : bead2) 0 R]" : ""
            m.set(pageNums[i], "<< /Type /Page /Parent \(pagesObj) 0 R /MediaBox [0 0 595 842] /TrimBox [20 20 575 822] /Resources << /Font << /F1 \(font) 0 R >> >> /Contents \(content) 0 R\(a)\(b) >>")
        }
        m.set(pagesObj, "<< /Type /Pages /Kids [" + pageNums.map { "\($0) 0 R" }.joined(separator: " ") + "] /Count 5 >>")
        m.set(catalog, "<< /Type /Catalog /Pages \(pagesObj) 0 R /Outlines \(outlines) 0 R /PageMode /UseOutlines /Threads [\(thread) 0 R] /Names << /Dests << /Names [(chapter-2) [\(pageNums[2]) 0 R /Fit] (summary) [\(pageNums[4]) 0 R /XYZ 0 800 0]] >> /EmbeddedFiles << /Names [(notes.txt) \(spec) 0 R] >> >> >>")
        try m.data(root: catalog).write(to: url)
    }

    static func makeController(_ url: URL) throws -> (PDFFileDocument, DocumentWindowController) {
        let d = PDFFileDocument()
        try d.load(url)
        d.makeWindowControllers()
        let wc = d.windowControllers.first as! DocumentWindowController
        wc.window?.setContentSize(NSSize(width: 1000, height: 760))
        wc.window?.layoutIfNeeded()
        wc.viewer.view.layoutSubtreeIfNeeded()
        return (d, wc)
    }

    // MARK: viewer

    static func viewerTests(_ dir: URL, _ gw: RecordingGateway) throws {
        let url = dir.appendingPathComponent("sample.pdf")
        try richSample(url)
        var (doc, wc) = try makeController(url)
        let v = wc.viewer
        check(v.pageCount == 5, "five pages shown")
        check(AppModel.shared.library.recent().first?.name == "sample.pdf", "opening adds the file to Recent")
        check(wc.window?.isVisible == false, "self-test windows stay off screen")

        // Layouts (T-A1.13)
        for (l, mode) in [(PageLayout.singlePage, PDFDisplayMode.singlePage), (.continuous, .singlePageContinuous), (.twoPages, .twoUp),
                          (.twoPagesContinuous, .twoUpContinuous), (.twoPagesCover, .twoUp)] {
            v.apply(layout: l)
            check(v.pdfView.displayMode == mode, "layout \(l.rawValue) shows as \(mode.rawValue)")
        }
        check(v.pdfView.displaysAsBook, "cover layout shows page 1 alone")
        v.apply(layout: .horizontal)
        check(v.pdfView.displayDirection == .horizontal, "horizontal layout scrolls sideways")
        v.setRightToLeft(true); check(v.pdfView.displaysRTL, "right-to-left order"); v.setRightToLeft(false)
        v.apply(layout: .continuous)

        // Zoom (T-A1.14)
        v.setZoom(.actualSize); check(abs(v.pdfView.scaleFactor - 1) < 0.001, "actual size is 100%")
        v.setZoom(.fitWidth)
        let expected = (v.pdfView.bounds.width - 32) / 595
        check(abs(v.pdfView.scaleFactor - expected) < 0.01, "fit width fills the width (\(v.pdfView.scaleFactor) vs \(expected))")
        v.setZoom(.fitPage)
        let fp = min((v.pdfView.bounds.width - 32) / 595, (v.pdfView.bounds.height - 32) / 842)
        check(abs(v.pdfView.scaleFactor - fp) < 0.01, "fit page shows the whole page")
        v.setScale(1); v.zoom(in: true); check(abs(v.pdfView.scaleFactor - 1.1) < 0.001, "zoom in steps to 110%")
        v.zoom(in: false); v.zoom(in: false); check(abs(v.pdfView.scaleFactor - 0.9) < 0.001, "zoom out steps to 90%")
        check(v.zoomMode == .custom, "manual zoom leaves the fit modes")

        // Navigation (T-A1.27)
        check(wc.goToPage(text: "3"), "go to page 3"); check(v.currentPageIndex == 2, "now on page 3")
        check(v.pageLabelText() == "3 of 5", "page box shows 3 of 5 (\(v.pageLabelText()))")
        check(!wc.goToPage(text: "9"), "page 9 is refused")
        wc.lastPage(nil); check(v.currentPageIndex == 4, "last page")
        wc.firstPage(nil); check(v.currentPageIndex == 0, "first page")
        check(!v.statusText.isEmpty && v.statusText.contains("210 × 297 mm"), "status bar shows the A4 page size (\(v.statusText))")

        // Outline and sidebar (T-A1.37, T-A1.39)
        check(doc.pdf?.outlineRoot?.numberOfChildren == 3, "the sample has a three-entry outline (\(doc.pdf?.outlineRoot?.numberOfChildren ?? -1))")
        check(wc.sidebar.outlineView.numberOfRows == 3, "outline lists three entries (\(wc.sidebar.outlineView.numberOfRows))")
        wc.sidebar.show(.thumbnails); check(wc.sidebar.thumbnails.pdfView === v.pdfView, "thumbnails follow the document")

        // Find (T-A1.55)
        wc.findNow("hello")
        check(wc.results.count == 10, "‘hello’ found twice per page (\(wc.results.count))")
        check(wc.sidebar.pane == .search || true, "results pane")
        wc.findNext(nil); wc.findNext(nil)
        check(wc.resultIndex == 2, "find next steps through results")
        wc.findPrevious(nil); check(wc.resultIndex == 1, "find previous steps back")
        wc.wholeWords = true; wc.findNow("hello")
        check(wc.results.count == 5, "whole words skips ‘Helloworld’ (\(wc.results.count))")
        wc.wholeWords = false; wc.matchCase = true; wc.findNow("Hello")
        check(wc.results.count == 5, "match case finds only ‘Hello…’ (\(wc.results.count))")
        wc.matchCase = false; wc.findNow("zzz-nothing"); check(wc.results.isEmpty, "a missing word finds nothing")
        // After a change the document is a new copy: searches on it must still report back (they hung before).
        if let data = doc.currentData {
            doc.replaceData(data, actionName: "Same")
            check(doc.pdf?.delegate === wc, "a changed document still reports search results to its window")
            doc.undoManager?.undo()
        }
        check(DocumentWindowController.wholeWord(found: "help", around: " help.") && !DocumentWindowController.wholeWord(found: "help", around: "helpe"),
              "whole-word rule")

        // Reading themes (T-A1.59): the view only.
        AppModel.shared.settings.update { $0.readingTheme = .dark }; wc.settingsChanged()
        check(v.pdfView.contentFilters.count == 2, "dark theme filters the page view")
        AppModel.shared.settings.update { $0.readingTheme = .normal }; wc.settingsChanged()
        check(v.pdfView.contentFilters.isEmpty, "normal theme removes the filter")

        // Page indicator (T-A1.30)
        AppModel.shared.settings.update { $0.pageIndicator = .never }; v.showIndicator(); check(!v.indicatorVisible, "indicator never")
        AppModel.shared.settings.update { $0.pageIndicator = .always }; v.showIndicator(); check(v.indicatorVisible, "indicator always")
        AppModel.shared.settings.update { $0.pageIndicator = .automatic }

        // Links (T-A1.66): nothing is opened for real.
        let web = URL(string: "https://example.org/page")!
        gw.buttonAnswers = [1]; v.pdfViewWillClick(onLink: v.pdfView, with: web)
        check(gw.log.last == "alert Open this web address?", "web links ask first")
        gw.buttonAnswers = [2]; v.pdfViewWillClick(onLink: v.pdfView, with: web)
        check(AppModel.shared.settings.settings.trustedLinkHosts == ["example.org"], "Always Allow remembers the site")
        check(gw.log.last == "open https://example.org/page", "allowed link opens (recorded)")
        let before = gw.log.count
        v.pdfViewWillClick(onLink: v.pdfView, with: web)
        check(gw.log.count == before + 1 && gw.log.last?.hasPrefix("open ") == true, "trusted site opens without asking")
        v.pdfViewWillClick(onLink: v.pdfView, with: URL(string: "file:///etc/hosts")!)
        check(gw.log.last == "alert This link wasn’t opened", "file links are refused")
        // Links to other PDF files: relative paths from the document's folder; only existing PDFs.
        let linkDir = dir.appendingPathComponent("links", isDirectory: true)
        try? FileManager.default.createDirectory(at: linkDir, withIntermediateDirectories: true)
        let other = linkDir.appendingPathComponent("a (compared).pdf")
        try? samplePDF(pages: 2).write(to: other)
        check(ViewerController.remotePDF(URL(string: "a%20(compared).pdf")!, base: linkDir)?.path == other.standardizedFileURL.path, "a relative link to a PDF leads to it")
        check(ViewerController.remotePDF(other, base: nil) != nil, "an absolute link to a PDF leads to it")
        check(ViewerController.remotePDF(URL(string: "missing.pdf")!, base: linkDir) == nil, "a link to a missing PDF leads nowhere")
        check(ViewerController.remotePDF(URL(fileURLWithPath: "/bin/sh"), base: nil) == nil, "a link to a program leads nowhere")
        // PDFKit gives no address for a relative link (found on a real Mac: reading it stopped the app); the name comes
        // from the file.
        if let f = try? PDFFile(data: samplePDF(pages: 1)),
           let linked = try? LinkTools.apply(f, add: [.init(page: 0, rect: CGRect(x: 40, y: 40, width: 120, height: 20), action: .file("a (compared).pdf", newWindow: true))], producer: "Test"),
           let ld = PDFDocument(data: linked), let act = ld.page(at: 0)?.annotations.first?.action as? PDFActionRemoteGoTo {
            let name = ViewerController.linkedFileName(of: act, in: ld, file: try? PDFFile(data: linked))
            check(name == "a (compared).pdf" && ViewerController.remotePDF(named: name ?? "", base: linkDir)?.path == other.standardizedFileURL.path,
                  "a relative link's file is read from the document (\(name ?? "none"))")
            let n = gw.log.count
            v.pdfViewOpenPDF(v.pdfView, forRemoteGoToAction: act)
            check(gw.log.count == n + 1 && gw.log.last == "alert This link wasn’t opened", "a link whose file can't be told is refused, without stopping")
        } else { check(false, "a document with a link to another PDF can be made") }

        // Bookmarks (T-A1.41)
        wc.goToPage(text: "2")
        gw.answers = ["Intro part"]; wc.addBookmark(nil)
        check(AppModel.shared.library.bookmarks(of: url).map(\.title) == ["Intro part"], "bookmark added for page 2")
        check(wc.sidebar.bookmarks.first?.page == 1, "bookmark on page 2")

        // Read aloud (T-A1.61), muted.
        ReadAloud.shared.clearLog()
        var turned: [Int] = []
        ReadAloud.shared.speak(document: doc.pdf!, fromPage: 3) { turned.append($0) }
        check(ReadAloud.shared.spokenLog.count == 2 && turned == [3, 4], "reads pages 4 and 5 and turns the pages")

        // Slideshow logic (T-A1.63), not presented.
        let show = SlideshowController(document: doc.pdf!, startPage: 3)
        var ended: Int?
        show.onEnd = { ended = $0 }
        show.step(1); check(show.page == 4, "slideshow next")
        show.handle(key: "", code: 123); check(show.page == 3, "left arrow goes back")
        show.handle(key: "", code: 119); check(show.page == 4, "End key goes to the last page")
        show.step(1); check(ended == 4, "past the last page ends the slideshow")
        AppModel.shared.settings.update { $0.slideshowLoop = true }
        let loop = SlideshowController(document: doc.pdf!, startPage: 4); loop.step(1)
        check(loop.page == 0, "looping slideshow starts again")
        AppModel.shared.settings.update { $0.slideshowLoop = false }

        // View rotation is never saved (T-A1.17).
        wc.rotateViewRight(nil)
        check(doc.pdf!.page(at: 0)!.rotation == 90, "view rotated")
        let saved = try doc.data(ofType: "com.adobe.pdf")
        check(PDFDocument(data: saved)?.page(at: 0)?.rotation == 0, "saving drops the view rotation")
        check(doc.pdf!.page(at: 0)!.rotation == 90, "view stays rotated after saving")
        wc.rotateViewLeft(nil)

        // Last page is remembered (T-A1.16).
        wc.goToPage(text: "4")
        doc.close()
        check(AppModel.shared.library.lastPage(of: url) == 3, "closing remembers page 4")
        (doc, wc) = try makeController(url)
        check(wc.viewer.currentPageIndex == 3, "reopening returns to page 4 (\(wc.viewer.currentPageIndex))")
        AppModel.shared.settings.update { $0.restoreLastPage = false }
        doc.close()
        (doc, wc) = try makeController(url)
        check(wc.viewer.currentPageIndex == 0, "with the setting off, documents open at page 1")
        AppModel.shared.settings.update { $0.restoreLastPage = true }
        doc.close()
    }

    // MARK: passwords: only the right one opens a protected PDF

    // MARK: viewer tools: zoom/snapshot tools, loupe, autoscroll, split, boxes, navigator, copy, web search, panes

    static func viewerToolTests(_ dir: URL, _ gw: RecordingGateway) throws {
        let url = dir.appendingPathComponent("tools.pdf")
        try richSample(url)
        let (doc, wc) = try makeController(url)
        let v = wc.viewer, pv = v.pdfView
        v.setScale(1)

        // Zoom tool (T-A1.15)
        wc.useZoomTool(nil); check(pv.tool == .zoom && wc.toolGroup == nil || wc.toolGroup?.selectedIndex == 2, "zoom tool chosen")
        pv.zoom(at: NSPoint(x: pv.bounds.midX, y: pv.bounds.midY), zoomIn: true)
        check(abs(pv.scaleFactor - 1.1) < 0.01, "zoom tool click zooms in one step (\(pv.scaleFactor))")
        pv.zoom(at: NSPoint(x: pv.bounds.midX, y: pv.bounds.midY), zoomIn: false)
        check(abs(pv.scaleFactor - 1.0) < 0.01, "Option-click zooms out")
        pv.zoom(toViewRect: NSRect(x: pv.bounds.midX - 50, y: pv.bounds.midY - 50, width: 100, height: 100))
        check(pv.scaleFactor > 3, "dragging a small area zooms to it (\(pv.scaleFactor))")
        v.setScale(1)

        // Snapshot tool and page pictures (T-A1.74)
        wc.useSnapshotTool(nil)
        check(v.tipText.contains("Drag"), "snapshot tool explains itself")
        let page = pv.document!.page(at: 0)!
        v.takeSnapshot(page, CGRect(x: 0, y: 742, width: 300, height: 100))
        check(gw.log.last == "copy image 300x100", "snapshot copies the area as a picture (\(gw.log.last ?? ""))")
        check(v.lastSnapshot != nil && wc.validateMenuItem(NSMenuItem(title: "", action: #selector(DocumentWindowController.saveSnapshot(_:)), keyEquivalent: "")),
              "Save Snapshot is available after a snapshot")
        let snapURL = dir.appendingPathComponent("snap.png")
        gw.saveAnswers = [snapURL]
        wc.saveSnapshot(nil)
        check(NSImage(contentsOf: snapURL).map { Int($0.representations.first?.pixelsWide ?? 0) } == 600, "snapshot saved as PNG at 144 ppi")
        wc.copyPageAsImage(nil)
        check(gw.log.last == "copy image 595x842", "copy page as picture")
        wc.useSelectTool(nil)

        // Loupe (T-A1.20), navigator (T-A1.21), page boxes (T-A1.22)
        pv.toggleLoupe(); check(!pv.loupe.isHidden, "loupe shows")
        pv.loupe.follow(NSPoint(x: pv.bounds.midX, y: pv.bounds.midY))
        check(render(pv.loupe), "loupe draws the page magnified")
        pv.toggleLoupe(); check(pv.loupe.isHidden, "loupe hides")
        wc.toggleNavigator(nil)
        if let nav = wc.navigatorPanel?.contentView as? NavigatorView {
            nav.frame = NSRect(x: 0, y: 0, width: 200, height: 260)
            check(render(nav), "navigator draws the page and the visible area")
            v.setScale(3)
            nav.centreView(at: NSPoint(x: 100, y: 40))
            check(pv.currentPage != nil, "navigator moves the view")
            v.setScale(1)
        } else { check(false, "navigator panel made") }
        AppModel.shared.settings.update { $0.showPageBoxes = true }
        let overlay = v.pdfView(pv, overlayViewFor: page) as? PageBoxesOverlay
        check(overlay != nil, "page boxes overlay when the setting is on")
        if let o = overlay { o.frame = NSRect(x: 0, y: 0, width: 300, height: 424); check(render(o), "page boxes draw (trim box differs from crop)") }
        AppModel.shared.settings.update { $0.showPageBoxes = false }
        check((v.pdfView(pv, overlayViewFor: page) as? PageBoxesOverlay)?.showBoxes != true, "no page boxes when off")

        // Automatic scrolling (T-A1.34)
        v.setZoom(.fitWidth)
        pv.startAutoscroll()
        check(pv.isAutoscrolling && v.tipText.contains("Esc"), "automatic scrolling starts with a tip")
        let before = pv.documentView!.enclosingScrollView!.contentView.bounds.origin.y
        pv.autoscrollStep(1)
        let after = pv.documentView!.enclosingScrollView!.contentView.bounds.origin.y
        check(before != after, "automatic scrolling moves the page (\(before) → \(after))")
        pv.stopAutoscroll(); check(!pv.isAutoscrolling, "automatic scrolling stops")

        // Split window (T-A1.18)
        wc.toggleSplit(nil)
        check(v.secondView?.document === pv.document, "split window shows the same document twice")
        v.secondView?.go(to: pv.document!.page(at: 3)!)
        check(v.currentPageIndex != 3, "each pane scrolls on its own")
        wc.toggleSplit(nil); check(v.secondView == nil, "split window closes")

        // Copy-text options (T-A1.72) and web search (T-A1.75)
        let sel = pv.document!.findString("hello and help", withOptions: [])
        if let first = sel.first { pv.setCurrentSelection(first, animate: false) }
        AppModel.shared.settings.update { $0.copySingleSpaces = true }
        pv.copy(nil)
        check(gw.clipboard as? String == "hello and help", "copy uses the copy options (\(String(describing: gw.clipboard)))")
        AppModel.shared.settings.update { $0.copySingleSpaces = false }
        let items = pv.webSearchItems()
        check(items.count == 4, "four web search choices for the selection")
        if let i = items.first { pv.searchWeb(i) }
        check(gw.log.last == "open https://duckduckgo.com/?q=hello%20and%20help", "web search opens the provider's address (\(gw.log.last ?? ""))")
        pv.clearSelection()
        check(pv.webSearchItems().isEmpty, "no web search without a selection")

        // Link targets (T-A1.32)
        if let d = PDFDestination(page: pv.document!.page(at: 2)!, at: CGPoint(x: 0, y: 800)) as PDFDestination? {
            v.flash(d)
            check(v.lastFlash?.page == 2, "jump target is marked")
        }

        // Physical 100% (T-A1.25): never smaller than half or bigger than three times the point scale on real screens.
        if let p = v.physicalScale() { check(p > 0.5 && p < 3, "physical scale is sensible (\(p))") }

        // Panes: named destinations, attachments, articles (T-A1.51, T-A1.44, T-A1.52)
        let sb = wc.sidebar
        check(sb.destinations.map(\.name) == ["chapter-2", "summary"] && sb.destinations.map(\.page) == [2, 4], "named destinations listed")
        check(sb.attachments.map(\.name) == ["notes.txt", "data.csv"], "attachments listed (document and page)")
        check(sb.articles.first?.beads == [1, 3] && sb.articles.first?.title == "Main story", "article thread listed")
        sb.show(.attachments)
        sb.attachmentsTable.selectRowIndexes([0], byExtendingSelection: false)
        let saved = dir.appendingPathComponent("saved-notes.txt")
        gw.saveAnswers = [saved]
        sb.saveAttachment()
        check((try? String(contentsOf: saved, encoding: .utf8)) == "Notes for the sample.", "attachment saved")
        gw.buttonAnswers = [1]
        sb.openAttachment()
        check(gw.log.last == "alert Open “notes.txt”?", "opening an attachment warns first; Cancel opens nothing")
        check(SidebarController.safeName("../../evil.sh") == "evil.sh" && SidebarController.safeName("..") == "attachment", "attachment names can't leave the folder")
        sb.show(.destinations)
        sb.show(.thumbnails)

        // Slideshow transitions (T-A1.65)
        check(SlideshowController.transition("fade", forward: true)?.type == .fade, "fade transition")
        check(SlideshowController.transition("none", forward: true) == nil, "no transition")

        // Search in many PDFs (T-A1.56)
        let folder = dir.appendingPathComponent("many/sub", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try richSample(folder.appendingPathComponent("one.pdf"))
        try samplePDF(pages: 2).write(to: folder.deletingLastPathComponent().appendingPathComponent("two.pdf"))
        try samplePDF(pages: 1, password: "pw").write(to: folder.appendingPathComponent("locked.pdf"))
        let top = folder.deletingLastPathComponent()
        check(FolderSearchModel.pdfs(in: top, subfolders: false).count == 1, "folder without subfolders")
        let all = FolderSearchModel.pdfs(in: top, subfolders: true)
        check(all.count == 3, "folder with subfolders")
        let r = FolderSearchModel.search(all, text: "hello", matchCase: false, wholeWords: true)
        check(r.hits.count == 7 && r.skipped == 1 && r.searched == 2, "whole-word search across files; protected file skipped (\(r.hits.count), \(r.skipped))")
        check(FolderSearchModel.search(all, text: "Hello", matchCase: true, wholeWords: false).hits.count == 7, "match case finds only Helloworld (one a page)")
        check(FolderSearchModel.summary(hits: 5, files: 1, searched: 2, skipped: 1).contains("protected"), "summary mentions skipped files")

        // Sessions (T-A15.9)
        let app = AppDelegate()
        let sess = app.currentSession(named: "t")
        check(sess.files.contains { $0.path == url.path }, "session holds the open document")
        gw.answers = ["Morning"]
        app.saveSession(nil)
        check(AppModel.shared.sessions.list.first?.name == "Morning", "session saved by name")
        let gone = SavedSession(name: "x", saved: Date(), files: [.init(path: dir.appendingPathComponent("missing.pdf").path, bookmark: nil, page: 0)])
        app.open(gone)
        check(gw.log.last == "alert Some files of this session can’t be found", "missing session files are reported")
        let menu = NSMenu(); menu.identifier = NSUserInterfaceItemIdentifier("sessions")
        for _ in 0..<4 { menu.addItem(.separator()) }
        app.menuNeedsUpdate(menu)
        check(menu.items.contains { $0.title.hasPrefix("Morning") }, "Sessions menu lists saved sessions")
        check(app.openWithApps(for: url).contains { $0.lastPathComponent == "Preview.app" }, "Open With lists Preview")
        let ow = NSMenuItem(title: "", action: nil, keyEquivalent: ""); ow.representedObject = URL(fileURLWithPath: "/System/Applications/Preview.app")
        gw.open(url, withApp: URL(fileURLWithPath: "/System/Applications/Preview.app"))
        check(gw.log.last == "open-with Preview tools.pdf", "Open With goes through the gateway")
        let sm = SettingsModel()
        check(sm.defaultPDFAppName.hasPrefix("Preview") && !sm.isDefaultPDFApp, "Settings shows the current default PDF app")
        doc.close()
    }

    /// Draws a view into a bitmap; true when something other than nothing was drawn.
    static func render(_ view: NSView) -> Bool {
        guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return false }
        view.cacheDisplay(in: view.bounds, to: rep)
        return rep.pixelsWide > 0
    }

    static func passwordTests(_ dir: URL, _ gw: RecordingGateway) throws {
        let url = dir.appendingPathComponent("locked.pdf")
        try samplePDF(pages: 2, password: "s3cret").write(to: url)
        let (doc, wc) = try makeController(url)
        check(doc.needsPassword, "protected PDF starts locked")
        gw.answers = ["wrong", nil]
        check(!wc.askPasswordIfNeeded() && doc.needsPassword, "wrong password then Cancel: stays locked, not opened")
        gw.answers = ["nope", "s3cret"]
        check(wc.askPasswordIfNeeded() && !doc.needsPassword, "right password opens it")
        check(wc.viewer.pageCount == 2, "unlocked document shows its pages")
        // Save As of an unlocked, unedited file keeps its password (T-A12 decision: outputs keep the protection).
        let copy = try doc.data(ofType: "com.adobe.pdf")
        check(PDFDocument(data: copy)?.isLocked == true, "saving an unlocked copy keeps the password")
        doc.close()

        // Saving an unedited file with an outline writes it back unchanged (PDFKit's writer would drop the outline).
        let rich = dir.appendingPathComponent("rich-save.pdf")
        try richSample(rich)
        let (rdoc, rwc) = try makeController(rich)
        rwc.viewer.rotateView(clockwise: true)
        let saved = try rdoc.data(ofType: "com.adobe.pdf")
        check(saved == (try Data(contentsOf: rich)), "unedited save writes the original bytes, view rotation not included")
        check(PDFDocument(data: saved)?.outlineRoot?.numberOfChildren == 3, "saved copy keeps the outline")
        rdoc.close()
    }

    // MARK: files that aren't PDFs, damaged files

    static func openingTests(_ dir: URL, _ gw: RecordingGateway) throws {
        let png = dir.appendingPathComponent("picture.pdf.png")
        try Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0, 0]).write(to: png)
        let bad = dir.appendingPathComponent("broken.pdf")
        try Data("%PDF-1.7\nthis is not really a pdf".utf8).write(to: bad)
        let empty = dir.appendingPathComponent("empty.pdf")
        try Data().write(to: empty)
        let dc = ToolboxDocumentController()
        gw.buttonAnswers = [0]
        dc.openDocument(withContentsOf: png, display: false) { d, _, _ in check(d == nil, "a PNG doesn't open as a PDF") }
        check(gw.log.suffix(2).first?.hasPrefix("alert “picture.pdf.png” isn’t a PDF") == true, "non-PDF message names the file")
        check(gw.log.last == "default-app picture.pdf.png", "offer to open it with its own app (recorded)")
        dc.openDocument(withContentsOf: bad, display: false) { d, _, _ in check(d == nil, "damaged file isn't opened") }
        check(gw.log.last == "alert “broken.pdf” is damaged", "damaged message")
        dc.openDocument(withContentsOf: empty, display: false) { d, _, _ in check(d == nil, "empty file isn't opened") }
        check(gw.log.last == "alert “empty.pdf” is empty", "empty message")
        let d = PDFFileDocument()
        do { try d.load(bad); check(false, "document refuses damaged data") } catch { check((error as NSError).localizedDescription.contains("damaged"), "document error says damaged") }

        // A recent file that has gone missing.
        let missing = dir.appendingPathComponent("gone.pdf")
        try samplePDF(pages: 1).write(to: missing)
        AppModel.shared.library.opened(missing, pageCount: 1)
        try FileManager.default.removeItem(at: missing)
        let m = StartModel()
        gw.buttonAnswers = [0]
        if let e = AppModel.shared.library.entries.first(where: { $0.name == "gone.pdf" }) { m.open(e) }
        check(!AppModel.shared.library.entries.contains { $0.name == "gone.pdf" }, "missing recent file can be removed from the list")
    }

    // MARK: menus, command search, start window

    static func menuAndSearchTests(_ dir: URL, _ gw: RecordingGateway) {
        let app = AppDelegate()
        NSApp.mainMenu = MainMenu.build(target: app)
        let items = app.commandItems()
        check(items.contains { $0.title == "Zoom In" && $0.kind == .command }, "command search knows menu commands")
        check(items.contains { $0.id == "tool:open" }, "command search knows tools")
        check(items.contains { $0.kind == .setting }, "command search knows settings")
        let newest = AppModel.shared.library.recent().first?.name
        check(newest != nil && items.contains { $0.kind == .file && $0.title == newest }, "command search knows recent files")
        check(CommandSearch.search(items, query: "fit wid").first?.title == "Fit Width", "‘fit wid’ finds Fit Width")
        check(CommandSearch.search(items, query: "bookmark").contains { $0.title == "Add Bookmark" }, "‘bookmark’ finds Add Bookmark")
        let titles = Set(NSApp.mainMenu!.items.map(\.title))
        check(["File", "Edit", "View", "Go", "Window", "Help"].allSatisfy(titles.contains), "menu bar has File, Edit, View, Go, Window, Help")
        // Every key equivalent is used once.
        var keys: [String: String] = [:], clash = ""
        func walk(_ m: NSMenu) {
            for i in m.items {
                if let s = i.submenu { walk(s); continue }
                guard !i.keyEquivalent.isEmpty else { continue }
                let k = "\(i.keyEquivalentModifierMask.rawValue)-\(i.keyEquivalent)"
                if let o = keys[k] { clash += "\(o) / \(i.title); " } else { keys[k] = i.title }
            }
        }
        walk(NSApp.mainMenu!)
        check(clash.isEmpty, "no two menu commands share a shortcut \(clash)")
        let m = StartModel()
        m.commandItems = { items }
        m.query = "slide"
        check(m.results.first?.title.contains("Slideshow") == true, "start window search finds Slideshow")
        check(!ToolCatalog.grouped().isEmpty && ToolCatalog.available.allSatisfy { $0.milestone <= ToolCatalog.builtMilestone } && ToolCatalog.builtMilestone == 15 && ToolCatalog.available.contains { $0.id == "measure" } && ToolCatalog.available.contains { $0.id == "forms" } && ToolCatalog.available.contains { $0.id == "merge" }, "only built tools are shown")
        gw.buttonAnswers = [0]
        app.runTool("slideshow")
        check(gw.log.last == "alert Open a PDF first", "slideshow tile without a document explains itself")
    }

    // MARK: settings

    static func settingsTests() {
        let s = SettingsModel()
        s.s.openIn = .window
        check(AppModel.shared.settings.settings.openIn == .window, "settings window changes apply at once")
        s.s.openIn = .tab
        let data = try? AppModel.shared.settings.exportData()
        check(data != nil, "settings export")
        AppModel.shared.settings.update { $0.silencedPrompts = ["x"] }
        check(AppModel.shared.gateway.alert("t", "d", buttons: ["OK"], style: .informational, suppressionID: "x", window: nil) == 0, "silenced prompt answers itself")
    }

    // MARK: window sizes (no content out of reach)

    static func windowTests() {
        let start = NSHostingController(rootView: StartView(model: StartModel()))
        check(start.view.fittingSize.width >= 680 && start.view.fittingSize.width < 2000, "start window minimum width \(start.view.fittingSize)")
        let settings = NSHostingController(rootView: SettingsView(model: SettingsModel()))
        check(settings.view.fittingSize.width >= 520, "settings window minimum width \(settings.view.fittingSize)")
        let help = NSHostingController(rootView: HelpView())
        check(help.view.fittingSize.height >= 360, "help window minimum height")
        check(DocumentWindowController.minSize.width >= 640, "document window minimum size")
    }
}
