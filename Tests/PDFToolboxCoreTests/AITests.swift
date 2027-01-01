import XCTest
import PDFKit
@testable import PDFToolboxCore

/// M14: the document text as the AI tools see it, finding the parts that answer a question, citations, and the
/// tasks run against a scripted stand-in model (no model needed). `GPDF_REAL_AI=1` also asks the Mac's own model.
final class AITests: XCTestCase {
    func doc(_ pages: [String]) -> AIDocument {
        AIDocument(title: "t", pages: pages.enumerated().map { AIDocument.Page(number: $0.offset + 1, text: $0.element) })
    }

    func testReadAndTidy() throws {
        let pdf = try XCTUnwrap(PDFDocument(data: OpenCheckTests.samplePDF(pages: 3)))
        let d = AIDocument.read(pdf, title: "s")
        XCTAssertEqual(d.pages.map(\.number), [1, 2, 3])
        XCTAssertTrue(d.pages[1].text.contains("Page 2"))
        XCTAssertEqual(AIDocument.tidy("infor-\nmation  is\t here\n\n\n\nnext"), "information is here\n\nnext")
        // Pages without text are read from their picture when a reader is given.
        let blank = PDFDocument(); blank.insert(PDFPage(), at: 0)
        let r = AIDocument.read(blank, title: "b", readPicture: { _ in "Scanned words" })
        XCTAssertEqual(r.pages.first?.text, "Scanned words"); XCTAssertEqual(r.readFromPictures, [1])
        XCTAssertFalse(AIDocument.read(blank, title: "b").hasText)
    }

    func testChunksKeepPagesAndBudget() {
        let long = Array(repeating: "This sentence talks about invoices and payments.", count: 120).joined(separator: " ")
        let d = doc(["Short first page.", long, "Last page about refunds."])
        let cs = d.chunks(budget: 300)
        XCTAssertTrue(cs.allSatisfy { AITokens.estimate($0.text) <= 300 }, "every piece fits")
        XCTAssertEqual(cs.first?.pages.lowerBound, 1)
        XCTAssertEqual(cs.last?.pages.upperBound, 3)
        XCTAssertTrue(cs.contains { $0.pages == 2...2 }, "a long page is cut into pieces of its own")
        XCTAssertEqual(AITokens.estimate("abcdef"), 2)
        XCTAssertEqual(AITokens.estimate("日本語"), 3)
    }

    func testRelevantPartsAndCitations() {
        let d = doc(["Introduction to the company and its history.", "The refund policy: refunds are paid within 30 days.",
                     "Shipping takes five working days.", "Contact the office for questions."])
        let r = d.relevant(to: "How long do refunds take?", budget: 40, chunkBudget: 12)
        XCTAssertTrue(r.contains { $0.pages.contains(2) } && !r.contains { $0.pages.contains(3) || $0.pages.contains(4) }, "the page about refunds is chosen, unrelated pages aren't: \(r.map(\.pages))")
        XCTAssertEqual(r.map(\.pages.lowerBound), r.map(\.pages.lowerBound).sorted(), "chosen parts come in page order")
        XCTAssertEqual(d.relevant(to: "zebra", budget: 1000, chunkBudget: 20).first?.pages.lowerBound, 1, "no match: the start of the document")
        XCTAssertEqual(AIAnswer.citations(in: "Paid in 30 days (p. 2). Shipping (pp. 3–4) and [page 7] and (p. 2)."), [2, 3, 4, 7])
        XCTAssertEqual(AIAnswer.citations(in: "No pages here (see below)."), [])
    }

    func testAskCitesOnlyPagesItWasShown() async throws {
        let e = ScriptedAIEngine()
        e.answers = ["Refunds are paid within 30 days (p. 2). Also see (p. 9)."]
        let d = doc(["Intro.", "Refunds are paid within 30 days.", "Shipping."])
        let a = try await AITasks.ask("When are refunds paid?", in: d, history: [.init(question: "Hi", answer: "Hello")], engine: e)
        XCTAssertEqual(a.citedPages, [2], "a page the model wasn't shown is not linked")
        XCTAssertTrue(e.requests[0].prompt.contains("[Page 2]") && e.requests[0].prompt.contains("Q: Hi"), "pages are labelled and the conversation is carried")
        XCTAssertTrue(e.requests[0].instructions.contains("(p. N)"))
        do { _ = try await AITasks.ask("x", in: doc(["", ""]), engine: e); XCTFail() } catch { XCTAssertEqual(error as? AIError, .noText) }
        let off = ScriptedAIEngine(availability: .appleIntelligenceOff)
        do { _ = try await AITasks.ask("x", in: d, engine: off); XCTFail() } catch { XCTAssertEqual(error as? AIError, .unavailable(.appleIntelligenceOff)) }
    }

