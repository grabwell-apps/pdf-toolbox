import AppKit
import PDFKit
import PDFToolboxCore

/// Self-tests for milestone C, the round-2 catch-up rows of M1–M4.
extension SelfTest {
    static func catchupTests(_ dir: URL, _ gw: RecordingGateway) throws {
        try viewerCatchupTests(dir, gw)
        try securityCatchupTests(dir, gw)
        try pagesCatchupTests(dir, gw)
        try commentsCatchupTests(dir, gw)
        try shellCatchupTests(dir, gw)
        try batch4CatchupTests(dir, gw)
        try batch5CatchupTests(dir, gw)
    }

    /// Text view and reflow, area text, reading ruler, float on top, risky attachments, other makers' protection.
    static func batch5CatchupTests(_ dir: URL, _ gw: RecordingGateway) throws {
        check(TextReflow.reflow("The quick brown\nfox jumps over the\nlazy dog. And then\nit ran.\n\n1. one\n2. two")
              == "The quick brown fox jumps over the lazy dog. And then it ran.\n\n1. one\n\n2. two", "reflow joins a paragraph's lines and keeps list items apart")
        check(TextReflow.reflow("an exam-\nple of joining") == "an example of joining", "reflow joins words broken at a line end")
        check(!AttachmentSafety.mayOpen("setup.command") && !AttachmentSafety.mayOpen("Tool.APP") && AttachmentSafety.mayOpen("photo.jpg"),
              "attachments that can run programs are never opened from the PDF")
        check(CommentExport.csvField("=HYPERLINK(\"x\")").hasPrefix("\"'=") && CommentExport.csvField("-12.5") == "-12.5",
              "comment CSV export defuses text a spreadsheet would run as a formula")
        check(OpenCheck.message(.unsupportedProtection("FOPN_foweb"), name: "x")?.detail.contains("FileOpen") == true,
              "files protected by other companies' software say whose protection it is")

        let url = dir.appendingPathComponent("reading.pdf")
        try textPDF("Opening line of the text\nSecond line here").write(to: url)
        let (doc, wc) = try makeController(url)
        wc.showTextView(nil)
        check(wc.textView?.plainText.contains("Opening line of the text Second line here") == true, "View › Text View shows the text reflowed")
        wc.textView?.reflowBox.state = .off
        check(wc.textView?.plainText.contains("text\nSecond") == true, "Text View can keep the page's own line breaks")
        wc.textView?.close()

        wc.viewer.lastSnapshotArea = (0, CGRect(x: 40, y: 770, width: 300, height: 30))
        let before = gw.log.count
        wc.copyAreaText(nil)
        check(gw.log.dropFirst(before).contains("copy text") && (gw.clipboard as? String)?.contains("Opening") == true, "Edit › Copy Snapshot Area as Text copies the words in the area")

        let pv = wc.viewer.pdfView
        wc.toggleReadingRuler(nil)
        let r = pv.readingRuler
        check(pv.showReadingRuler && !r.isHidden, "View › Reading Ruler shows the strip")
        let inside = pv.convert(NSPoint(x: r.strip.midX, y: r.strip.midY), from: r)
        let outside = pv.convert(NSPoint(x: r.strip.midX, y: r.strip.maxY + 40), from: r)
        check(r.hitTest(inside) === r && r.hitTest(outside) == nil, "the strip can be dragged; clicks beside it go to the page")
        r.turn()
        check(r.vertical && r.strip.height == r.bounds.height, "the reading ruler can stand upright")
        r.close()
        check(!pv.showReadingRuler, "its menu closes it")

        wc.toggleFloatOnTop(nil)
        check(wc.window?.level == .floating, "Window › Float on Top keeps the window above other apps")
        wc.toggleFloatOnTop(nil)
        doc.close()
    }

