import SwiftUI
import AppKit
import PDFKit
import NaturalLanguage
import PDFToolboxCore

/// The AI Assistant of a document window (M14, on the Mac only). Chat about the document with page links,
/// one-click summaries and extraction, explain or rewrite the selection, and requests in plain words that run the
/// app's commands (those that change the document ask first). Nothing is uploaded; chats stay in memory.
final class AIAssistantModel: ObservableObject {
    struct Message: Identifiable, Equatable {
        enum Role { case user, assistant, notice }
        let id = UUID()
        var role: Role
        var text: String
        var pages: [Int] = []
        /// A suggested follow-up: a command to confirm, or "make searchable".
        var command: AITools.Command?
        /// Buttons under the message (Add Bookmarks, Try Again, Answer as a Question…), run through `handlers`.
        var actions: [Action] = []
        /// Quiz questions, shown with their answers hidden until revealed.
        var quiz: [AITasks.QuizQuestion] = []
    }
    struct Action: Identifiable, Equatable { let id = UUID(); var title: String }
    var handlers: [UUID: () -> Void] = [:]
    @Published var revealed: Set<String> = []
    @Published var right: Set<String> = []
    private var stopped = false
    private var toldAboutPictures = false
    private var lastRequest: (() -> Void)?
    /// Summaries already made of this document, shown at once when asked again (in memory only).
    private var summaries: [String: (String, [Int])] = [:]
    /// Pages and characters the assistant reads at most; the rest is left out and the answer says so (W3 F-3).
    static let pageLimit = 500

    weak var wc: DocumentWindowController?
    @Published var messages: [Message] = []
    @Published var input = ""
    @Published var busy = false
    @Published var status = ""
    @Published var suggestions: [String] = []
    private var task: Task<Void, Never>?
    private var cached: (doc: AIDocument, key: ObjectIdentifier, count: Int)?

    init(wc: DocumentWindowController?) { self.wc = wc }

    var gateway: SystemGateway { AppModel.shared.gateway }
    var settings: AISettings { AppModel.shared.settings.settings.ai }
    var availability: AIAvailability { AppModel.shared.aiAvailability }
    var language: String? {
        let l = settings.answerLanguage
        return l.isEmpty ? nil : Locale.current.localizedString(forIdentifier: l) ?? l
    }

    // MARK: the document's text

    /// The document as the model sees it, read again when the document changed. Pages without text are read from
    /// their picture when the setting allows (nothing is written into the file).
    func document() -> AIDocument? {
        guard let wc, let pdf = wc.viewer.pdfView.document else { return nil }
        // A page change swaps in a new PDFDocument, so its identity tells whether the text may have changed.
        let key = ObjectIdentifier(pdf)
        if let c = cached, c.key == key, c.count == pdf.pageCount { return c.doc }
        let ocr: ((PDFPage) -> String?)? = settings.readScannedPages ? { page in Self.readPicture(page) } : nil
        let d = AIDocument.read(pdf, title: wc.pdfDoc?.displayName ?? "", pages: Array(0..<min(pdf.pageCount, Self.pageLimit)), readPicture: ocr)
        // The document changed under an open chat: say that answers from now on use the new text (W2).
        // (Comments and highlights swap the PDF too, but leave its text as it was: no notice then.)
        if let c = cached, c.doc.pages != d.pages {
            if !messages.isEmpty { notice(L("The document changed. Answers from now on use its new text.")) }
            summaries = [:]
        }
        cached = (d, key, pdf.pageCount)
        return d
    }

    /// On-device text recognition of one page picture (Vision), for scans (T-A4.51).
    static func readPicture(_ page: PDFPage) -> String? {
        if AppModel.shared.isSelfTest { return selfTestPictureText }
        let box = page.bounds(for: .cropBox)
        let scale = 2.0
        let img = page.thumbnail(of: NSSize(width: box.width * scale, height: box.height * scale), for: .cropBox)
        guard let cg = img.cgImage(forProposedRect: nil, context: nil, hints: nil),
              let lines = try? VisionOCREngine().recognize(cg, languages: []) else { return nil }
        return lines.map(\.text).joined(separator: "\n")
    }
    static var selfTestPictureText: String?

    // MARK: running requests

