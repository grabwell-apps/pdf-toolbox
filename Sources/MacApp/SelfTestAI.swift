import AppKit
import PDFKit
import PDFToolboxCore

/// Self-tests for M14 (AI on the Mac): the menu hides with the setting, the first-use notice, questions with page
/// links, summaries (kept for the session), typed commands (sure and unsure, allowed or not), Stop and Try Again,
/// quiz cards, custom prompts, key-sentence highlights and their removal, suggested bookmarks, redaction marks from a
/// description, split by meaning, Translate (with a stand-in translator), and Ask Help with AI. The model is the
/// scripted engine: no real model, network or server is used.
extension SelfTest {
    static func aiTests(_ dir: URL, _ gw: RecordingGateway) throws {
        guard let engine = AppModel.shared.aiEngine as? ScriptedAIEngine else { check(false, "the self-test uses the scripted AI engine"); return }
        engine.answer = { ins, prompt in
            if ins.contains("turn a request about a PDF") { return prompt.contains("spin") ? "command: rotatePages; pages: 2; value: 90" : "command: none" }
            if ins.contains("Suggest") { return "When is breakfast?\nWhen does the pool open?" }
            if ins.contains("most important sentences") { return "2: Breakfast is served from seven o’clock.\n9: A sentence that is not there at all." }
            if ins.contains("make bookmarks") { return "1: Welcome\n2: Meals\n3: Pool" }
            if ins.contains("for redaction") { return "Anna Berg\nSomeone Else" }
            if ins.contains("divide a long PDF") { return "1, 3" }
            if ins.contains("test understanding") { return "Q: When is breakfast served?\nA: From seven o’clock (p. 2)\nQ: Who is the host?\nA: Anna Berg (p. 1)" }
            if ins.contains("Mac app") { return "Choose Tools > Batch Actions, add the files and the steps." }
            if ins.contains("cite the page") { return "Breakfast is served from seven o’clock (p. 2)." }
            if ins.contains("Task:") || prompt.contains("Task:") { return "Deadlines: none (p. 3)." }
            return "A short stay guide: breakfast, the pool and the host."
        }
        let url = dir.appendingPathComponent("hotel.pdf")
        try comparePDF([["Welcome to the Lakeside Hotel.", "Your host is Anna Berg."],
                        ["Breakfast is served from seven o’clock.", "Dinner starts at six."],
                        ["The pool opens at eight.", "Towels are at the desk."]]).write(to: url)
        let (doc, wc) = try makeController(url)
        defer { doc.close() }

        // The menu: Tools › AI and Help › Ask Help with AI hide when AI is turned off, and come back.
        let menu = MainMenu.build(target: NSApp.delegate as? AppDelegate ?? AppDelegate())
        func aiItem() -> NSMenuItem? { menu.item(withTitle: L("Tools"))?.submenu?.item(withTitle: L("AI")) }
        MainMenu.updateAI(menu)
        check(aiItem()?.isHidden == false && aiItem()?.submenu?.item(withTitle: L("AI Assistant"))?.keyEquivalent == "a", "Tools › AI is shown with the assistant on ⌃⌘A")
        AppModel.shared.settings.update { $0.ai.enabled = false }
        MainMenu.updateAI(menu)
        check(aiItem()?.isHidden == true && menu.item(withTitle: L("Help"))?.submenu?.items.first { $0.title == L("Ask Help with AI…") }?.isHidden == true, "turning AI off hides its menus (not greyed)")
        check(AppModel.shared.aiAvailability == .turnedOff, "AI off reads as turned off")
        AppModel.shared.settings.update { $0.ai.enabled = true }
        MainMenu.updateAI(menu)
        check(aiItem()?.isHidden == false, "turning AI on shows them again")

        // The panel; the first request shows the privacy notice once (Cancel stops it, Continue remembers it).
        wc.showAIAssistant(nil)
        check(DocumentPanel.shown.last == "ai", "AI Assistant opens as a panel of the document")
        let a = wc.assistant
        gw.buttonAnswers = [1]
        a.input = "When is breakfast?"; a.send()
        check(a.messages.isEmpty && gw.log.suffix(3).contains("alert " + L("About the AI Assistant")), "the first request shows the notice; Cancel sends nothing")
        gw.buttonAnswers = [0]
        a.input = "When is breakfast?"; a.send(); a.waitUntilIdle()
        check(AppModel.shared.settings.settings.ai.privacyNoticeSeen, "Continue remembers the notice")
        let ans = a.messages.last { $0.role == .assistant }
        check(ans?.text.contains("seven") == true && ans?.pages == [2], "a question is answered with a link to page 2: \(String(describing: ans?.pages))")
        check(engine.requests.last?.prompt.contains("[Page 2]") == true, "the model sees the pages labelled")
        a.goTo(page: 2)
        check(wc.viewer.currentPageIndex == 1, "a page link goes to its page")
        if let m = ans { a.copy(m) }
        check((gw.clipboard as? String)?.contains("seven") == true, "Copy puts the answer on the (recorded) clipboard")

        // Summaries: shown, then given again at once from memory.
        var n = engine.requests.count
        a.summarise(.brief); a.waitUntilIdle()
        check(a.messages.last?.text.contains("stay guide") == true && engine.requests.count == n + 1, "Summarise answers from the document")
        n = engine.requests.count
        a.summarise(.brief)
        check(a.messages.last?.text.contains("stay guide") == true && engine.requests.count == n, "the same summary comes back without asking again")

        // Typed commands: our own rules (with the confirm), the model's guess (Yes / No), and the off switch.
        let rot = doc.pdf?.page(at: 1)?.rotation ?? 0
        gw.buttonAnswers = [0]
        a.input = "rotate page 2"; a.send()
        check(gw.log.last == "alert " + L("Make this change?") && doc.pdf?.page(at: 1)?.rotation == (rot + 90) % 360, "“rotate page 2” asks, then rotates page 2")
        doc.undoManager?.undo()
        check(doc.pdf?.page(at: 1)?.rotation == rot, "the assistant’s change undoes like any other")
        a.input = "please spin the second page"; a.send()
        let guess = a.messages.last
        check(guess?.role == .notice && guess?.actions.map(\.title) == [L("Yes"), L("No, Answer as a Question")], "a request only the model recognises asks Yes or No")
        n = engine.requests.count
        if let no = guess?.actions.last { a.perform(no) }
        a.waitUntilIdle()
        check(engine.requests.count == n + 1 && engine.requests.last?.instructions.contains("cite the page") == true, "No answers it as a question")
        AppModel.shared.settings.update { $0.ai.allowChanges = false }
        a.input = "delete page 3"; a.send()
        check(a.messages.last?.text.contains("isn’t allowed") == true && doc.pdf?.pageCount == 3, "with changes off, the assistant changes nothing")
        AppModel.shared.settings.update { $0.ai.allowChanges = true }
        a.input = "go to page 3"; a.send()
        check(wc.viewer.currentPageIndex == 2, "“go to page 3” goes there without asking")

        // A failure offers Try Again, which works once the model answers.
        engine.error = .failed("busy")
        a.summarise(.keyPoints); a.waitUntilIdle()
        let fail = a.messages.last
        check(fail?.role == .notice && fail?.actions.first?.title == L("Try Again"), "a failed request offers Try Again")
        engine.error = nil
        if let t = fail?.actions.first { a.perform(t) }
        a.waitUntilIdle()
        check(a.messages.last?.role == .assistant && a.messages.last?.text.isEmpty == false, "Try Again runs the request again")
        // Stop keeps one note.
        a.busy = true; a.stop()
        check(a.messages.last?.text == AIError.cancelled.description && !a.busy, "Stop ends the request with one note")

        // Quiz cards: answers hidden until revealed; the score counts the ones ticked.
        a.quiz(); a.waitUntilIdle()
        let q = a.messages.last?.quiz ?? []
        check(q.count == 2 && !a.messages.last!.text.contains("Anna"), "Quiz Me gives questions with the answers hidden")
        if let first = q.first { a.reveal(first); a.markRight(first) }
        check(a.revealed.count == 1 && a.right.count == 1, "revealing and ticking an answer is counted")

        if let last = a.messages.last { a.revealAll(last.quiz) }
        check(a.revealed.count == 2, "Reveal All shows every answer")

        // The chat: copied with the document's name and page references; exported as text; cleared after asking.
        a.copyChat()
        check((gw.clipboard as? String).map { $0.hasPrefix(String(format: L("Chat about %@"), doc.displayName)) && $0.contains(String(format: L("p. %d"), 2)) } == true, "Copy Chat copies the chat with its pages")
        let chatFile = dir.appendingPathComponent("chat.txt")
        gw.saveAnswers = [chatFile]; a.exportChat()
        check(((try? String(contentsOf: chatFile, encoding: .utf8)) ?? "").contains("breakfast"), "Export Chat as Text writes the chat")
        let count = a.messages.count
        gw.buttonAnswers = [1]; a.clearChat()
        check(a.messages.count == count, "Clear Chat asks first; Cancel keeps it")

        // "translate … into German" goes to the Translate panel.
        check(AIAssistantModel.translateRequest("Translate this page into German")?.0 == .page && AIAssistantModel.translateRequest("translate this page into German")?.1 == "de", "“translate this page into German” is a translation of page… into German")
        check(AIAssistantModel.translateRequest("translate the document to Klingonese") == nil && AIAssistantModel.translateRequest("what is this?") == nil, "unknown languages and questions aren’t translation requests")

        // Comments: summarised; none with text says so.
        let noteURL = dir.appendingPathComponent("hotel-notes.pdf")
        try comparePDF([["Welcome."], ["Breakfast."]]).write(to: noteURL)
        let (nd, nwc) = try makeController(noteURL)
        nwc.assistant.summariseComments()
        check(nwc.assistant.messages.last?.text == L("There are no comments with text to summarise."), "no comments: Summarise Comments says so")
        var note = nwc.comments.make(.note, page: 1, rect: CGRect(x: 10, y: 10, width: 20, height: 20), tool: .note)
        note.contents = "Please check the breakfast times."
        _ = nwc.comments.commit("note", upserts: [note])
        nwc.assistant.summariseComments(); nwc.assistant.waitUntilIdle()
        check(engine.requests.last?.prompt.contains("check the breakfast times") == true && nwc.assistant.messages.last?.role == .assistant, "Summarise Comments reads the comments’ text")
        nd.close()

        // A saved prompt.
        let p = AICustomPrompt(name: "Deadlines", prompt: "List every deadline with its page", description: "")
        a.runCustom(p); a.waitUntilIdle()
        check(a.messages.last?.text.contains("Deadlines") == true && engine.requests.last?.prompt.contains("List every deadline") == true, "a saved prompt runs on the document")

        // Key sentences become highlights (only the sentence really on the page), and are removed together.
        let before = wc.comments.all.count
        a.highlightKeySentences(); a.waitUntilIdle()
        let hl = wc.comments.all.filter { $0.subject == AIAssistantModel.keyPointSubject }
        check(hl.count == 1 && hl.first?.page == 1 && wc.comments.all.count == before + 1, "the key sentence on page 2 is highlighted, the made-up one is not: \(hl.count)")
        check(!a.messages.contains { $0.text == L("The document changed. Answers from now on use its new text.") }, "highlights don’t count as a change of the text")
        a.removeKeyHighlights()
        check(wc.comments.all.filter { $0.subject == AIAssistantModel.keyPointSubject }.isEmpty, "Remove These Highlights takes them off")

        // Suggested bookmarks are added to the outline.
        a.suggestBookmarks(); a.waitUntilIdle()
        let bm = a.messages.last
        check(bm?.pages == [1, 2, 3] && bm?.actions.first?.title == L("Add These Bookmarks"), "Suggest Bookmarks lists headings with pages")
        if let add = bm?.actions.first { a.perform(add) }
        let outline = (try? doc.pdfFile())?.outline ?? []
        check(outline.map(\.title).suffix(3) == ["Welcome", "Meals", "Pool"], "Add These Bookmarks adds them to the outline: \(outline.map(\.title))")

        // Redact by description marks only text in the document; nothing is removed yet.
        gw.answers = ["the host’s name"]
        a.redactByDescription(); a.waitUntilIdle()
        let marks = wc.comments.redactionMarks
        check(marks.count == 1 && marks.first?.page == 0 && marks.first?.contents == "Anna Berg", "the host’s name is marked for redaction, the made-up name is not")
        check(doc.pdf?.page(at: 0)?.string?.contains("Anna Berg") == true, "nothing is removed until the marks are applied")
        _ = wc.comments.commit("t", deletions: marks)

        // Split by meaning: parts from the pages the model names; parts open as new documents.
        gw.answers = ["each section"]
        a.splitByMeaning(); a.waitUntilIdle()
        let sp = a.messages.last
        check(sp?.text.contains("2") == true && sp?.pages == [1, 3], "Split by Meaning finds two parts (pages 1–2 and 3)")
        let opened = a.openParts([1...2, 3...3])
        check(opened == 2, "the parts open as new documents")
        for d in NSDocumentController.shared.documents where d !== doc { d.close() }

        // No text: the request says so and offers Make Searchable.
        let empty = AIAssistantModel(wc: nil)
        empty.summarise(.brief); empty.waitUntilIdle()
        check(empty.messages.last?.command?.id == .makeSearchable, "a document without text offers Make Searchable")

        // Unavailable: the reason is shown and nothing is asked; the menu stays, greyed, when the user can fix it.
        engine.availability = .appleIntelligenceOff
        MainMenu.updateAI(menu)
        check(aiItem()?.isHidden == false && !wc.validateMenuItem(NSMenuItem(title: "", action: #selector(DocumentWindowController.aiSummarise(_:)), keyEquivalent: "")), "with Apple Intelligence off the AI menu shows, greyed")
        engine.availability = .deviceNotEligible
        MainMenu.updateAI(menu)
        check(aiItem()?.isHidden == true && !ToolCatalog.available.contains { $0.id == "ai" }, "on a Mac that can’t run the model the AI menu and tool are hidden")
        engine.availability = .appleIntelligenceOff
        MainMenu.updateAI(menu)
        n = engine.requests.count
        a.summarise(.detailed)
        check(a.messages.last?.text == AIAvailability.appleIntelligenceOff.message && engine.requests.count == n, "without Apple Intelligence the reason is shown")
        engine.availability = .available
        MainMenu.updateAI(menu)

        // A PDF that forbids copying its text isn't read.
        let lockedURL = dir.appendingPathComponent("nocopy.pdf")
        try comparePDF([["Secret text here."]], ownerOnlyNoCopy: true).write(to: lockedURL)
        let (ld, lwc) = try makeController(lockedURL)
        n = engine.requests.count
        lwc.assistant.summarise(.brief)
        check(lwc.assistant.messages.last?.text == L("This PDF doesn’t allow its text to be copied, so the AI tools can’t read it.") && engine.requests.count == n, "a PDF that forbids copying is not read by the AI tools")
        ld.close()

        // Translate, with a stand-in translator: detected source, page by page, a failed page tried again, a new PDF.
        var failOnce = true
        AITranslateModel.testTranslator = { text, src, dst in
            if text.contains("pool") && failOnce { failOnce = false; throw AIError.failed("offline") }
            return "[\(src)→\(dst)] " + text
        }
        defer { AITranslateModel.testTranslator = nil }
        wc.showTranslate(nil)
        check(DocumentPanel.shown.last == "translate", "Translate opens as a panel")
        let t = wc.translator
        t.from = ""; t.to = "de"; t.scope = .document
        t.start()
        check(t.detected == "en" && t.results.count == 3, "the source language is detected (English) and each page translated")
        check(t.results[0].translated.hasPrefix("[en→de]") && t.results[2].error != nil, "a page that fails shows its error")
        check(AppModel.shared.settings.settings.ai.translateTo == "de", "the language pair is remembered")
        t.retry(t.results[2].id)
        check(t.results[2].done, "Try Again translates the failed page")
        t.copyAll()
        check((gw.clipboard as? String)?.contains("Page 2") == true, "Copy All copies every page")
        let newDoc = t.openAsNewPDF()
        check(newDoc?.pdf?.pageCount == 3 && newDoc?.displayName.contains(AITranslateModel.name("de")) == true,
              "Open as New PDF makes a three-page document named after the language: \(newDoc?.displayName ?? "")")
        newDoc?.close()
        // Comments: translated and put back as one change.
        var c1 = wc.comments.make(.note, page: 0, rect: CGRect(x: 10, y: 10, width: 20, height: 20), tool: .note)
        c1.contents = "Check the towels."
        _ = wc.comments.commit("note", upserts: [c1])
        RunLoop.current.run(until: Date().addingTimeInterval(0.05))   // ends the undo group, as a real event would
        t.scope = .comments; t.start()
        check(t.results.count == 1 && t.results[0].annotation == c1.id && t.results[0].done, "Comments: each comment’s text is translated")
        check(t.applyToComments() == 1 && wc.comments.all.first { $0.id == c1.id }?.contents.hasPrefix("[en→de]") == true, "Apply to Comments puts the translations into the comments")
        RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        doc.undoManager?.undo()
        check(wc.comments.all.first { $0.id == c1.id }?.contents == "Check the towels.", "and it can be undone")
        t.scope = .document
        t.to = "en"; t.from = "en"; t.start()
        check(t.status == L("The text is already in that language."), "translating into the same language is refused")

        // Ask Help with AI: answered from the Help, with the topic's command to open.
        let h = AIHelpModel()
        h.input = "How do I process many files?"; h.ask(); h.waitUntilIdle()
        let e = h.entries.last
        check(e?.answer.contains("Batch Actions") == true && engine.requests.last?.prompt.contains("Topic ") == true, "Ask Help answers from the Help text")
        check(e?.tool != nil, "the answer offers the command it describes: \(e?.tool ?? "none")")

        // The Service opens the file with the assistant summarising it.
        let shownBefore = DocumentPanel.shown.count
        ExternalEntry.summarise(url)
        let end = Date().addingTimeInterval(3)
        while DocumentPanel.shown.count == shownBefore && Date() < end { RunLoop.current.run(until: Date().addingTimeInterval(0.02)) }
        check(DocumentPanel.shown.last == "ai", "Services › Summarise with AI opens the file with the assistant")
        AIAssistantModel.models = [:]; AITranslateModel.models = [:]
    }
}