    /// Split by ranges, file-name labels, one page's label, the PDF/UA claim, comment groups, copying to pages.
    static func batch4CatchupTests(_ dir: URL, _ gw: RecordingGateway) throws {
        let ten = try PDFFile(data: samplePDF(pages: 10))
        var sp = SplitSettings(); sp.method = .ranges; sp.afterPages = "1-3; 5-6; 9-"
        check((try? sp.plan(ten))?.map(\.pages) == [[0, 1, 2], [4, 5], [8, 9]], "Split › By page ranges makes one file per range")

        var mo = MergeOptions(); mo.labels = .fileNames
        let merged = try PageTools.merge([PageInput(file: try PDFFile(data: samplePDF(pages: 2)), name: "Report.pdf"),
                                          PageInput(file: try PDFFile(data: samplePDF(pages: 1)), name: "Annex.pdf")], options: mo, producer: AppInfo.producer)
        let mf = try PDFFile(data: merged)
        check(PDFPageLabelRange.labels(mf.pageLabelRanges, pageCount: 3) == ["Report-1", "Report-2", "Annex-1"], "Merge can label pages with their file names")

        let r = PDFPageLabelRange.setting([PDFPageLabelRange(start: 0, style: .lowerRoman), PDFPageLabelRange(start: 3, style: .decimal)], page: 4, to: "Map", pageCount: 8)
        check(PDFPageLabelRange.labels(r, pageCount: 8) == ["i", "ii", "iii", "1", "Map", "3", "4", "5"], "renaming one page's label leaves the others as they were")
        let back = PDFPageLabelRange.setting(r, page: 4, to: "", pageCount: 8)
        check(PDFPageLabelRange.labels(back, pageCount: 8) == ["i", "ii", "iii", "1", "2", "3", "4", "5"], "an empty label gives the page its number back")

        var md = DocumentMetadata.read(ten); md.claimsPDFUA = true
        var uch = DocumentChanges(); uch.metadata = md
        let ua = try DocumentEditor.apply(uch, to: ten, name: "ua", producer: AppInfo.producer)
        check(DocumentMetadata.read(try PDFFile(data: ua)).claimsPDFUA, "Document Properties can mark the file as claiming PDF/UA")

        // Groups and copying to pages.
        let a = Annotation(kind: .square, page: 0, rect: CGRect(x: 50, y: 50, width: 60, height: 40))
        let b = Annotation(kind: .circle, page: 0, rect: CGRect(x: 150, y: 50, width: 60, height: 40))
        let url = dir.appendingPathComponent("groups.pdf")
        try AnnotationWriter.apply(.init(upserts: [a, b]), to: PDFFile(data: samplePDF(pages: 3)), producer: AppInfo.producer).write(to: url)
        let (doc, wc) = try makeController(url)
        let c = wc.comments
        c.select([a.id, b.id])
        check(c.canGroup && c.groupSelection(), "Comment › Group joins the selected comments")
        c.select([b.id])
        check(Set(c.selection) == [a.id, b.id], "clicking one comment of a group selects the whole group")
        c.nudge(dx: 10, dy: 0)
        check(c.all.filter { $0.page == 0 }.allSatisfy { $0.rect.minX == 60 || $0.rect.minX == 160 }, "the group moves together")
        c.select([a.id])
        check(c.copySelection(toPages: [1, 2]) == 4 && c.all.filter { $0.page == 2 }.count == 2, "Copy to Pages puts copies at the same place on other pages")
        doc.undoManager?.undo()
        c.select([a.id]); c.ungroupSelection()
        c.select([b.id])
        check(c.selection == [b.id], "Ungroup separates them again")
        doc.close()
    }