    /// Runs one request: shows the user's line, an answer that fills in as it is written, and a notice on failure.
    func run(_ label: String, showAsUser: Bool = true, _ work: @escaping (AIEngine, AIDocument?, @escaping @Sendable (String) -> Void) async throws -> (String, [Int])) {
        guard !busy else { return }
        let a = availability
        guard a.isAvailable, let engine = AppModel.shared.aiEngine else { notice(a.message); return }
        guard firstUseAccepted() else { return }
        // A PDF whose permissions forbid copying its text isn't read by the AI tools: never worked around (item 15).
        if let pdf = wc?.viewer.pdfView.document, !pdf.allowsCopying {
            notice(L("This PDF doesn’t allow its text to be copied, so the AI tools can’t read it.")); return
        }
        lastRequest = { [weak self] in self?.run(label, showAsUser: false, work) }
        stopped = false
        if showAsUser { messages.append(Message(role: .user, text: label)) }
        messages.append(Message(role: .assistant, text: ""))
        busy = true; status = L("Finding the relevant pages…")
        let doc = document()
        // Say once which pages were read from their picture (item 39).
        if let d = doc, !d.readFromPictures.isEmpty, !toldAboutPictures {
            toldAboutPictures = true
            let pages = d.readFromPictures.sorted().map(String.init).joined(separator: ", ")
            messages.insert(Message(role: .notice, text: String(format: L("Pages %@ have no text, so they were read with text recognition on this Mac (nothing was added to the file)."), pages),
                                    command: AITools.Command(.makeSearchable)), at: messages.count - 1)
        }
        let index = messages.count - 1
        task = Task { @MainActor [weak self] in
            do {
                let (text, pages) = try await work(engine, doc) { partial in
                    Task { @MainActor in if let s = self, s.messages.indices.contains(index), s.busy { s.messages[index].text = partial; s.status = L("Writing the answer…") } }
                }
                guard let self else { return }
                self.messages[index].text = text.isEmpty ? L("(No answer.)") : text
                self.messages[index].pages = pages
            } catch {
                guard let self else { return }
                let e = (error as? AIError) ?? (error is CancellationError ? .cancelled : .failed(error.localizedDescription))
                // Stop keeps what was written so far, with one note (W3 F-9).
                if self.messages.indices.contains(index), self.messages[index].text.isEmpty { self.messages.remove(at: index) }
                if e == .cancelled && self.stopped { self.busy = false; self.status = ""; return }
                self.notice(e.description)
                if e == .noText { self.messages[self.messages.count - 1].command = AITools.Command(.makeSearchable) }
                // Failed requests offer Try Again, except when the model declined (W2 error cards, W3 F-9).
                else if !e.isRefusal, let again = self.lastRequest { self.addAction(L("Try Again"), to: self.messages.count - 1, again) }
            }
            self?.busy = false; self?.status = ""
        }
    }

    func notice(_ text: String) { messages.append(Message(role: .notice, text: text)) }
    func stop() { guard busy else { return }; stopped = true; task?.cancel(); busy = false; status = ""; notice(AIError.cancelled.description) }
    func newChat() { task?.cancel(); messages = []; input = ""; busy = false; status = ""; handlers = [:]; revealed = []; right = []; toldAboutPictures = false }

    /// The chat as text, headed with the document's name, with page references; notices left out (item 31).
    var chatText: String {
        var out = String(format: L("Chat about %@"), wc?.pdfDoc?.displayName ?? "") + "\n\n"
        for m in messages where m.role != .notice {
            out += (m.role == .user ? L("You:") : L("Assistant:")) + " " + m.text
            if !m.pages.isEmpty { out += " [" + m.pages.map { String(format: L("p. %d"), $0) }.joined(separator: ", ") + "]" }
            for (n, q) in m.quiz.enumerated() { out += "\n\(n + 1). \(q.question)\n   " + L("Answer:") + " \(q.answer)" }
            out += "\n\n"
        }
        return out
    }
    func copyChat() { gateway.copy(string: chatText) }
    func exportChat() {
        guard let u = gateway.saveLocation(suggestedName: String(format: L("%@ chat"), wc?.pdfDoc?.displayName ?? L("Document")) + ".txt", types: [.plainText]) else { return }
        do { try chatText.write(to: u, atomically: true, encoding: .utf8) } catch { notice(error.localizedDescription) }
    }
    func clearChat() {
        guard !messages.isEmpty else { return }
        guard gateway.alert(L("Clear this chat?"), L("The questions and answers in this panel are removed."), buttons: [L("Clear"), L("Cancel")], style: .informational, suppressionID: nil, window: wc?.window) == 0 else { return }
        newChat()
    }

