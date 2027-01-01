import AppKit
import PDFKit
import PDFToolboxCore

/// M4 self-tests: making, editing and managing comments in a real window, driven with synthesized mouse events.
/// Files are written only in the test folder; the clipboard is a private pasteboard; dialogs answer through the
/// recording gateway.
extension SelfTest {
    static func commentTests(_ dir: URL, _ gw: RecordingGateway) throws {
        let url = dir.appendingPathComponent("comments.pdf")
        try samplePDF(pages: 3).write(to: url)
        let original = try Data(contentsOf: url)
        let (doc, wc) = try makeController(url)
        doc.undoManager?.groupsByEvent = false
        let c = wc.comments
        let pb = NSPasteboard(name: NSPasteboard.Name("gpdf-selftest-\(UUID().uuidString)"))
        c.pasteboard = pb
        defer { pb.releaseGlobally() }
        let pv = wc.viewer.pdfView
        check(pv.comments === c && wc.viewer.comments === c, "the comment layer is attached to the view")
        func comments() -> [Annotation] { c.all.filter { $0.isComment && !$0.isReply && !$0.isStatusReply } }
        func ev(_ type: NSEvent.EventType, _ p: CGPoint, page i: Int = 0, clicks: Int = 1, mods: NSEvent.ModifierFlags = []) -> NSEvent {
            let page = pv.document!.page(at: i)!
            let w = pv.convert(pv.convert(p, from: page), to: nil)
            return NSEvent.mouseEvent(with: type, location: w, modifierFlags: mods, timestamp: ProcessInfo.processInfo.systemUptime,
                                      windowNumber: wc.window?.windowNumber ?? 0, context: nil, eventNumber: 0, clickCount: clicks, pressure: 1)!
        }
        func drag(_ from: CGPoint, _ to: CGPoint, page: Int = 0) {
            _ = c.mouseDown(ev(.leftMouseDown, from, page: page))
            let mid = CGPoint(x: (from.x + to.x) / 2, y: (from.y + to.y) / 2)
            _ = c.mouseDragged(ev(.leftMouseDragged, mid, page: page))
            _ = c.mouseDragged(ev(.leftMouseDragged, to, page: page))
            _ = c.mouseUp(ev(.leftMouseUp, to, page: page))
        }

        // Draw a rectangle with the mouse.
        c.setTool(.rectangle)
        check(pv.comments?.cursor == .crosshair, "a shape tool shows a crosshair")
        drag(CGPoint(x: 100, y: 500), CGPoint(x: 220, y: 600))
        guard let square = comments().first(where: { $0.kind == .square }) else { check(false, "drag draws a rectangle"); return }
        check(abs(square.frame.width - 120) < 3 && abs(square.frame.height - 100) < 3, "the rectangle has the dragged size")
        check(c.selection == [square.id], "the new comment is selected")
        check(c.tool == nil, "the tool goes back after one use")
        let saved1 = try doc.data(ofType: "com.adobe.pdf")
        check(saved1.prefix(original.count) == original, "comments are appended: the original bytes are unchanged")
        check(PDFDocument(data: saved1)?.page(at: 0)?.annotations.contains { $0.type == "Square" } == true, "macOS sees the rectangle")

        // Nudge, move with the mouse, undo.
        c.nudge(dx: 10, dy: 0)
        check(abs((c.annotation(square.id)?.frame.minX ?? 0) - (square.frame.minX + 10)) < 0.5, "arrow keys nudge the comment")
        let before = c.annotation(square.id)!.frame
        drag(CGPoint(x: before.midX, y: before.midY), CGPoint(x: before.midX + 30, y: before.midY - 20))
        let moved = c.annotation(square.id)?.frame ?? .zero
        check(abs(moved.minX - before.minX - 30) < 2 && abs(moved.minY - before.minY + 20) < 2, "drag moves the comment")
        doc.undoManager?.undo()
        check(abs((c.annotation(square.id)?.frame.minX ?? 0) - before.minX) < 0.5, "undo puts it back")
        doc.undoManager?.redo()

        // Resize from a corner handle.
        let f0 = c.annotation(square.id)!.frame
        c.select([square.id])
        drag(CGPoint(x: f0.maxX, y: f0.maxY), CGPoint(x: f0.maxX + 40, y: f0.maxY + 20))
        let f1 = c.annotation(square.id)?.frame ?? .zero
        check(f1.width > f0.width + 30, "drag a handle to resize")

        // Highlight text found on the page.
        if let sel = pv.document?.findString("hello", withOptions: []).first {
            c.markup(.highlight, sel)
            let hl = comments().first { $0.kind == .highlight }
            check(hl != nil && !(hl?.quads.isEmpty ?? true), "highlight selected text")
            if let h = hl { check(c.markedText([h])[h.id]?.lowercased().contains("hello") == true, "the highlighted text is known for summaries") }
        } else { check(false, "sample has text to highlight") }

        // A note with a reply, a status and a check mark.
        c.create(.note, page: 0, start: CGPoint(x: 400, y: 300), end: CGPoint(x: 400, y: 300))
        guard let note = comments().first(where: { $0.kind == .note }) else { check(false, "click makes a note"); return }
        c.setContents(note, "Check this figure")
        check(c.annotation(note.id)?.contents == "Check this figure", "note text is saved")
        c.reply(to: c.annotation(note.id)!, text: "Done")
        check(c.commentList.replies(to: c.annotation(note.id)!).first?.contents == "Done", "reply to a note")
        c.setStatus("Accepted", for: [c.annotation(note.id)!])
        check(c.commentList.status(c.annotation(note.id)!) == "Accepted", "set a review status")
        c.toggleChecked(c.annotation(note.id)!)
        check(c.commentList.isChecked(c.annotation(note.id)!), "tick a comment off")
        let model = NoteEditorModel(c.annotation(note.id)!, controller: c)
        model.text = "Check this figure again"; model.reply = "Second reply"; model.save()
        check(c.annotation(note.id)?.contents == "Check this figure again" && c.commentList.replies(to: c.annotation(note.id)!).count == 2, "the note window saves text and a reply")

        // Typewriter text typed on the page.
        c.create(.typewriter, page: 0, start: CGPoint(x: 60, y: 200), end: CGPoint(x: 60, y: 200))
        check(c.inlineEditor != nil, "typewriter opens a text field on the page")
        c.inlineEditor?.text.string = "Typed on the page"
        c.endTextEdit()
        let tw = comments().first { $0.intent == "FreeTextTypeWriter" }
        check(tw?.contents == "Typed on the page", "typed text becomes a typewriter comment")
        check((tw?.frame.width ?? 0) > 60, "the typewriter box fits its text")

        // Stamp, distance, polygon by clicks, pen stroke.
        c.stamp = .standard("Approved#d")
        c.create(.stamp, page: 1, start: CGPoint(x: 300, y: 400), end: CGPoint(x: 300, y: 400))
        let st = comments().first { $0.kind == .stamp }
        check(st?.icon == "Approved" && st?.stampDetail?.isEmpty == false, "a dynamic stamp carries the name and time")
        c.create(.distance, page: 1, start: CGPoint(x: 100, y: 100), end: CGPoint(x: 172, y: 100))
        let dist = comments().first { $0.measure != nil }
        check(dist.flatMap { Measurement.value($0)?.value }.map { $0 > 0 } == true && !(dist.map { Measurement.label($0) } ?? "").isEmpty, "measure a distance")
        c.setTool(.polygon)
        for p in [CGPoint(x: 100, y: 300), CGPoint(x: 200, y: 300), CGPoint(x: 150, y: 380)] { _ = c.mouseDown(ev(.leftMouseDown, p, page: 1)); _ = c.mouseUp(ev(.leftMouseUp, p, page: 1)) }
        _ = c.mouseDown(ev(.leftMouseDown, CGPoint(x: 150, y: 380), page: 1, clicks: 2))
        check(comments().contains { $0.kind == .polygon && $0.points.count >= 3 }, "click corners to draw a polygon")
        c.setTool(.pen)
        _ = c.mouseDown(ev(.leftMouseDown, CGPoint(x: 300, y: 600), page: 1))
        for k in 1...8 { _ = c.mouseDragged(ev(.leftMouseDragged, CGPoint(x: 300 + Double(k) * 8, y: 600 + Double(k % 3) * 6), page: 1)) }
        _ = c.mouseUp(ev(.leftMouseUp, CGPoint(x: 364, y: 606), page: 1))
        check(comments().contains { $0.kind == .ink }, "draw with the pen")
        c.setTool(nil)

        // Copy, paste, duplicate, delete (private pasteboard).
        let n0 = comments().count
        c.select([square.id]); c.copySelected()
        check(c.canPaste, "copied comments can be pasted")
        c.paste()
        check(comments().count == n0 + 1, "paste a copied comment")
        c.duplicateSelected()
        check(comments().count == n0 + 2, "duplicate a comment")
        c.deleteSelected()
        check(comments().count == n0 + 1, "delete a comment")
        check(pb.string(forType: .string) != nil || pb.string(forType: CommentController.pasteType) != nil, "the copy went to the test's own pasteboard")

        // Styles, the inspector, locking, arranging.
        c.select([square.id])
        c.inspector.reload()
        var p = c.inspector.props; p.color = AnnotColor(0, 0, 1); c.inspector.props = p
        c.inspector.apply()
        check(c.annotation(square.id)?.color?.hex == "#0000FF", "the properties panel changes the colour")
        c.copyStyle()
        if let other = comments().first(where: { $0.kind == .polygon }) {
            c.select([other.id]); c.applyCopiedStyle()
            check(c.annotation(other.id)?.color?.hex == "#0000FF", "paste a style onto another comment")
        }
        c.select([square.id]); c.setLocked(true)
        let lockedAt = c.annotation(square.id)!.frame
        c.nudge(dx: 20, dy: 0)
        check(c.annotation(square.id)?.frame == lockedAt, "a locked comment doesn't move")
        c.setLocked(false)
        c.arrange(.back)
        check(c.onPage(0).filter(\.isComment).first?.id == square.id, "send to back")
        c.setTool(.oval); c.inspector.reload()
        var tp = c.inspector.props; tp.width = 4; c.inspector.props = tp; c.inspector.apply()
        check(c.settings.style(.oval).width == 4, "with a tool armed, the panel sets the tool's defaults")
        c.setTool(nil)

        // The comment list.
        c.list.reload()
        check(c.list.total == comments().count, "the list counts every comment")
        c.list.grouping = .author
        check(c.list.groups.count == 1, "group by author")
        c.list.filter.kinds = [square.kindName]
        check(c.list.shown == comments().filter { $0.kind == .square }.count, "filter by type")
        check(pv.document?.page(at: 0)?.annotations.first { $0.type == "Text" }?.shouldDisplay == false, "filtered-out comments are hidden on the page")
        c.list.filter = CommentList.Filter()
        c.list.grouping = .page
        c.setCommentsShown(false)
        check(pv.document?.page(at: 0)?.annotations.filter { $0.type != "Link" && $0.type != "Widget" }.allSatisfy { !$0.shouldDisplay } == true, "hide all comments")
        c.setCommentsShown(true)

        // The overlay draws selection handles, the grid and guides.
        c.updateSettings { $0.showGrid = true }
        c.guides = ([100], [400])
        c.select([square.id])
        if let page = pv.document?.page(at: 0), let o = wc.viewer.pdfView(pv, overlayViewFor: page) as? PageBoxesOverlay {
            o.frame = NSRect(x: 0, y: 0, width: 300, height: 420)
            check(o.comments === c && render(o), "the comment overlay draws")
        } else { check(false, "pages get the comment overlay") }
        c.updateSettings { $0.showGrid = false }
        c.guides = ([], [])

        // Export, summarize, import.
        let xfdf = dir.appendingPathComponent("out.xfdf")
        gw.saveAnswers = [xfdf]
        check(c.export(.xfdf) == xfdf && (try? String(contentsOf: xfdf, encoding: .utf8))?.contains("<xfdf") == true, "export comments as XFDF")
        let csv = dir.appendingPathComponent("out.csv")
        gw.saveAnswers = [csv]
        check(c.export(.csv) != nil && ((try? String(contentsOf: csv, encoding: .utf8))?.contains("Check this figure") == true), "export comments as CSV")
        let md = dir.appendingPathComponent("summary.md")
        gw.saveAnswers = [md]
        check(c.summarize(CommentSummary.Options(), format: .markdown) != nil && ((try? String(contentsOf: md, encoding: .utf8))?.contains("Page 1") == true), "summarize as Markdown")
        let sumPDF = dir.appendingPathComponent("summary.pdf")
        gw.saveAnswers = [sumPDF]; gw.log.removeAll()
        check(c.summarize(CommentSummary.Options(), format: nil) != nil && (PDFDocument(url: sumPDF)?.pageCount ?? 0) >= 2, "summary PDF with the pages")
        check(gw.log.contains { $0.hasPrefix("after-saving open") }, "the summary opens as a document")
        gw.saveAnswers = [dir.appendingPathComponent("m.csv")]
        check(c.export(.measurements) != nil, "export measurements")

        let url2 = dir.appendingPathComponent("import-target.pdf")
        try samplePDF(pages: 3).write(to: url2)
        let (doc2, wc2) = try makeController(url2)
        doc2.undoManager?.groupsByEvent = false
        let topCount = comments().count
        check(wc2.comments.importComments(from: [xfdf]) >= topCount, "import XFDF into another document")
        check(wc2.comments.all.filter { $0.isComment && !$0.isReply && !$0.isStatusReply }.count == topCount, "every comment arrives")
        let url3 = dir.appendingPathComponent("short.pdf")
        try samplePDF(pages: 1).write(to: url3)
        let (doc3, wc3) = try makeController(url3)
        doc3.undoManager?.groupsByEvent = false
        gw.log.removeAll()
        _ = wc3.comments.importComments(from: [xfdf])
        check(gw.log.contains { $0.hasPrefix("alert") && $0.contains("imported") }, "comments for missing pages are reported")
        doc2.close(); doc3.close()

        // New stamp from a comment; the library lives in the test's data folder.
        c.select([square.id])
        gw.answers = ["Blue box"]
        c.newStampFromComment()
        let lib = AppModel.shared.stampLibrary
        check(lib.entries.contains { $0.title == "Blue box" } && lib.folder.path.contains("gpdf-selftest"), "save a comment as a custom stamp")
        if case .custom = c.stamp { check(true, "the new stamp is chosen") } else { check(false, "the new stamp is chosen") }
        c.create(.stamp, page: 2, start: CGPoint(x: 200, y: 200), end: CGPoint(x: 200, y: 200))
        check(comments().contains { $0.kind == .stamp && $0.page == 2 }, "stamp with a custom stamp")
        c.stamp = .standard("Approved")

        // Sound comments: samples are wrapped for playback.
        let wav = SoundRecorder.wav(Data([0x01, 0x02, 0x03, 0x04]), rate: 8000, bits: 16, channels: 1, bigEndian: true)
        check(wav.prefix(4) == Data("RIFF".utf8) && wav.suffix(4) == Data([0x02, 0x01, 0x04, 0x03]), "sound comments play as 16-bit audio")

        // Points, conversions, labels.
        if let poly = comments().first(where: { $0.kind == .polygon }) {
            let n = poly.points.count
            let mid = CGPoint(x: (poly.points[0].x + poly.points[1].x) / 2, y: (poly.points[0].y + poly.points[1].y) / 2 - 1)
            c.addPoint(poly, at: mid)
            check(c.annotation(poly.id)?.points.count == n + 1, "add a point to a polygon")
            c.deletePoint(c.annotation(poly.id)!, index: 1)
            check(c.annotation(poly.id)?.points.count == n, "delete a point")
            c.convert(c.annotation(poly.id)!, .toArea)
            check(c.annotation(poly.id)?.measure != nil && c.annotation(poly.id)?.intent == "PolygonDimension", "convert a polygon to an area measure")
            c.convert(c.annotation(poly.id)!, .toPlain)
            check(c.annotation(poly.id)?.measure == nil, "convert back to a plain shape")
            let before = comments().count
            c.convert(c.annotation(poly.id)!, .toLines)
            check(comments().count == before + n - 1, "split a polygon into lines")
        } else { check(false, "polygon for point tests") }
        if let m = comments().first(where: { $0.measure != nil }) {
            gw.answers = ["Wall A"]
            c.editLabel(m)
            check(c.annotation(m.id)?.contents == "Wall A" && c.annotation(m.id)?.measure != nil, "edit a measurement label")
            c.deleteLabel(c.annotation(m.id)!)
            check(c.annotation(m.id)?.contents.isEmpty == true, "delete a measurement label")
        }

        // Saved styles, favourites, colour presets.
        c.select([square.id])
        gw.answers = ["Blue frame"]
        c.saveStyle(of: c.annotation(square.id)!, favourite: true)
        check(c.settings.favourites.first?.name == "Blue frame", "save a style as a favourite")
        c.select([])
        if let fav = c.settings.favourites.first { c.use(fav) }
        check(c.tool == .rectangle && c.settings.style(.rectangle).color?.hex == "#0000FF", "a favourite arms its tool with its look")
        c.setTool(nil)
        c.select([square.id])
        c.applyPreset(3)
        check(c.annotation(square.id)?.color?.hex == c.settings.presets(.rectangle)[3].hex, "apply a colour preset")

        // Mark all search results; text inside a drawn shape.
        let found = pv.document?.findString("section", withOptions: []) ?? []
        check(c.markAll(found, with: .underline) == found.count && found.count == 3, "underline every search result")
        c.updateSettings { $0.copyEncircledText = true }
        c.setTool(.rectangle)
        drag(CGPoint(x: 40, y: 740), CGPoint(x: 400, y: 775), page: 2)
        check(comments().contains { $0.kind == .square && $0.page == 2 && $0.contents.contains("Page 3") }, "a shape takes the text it encircles")
        c.updateSettings { $0.copyEncircledText = false }

        // Text stamps with tokens are filled when placed.
        let ts = try AppModel.shared.stampLibrary.addText("No. %counter%", color: .blue, title: "Numbered", category: "Text")
        c.stamp = .custom(ts.id)
        c.create(.stamp, page: 2, start: CGPoint(x: 300, y: 300), end: CGPoint(x: 300, y: 300))
        let placed = comments().last { $0.kind == .stamp && $0.page == 2 }
        check(placed != nil && AppModel.shared.stampLibrary.counters[ts.id] == 1, "a numbered text stamp is filled in when placed")
        c.stamp = .standard("Approved")

        // Menus.
        check(wc.validateCommentItem(menuItem(#selector(DocumentWindowController.exportCommentsMenu(_:)))) == true, "Export Comments is enabled")
        check(wc.validateCommentItem(menuItem(#selector(DocumentWindowController.alignComments(_:)))) == false, "Align needs two comments")
        let menuTarget = AppDelegate()
        let menu = MainMenu.build(target: menuTarget)
        check(menu.items.contains { $0.title == L("Comment") && ($0.submenu?.items.count ?? 0) > 20 }, "the Comment menu is there")

        // Flatten and delete all, with undo.
        let contentBefore = try doc.pdfFile().pageCount
        check(c.flatten(pages: [0], ids: nil, nonPrinting: .flatten), "flatten the comments on page 1")
        check(!c.all.contains { $0.isComment && $0.page == 0 } && c.all.contains { $0.isComment && $0.page == 1 }, "only page 1’s comments are flattened")
        check(try doc.pdfFile().pageCount == contentBefore, "flattening keeps the pages")
        doc.undoManager?.undo()
        check(c.all.contains { $0.isComment && $0.page == 0 }, "undo brings the comments back")
        gw.buttonAnswers = [0]
        c.removeAllComments()
        check(!c.all.contains(where: \.isComment), "delete all comments")
        check(PDFDocument(data: try doc.data(ofType: "com.adobe.pdf"))?.page(at: 0)?.annotations.contains { $0.type == "Link" || $0.type == "Text" } != true, "nothing left in the saved file")
        doc.undoManager?.undo()
        check(c.all.contains(where: \.isComment), "undo delete all")
        doc.close()

        try protectedCommentTests(dir, gw)
    }

    /// A file that doesn't allow commenting asks for the permissions password; only the right one goes ahead.
    static func protectedCommentTests(_ dir: URL, _ gw: RecordingGateway) throws {
        let src = try PDFFile(data: samplePDF(pages: 1))
        var s = Protection.Settings(level: .aes256)
        s.permissions = PDFPermissions(printing: .highResolution, changes: .none, copying: true)
        let locked = try Protection.protect(src, name: "c", settings: s, userPassword: "u", ownerPassword: "o", producer: AppInfo.producer)
        let url = dir.appendingPathComponent("no-comments.pdf")
        try locked.write(to: url)
        let (doc, wc) = try makeController(url)
        doc.undoManager?.groupsByEvent = false
        gw.answers = ["u"]
        check(wc.askPasswordIfNeeded(), "open the protected file with its password")
        let c = wc.comments
        gw.answers = [nil]
        c.create(.note, page: 0, start: CGPoint(x: 100, y: 100), end: CGPoint(x: 100, y: 100))
        check(!c.all.contains(where: \.isComment), "no comment without the permissions password")
        gw.answers = ["wrong", "o"]
        c.create(.note, page: 0, start: CGPoint(x: 100, y: 100), end: CGPoint(x: 100, y: 100))
        check(c.all.contains(where: \.isComment), "the permissions password allows commenting")
        let saved = try doc.data(ofType: "com.adobe.pdf")
        check(PDFFile.isProtected(saved), "the file stays protected")
        doc.close()
    }
}