    func testLongDocumentsAreSummarisedPartByPart() async throws {
        let e = ScriptedAIEngine(contextTokens: 1500)
        e.answer = { ins, _ in ins.contains("concise notes") ? "Note about this part." : "The final summary." }
        let page = Array(repeating: "Contract terms and payment schedule for the supplier.", count: 40).joined(separator: " ")
        let d = doc(Array(repeating: page, count: 6))
        final class Steps: @unchecked Sendable { var list: [Int] = [] }
        let steps = Steps()
        let a = try await AITasks.summarise(d, kind: .keyPoints, engine: e, language: "English", progress: { i, _ in steps.list.append(i) })
        XCTAssertEqual(a.text, "The final summary.")
        XCTAssertGreaterThan(e.requests.count, 2, "parts first, then the summary")
        XCTAssertTrue(e.requests.last!.instructions.contains("key points") && e.requests.last!.instructions.contains("Answer in English"))
        XCTAssertFalse(steps.list.isEmpty)
        // A short document is summarised in one request.
        let e2 = ScriptedAIEngine(); e2.answers = ["Short."]
        _ = try await AITasks.summarise(doc(["One page."]), kind: .brief, engine: e2)
        XCTAssertEqual(e2.requests.count, 1)
    }

    func testExtractRewriteQuizExplain() async throws {
        let e = ScriptedAIEngine()
        e.answers = ["- 1 March: contract starts (p. 1)\n- 1 March: contract starts (p. 1)\n- 30 June: payment due (p. 1)"]
        let x = try await AITasks.extract(.dates, from: doc(["The contract starts 1 March. Payment is due 30 June."]), engine: e)
        XCTAssertEqual(x.count, 2, "repeated lines are listed once")
        e.answers = ["Q: When does it start?\nA: 1 March (p. 1)\nQ: When is payment due?\nA: 30 June (p. 1)"]
        let q = try await AITasks.quiz(doc(["text"]), count: 5, engine: e)
        XCTAssertEqual(q.map(\.question), ["When does it start?", "When is payment due?"]); XCTAssertEqual(q.first?.page, 1)
        e.answers = ["Fixed text."]
        let r = try await AITasks.rewrite("Teh text", style: .proofread, engine: e)
        XCTAssertEqual(r, "Fixed text."); XCTAssertTrue(e.requests.last!.instructions.contains("Correct spelling"))
        e.answers = ["It means…"]
        _ = try await AITasks.explain("force majeure", pageText: "Clause 9 force majeure applies.", engine: e)
        XCTAssertTrue(e.requests.last!.prompt.contains("Context:"))
        do { _ = try await AITasks.rewrite(String(repeating: "word ", count: 5000), style: .shorter, engine: e); XCTFail() } catch { XCTAssertEqual(error as? AIError, .tooLong) }
        e.answers = ["What is it?\nWho signs?\nWhen?"]
        let s = try await AITasks.suggestQuestions(doc(["text"]), engine: e)
        XCTAssertEqual(s, ["What is it?", "Who signs?", "When?"])
    }

    func testRequestsBecomeCommands() async throws {
        XCTAssertEqual(AITools.parseCommand("Rotate pages 2 to 4 left"), .init(.rotatePages, pages: "2-4", value: "270"))
        XCTAssertEqual(AITools.parseCommand("go to page 12"), .init(.goToPage, pages: "12"))
        XCTAssertEqual(AITools.parseCommand("Delete the last page"), .init(.deletePages, pages: "^1"))
        XCTAssertEqual(AITools.parseCommand("extract pages 1, 3 and 5-6"), .init(.extractPages, pages: "1,3,5-6"))
        XCTAssertEqual(AITools.parseCommand("convert this to Word"), .init(.export, value: "Word"))
        XCTAssertEqual(AITools.parseCommand("zoom to 150%"), .init(.zoom, value: "150"))
        XCTAssertEqual(AITools.parseCommand("add the watermark 'DRAFT'")?.value, "draft")
        XCTAssertNil(AITools.parseCommand("What does clause 4 say about refunds?"), "a question is not a command")
        XCTAssertTrue(AITools.Command(.deletePages).changesDocument && !AITools.Command(.goToPage).changesDocument)
        // The model is asked only when our rules find nothing; its line is read strictly.
        let e = ScriptedAIEngine(); e.answers = ["command: makeSearchable; pages: ; value: "]
        let c = try await AITools.command(for: "please make the scanned pages readable by the computer", engine: e)
        XCTAssertEqual(c?.id, .makeSearchable)
        e.answers = ["command: none"]
        let none = try await AITools.command(for: "who signed it", engine: e)
        XCTAssertNil(none)
        let fast = try await AITools.command(for: "rotate page 1", engine: e)
        XCTAssertEqual(fast?.id, .rotatePages); XCTAssertEqual(e.requests.count, 2, "our own rules answered without the model")
    }