    func addAction(_ title: String, to index: Int, _ f: @escaping () -> Void) {
        guard messages.indices.contains(index) else { return }
        let a = Action(title: title)
        handlers[a.id] = f
        messages[index].actions.append(a)
    }
    func perform(_ a: Action) { handlers[a.id]?() }

    /// The first time: what the assistant does and that nothing leaves the Mac; remembered once accepted (W2).
    func firstUseAccepted() -> Bool {
        guard !settings.privacyNoticeSeen else { return true }
        let n = gateway.alert(L("About the AI Assistant"),
                              L("The assistant reads this document’s text and answers with Apple’s language model, which runs on this Mac. Nothing is sent to any server, and chats are forgotten when the window closes. Answers can be wrong: check them against the pages linked."),
                              buttons: [L("Continue"), L("Cancel")], style: .informational, suppressionID: nil, window: wc?.window)
        guard n == 0 else { return false }
        AppModel.shared.settings.update { $0.ai.privacyNoticeSeen = true }
        return true
    }

    /// Long documents take a while on the Mac: ask first (W2 "ask before very large requests").
    func longDocumentOK() -> Bool {
        guard let d = document(), d.tokenEstimate > 40_000 else { return true }
        return gateway.alert(L("This is a long document"),
                             String(format: L("Reading all %d pages on this Mac may take several minutes. You can stop at any time."), d.pages.count),
                             buttons: [L("Continue"), L("Cancel")], style: .informational, suppressionID: "ai-long-document", window: wc?.window) == 0
    }

    /// The box at the bottom: a request for a command, or a question about the document.
    func send() {
        let q = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty, !busy else { return }
        input = ""
        if let c = AITools.parseCommand(q) { messages.append(Message(role: .user, text: q)); offer(c); return }
        // "translate this page into Spanish" goes to Apple Translation, not the language model (item 56).
        if let (scope, lang) = Self.translateRequest(q), AITranslateModel.available, let wc {
            messages.append(Message(role: .user, text: q))
            let t = wc.translator
            t.scope = scope; if let l = lang { t.to = l }
            wc.showTranslate(nil); t.scope = scope
            t.start()
            notice(L("Translating in the Translate panel."))
            return
        }
        let history = turns()
        run(q) { [language] engine, doc, partial in
            // The model may still recognise a command our rules missed.
            if let c = try await AITools.command(for: q, engine: engine) { return ("\u{1}" + c.id.rawValue + "\u{1}" + c.pages + "\u{1}" + c.value + "\u{1}" + q, []) }
            guard let doc else { throw AIError.noText }
            let a = try await AITasks.ask(q, in: doc, history: history, engine: engine, language: language, partial: partial)
            return (a.text, a.citedPages.isEmpty ? a.sourcePages.prefix(3).map { $0 } : a.citedPages)
        }
        resolveCommandAnswer()
    }

    /// A command recognised by the model comes back as a marked answer: turn it into an offer.
    private func resolveCommandAnswer() {
        let check = { [weak self] in
            guard let self, let i = self.messages.lastIndex(where: { $0.role == .assistant }), self.messages[i].text.hasPrefix("\u{1}") else { return }
            let f = self.messages[i].text.split(separator: "\u{1}", omittingEmptySubsequences: false).map(String.init)
            self.messages.remove(at: i)
            guard f.count >= 4, let id = AITools.Command.ID(rawValue: f[1]) else { return }
            let c = AITools.Command(id, pages: f[2], value: f[3])
            // The model's reading of a request is a guess: show it and let the user choose (W3 F-6).
            self.messages.append(Message(role: .notice, text: String(format: L("Do you want to: %@?"), c.summary)))
            let n = self.messages.count - 1
            self.addAction(L("Yes"), to: n) { [weak self] in self?.messages[n].actions = []; self?.offer(c) }
            self.addAction(L("No, Answer as a Question"), to: n) { [weak self] in self?.messages[n].actions = []; self?.answer(f[4...].joined()) }
        }
        if AppModel.shared.isSelfTest { waitUntilIdle(); check() } else {
            Task { @MainActor [weak self] in while self?.busy == true { try? await Task.sleep(nanoseconds: 50_000_000) }; check() }
        }
    }