    /// A one-page PDF whose text is `text` (MiniPDF), optionally claiming PDF/A-2b.
    static func textPDF(_ text: String, pdfa: Bool = false) -> Data {
        var m = MiniPDF()
        let cat = m.reserve(), pages = m.reserve()
        let font = m.add("<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica /Encoding /WinAnsiEncoding >>")
        let lines = text.split(separator: "\n").enumerated().map { k, l in "BT /F1 12 Tf 50 \(780 - k * 18) Td (\(l)) Tj ET" }.joined(separator: "\n")
        let content = m.add("<< /Length \(lines.utf8.count) >>\nstream\n\(lines)\nendstream")
        let page = m.add("<< /Type /Page /Parent \(pages) 0 R /MediaBox [0 0 595 842] /Resources << /Font << /F1 \(font) 0 R >> >> /Contents \(content) 0 R >>")
        m.set(pages, "<< /Type /Pages /Kids [\(page) 0 R] /Count 1 >>")
        var meta = ""
        if pdfa {
            let x = "<?xpacket begin=\"\" id=\"W5M0MpCehiHzreSzNTczkc9d\"?><x:xmpmeta xmlns:x=\"adobe:ns:meta/\"><rdf:RDF xmlns:rdf=\"http://www.w3.org/1999/02/22-rdf-syntax-ns#\"><rdf:Description rdf:about=\"\" xmlns:pdfaid=\"http://www.aiim.org/pdfa/ns/id/\"><pdfaid:part>2</pdfaid:part><pdfaid:conformance>B</pdfaid:conformance></rdf:Description></rdf:RDF></x:xmpmeta><?xpacket end=\"w\"?>"
            meta = " /Metadata \(m.add("<< /Type /Metadata /Subtype /XML /Length \(x.utf8.count) >>\nstream\n\(x)\nendstream")) 0 R"
        }
        m.set(cat, "<< /Type /Catalog /Pages \(pages) 0 R\(meta) >>")
        return m.data(root: cat)
    }