    func testRedactSplitAndBookmarkSuggestions() async throws {
        let d = doc(["Invoice 1001 for ACME. Car plate AB12 CDE parked.", "Page two of invoice 1001.", "Invoice 1002 for Beta Ltd.", "Notes."])
        let e = ScriptedAIEngine()
        e.answers = ["- AB12 CDE\n- ZZ99 XXX\n- None"]
        let terms = try await AITools.redactionTerms("vehicle plate numbers", in: d, engine: e)
        XCTAssertEqual(terms, ["AB12 CDE"], "only text that is really in the document is suggested")
        e.answers = ["1, 3, 9"]
        let pts = try await AITools.splitPoints("one file per invoice", in: d, engine: e)
        XCTAssertEqual(pts, [1, 3], "pages outside the document are dropped; page 1 always starts a part")
        e.answers = ["1: Invoice 1001\n3: Invoice 1002\n7: Nothing\nnot a line"]
        let b = try await AITools.bookmarks(for: d, engine: e)
        XCTAssertEqual(b, [.init(page: 1, title: "Invoice 1001"), .init(page: 3, title: "Invoice 1002")])
    }

    func testPagesInWords() {
        XCTAssertEqual(AITools.parseCommand("could you turn the second page sideways")?.pages, "2")
        XCTAssertEqual(AITools.parseCommand("rotate this page")?.pages, "current")
        XCTAssertEqual(AITools.parseCommand("delete the page")?.summary, String(format: L("Delete %@"), L("the current page")))
        XCTAssertEqual(AITools.parseCommand("rotate pages 2 to 4 and 7")?.pages, "2-4,7")
        XCTAssertEqual(AITools.parseModelLine("command: rotatePages; pages: this page; value: 90")?.pages, "current")
    }

    func testKeySentencesAreVerifiedOnThePage() async throws {
        let d = doc(["Welcome to the hotel.", "Breakfast is served from seven o'clock.\nDinner starts at six.", "The pool opens at eight."])
        let e = ScriptedAIEngine()
        e.answers = ["2: Breakfast is served from seven o'clock.\n3: A made-up sentence about nothing.\nN: Welcome to the hotel. — [Page 1]\nshort"]
        let k = try await AITasks.keySentences(d, engine: e)
        XCTAssertEqual(k, [.init(page: 2, text: "Breakfast is served from seven o'clock."), .init(page: 1, text: "Welcome to the hotel.")],
                       "only sentences found word for word are kept, with their page; short lines are dropped")
    }

    func testCustomPromptAndHelpAnswers() async throws {
        let d = doc(["Invoice due on 3 March.", "Payment by bank transfer."])
        let e = ScriptedAIEngine()
        e.answers = ["Due 3 March (p. 1); paid by transfer (p. 2)."]
        let a = try await AITasks.run(prompt: "List deadlines", on: d, engine: e)
        XCTAssertEqual(a.citedPages, [1, 2]); XCTAssertTrue(e.requests.last!.prompt.contains("Task: List deadlines"))
        do { _ = try await AITasks.run(prompt: "  ", on: d, engine: e); XCTFail("an empty prompt is refused") } catch {}

        let topics = [AITasks.HelpTopic(title: "Getting started", text: "Open a PDF with File > Open."),
                      AITasks.HelpTopic(title: "Working on many files", text: "Tools > Batch Actions runs steps on many files.", tool: "Batch Actions…")]
        e.answers = ["Use Tools > Batch Actions (Topic 2)."]
        let h = try await AITasks.answerHelp("How do I process many files at once?", topics: topics, engine: e, appName: "App")
        XCTAssertEqual(h.tool, "Batch Actions…"); XCTAssertEqual(h.topics.first, 1)
        XCTAssertTrue(e.requests.last!.prompt.contains("Topic 2:"), "topics are labelled as topics")
        e.answers = ["Use Batch Actions."]
        let h2 = try await AITasks.answerHelp("many files batch", topics: topics, engine: e, appName: "App")
        XCTAssertEqual(h2.tool, "Batch Actions…", "without a citation the topic whose title matches the question wins")
    }