    /// A question answered from the document, without checking it for a command.
    func answer(_ q: String) {
        let history = turns()
        run(q, showAsUser: false) { [language] engine, doc, partial in
            guard let doc else { throw AIError.noText }
            let a = try await AITasks.ask(q, in: doc, history: history, engine: engine, language: language, partial: partial)
            return (a.text, a.citedPages.isEmpty ? a.sourcePages.prefix(3).map { $0 } : a.citedPages)
        }
    }

    /// "translate (this page | the document | the selection) (in)to <language>" → scope and language code.
    static func translateRequest(_ q: String) -> (AITranslateModel.Scope, String?)? {
        let r = q.lowercased().trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: ".!?")))
        guard r.hasPrefix("translate") else { return nil }
        let scope: AITranslateModel.Scope = r.contains("selection") || r.contains("selected") ? .selection : (r.contains("page") && !r.contains("pages") ? .page : .document)
        var lang: String?
        if let m = r.range(of: #"(?:in)?to ([a-z\- ]+)$"#, options: .regularExpression) {
            let name = String(r[m]).replacingOccurrences(of: #"^(?:in)?to "#, with: "", options: .regularExpression).trimmingCharacters(in: .whitespaces)
            for code in Locale.LanguageCode.isoLanguageCodes.map(\.identifier) where code.count == 2 {
                let names = [Locale.current.localizedString(forLanguageCode: code), Locale(identifier: "en").localizedString(forLanguageCode: code)].compactMap { $0?.lowercased() }
                if names.contains(name) { lang = code; break }
            }
            if lang == nil { return nil }
        }
        return (scope, lang)
    }

    func turns() -> [AITasks.Turn] {
        var out: [AITasks.Turn] = [], q: String?
        for m in messages {
            if m.role == .user { q = m.text } else if m.role == .assistant, let qq = q { out.append(.init(question: qq, answer: m.text)); q = nil }
        }
        return out
    }

    // MARK: one-click prompts

    func summarise(_ kind: SummaryKind) {
        guard !busy else { return }
        if let (text, pages) = summaries[kind.rawValue] {
            messages.append(Message(role: .user, text: kind.title)); messages.append(Message(role: .assistant, text: text, pages: pages)); return
        }
        guard longDocumentOK() else { return }
        run(kind.title) { [weak self, language] engine, doc, partial in
            guard let doc else { throw AIError.noText }
            let a = try await AITasks.summarise(doc, kind: kind, engine: engine, language: language, progress: { [weak self] i, n in
                Task { @MainActor in self?.status = n > 1 ? String(format: L("Reading part %d of %d…"), min(i + 1, n), n) : L("Thinking…") }
            }, partial: partial)
            let pages = AIAnswer.citations(in: a.text)
            await MainActor.run { self?.summaries[kind.rawValue] = (a.text, pages) }
            return (a.text, pages)
        }
    }
    func extract(_ kind: ExtractKind) {
        run(kind.title) { [language] engine, doc, _ in
            guard let doc else { throw AIError.noText }
            let lines = try await AITasks.extract(kind, from: doc, engine: engine, language: language)
            let text = lines.isEmpty ? L("None found.") : lines.map { "• " + $0 }.joined(separator: "\n")
            return (text, AIAnswer.citations(in: lines.joined(separator: " ")))
        }
    }
    func quiz() {
        run(L("Quiz Me")) { [language] engine, doc, _ in
            guard let doc else { throw AIError.noText }
            let q = try await AITasks.quiz(doc, engine: engine, language: language)
            guard !q.isEmpty else { return (L("No questions could be made from this document."), []) }
            await MainActor.run { [weak self] in
                guard let self, let i = self.messages.indices.last, self.messages[i].role == .assistant else { return }
                self.messages[i].quiz = q
            }
            return (String(format: L("%d questions. Think of your answer, then reveal it."), q.count), [])
        }
    }
    func reveal(_ q: AITasks.QuizQuestion) { revealed.insert(q.question) }
    func revealAll(_ q: [AITasks.QuizQuestion]) { q.forEach { revealed.insert($0.question) } }

    /// A summary of the comments' text (item 37).
    func summariseComments() {
        guard let wc else { return }
        let notes = wc.comments.all.filter { !$0.contents.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && $0.kind != .redact && $0.subject != Self.keyPointSubject }
        guard !notes.isEmpty else { notice(L("There are no comments with text to summarise.")); return }
        var byPage: [Int: [String]] = [:]
        for n in notes { byPage[n.page + 1, default: []].append((n.author.isEmpty ? "" : n.author + ": ") + n.contents) }
        let doc = AIDocument(title: L("Comments"), pages: byPage.keys.sorted().map { .init(number: $0, text: byPage[$0]!.joined(separator: "\n")) })
        run(L("Summarise Comments")) { [language] engine, _, partial in
            let a = try await AITasks.run(prompt: "Summarise these review comments: the main points raised, grouped by theme, with their pages.", on: doc, engine: engine, language: language, partial: partial)
            return (a.text, a.citedPages)
        }
    }

    /// A summary of the selected text only.
    func summariseSelection() {
        let sel = selectionText
        guard !sel.isEmpty else { notice(L("Select some text in the document first.")); return }
        let page = (wc?.viewer.pdfView.currentSelection?.pages.first).flatMap { wc?.viewer.pdfView.document?.index(for: $0) }.map { $0 + 1 } ?? 1
        let doc = AIDocument(title: L("Selection"), pages: [.init(number: page, text: sel)])
        run(String(format: L("Summarise “%@”"), String(sel.prefix(80)))) { [language] engine, _, partial in
            let a = try await AITasks.summarise(doc, kind: .brief, engine: engine, language: language, partial: partial)
            return (a.text, [])
        }
    }
    func markRight(_ q: AITasks.QuizQuestion) { if right.contains(q.question) { right.remove(q.question) } else { right.insert(q.question) } }

    /// A saved prompt run on the document (T-A2.92).
    func runCustom(_ p: AICustomPrompt) {
        run(p.name) { [language] engine, doc, partial in
            guard let doc else { throw AIError.noText }
            let a = try await AITasks.run(prompt: p.prompt, on: doc, engine: engine, language: language, partial: partial)
            return (a.text, a.citedPages)
        }
    }
    func suggest() {
        guard availability.isAvailable, let engine = AppModel.shared.aiEngine, let doc = document(), doc.hasText else { return }
        Task { @MainActor [weak self, language] in
            self?.suggestions = (try? await AITasks.suggestQuestions(doc, engine: engine, language: language)) ?? []
        }
    }

    // MARK: the selection

    var selectionText: String { wc?.viewer.pdfView.currentSelection?.string?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "" }

    func explainSelection() {
        let sel = selectionText
        guard !sel.isEmpty else { notice(L("Select some text in the document first.")); return }
        let pageText = wc?.viewer.pdfView.currentSelection?.pages.first?.string ?? ""
        run(String(format: L("Explain “%@”"), String(sel.prefix(80)))) { [language] engine, _, _ in
            (try await AITasks.explain(sel, pageText: pageText, engine: engine, language: language), [])
        }
    }
    func rewriteSelection(_ style: RewriteStyle) {
        let sel = selectionText
        guard !sel.isEmpty else { notice(L("Select some text in the document first.")); return }
        run(style.title + ": “" + String(sel.prefix(80)) + "”") { [language] engine, _, _ in
            (try await AITasks.rewrite(sel, style: style, engine: engine, language: language), [])
        }
    }

    // MARK: commands from requests (T-A15.79, T-A2.115, T-A9.158, T-A12.35)

    /// Shows what the request will do; commands that only look or open a dialog run at once, direct changes wait for
    /// Do It (or ask in an alert when the setting says so).
    func offer(_ c: AITools.Command) {
        let direct: Set<AITools.Command.ID> = [.rotatePages, .deletePages, .insertBlankPage]
        if direct.contains(c.id) && !settings.allowChanges {
            notice(L("The assistant isn’t allowed to change documents. Turn this on in Settings › AI, or use the menu command.")); return
        }
        if direct.contains(c.id) && (settings.confirmChanges || c.id == .deletePages) {
            guard gateway.alert(L("Make this change?"), c.summary, buttons: [L("Do It"), L("Cancel")], style: .informational, suppressionID: nil, window: wc?.window) == 0 else {
                notice(L("Nothing was changed.")); return
            }
        }
        perform(c)
    }

    func perform(_ c: AITools.Command) {
        guard let wc, let d = wc.pdfDoc else { return }
        let count = wc.viewer.pdfView.document?.pageCount ?? 0
        let current = wc.viewer.currentPageIndex
        func pages() -> [Int]? {
            guard !c.pages.isEmpty else { return nil }
            return try? PageSelection.evaluate(c.pages, pageCount: count, current: current)
        }
        if !c.pages.isEmpty && (pages() ?? []).isEmpty { notice(String(format: L("The document has no page %@."), c.pages)); return }
        switch c.id {
        case .goToPage: if let p = pages()?.first { wc.viewer.go(toPage: p) }
        case .zoom:
            if let v = Double(c.value), v >= 10, v <= 1600 { wc.viewer.pdfView.autoScales = false; wc.viewer.pdfView.scaleFactor = v / 100 }
        case .rotatePages: d.rotate(pages() ?? Array(0..<count), by: c.value == "270" ? -90 : (Int(c.value) ?? 90))
        case .deletePages: wc.deletePages(pages() ?? [current])
        case .insertBlankPage: d.insertBlank(count: 1, size: nil, at: (pages()?.first).map { $0 + 1 } ?? count)
        case .extractPages:
            if let p = pages(), let data = try? d.extractData(p), let f = try? PDFFile(data: data) { _ = ScanImport.openAsNewDocument(f) }
        case .compress: wc.reduceFileSize(nil)
        case .makeSearchable: wc.makeSearchable(nil)
        case .protect: wc.changeProtection(nil)
        case .export:
            let f: ExportFormat = ["Excel": .excel, "PowerPoint": .powerPoint, "Text": .text, "Images": .images, "HTML": .html][c.value] ?? .word
            wc.exportDocument(f)
        case .find: if !c.value.isEmpty { wc.find(c.value) }
        case .summarise: summarise(.brief); return
        case .print: d.printDocument(nil)
        case .slideshow: wc.startSlideshow(nil)
        case .addPageNumbers: wc.addPageNumbers(nil)
        case .addWatermark: wc.addWatermark(nil)
        case .merge: (NSApp.delegate as? AppDelegate)?.runTool("merge")
        case .split: (NSApp.delegate as? AppDelegate)?.runTool("split")
        }
        notice(L("Done:") + " " + c.summary)
    }

    func goTo(page: Int) { wc?.viewer.go(toPage: page - 1) }
    func copy(_ m: Message) { gateway.copy(string: m.text) }

    /// For the self-test: lets queued work finish.
    func waitUntilIdle(timeout: TimeInterval = 10) {
        let end = Date().addingTimeInterval(timeout)
        while busy && Date() < end { RunLoop.current.run(until: Date().addingTimeInterval(0.01)) }
        RunLoop.current.run(until: Date().addingTimeInterval(0.02))
    }

    /// System Settings › Apple Intelligence & Siri.
    static func openIntelligenceSettings() {
        if let u = URL(string: "x-apple.systempreferences:com.apple.Siri-Settings.extension") { AppModel.shared.gateway.open(u) }
    }
}

