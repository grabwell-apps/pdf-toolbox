import AppKit
import PDFKit
import PDFToolboxCore

/// Self-tests for M10: marking (text, areas, pages, search results), mark properties and codes, Apply with its
/// report, the unapplied-marks bar and save warning, the redacted copy's name, instant redaction, the "this box hides
/// nothing" warning and Remove Hidden Information. Prompts are answered by the recording gateway.
extension SelfTest {
    static func redactionTests(_ dir: URL, _ gw: RecordingGateway) throws {
        let url = dir.appendingPathComponent("redact.pdf")
        try samplePDF(pages: 3).write(to: url)
        let (doc, wc) = try makeController(url)
        doc.undoManager?.groupsByEvent = false
        func f() -> PDFFile? { try? doc.pdfFile() }
        func marks() -> Int { f().map(RedactionMarks.count) ?? -1 }
        func text(_ i: Int) -> String { doc.pdf?.page(at: i)?.string ?? "" }
        func wordRect(_ w: String, page i: Int) -> CGRect? {
            guard let p = doc.pdf?.page(at: i), let r = (p.string as NSString?)?.range(of: w), r.location != NSNotFound else { return nil }
            return p.selection(for: r)?.bounds(for: p)
        }

        // Tools: both mark tools exist, explain themselves once, and map back from a mark.
        var b = gw.log.count
        wc.markAreaForRedaction(nil)
        check(wc.comments.tool == .redactArea && gw.log.dropFirst(b).contains("alert Marking for redaction"), "the mark tool starts with its explainer")
        check(!CommentController.tip(for: .redactText).isEmpty, "the text mark tool has a tip")
        wc.comments.setTool(nil)

        // Search and redact: words, patterns, the results list, marks for review.
        let s = SearchRedactModel(wc: wc, doc: doc)
        s.termsText = "bravo\nnot-in-the-file"
        s.query = RedactSearch.Query()
        s.find()
        check(s.hits.count == 1 && s.hits.first?.page == 1 && s.checked.count == 1, "search finds the word on its page and checks it")
        check(AppModel.shared.settings.settings.redaction.search.terms == ["bravo", "not-in-the-file"], "the last search is remembered")
        check(s.mark(apply: false) && marks() == 1, "Mark Checked adds a redaction mark")
        let none = SearchRedactModel(wc: wc, doc: doc)
        none.termsText = "zzzz"; none.find()
        check(none.hits.isEmpty && none.error == L("No text matched."), "a search with no hits says so")
        let bad = SearchRedactModel(wc: wc, doc: doc)
        bad.termsText = "(oops"; bad.query.regex = true; bad.find()
        check(!bad.error.isEmpty && bad.hits.isEmpty, "a bad regular expression is refused with a message")

        // The unapplied-marks bar.
        wc.refreshNotices()
        check(wc.viewer.infoBarKinds.contains(.redactions), "a bar says marks are not applied yet")

        // Whole page, an area, codes and repeat.
        wc.markPages([2])
        check(marks() == 2, "Mark Pages adds one mark for the page")
        if let r = wordRect("alpha", page: 0) {
            wc.comments.markForRedaction(page: 0, rects: [r])
            check(marks() == 3, "an area mark is added")
        } else { check(false, "the sample has the word alpha") }
        let area = wc.comments.redactionMarks.first { $0.page == 0 }
        if let a = area {
            let it = NSMenuItem(); it.representedObject = [a.id, "(b)(6)"]
            wc.menuToggleCode(it)
            let changed = wc.comments.redactionMarks.first { $0.page == 0 }
            check(changed?.redactionLook.overlayText == "(b)(6)", "choosing a redaction code puts it on the mark")
            let m = NSMenu(); wc.redactionMenuItems(changed ?? a, into: m)
            check(m.items.contains { $0.title == L("Redaction Codes") } && m.items.contains { $0.title == L("Apply This Mark…") }, "a mark's menu offers codes and Apply This Mark")
            let more = RedactionMarks.repeated(changed ?? a, on: [0, 1], author: "Self-test")
            check(more.count == 1 && more[0].page == 1, "Repeat Mark Across Pages copies it to the other pages")
        }

        // Saving with marks not applied: Cancel stops, Save goes on.
        gw.buttonAnswers = [2]
        check(!doc.confirmUnappliedRedactions(), "Cancel in the unapplied-marks warning stops the save")
        gw.buttonAnswers = [1]
        check(doc.confirmUnappliedRedactions(), "Save in the unapplied-marks warning goes on")

        // Apply: everything under the marks goes; the report counts it; the copy gets a new name.
        let apply = ApplyRedactionsModel(wc: wc)
        apply.thenRemoveHidden = false
        b = gw.log.count
        check(apply.run(), "Apply Redactions runs")
        check(marks() == 0, "applied marks are gone")
        check(!text(1).contains("bravo") && text(1).contains("section"), "the marked word is removed and the rest of the line stays")
        check(!text(0).contains("alpha") && text(0).contains("Page 1"), "the area's word is removed")
        check(text(2).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !text(2).contains("charlie"), "the marked page is wiped")
        check((apply.report?.glyphs ?? 0) >= 10 && gw.log.dropFirst(b).contains("alert Redaction applied"), "the report counts what was removed")
        check(doc.appliedRedaction && wc.redactedSaveName == "redact_Redacted.pdf", "saving proposes a _Redacted copy")
        if let all = f() { check(!String(decoding: all.bytes, as: UTF8.self).contains("bravo"), "the removed word is nowhere in the file") }
        let again = ApplyRedactionsModel(wc: wc)
        check(!again.run() && !again.error.isEmpty, "applying with no marks left says so")

        // Instant redaction: the mark is applied at once.
        AppModel.shared.settings.update { $0.redaction.instant = true }
        if let r = wordRect("delta", page: 0) ?? wordRect("Helloworld", page: 0) {
            gw.buttonAnswers = []
            wc.comments.markForRedaction(page: 0, rects: [r])
            check(marks() == 0 && !text(0).contains("Helloworld"), "in instant mode a mark is applied at once")
        }
        AppModel.shared.settings.update { $0.redaction.instant = false }

        // A black box is not redaction: offer the real thing.
        var box = Annotation(kind: .square, page: 1, rect: CGRect(x: 40, y: 600, width: 200, height: 40))
        box.interior = .black; box.color = .black
        wc.comments.commit("box", upserts: [box])
        gw.buttonAnswers = [0]
        b = gw.log.count
        wc.comments.checkLookalike([box])
        check(gw.log.dropFirst(b).contains("alert This box doesn’t remove anything") && marks() == 1 && !wc.comments.all.contains { $0.kind == .square },
              "a black box is turned into a redaction mark when asked")

        // Mark look: defaults and per mark.
        var l = RedactionLook(); l.overlayText = "WITHHELD"; l.fill = "FFFFFF"
        RedactionLookDialog.save(l, outline: "0000FF", marks: wc.comments.redactionMarks, makeDefault: false, controller: wc)
        let mk = wc.comments.redactionMarks.first
        check(mk?.redactionLook.overlayText == "WITHHELD" && mk?.redactionLook.fill == "FFFFFF", "Redaction Properties change the mark's look")
        check(AppModel.shared.settings.settings.redaction.look.overlayText != "WITHHELD", "changing one mark leaves the defaults alone")

        // Remove Hidden Information: examine first, then remove the chosen kinds.
        let h = HiddenInfoModel(wc: wc, doc: doc)
        h.examine()
        check(h.found.contains { $0.kind == .metadata } && h.chosen.contains(.metadata), "examining finds the document's metadata and ticks it")
        h.chosen = [.metadata]
        check(h.run(), "Remove Hidden Information runs")
        if let g = f() { check(!DocumentSanitizer.examine(g).contains { $0.kind == .metadata } && g.info?["Title"] == nil, "the metadata is gone") }
        let empty = HiddenInfoModel(wc: wc, doc: doc)
        empty.examine(); empty.chosen = []
        check(!empty.run() && !empty.error.isEmpty, "nothing chosen: nothing removed, with a message")

        // Round 2: whiteout (T-A7.61) and blurred areas (T-A7.14).
        let wb = gw.log.count
        wc.whiteoutTool(nil)
        check(wc.comments.tool == .whiteout && !CommentController.tip(for: .whiteout).isEmpty, "the whiteout tool starts, with a tip")
        wc.comments.setTool(nil)
        if let r = wordRect("section", page: 1) {
            gw.buttonAnswers = [0]
            let before = marks()
            wc.comments.whiteout(page: 1, rects: [r])
            check(!text(1).contains("section") && text(1).contains("talks"), "whiteout removes the word at once and keeps its neighbours")
            check(marks() == before && gw.log.dropFirst(wb).contains("alert Whiteout removes content for good"), "whiteout asks first and leaves no mark behind")
            check(doc.undoManager?.undoActionName == L("Whiteout"), "the undo step is named Whiteout")
            check(!gw.log.dropFirst(wb).contains("alert Redaction applied"), "whiteout shows no redaction report")
        } else { check(false, "the sample has the word section") }
        if let r = wordRect("hello", page: 1) {
            gw.buttonAnswers = [1]
            wc.comments.whiteout(page: 1, rects: [r])
            check(text(1).contains("hello"), "cancelling the whiteout leaves the page alone")
        }
        gw.buttonAnswers = [0, 0]
        b = gw.log.count
        wc.comments.whiteout(page: 1, rects: [CGRect(x: 300, y: 100, width: 50, height: 50)])
        check(gw.log.dropFirst(b).contains("alert Nothing was found under the whiteout"), "a whiteout over empty space says nothing was found")
        if let r = wordRect("Helloworld", page: 1) {
            var bl = RedactionLook(); bl.effect = .blur
            AppModel.shared.settings.update { $0.redaction.look = bl }
            wc.comments.markForRedaction(page: 1, rects: [r])
            let mk = wc.comments.redactionMarks.first { $0.page == 1 && $0.redactionLook.effect == .blur }
            check(mk != nil, "a new mark takes the blurred look")
            gw.buttonAnswers = [0]
            wc.applyMarks(mk.map { [$0] }, ask: false, sanitize: false)
            check(!text(1).contains("Helloworld"), "a blurred mark still removes its text")
            AppModel.shared.settings.update { $0.redaction.look = RedactionLook() }
        } else { check(false, "the sample has the word Helloworld on page 2") }

        // Menu commands.
        let bar = MainMenu.build(target: AppDelegate())
        let redact = bar.items.first { $0.title == L("Tools") }?.submenu?.items.first { $0.title == L("Redact") }?.submenu
        check(redact?.items.contains { $0.title == L("Apply Redactions…") } == true && redact?.items.contains { $0.title == L("Search and Redact…") } == true
              && redact?.items.contains { $0.title == L("Whiteout") } == true,
              "Tools > Redact holds the redaction commands")
        doc.close()
    }
}