    /// Patterns, accent-insensitive find, the Dock menu, single-key tools, PDF/A view mode, speech into a file.
    static func shellCatchupTests(_ dir: URL, _ gw: RecordingGateway) throws {
        check(TextPattern.creditCard.matches(in: "card 4111 1111 1111 1111 and 4111 1111 1111 1112").count == 1
              && TextPattern.iban.matches(in: "IBAN GB82 WEST 1234 5698 7654 32 end").count == 1
              && TextPattern.usSSN.matches(in: "SSN 123-45-6789, not 000-12-3456").count == 1
              && TextPattern.email.matches(in: "write to ada@example.org today").count == 1,
              "patterns find card numbers (with the check digit), IBANs, SSNs and e-mail addresses")
        let url = dir.appendingPathComponent("patterns.pdf")
        try textPDF("Call 0161 496 0000 or write to ada@example.org\nCafe opens 3 March 2027\nCard 4111 1111 1111 1111").write(to: url)
        let (doc, wc) = try makeController(url)
        wc.findPattern(.email)
        check(wc.sidebar.searchResults.count == 1 && wc.sidebar.searchResults.first?.string?.contains("ada@example.org") == true, "Find Text That Looks Like › E-mail Addresses lists the address")
        wc.findPattern(.creditCard)
        check(wc.sidebar.searchResults.count == 1, "and card numbers")
        wc.ignoreAccents = true
        wc.findNow("Café")
        check(wc.sidebar.searchResults.count == 1, "Ignore Accents finds “Cafe” for “Café”")
        wc.ignoreAccents = false
        wc.findNow("Café")
        check(wc.sidebar.searchResults.isEmpty, "without it, accents count")
        wc.ignoreAccents = true

        // Single-key tools.
        AppModel.shared.settings.update { $0.singleKeyTools = true }
        check(wc.toolKey("h") && wc.viewer.pdfView.tool == .hand && wc.toolKey("u") && wc.comments.tool == .highlight && !wc.toolKey("q"),
              "single-key shortcuts pick tools")
        wc.comments.setTool(nil); wc.setTool(.select)
        AppModel.shared.settings.update { $0.singleKeyTools = false }

        // The Dock menu.
        AppModel.shared.library.opened(url, pageCount: 1)
        let dock = (NSApp.delegate as? AppDelegate)?.applicationDockMenu(NSApp) ?? AppDelegate().applicationDockMenu(NSApp)
        check(dock?.items.contains { $0.title == "patterns.pdf" } == true && dock?.items.contains { $0.representedObject as? String == "merge" } == true,
              "the Dock menu lists recent files and quick tasks")

        // Speech into a file.
        let audio = dir.appendingPathComponent("spoken.aiff")
        gw.saveAnswers = [audio]
        wc.saveSpeechAsAudio(nil)
        let until = Date().addingTimeInterval(20)
        while Date() < until, ((try? audio.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) < 1000 || ReadAloudWriting.active {
            RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        }
        check(((try? audio.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) > 1000, "Save as Audio File speaks the document into a file")
        doc.close()

        // PDF/A view mode.
        let aURL = dir.appendingPathComponent("archive.pdf")
        try textPDF("Archived", pdfa: true).write(to: aURL)
        let (ad, _) = try makeController(aURL)
        check(ad.pdfaView, "a PDF/A file opens read-only")
        let before = ad.currentData
        gw.buttonAnswers = [1]
        ad.rotate([0], by: 90)
        check(ad.currentData == before, "changes wait until editing is enabled")
        gw.buttonAnswers = [0]
        ad.rotate([0], by: 90)
        check(ad.currentData != before && !ad.pdfaView, "Enable Editing lets them through")
        ad.close()
    }

    /// Printing with or without comments; replacing a colour.
    static func commentsCatchupTests(_ dir: URL, _ gw: RecordingGateway) throws {
        var red = Annotation(kind: .square, page: 0, rect: CGRect(x: 50, y: 50, width: 80, height: 60)); red.color = AnnotColor(1, 0, 0)
        var red2 = Annotation(kind: .circle, page: 0, rect: CGRect(x: 200, y: 50, width: 80, height: 60)); red2.color = AnnotColor(1, 0, 0); red2.interior = AnnotColor(1, 0, 0)
        var blue = Annotation(kind: .line, page: 0, rect: CGRect(x: 50, y: 300, width: 200, height: 10)); blue.color = AnnotColor(0, 0, 1)
        blue.points = [CGPoint(x: 50, y: 305), CGPoint(x: 250, y: 305)]
        var stamp = Annotation(kind: .stamp, page: 0, rect: CGRect(x: 300, y: 500, width: 120, height: 40)); stamp.color = AnnotColor(0, 0.5, 0)
        let url = dir.appendingPathComponent("catchup-comments.pdf")
        try AnnotationWriter.apply(.init(upserts: [red, red2, blue, stamp]), to: PDFFile(data: samplePDF(pages: 1)), producer: AppInfo.producer).write(to: url)
        let (doc, wc) = try makeController(url)
        func kinds(_ d: PDFDocument?) -> [String] { (d?.page(at: 0)?.annotations ?? []).compactMap(\.type).filter { $0 != "Popup" }.sorted() }
        check(kinds(doc.printableDocument()).count == 4, "printing with comments keeps them all")
        AppModel.shared.settings.update { $0.printComments = "none" }
        check(kinds(doc.printableDocument()).isEmpty, "Print › the document only leaves comments out")
        AppModel.shared.settings.update { $0.printComments = "stamps" }
        check(kinds(doc.printableDocument()) == ["Stamp"], "Print › the document and its stamps")
        AppModel.shared.settings.update { $0.printComments = "all" }
        check(doc.pdf?.page(at: 0)?.annotations.filter { $0.type != "Popup" }.count == 4, "the open document keeps its comments")

        let c = wc.comments
        let use = c.colourUse(onlySelected: false)
        check(use.first?.colour.hex == "#FF0000" && use.first?.count == 2, "Replace Colour lists the colours in use, most used first")
        let n = c.replaceColour(AnnotColor(1, 0, 0), with: AnnotColor(0, 0.6, 0), onlySelected: false)
        let after = c.all.filter { $0.color?.hex == "#009900" }
        check(n == 2 && after.count == 2 && after.contains { $0.interior?.hex == "#009900" } && c.all.contains { $0.color?.hex == "#0000FF" },
              "replacing red with green changes both red comments (and a matching fill), nothing else")
        doc.undoManager?.undo()
        check(c.all.filter { $0.color?.hex == "#FF0000" }.count == 2, "one undo brings red back")
        doc.close()
    }

    /// Paper styles, hover buttons in the page grid, page labels from bookmarks.
    static func pagesCatchupTests(_ dir: URL, _ gw: RecordingGateway) throws {
        check(PaperStyle.plain.content(width: 595, height: 842).isEmpty && PaperStyle.allCases.dropFirst().allSatisfy { !$0.content(width: 595, height: 842).isEmpty },
              "every paper style but plain draws lines")
        let url = dir.appendingPathComponent("catchup-pages.pdf")
        try richSample(url)
        let (doc, wc) = try makeController(url)
        let n = doc.pdf!.pageCount
        doc.insertBlank(count: 1, size: .a4, at: n, style: .squares5mm)
        if let p = doc.pdf?.page(at: n) {
            let img = p.thumbnail(of: NSSize(width: 1190, height: 1684), for: .mediaBox)
            let rep = img.tiffRepresentation.flatMap(NSBitmapImageRep.init(data:))
            var tinted = 0
            if let rep { for x in 10..<(rep.pixelsWide - 10) { if let c = rep.colorAt(x: x, y: rep.pixelsHigh / 2 + 3), c.blueComponent - c.redComponent > 0.03 { tinted += 1 } } }
            check(doc.pdf!.pageCount == n + 1 && tinted > 5, "Insert Blank Pages makes squared paper")
        } else { check(false, "Insert Blank Pages makes squared paper") }
        doc.undoManager?.undo()

        // Hover buttons on a thumbnail.
        wc.showGrid(true)
        wc.pageGrid.collection.layoutSubtreeIfNeeded()
        if let item = wc.pageGrid.collectionView(wc.pageGrid.collection, itemForRepresentedObjectAt: IndexPath(item: 1, section: 0)) as? PageGridItem {
            item.showHover(true)
            check(!item.hoverBar.isHidden && item.hoverBar.arrangedSubviews.count == 3, "a hovered thumbnail shows rotate left, rotate right and delete")
            item.rotateRight()
            check(doc.pdf?.page(at: 1)?.rotation == 90, "its rotate button turns that page")
            wc.pageGrid.select([0, 2])
            item.showHover(true)
            check((item.hoverBar.arrangedSubviews.last as? NSButton)?.isHidden == true, "delete hides when other pages are selected")
            item.showHover(false)
        } else { check(false, "a hovered thumbnail shows rotate left, rotate right and delete") }
        wc.showGrid(false)

        // Page labels from bookmarks.
        let f = try doc.pdfFile()
        let ranges = PDFPageLabelRange.fromBookmarks(f.outline, pageCount: f.pageCount)
        let labels = PDFPageLabelRange.labels(ranges, pageCount: f.pageCount) ?? []
        let titles = f.outline.compactMap { item -> (Int, String)? in if case .page(let p, _) = item.target { return (p, item.title) }; return nil }
        check(!ranges.isEmpty && titles.allSatisfy { labels.indices.contains($0.0) && labels[$0.0] == $0.1 }, "page labels can be made from the bookmarks (\(labels))")
        doc.close()
    }

    /// Password strength, FIPS mode, signed documents, Protected View.
    static func securityCatchupTests(_ dir: URL, _ gw: RecordingGateway) throws {
        check([PasswordStrength.rate("abc"), .rate("abcdef12"), .rate("Abcdef12"), .rate("Abcdef12!"), .rate("Abcdef12!xyz")] == [.weak, .weak, .medium, .strong, .best],
              "password strength: weak, medium, strong, best")
        check(PDFSecurity.Level.offered(fips: true) == [.aes128, .aes256] && PDFSecurity.Level.offered(fips: false).count == 4, "FIPS mode offers only AES")

        // FIPS mode refuses RC4 files.
        var rc4 = Protection.Settings(); rc4.level = .rc4_128
        let rc4URL = dir.appendingPathComponent("rc4.pdf")
        try Protection.protect(PDFFile(data: samplePDF(pages: 1)), name: "rc4", settings: rc4, userPassword: "", ownerPassword: "owner-pw", producer: AppInfo.producer).write(to: rc4URL)
        AppModel.shared.settings.update { $0.fipsMode = true }
        check((try? makeController(rc4URL)) == nil, "in FIPS mode an RC4 file doesn't open")
        AppModel.shared.settings.update { $0.fipsMode = false }
        if let (d, _) = try? makeController(rc4URL) { check(true, "without FIPS mode it opens"); d.close() } else { check(false, "without FIPS mode it opens") }

        // A signed document warns before password protection.
        var sig = FormField(name: "Signature1", kind: .signature); sig.widgets = [FormWidget(page: 0, rect: CGRect(x: 40, y: 40, width: 160, height: 40))]
        sig.value = .text("signed")
        let signedURL = dir.appendingPathComponent("signed.pdf")
        try FormWriter.apply(FormWriter.Changes(upserts: [sig]), to: PDFFile(data: samplePDF(pages: 1)), producer: AppInfo.producer).write(to: signedURL)
        let sf = try PDFFile(data: Data(contentsOf: signedURL))
        if DocumentNotice.notices(sf).contains(where: { $0.kind == .signed }) {
            gw.buttonAnswers = [1]
            check(!DocumentWindowController.goAheadDespiteSignatures(sf, name: "signed.pdf", window: nil) && gw.log.last?.contains("digitally signed") == true,
                  "protecting a signed document warns that signatures stop being valid; Cancel stops")
            gw.buttonAnswers = [0]
            check(DocumentWindowController.goAheadDespiteSignatures(sf, name: "signed.pdf", window: nil), "Protect Anyway goes on")
        } else { check(false, "the sample counts as signed") }

        // Read aloud follows the accessibility permission.
        var noReader = Protection.Settings(); noReader.permissions.copying = false; noReader.permissions.accessibility = false
        let nrURL = dir.appendingPathComponent("no-reader.pdf")
        try Protection.protect(PDFFile(data: samplePDF(pages: 1)), name: "nr", settings: noReader, userPassword: "", ownerPassword: "owner-pw", producer: AppInfo.producer).write(to: nrURL)
        let (nrd, nrwc) = try makeController(nrURL)
        nrwc.startSpeaking(nil)
        check(gw.log.last?.contains("can’t be read aloud") == true && !ReadAloud.shared.isSpeaking, "a file that forbids screen readers isn't read aloud")
        nrd.close()

        // Protected View for downloaded files.
        let netURL = dir.appendingPathComponent("downloaded.pdf")
        try samplePDF(pages: 2).write(to: netURL)
        _ = netURL.path.withCString { p in setxattr(p, "com.apple.quarantine", "0081;00000000;Test;", 19, 0, 0) }
        AppModel.shared.settings.update { $0.protectedView = true }
        let (nd, _) = try makeController(netURL)
        AppModel.shared.settings.update { $0.protectedView = false }
        check(nd.protectedView, "a downloaded file opens in Protected View")
        let before = nd.currentData
        gw.buttonAnswers = [1]
        nd.rotate([0], by: 90)
        check(nd.currentData == before && nd.protectedView, "changes are refused until editing is enabled")
        gw.buttonAnswers = [0]
        nd.rotate([0], by: 90)
        check(nd.currentData != before && !nd.protectedView, "Enable Editing lets the change through")
        nd.close()
        let (pd, _) = try makeController(netURL)
        check(!pd.protectedView, "with the setting off, downloaded files open normally")
        pd.close()
    }

    /// Dimmer, crosshair, per-file zoom and layout, neighbouring files, the start-up file, window arranging.
    static func viewerCatchupTests(_ dir: URL, _ gw: RecordingGateway) throws {
        let folder = dir.appendingPathComponent("neighbours", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for n in ["b.pdf", "a.pdf", "c.pdf", "notes.txt", "a10.pdf", "a2.pdf"] {
            try (n.hasSuffix(".pdf") ? samplePDF(pages: 2) : Data("x".utf8)).write(to: folder.appendingPathComponent(n))
        }
        let a = folder.appendingPathComponent("a.pdf"), a2 = folder.appendingPathComponent("a2.pdf")
        check(FileLibrary.neighbour(of: a, forward: true)?.lastPathComponent == "a2.pdf"
              && FileLibrary.neighbour(of: a2, forward: true)?.lastPathComponent == "a10.pdf"
              && FileLibrary.neighbour(of: a, forward: false) == nil
              && FileLibrary.neighbour(of: folder.appendingPathComponent("c.pdf"), forward: true) == nil,
              "neighbouring PDFs follow Finder's name order and stop at the ends")

        let (doc, wc) = try makeController(a2)
        doc.fileURL = a2
        // Next file in the folder replaces this document.
        var opened: [URL] = []
        let other = PDFFileDocument()
        ToolboxDocumentController.pdfOpener = { u, _, done in opened.append(u); done(other, false, nil) }
        defer { ToolboxDocumentController.pdfOpener = nil }
        let next = NSMenuItem(); next.tag = 0
        check(wc.validateMenuItem({ let i = NSMenuItem(title: "", action: #selector(DocumentWindowController.openNeighbourFile(_:)), keyEquivalent: ""); i.tag = 1; return i }()),
              "Open Previous File in Folder is offered in the middle of the folder")
        wc.openNeighbourFile(next)
        check(opened.map(\.lastPathComponent) == ["a10.pdf"], "Open Next File in Folder opens the next PDF")

        // Dimmer and crosshair.
        let (doc2, wc2) = try makeController(a)
        wc2.toggleDimmer(nil)
        let page = doc2.pdf!.page(at: 0)!
        let o = wc2.viewer.pdfView(wc2.viewer.pdfView, overlayViewFor: page) as? PageBoxesOverlay
        check(wc2.viewer.dimmerOn && abs((o?.dimmer ?? 0) - 0.6) < 0.001, "View › Dimmer fades page content by the set amount")
        if let o {
            o.frame = NSRect(x: 0, y: 0, width: 120, height: 170)
            let rep = o.bitmapImageRepForCachingDisplay(in: o.bounds)!
            o.cacheDisplay(in: o.bounds, to: rep)
            check((rep.colorAt(x: 60, y: 85)?.alphaComponent ?? 0) > 0.5, "the dimmer veil is drawn over the page")
        }
        wc2.toggleDimmer(nil)
        wc2.toggleCrosshair(nil)
        check(wc2.viewer.pdfView.showCrosshair && !wc2.viewer.pdfView.crosshair.isHidden && wc2.viewer.pdfView.crosshair.hitTest(.zero) == nil,
              "View › Crosshair shows lines that never take clicks")
        wc2.toggleCrosshair(nil)

        // Per-file zoom and layout.
        wc2.viewer.apply(layout: .twoPages)
        wc2.viewer.setScale(1.7)
        AppModel.shared.library.opened(a, pageCount: 2)
        doc2.fileURL = a
        doc2.close()
        let (doc3, wc3) = try makeController(a)
        check(wc3.viewer.layout == .twoPages && abs(wc3.viewer.pdfView.scaleFactor - 1.7) < 0.01, "a file reopens with its own zoom and layout")
        doc3.close()

        // The start-up file.
        var s = AppSettings()
        check(AppDelegate.startupFileURL(s) == nil, "no start-up file by default")
        s.startupFile = a.path
        check(AppDelegate.startupFileURL(s)?.path == a.path, "the chosen PDF opens at every start")
        s.startupFile = folder.appendingPathComponent("gone.pdf").path
        check(AppDelegate.startupFileURL(s) == nil, "a start-up file that's gone is skipped")

        // Window arranging.
        let area = CGRect(x: 0, y: 40, width: 1200, height: 800)
        let h = WindowArrangement.tileHorizontally.frames(count: 2, in: area)
        let v = WindowArrangement.tileVertically.frames(count: 3, in: area)
        let c = WindowArrangement.cascade.frames(count: 3, in: area)
        check(h == [CGRect(x: 0, y: 440, width: 1200, height: 400), CGRect(x: 0, y: 40, width: 1200, height: 400)]
              && v.map(\.minX) == [0, 400, 800] && v.allSatisfy { $0.height == 800 }
              && c[1].minX == c[0].minX + 26 && c[1].maxY == c[0].maxY - 26 && c.allSatisfy { area.contains($0) },
              "Cascade, Tile Horizontally and Tile Vertically place windows on the screen")
        doc.close()
    }
}