/// The panel.
struct AIAssistantView: View {
    @ObservedObject var model: AIAssistantModel
    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            if !model.availability.isAvailable {
                VStack(spacing: 10) {
                    Image(systemName: "sparkles").font(.largeTitle).foregroundColor(.secondary)
                    Text(model.availability.message).multilineTextAlignment(.center)
                    if model.availability == .appleIntelligenceOff {
                        Button(L("Open System Settings")) { AIAssistantModel.openIntelligenceSettings() }
                    }
                }.padding().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 10) {
                            if model.messages.isEmpty { intro }
                            ForEach(model.messages) { m in bubble(m).id(m.id) }
                        }.padding(10)
                    }
                    .onChange(of: model.messages.last?.text) { _, _ in if let id = model.messages.last?.id { proxy.scrollTo(id, anchor: .bottom) } }
                }
                Divider()
                inputBar
            }
        }
        .frame(minWidth: 320, minHeight: 360)
    }

    var header: some View {
        HStack(spacing: 6) {
            Menu(L("Summarise")) { ForEach(SummaryKind.allCases, id: \.self) { k in Button(k.title) { model.summarise(k) } } }.frame(width: 110)
            Menu(L("Find")) {
                ForEach(ExtractKind.allCases, id: \.self) { k in Button(k.title) { model.extract(k) } }
                Divider()
                Button(L("Quiz Me")) { model.quiz() }
                Divider()
                Button(L("Highlight Key Sentences")) { model.highlightKeySentences() }
                Button(L("Suggest Bookmarks")) { model.suggestBookmarks() }
                if !AppModel.shared.settings.settings.ai.customPrompts.isEmpty {
                    Divider()
                    ForEach(AppModel.shared.settings.settings.ai.customPrompts) { p in Button(p.name) { model.runCustom(p) }.help(p.description) }
                }
            }.frame(width: 70)
            Menu(L("Selection")) {
                Button(L("Explain")) { model.explainSelection() }
                if AITranslateModel.available { Button(L("Translate…")) { model.wc?.showTranslate(nil) } }
                Divider()
                ForEach(RewriteStyle.allCases, id: \.self) { s in Button(s.title) { model.rewriteSelection(s) } }
            }.frame(width: 90)
            Spacer()
            Button { model.newChat() } label: { Image(systemName: "square.and.pencil") }.help(L("New Chat")).buttonStyle(.borderless)
            Menu {
                Button(L("Summarise Comments")) { model.summariseComments() }
                Divider()
                Button(L("Copy Chat")) { model.copyChat() }.disabled(model.messages.isEmpty)
                Button(L("Export Chat as Text…")) { model.exportChat() }.disabled(model.messages.isEmpty)
                Button(L("Clear Chat…")) { model.clearChat() }.disabled(model.messages.isEmpty)
            } label: { Image(systemName: "ellipsis.circle") }.menuStyle(.borderlessButton).frame(width: 34).help(L("More"))
        }
        .disabled(!model.availability.isAvailable)
        .padding(8)
    }

    var intro: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(L("Ask about this document, or ask the app to do something (“rotate pages 2–4”, “convert to Word”).")).foregroundColor(.secondary)
            HStack {
                Button(L("Summarise")) { model.summarise(.brief) }
                Button(L("Main Points")) { model.summarise(.keyPoints) }
                Button(L("Explain Simply")) { model.summarise(.simple) }
            }.controlSize(.small)
            Text(L("Runs on this Mac. Nothing is uploaded. The assistant reads the text of the pages, not pictures or drawings.")).font(.caption).foregroundColor(.secondary)
            ForEach(model.suggestions, id: \.self) { q in
                Button(q) { model.input = q; model.send() }.buttonStyle(.link)
            }
        }
        .onAppear { if model.suggestions.isEmpty { model.suggest() } }
    }

    @ViewBuilder func bubble(_ m: AIAssistantModel.Message) -> some View {
        switch m.role {
        case .user:
            HStack { Spacer(minLength: 40); Text(m.text).padding(8).background(RoundedRectangle(cornerRadius: 8).fill(Color.accentColor.opacity(0.18))).textSelection(.enabled) }
        case .assistant:
            VStack(alignment: .leading, spacing: 4) {
                Text(m.text.isEmpty ? "…" : m.text).textSelection(.enabled)
                if !m.quiz.isEmpty { quizView(m.quiz) }
                actionRow(m)
                HStack(spacing: 6) {
                    ForEach(m.pages.prefix(8), id: \.self) { p in Button(String(format: L("p. %d"), p)) { model.goTo(page: p) }.buttonStyle(.link).font(.caption) }
                    Spacer()
                    if !m.text.isEmpty { Button { model.copy(m) } label: { Image(systemName: "doc.on.doc") }.buttonStyle(.borderless).help(L("Copy")) }
                }
            }
            .padding(8).background(RoundedRectangle(cornerRadius: 8).fill(Color.secondary.opacity(0.1)))
        case .notice:
            HStack(alignment: .top) {
                Image(systemName: "info.circle").foregroundColor(.secondary)
                VStack(alignment: .leading, spacing: 4) {
                    Text(m.text).font(.callout).foregroundColor(.secondary)
                    if let c = m.command { Button(c.summary) { model.perform(c) }.buttonStyle(.link) }
                    actionRow(m)
                }
            }
        }
    }

    @ViewBuilder func actionRow(_ m: AIAssistantModel.Message) -> some View {
        if !m.actions.isEmpty {
            HStack { ForEach(m.actions) { a in Button(a.title) { model.perform(a) }.controlSize(.small) } }
        }
    }

    /// Quiz cards: the answer is hidden until revealed; ticking the ones answered right keeps a score (W2).
    func quizView(_ q: [AITasks.QuizQuestion]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(q.enumerated()), id: \.offset) { n, item in
                VStack(alignment: .leading, spacing: 3) {
                    Text("\(n + 1). " + item.question).fontWeight(.medium)
                    if model.revealed.contains(item.question) {
                        HStack(alignment: .top) {
                            Text(item.answer).foregroundColor(.secondary).textSelection(.enabled)
                            Spacer()
                            if let p = item.page { Button(String(format: L("p. %d"), p)) { model.goTo(page: p) }.buttonStyle(.link).font(.caption) }
                        }
                        Toggle(L("I got it right"), isOn: Binding(get: { model.right.contains(item.question) }, set: { _ in model.markRight(item) })).controlSize(.small)
                    } else {
                        Button(L("Show Answer")) { model.reveal(item) }.controlSize(.small)
                    }
                }
            }
            if q.contains(where: { !model.revealed.contains($0.question) }) { Button(L("Reveal All")) { model.revealAll(q) }.controlSize(.small) }
            let shown = q.filter { model.revealed.contains($0.question) }.count
            if shown > 0 { Text(String(format: L("Score: %d of %d"), q.filter { model.right.contains($0.question) }.count, shown)).font(.caption) }
        }
    }

    var inputBar: some View {
        VStack(alignment: .leading, spacing: 4) {
            if model.busy { HStack { ProgressView().controlSize(.small); Text(model.status).font(.caption); Spacer(); Button(L("Stop"), action: model.stop) } }
            HStack {
                TextField(L("Ask a question or give a command"), text: $model.input, axis: .vertical).lineLimit(1...4)
                    .onSubmit { model.send() }
                Button { model.send() } label: { Image(systemName: "arrow.up.circle.fill").font(.title2) }
                    .buttonStyle(.borderless).disabled(model.input.trimmingCharacters(in: .whitespaces).isEmpty || model.busy)
                    .keyboardShortcut(.return, modifiers: .command)
            }
            Text(L("AI can make mistakes. Check important details.")).font(.caption2).foregroundColor(.secondary)
        }.padding(8)
    }
}

