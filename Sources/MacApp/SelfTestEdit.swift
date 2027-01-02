import AppKit
import PDFKit
import PDFToolboxCore

/// Self-tests for M12: the Edit Page Content mode (select, move, delete, text and pictures, lock, copies, layers),
/// Find and Replace in page text, and the Bookmarks, Links, Named Destinations, Layers and Attachments windows.
/// Prompts are answered by the recording gateway and the text dialog's self-test hook.
extension SelfTest {
    static func contentEditTests(_ dir: URL, _ gw: RecordingGateway) throws {
        let url = dir.appendingPathComponent("edit.pdf")
        try richSample(url)
        let (doc, wc) = try makeController(url)
        doc.undoManager?.groupsByEvent = false
        let c = wc.content
        func text(_ i: Int) -> String { doc.pdf?.page(at: i)?.string ?? "" }
        func object(_ page: Int, containing s: String) -> PageObject? { c.model(page)?.objects.first { $0.kind == .text && $0.text.contains(s) } }

        // On and off: the mode, its panel and the menu item's tick.
        wc.toggleContentEditing(nil)
        check(c.active && ContentPropertiesPanel.panels[ObjectIdentifier(c)] != nil, "Edit Page Content turns the mode on with its panel")
        let item = NSMenuItem(title: "", action: #selector(DocumentWindowController.toggleContentEditing(_:)), keyEquivalent: "")
        _ = wc.validateMenuItem(item)
        check(item.state == .on, "the menu item is ticked while editing")

        // Select and move a paragraph (one undo step).
        guard let para = object(0, containing: "alpha") else { check(false, "page 1 has an editable paragraph"); return }
        c.selection = (0, [para.id])
        check(c.properties.count == 1 && c.properties.kinds == [.text], "the panel describes the selection")
        let before = para.bounds
        c.transform(CGAffineTransform(translationX: 40, y: -20), name: L("Move"))
        let moved = object(0, containing: "alpha")
        check(moved.map { abs($0.bounds.minX - before.minX - 40) < 1 && abs($0.bounds.minY - before.minY + 20) < 1 } == true, "moving shifts the paragraph")
        check(c.selection?.ids.count == 1, "the moved item stays selected")
        doc.undoManager?.undo()
        check(object(0, containing: "alpha").map { abs($0.bounds.minX - before.minX) < 1 } == true, "undo puts it back")

        // Keys: nudging, select all.
        if let o = object(0, containing: "alpha") {
            c.selection = (0, [o.id])
            _ = c.nudge(10, 0)
            check(object(0, containing: "alpha").map { abs($0.bounds.minX - before.minX - 10) < 1 } == true, "arrow keys nudge the selection")
        }
        c.selectAll()
        check((c.selection?.ids.count ?? 0) >= 1, "Select All selects the page's items")

        // Locked items can't be changed.
        if let o = object(0, containing: "alpha") {
            c.selection = (0, [o.id]); c.lockSelection(true)
            let n = doc.dataVersion
            c.deleteSelection()
            check(doc.dataVersion == n && text(0).contains("alpha"), "a locked item isn't deleted")
            c.unlockAll()
        }

        // Text: edited in the dialog, then an empty text deletes it.
        TextEditDialog.selfTestAnswer = { _, s in ("The new paragraph", s) }
        if let o = object(1, containing: "bravo") {
            c.editTextAsk(page: 1, object: o)
            check(TextEditDialog.lastTitle == L("Edit Text") && text(1).contains("The new paragraph") && !text(1).contains("bravo"), "Edit Text replaces the paragraph")
        } else { check(false, "page 2 has an editable paragraph") }
        TextEditDialog.selfTestAnswer = { _, s in ("", s) }
        if let o = object(1, containing: "The new paragraph") {
            c.editTextAsk(page: 1, object: o)
            check(!text(1).contains("The new paragraph"), "an empty text deletes the paragraph")
        }
        // One line changed in place.
        if let o = object(2, containing: "charlie"), let line = o.lines.firstIndex(where: { o.lineText($0).contains("charlie") }) {
            gw.answers = ["The changed line"]
            c.editLineAsk(page: 2, object: o, line: line)
            check(text(2).contains("The changed line") && text(2).contains("Page 3 of the sample"), "Edit Line changes one line and keeps the others")
        }
        // Added text, in a font of the Mac.
        TextEditDialog.selfTestAnswer = { _, s in ("Added by the self-test", s) }
        c.addTextAsk(page: 3, at: CGPoint(x: 60, y: 400))
        check(TextEditDialog.lastTitle == L("Add Text") && text(3).contains("Added by the self-test"), "Add Text puts new text on the page")
        TextEditDialog.selfTestAnswer = nil

        // M20: text changed right on the page, with spelling checked; Esc drops it.
        if let o = object(3, containing: "Added by the self-test") {
            let zoom = c.pdfView?.scaleFactor ?? 1
            c.pdfView?.autoScales = false
            c.pdfView?.scaleFactor = 1.5
            let tv = c.startInlineEdit(page: 3, object: o, line: nil)
            check(tv != nil && tv?.isContinuousSpellCheckingEnabled == true && tv?.superview != nil && c.inline != nil,
                  "a double-click opens a text box on the page with spelling checked as you type")
            if let tv, let host = tv.superview as? PageBoxesOverlay, let sup = host.superview {
                let inside = host.convert(NSPoint(x: tv.frame.midX, y: tv.frame.midY), to: sup)
                check(host.hitTest(inside) === tv, "in the page's overlay (shown pages only), the box takes clicks")
            }
            check(tv?.backgroundColor.alphaComponent == 1, "the box hides the page text under it")
            if let tv, let pv = c.pdfView, let host = tv.superview, let page = pv.document?.page(at: 3) {
                // The letters in the box are as big as on the page, whatever the zoom.
                let onScreen = host.convert(NSRect(x: 0, y: 0, width: 0, height: tv.font?.pointSize ?? 0), to: nil).height
                let wanted = pv.convert(NSRect(x: 0, y: 0, width: 0, height: CGFloat(o.fontSize)), from: page)
                let wantedOnScreen = pv.convert(wanted, to: nil).height
                check(abs(onScreen - wantedOnScreen) < 0.5, "the box's letters match the page's size (\(onScreen) vs \(wantedOnScreen))")
            }
            tv?.string = "Changed on the page\nwith a second line"
            c.commitInline()
            c.pdfView?.scaleFactor = zoom
            check(text(3).contains("Changed on the page") && !text(3).contains("Added by") && tv?.superview == nil && doc.undoManager?.undoActionName == L("Edit Text"),
                  "⌘Return or a click elsewhere writes the new text as one undo step")
            check(c.selectedObjects.first?.text.contains("Changed on the page") == true, "the changed text stays selected")
        } else { check(false, "the added text can be found again") }
        if let o = object(3, containing: "Changed on the page") {
            let tv = c.startInlineEdit(page: 3, object: o, line: nil)
            tv?.string = "Thrown away"
            c.cancelInline()
            check(text(3).contains("Changed on the page") && !text(3).contains("Thrown away"), "Esc drops what was typed")
            // Line mode (T-A8.105): a plain double-click takes one line; in dialog mode the dialog opens.
            AppModel.shared.settings.update { $0.contentText.lines = true }
            let first = o.runs[o.lines[0][0]].bounds
            c.editTextOnDoubleClick(page: 3, object: o, at: CGPoint(x: first.midX, y: first.midY), option: false)
            check(c.inline?.line == 0 && c.inline?.view.singleLine == true, "with “Double-Click Edits One Line”, the box holds one line")
            c.cancelInline()
            AppModel.shared.settings.update { $0.contentText.lines = false; $0.contentText.inPlace = false }
            TextEditDialog.selfTestAnswer = { t, s in (t, s) }
            TextEditDialog.lastTitle = ""
            c.editTextOnDoubleClick(page: 3, object: o, at: CGPoint(x: first.midX, y: first.midY), option: false)
            check(TextEditDialog.lastTitle == L("Edit Text") && c.inline == nil, "with “Edit Text on the Page” off, the dialog opens instead")
            AppModel.shared.settings.update { $0.contentText.inPlace = true }
        }
        // Wrapped new text and the fuller look (T-A8.106–T-A8.108).
        TextEditDialog.selfTestWidth = 120
        TextEditDialog.selfTestAnswer = { _, s in
            var st = s; st.size = 20; st.underline = true; st.alignment = .justify
            return ("Several words that have to wrap inside a narrow box", st)
        }
        c.addTextAsk(page: 4, at: CGPoint(x: 60, y: 500))
        let wrapped = object(4, containing: "Several")
        check((wrapped?.lines.count ?? 0) >= 3 && (wrapped?.bounds.width ?? 999) <= 125, "new text with “Wraps at” keeps to its width")
        TextEditDialog.selfTestWidth = 0
        TextEditDialog.selfTestAnswer = nil
        // Text styles (T-A8.109).
        if let big = object(4, containing: "Several"), let other = object(3, containing: "Changed on the page") {
            c.selection = (4, [big.id]); c.copyStyle()
            check(c.copiedStyle.map { abs($0.size - 20) < 0.5 } == true, "Copy Style takes the selected text's look")
            c.selection = (3, [other.id]); c.applyCopiedStyle()
            check(object(3, containing: "Changed").map { abs($0.fontSize - 20) < 0.5 } == true, "Apply Copied Style gives other text the same letters")
            c.makeDefaultStyle()
            check(abs(AppModel.shared.settings.settings.contentText.defaultStyle.size - 20) < 0.5 && abs(c.textStyle.size - 20) < 0.5, "Make Default sets the look new text starts with")
            c.clearDefaultStyle()
            check(AppModel.shared.settings.settings.contentText.defaultStyle == PageTextStyle(), "Clear Default goes back to the standard look")
        } else { check(false, "the wrapped text and the edited text are found") }

        // Pictures: added inside the page edges, replaced, saved.
        let png = samplePNG(width: 40, height: 20)
        c.addImage(page: 4, rect: CGRect(x: 580, y: 10, width: 100, height: 50), data: png)
        let img = c.model(4)?.objects.first { $0.kind == .image }
        check(img.map { $0.bounds.maxX <= 585.5 && $0.bounds.minY >= 9.5 } == true, "an added picture stays 10 points inside the page")
        if let i = img {
            c.selection = (4, [i.id])
            let pic = dir.appendingPathComponent("other.png")
            try samplePNG(width: 30, height: 30).write(to: pic)
            gw.chooseAnswers = [[pic]]
            c.replaceImageAsk()
            check(c.model(4)?.objects.first { $0.kind == .image }?.pixels == CGSize(width: 30, height: 30), "Replace Image swaps the picture")
            if let j = c.model(4)?.objects.first(where: { $0.kind == .image }) { c.selection = (4, [j.id]) }
            let out = dir.appendingPathComponent("saved.png")
            gw.saveAnswers = [out]
            c.saveImageAsk()
            check(FileManager.default.fileExists(atPath: out.path), "Save Image writes the picture")
        }

        // Copies: duplicate to pages, a new document from the selection, move to a layer.
        if let o = object(0, containing: "Page 1") {
            c.selection = (0, [o.id])
            gw.answers = ["2-3"]
            wc.duplicateContentToPages(nil)
            check(text(1).contains("Page 1 of the sample") && text(2).contains("Page 1 of the sample"), "Duplicate to Pages copies the selection")
        }
        if let o = object(3, containing: "Added by the self-test") {
            c.selection = (3, [o.id])
            c.newDocumentFromSelection()
            let sel = c.lastSelectionDocument.flatMap { PDFDocument(data: $0) }
            check(sel?.pageCount == 1 && (sel?.page(at: 0)?.string ?? "").contains("Added by") && !(sel?.page(at: 0)?.string ?? "").contains("Helloworld"),
                  "New Document from Selection keeps only the selection")
            check(sel.map { $0.page(at: 0)!.bounds(for: .mediaBox).width < 400 } == true, "the new document is cut to the selection")
        }
        if let o = object(0, containing: "Helloworld") {
            c.selection = (0, [o.id])
            gw.answers = ["Notes"]
            wc.moveContentToLayer(nil)
            let f = try doc.pdfFile()
            check(LayerTools.list(f).map(\.name) == ["Notes"], "Move to Layer makes the named layer")
        }

        // Erase tool and the end of the mode.
        wc.eraseObjects(nil)
        check(c.tool == .erase, "Erase Objects picks the erase tool")
        wc.toggleContentEditing(nil)
        check(!c.active && c.selection == nil && ContentPropertiesPanel.panels[ObjectIdentifier(c)] == nil, "Edit Page Content turns off")
        wc.close()

        try structureTests(dir, gw)
        try editRefusalTests(dir, gw)
    }

    static func samplePNG(width: Int, height: Int) -> Data {
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                   isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        for x in 0..<width { for y in 0..<height { rep.setColor(NSColor(red: CGFloat(x) / CGFloat(width), green: 0.4, blue: CGFloat(y) / CGFloat(height), alpha: 1), atX: x, y: y) } }
        return rep.representation(using: .png, properties: [:])!
    }

    /// The structure windows on the rich sample: bookmarks, links, destinations, layers, attachments, page text.
    static func structureTests(_ dir: URL, _ gw: RecordingGateway) throws {
        let url = dir.appendingPathComponent("structure.pdf")
        try richSample(url)
        let (doc, wc) = try makeController(url)
        doc.undoManager?.groupsByEvent = false
        DocumentPanel.shown = []

        // Bookmarks.
        wc.editBookmarks(nil)
        let b = wc.bookmarkModel
        check(DocumentPanel.shown.contains("bookmarks") && b.nodes.map(\.title) == ["Introduction", "Results", "Appendix"], "the Bookmarks window lists the outline")
        b.selected = "0"; b.rename("Start")
        check(b.items.first?.title == "Start" && doc.pdf?.outlineRoot?.child(at: 0)?.label == "Start", "a bookmark is renamed in the file")
        b.selected = "1"; b.demote()
        check(b.items.count == 2 && b.items[0].children.first?.title == "Results", "Demote nests a bookmark under the one above")
        doc.undoManager?.undo(); b.reload()
        check(b.items.count == 3, "undo restores the outline")
        b.changeCase(.upper, keep: "")
        check(b.items.map(\.title) == ["START", "RESULTS", "APPENDIX"], "Change Case changes every title")
        b.selected = "1"
        check(b.pagesUnderSelected() == [2, 3], "the pages under a bookmark run to the next one")
        b.selected = nil; b.add(title: "Extra")
        check(b.items.count == 4 && b.items.last?.title == "Extra", "Add Bookmark appends a bookmark")
        b.validate()
        check(b.problems.isEmpty, "a sound outline has no problems")

        // Named destinations: kept by bookmark edits, added and deleted.
        wc.editDestinations(nil)
        let d = wc.destinationsModel
        check(Set(d.list.map(\.name)) == ["chapter-2", "summary"], "bookmark edits keep the named destinations")
        d.add(name: "extra")
        check(d.list.count == 3, "a destination is added for the current view")
        d.add(name: "extra")
        check(d.list.count == 3 && !d.message.isEmpty, "a duplicate destination name is refused")
        d.selected = "extra"; d.delete()
        check(d.list.count == 2, "a destination is deleted")

        // Links.
        wc.editLinks(nil)
        let l = wc.linksModel
        check(l.links.count == 1 && l.links.first?.action == .web("https://example.org/page"), "the Links window lists the web link")
        check(l.action(from: "file:///etc/hosts") == nil && l.action(from: "www.example.org") == .web("https://www.example.org") && l.action(from: "3") == .page(2, zoom: .inherit, top: nil),
              "links go to pages, http/https/mailto or destinations; local files are refused")
        l.add(page: 1, rect: CGRect(x: 50, y: 700, width: 100, height: 20), action: .named("summary"))
        check(l.links.count == 2 && l.links.contains { $0.page == 1 && $0.action == .named("summary") }, "a link to a named destination is added")
        l.selected = l.links.first { $0.page == 1 }?.id
        l.deleteSelected()
        check(l.links.count == 1, "a link is deleted")
        gw.buttonAnswers = [1]
        l.removeWebLinks()
        check(l.links.count == 1, "Remove Web Links asks first, and Cancel keeps them")
        let csv = dir.appendingPathComponent("links.csv")
        gw.saveAnswers = [csv]; l.exportCSV()
        check(((try? String(contentsOf: csv, encoding: .utf8)) ?? "").contains("example.org"), "the link list is exported as CSV")

        // Layers.
        wc.editLayers(nil)
        let y = wc.layersModel
        y.add(name: "Draft")
        check(y.layers.map(\.name) == ["Draft"], "a layer is added")
        if let id = y.layers.first?.id { y.update(id) { $0.on = false } }
        check(y.layers.first?.on == false, "a layer is hidden by default")
        y.selected = y.layers.first?.id
        gw.buttonAnswers = [0]
        y.deleteAsk()
        check(y.layers.isEmpty, "a layer is deleted")

        // Attachments: listed, added, duplicates asked about, folders refused, saved, risky types never opened.
        wc.editAttachments(nil)
        let a = wc.attachmentsModel
        let start = a.items.count
        check(a.items.contains { $0.name == "notes.txt" && $0.description == "Reading notes" }, "the Attachments window lists the attached file")
        let extra = dir.appendingPathComponent("extra.txt"); try Data("extra".utf8).write(to: extra)
        a.add([extra])
        check(a.items.count == start + 1, "a file is attached")
        gw.buttonAnswers = [2]
        a.add([extra])
        check(a.items.count == start + 1 && gw.log.last == "alert “extra.txt” is attached already", "a second copy asks first; Skip keeps one")
        a.add([dir])
        check(a.items.count == start + 1 && !a.message.isEmpty, "folders are refused")
        a.selected = "extra.txt"; a.describe("More notes")
        check(a.items.first { $0.name == "extra.txt" }?.description == "More notes", "an attachment gets a description")
        let saved = dir.appendingPathComponent("saved.txt")
        gw.saveAnswers = [saved]; a.save()
        check((try? String(contentsOf: saved, encoding: .utf8)) == "extra", "an attachment is saved")
        let risky = dir.appendingPathComponent("run.command"); try Data("echo".utf8).write(to: risky)
        a.add([risky]); a.selected = "run.command"
        let n = gw.log.count
        a.open()
        check(!gw.log.dropFirst(n).contains { $0.hasPrefix("default-app") } && gw.log.dropFirst(n).contains("alert This attachment isn’t opened"), "attachments that can run programs are never opened")
        a.selected = "run.command"; a.delete()
        check(!a.items.contains { $0.name == "run.command" }, "an attachment is deleted")

        // Find and replace in page text.
        wc.findReplacePageText(nil)
        let r = wc.pageTextReplaceModel
        r.find = "bravo"; r.replaceWith = "BRAVO"; r.options.matchCase = true; r.findAll()
        check(r.hits.count == 1 && r.hits.first?.page == 1, "page text search finds the word")
        r.replaceAll()
        check((doc.pdf?.page(at: 1)?.string ?? "").contains("BRAVO") && r.hits.isEmpty, "Replace All changes the page text")
        r.find = "zzzz"; r.findAll()
        check(r.hits.isEmpty && r.message == L("Not found in the page text."), "a search with no hits says so")

        // Flatten portfolio: a document with an attached PDF joins it in.
        let joined = dir.appendingPathComponent("joined.pdf")
        let pdfAttach = dir.appendingPathComponent("inner.pdf"); try samplePDF(pages: 2).write(to: pdfAttach)
        a.add([pdfAttach])
        gw.saveAnswers = [joined]
        wc.flattenPortfolio(nil)
        check(PDFDocument(url: joined)?.pageCount == 2 && gw.log.contains("alert Some files were left out"), "Flatten Portfolio joins the attached PDFs and names the files left out")
        DocumentPanel.closeAll(for: wc)
        wc.close()

        // Create Portfolio from files.
        let port = dir.appendingPathComponent("portfolio.pdf")
        gw.chooseAnswers = [[pdfAttach, extra]]; gw.saveAnswers = [port]
        AppDelegate().createPortfolio(nil)
        let pf = try PDFFile(data: Data(contentsOf: port))
        check(AttachmentTools.isPortfolio(pf) && AttachmentTools.list(pf).count == 2, "Create Portfolio attaches the chosen files")
    }

    /// Files that can't have their content edited say why.
    static func editRefusalTests(_ dir: URL, _ gw: RecordingGateway) throws {
        var m = MiniPDF()
        let catalog = m.reserve(), pages = m.reserve()
        let content = m.add(MiniPDF.stream("BT /F1 12 Tf 50 700 Td (Dynamic form) Tj ET"))
        let page = m.add("<< /Type /Page /Parent \(pages) 0 R /MediaBox [0 0 595 842] /Contents \(content) 0 R >>")
        m.set(pages, "<< /Type /Pages /Kids [\(page) 0 R] /Count 1 >>")
        m.set(catalog, "<< /Type /Catalog /Pages \(pages) 0 R /AcroForm << /Fields [] /XFA (x) >> >>")
        let url = dir.appendingPathComponent("xfa.pdf")
        try m.data(root: catalog).write(to: url)
        let (_, wc) = try makeController(url)
        let n = gw.log.count
        wc.toggleContentEditing(nil)
        check(!wc.content.active && gw.log.dropFirst(n).contains("alert This document can’t be edited"), "an XFA form can't have its content edited")
        wc.close()
    }
}