    func testTranslateHelpers() {
        XCTAssertEqual(AITranslate.detectLanguage("Bonjour, je voudrais une chambre pour deux nuits, s'il vous plaît."), "fr")
        XCTAssertNil(AITranslate.detectLanguage("123 456"))
        let long = (1...40).map { "Sentence number \($0) is here." }.joined(separator: " ")
        let p = AITranslate.pieces("First paragraph.\n\n" + long, maxCharacters: 200)
        XCTAssertTrue(p.allSatisfy { $0.count <= 200 }, "pieces stay under the limit")
        XCTAssertTrue(p.dropFirst().allSatisfy { $0.hasSuffix(".") }, "long paragraphs are cut at sentence ends")
        XCTAssertEqual(p.joined(separator: " ").replacingOccurrences(of: "\n\n", with: " ").split(separator: " ").count,
                       ("First paragraph. " + long).split(separator: " ").count, "no words are lost")
        let h = AITranslate.html(title: "T <1>", language: "ar", pages: [(1, "a & b"), (2, "c")], rightToLeft: true)
        XCTAssertTrue(h.contains("dir=\"rtl\"") && h.contains("a &amp; b") && h.contains("T &lt;1&gt;"))
        XCTAssertEqual(h.components(separatedBy: "page-break-after:always").count, 2, "one page break between two pages")
        XCTAssertTrue(AITranslate.isRightToLeft("ur") && !AITranslate.isRightToLeft("en"))
    }

    func testAISettingsDecodeOldFiles() throws {
        let old = try JSONDecoder().decode(AISettings.self, from: Data(#"{"enabled":false}"#.utf8))
        XCTAssertFalse(old.enabled); XCTAssertTrue(old.allowChanges); XCTAssertTrue(old.customPrompts.isEmpty)
        var s = AISettings(); s.customPrompts = [AICustomPrompt(name: "N", prompt: "P", description: "D")]; s.translateTo = "de"
        XCTAssertEqual(try JSONDecoder().decode(AISettings.self, from: JSONEncoder().encode(s)), s)
    }

    /// Opt-in: the Mac's own model answers a question from a small document (needs Apple Intelligence on).
    func testRealOnDeviceModel() async throws {
        guard ProcessInfo.processInfo.environment["GPDF_REAL_AI"] == "1" else { throw XCTSkip("set GPDF_REAL_AI=1 to ask the on-device model") }
        guard let engine = AIEngines.onDevice() else { throw XCTSkip("needs macOS 26") }
        guard engine.availability == .available else { throw XCTSkip(engine.availability.message) }
        let d = doc(["Welcome to the Harbour Hotel.", "Breakfast is served from 7:00 to 10:30 in the garden room.", "Checkout is at 11:00."])
        let a = try await AITasks.ask("Until what time is breakfast served?", in: d, engine: engine, language: "English")
        print("on-device answer:", a.text, a.citedPages)
        XCTAssertTrue(a.text.contains("10:30") || a.text.contains("10.30"), a.text)
        let k = try await AITasks.keySentences(d, engine: engine)
        print("on-device key sentences:", k)
        XCTAssertFalse(k.isEmpty, "the model quotes at least one sentence exactly")
        let c = try await AITools.command(for: "could you turn the second page sideways", engine: engine)
        print("on-device command:", String(describing: c))
        let h = try await AITasks.answerHelp("How do I combine two PDFs?", topics: [
            .init(title: "Working with pages", text: "Tools > Merge combines PDFs, with bookmarks and a contents page.", tool: "Merge…"),
            .init(title: "Signatures", text: "Sign with Certificate signs the document.", tool: "Sign with Certificate…")], engine: engine, appName: "App")
        print("on-device help:", h.text, h.tool ?? "-")
        XCTAssertEqual(h.tool, "Merge…")
    }
}