extension DocumentWindowController {
    /// The window's assistant (one per window, kept while it is open).
    var assistant: AIAssistantModel {
        let k = ObjectIdentifier(self)
        if let m = AIAssistantModel.models[k] { return m }
        let m = AIAssistantModel(wc: self)
        AIAssistantModel.models[k] = m
        return m
    }
    /// View › AI Assistant (⌃⌘A).
    @objc func showAIAssistant(_ s: Any?) {
        DocumentPanel.show("ai", for: self, title: L("AI Assistant"), size: NSSize(width: 380, height: 560)) { AIAssistantView(model: assistant) }
    }
    @objc func aiSummarise(_ s: Any?) { showAIAssistant(nil); assistant.summarise(SummaryKind(rawValue: (s as? NSMenuItem)?.representedObject as? String ?? "") ?? .brief) }
    @objc func aiHighlightKeySentences(_ s: Any?) { showAIAssistant(nil); assistant.highlightKeySentences() }
    @objc func aiRemoveKeyHighlights(_ s: Any?) { assistant.removeKeyHighlights() }
    @objc func aiSuggestBookmarks(_ s: Any?) { showAIAssistant(nil); assistant.suggestBookmarks() }
    @objc func aiRedactByDescription(_ s: Any?) { showAIAssistant(nil); assistant.redactByDescription() }
    @objc func aiSplitByMeaning(_ s: Any?) { showAIAssistant(nil); assistant.splitByMeaning() }
    @objc func aiSummariseSelection(_ s: Any?) { showAIAssistant(nil); assistant.summariseSelection() }
    @objc func aiExplainSelection(_ s: Any?) { showAIAssistant(nil); assistant.explainSelection() }
    @objc func aiRewriteSelection(_ s: Any?) {
        showAIAssistant(nil); assistant.rewriteSelection(RewriteStyle(rawValue: (s as? NSMenuItem)?.representedObject as? String ?? "") ?? .proofread)
    }
}

extension AIAssistantModel {
    static var models: [ObjectIdentifier: AIAssistantModel] = [:]
}
