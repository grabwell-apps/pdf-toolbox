import SwiftUI
import AppKit
import PDFKit
import PDFToolboxCore
#if canImport(Translation)
import Translation
#endif

/// Translate (M14, W2): the document, the current page or the selection, with Apple's on-device Translation. The
/// source language is detected unless chosen; the pair is remembered. Results come page by page, each with Copy and
/// Try Again; the whole result can open as a new PDF named "<title> translated to <language>". Language downloads
/// are asked for by macOS itself. Nothing is uploaded.
final class AITranslateModel: ObservableObject {
    enum Scope: String, CaseIterable { case document, page, selection, comments
        var title: String {
            switch self {
            case .document: return L("Whole Document"); case .page: return L("Current Page"); case .selection: return L("Selected Text")
            case .comments: return L("Comments")
            }
        }
    }
    struct Result: Identifiable, Equatable {
        let id = UUID()
        var page: Int           // 1-based; 0 = the selection
        /// The comment translated (Comments scope, T-A8.210).
        var annotation: String?
        var original: String
        var translated = ""
        var error: String?
        var done: Bool { error == nil && !translated.isEmpty }
    }

    weak var wc: DocumentWindowController?
    @Published var from: String       // "" = detect
    @Published var to: String
    @Published var scope: Scope = .document
    @Published var results: [Result] = []
    @Published var busy = false
    @Published var status = ""
    @Published var detected = ""
    /// Set to start the system's translation task in the view (also triggers language downloads when needed).
    @Published var request: AnyHashable?
    var config: Any?
    var queue: [Int] = []          // indexes into results still to translate
    var cancelled = false

    /// The self-test's stand-in for the system translator: (text, source, target) → translation.
    static var testTranslator: ((String, String, String) throws -> String)?

    init(wc: DocumentWindowController?) {
        self.wc = wc
        let s = AppModel.shared.settings.settings.ai
        from = s.translateFrom
        to = s.translateTo.isEmpty ? (Locale.current.language.languageCode?.identifier ?? "en") : s.translateTo
    }

    static var available: Bool {
        if testTranslator != nil { return true }
        if #available(macOS 15, *) { return true }
        return false
    }

    /// Languages offered in the menus (the system's list; a fixed list in the self-test or before it loads).
    @Published var languages: [String] = ["ar", "de", "en", "es", "fr", "hi", "id", "it", "ja", "ko", "nl", "pl", "pt", "ru", "th", "tr", "uk", "vi", "zh-Hans", "zh-Hant"]
    func loadLanguages() {
        guard Self.testTranslator == nil else { return }
        #if canImport(Translation)
        if #available(macOS 15, *) {
            Task { @MainActor [weak self] in
                let l = await LanguageAvailability().supportedLanguages.map { $0.minimalIdentifier }
                if !l.isEmpty { self?.languages = Array(Set(l)).sorted { Self.name($0) < Self.name($1) } }
            }
        }
        #endif
    }
    static func name(_ code: String) -> String { Locale.current.localizedString(forIdentifier: code) ?? code }

    // MARK: running

    func start() {
        guard !busy, let wc else { return }
        var r: [Result] = []
        switch scope {
        case .selection:
            let s = wc.viewer.pdfView.currentSelection?.string?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !s.isEmpty else { status = L("Select some text in the document first."); return }
            r = [Result(page: 0, original: s)]
        case .comments:
            r = wc.comments.all.filter { !$0.contents.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && $0.kind != .redact }
                .map { Result(page: $0.page + 1, annotation: $0.id, original: $0.contents) }
            guard !r.isEmpty else { status = L("There are no comments with text to translate."); return }
        case .page, .document:
            let doc = wc.assistant.document()
            let cur = wc.viewer.currentPageIndex + 1
            r = (doc?.pages ?? []).filter { scope == .document || $0.number == cur }.map { Result(page: $0.number, original: $0.text) }
        }
        let withText = r.filter { !$0.original.isEmpty }
        guard !withText.isEmpty else { status = AIError.noText.description; return }
        results = r.map { var x = $0; if x.original.isEmpty { x.error = L("This page has no text.") }; return x }
        queue = results.indices.filter { !results[$0].original.isEmpty }
        let src = from.isEmpty ? (AITranslate.detectLanguage(withText.map(\.original).joined(separator: "\n")) ?? "") : from
        detected = from.isEmpty ? src : ""
        if src.isEmpty { status = L("The document’s language couldn’t be told. Choose it under From."); results = []; return }
        if src.prefix(2) == to.prefix(2) { status = L("The text is already in that language."); results = []; return }
        remember()
        begin(source: src)
    }

    /// Tries one failed page again.
    func retry(_ id: UUID) {
        guard !busy, let i = results.firstIndex(where: { $0.id == id }) else { return }
        results[i].error = nil; results[i].translated = ""
        queue = [i]
        let src = from.isEmpty ? (AITranslate.detectLanguage(results[i].original) ?? detected) : from
        begin(source: src)
    }

    private var source = ""
    private func begin(source: String) {
        self.source = source
        busy = true; cancelled = false
        status = L("Translating…")
        if let t = Self.testTranslator {
            for i in queue where !cancelled { translateOne(i) { try t($0, source, self.to) } }
            finish(); return
        }
        // The view's translation task picks this up and calls `run(session:)`.
        #if canImport(Translation)
        if #available(macOS 15, *) { makeConfiguration() }
        #endif
        request = AnyHashable(UUID())
    }

    private func translateOne(_ i: Int, _ f: (String) throws -> String) {
        var out: [String] = []
        do {
            for piece in AITranslate.pieces(results[i].original) { out.append(try f(piece)) }
            results[i].translated = out.joined(separator: "\n\n")
        } catch { results[i].error = Self.describe(error) }
    }

    #if canImport(Translation)
    @available(macOS 15, *)
    @MainActor func run(session: TranslationSession) async {
        let all = queue
        for (n, i) in all.enumerated() {
            if cancelled { break }
            status = all.count > 1 ? String(format: L("Translating page %d of %d…"), n + 1, all.count) : L("Translating…")
            var out: [String] = []
            do {
                for piece in AITranslate.pieces(results[i].original) {
                    try Task.checkCancellation()
                    out.append(try await session.translate(piece).targetText)
                }
                results[i].translated = out.joined(separator: "\n\n")
            } catch { results[i].error = Self.describe(error) }
        }
        finish()
    }
    @available(macOS 15, *)
    var configuration: TranslationSession.Configuration? { config as? TranslationSession.Configuration }
    @available(macOS 15, *)
    func makeConfiguration() {
        let s = Locale.Language(identifier: source), t = Locale.Language(identifier: to)
        if var c = configuration, c.source == s, c.target == t { c.invalidate(); config = c }
        else { config = TranslationSession.Configuration(source: s, target: t) }
    }
    #endif

    private func finish() {
        busy = false; request = nil; queue = []
        let failed = results.filter { $0.error != nil && !$0.original.isEmpty }.count
        status = cancelled ? L("Stopped.") : failed > 0 ? String(format: L("%d pages couldn’t be translated."), failed) : L("Done.")
    }
    func stop() { cancelled = true; if Self.testTranslator == nil && busy { finish() } }

    static func describe(_ e: Error) -> String {
        if e is CancellationError { return L("Stopped.") }
        let s = e.localizedDescription
        return s.isEmpty ? L("This page couldn’t be translated.") : s
    }

    func remember() {
        let s = AppModel.shared.settings.settings
        guard s.ai.translateFrom != from || s.ai.translateTo != to else { return }
        let (f, t) = (from, to)
        AppModel.shared.settings.update { $0.ai.translateFrom = f; $0.ai.translateTo = t }
    }

    // MARK: results

    var translatedText: String {
        results.filter(\.done).map { results.count > 1 ? String(format: L("Page %d"), $0.page) + "\n" + $0.translated : $0.translated }.joined(separator: "\n\n")
    }
    /// Comments scope: puts the translations into the comments (one undoable change).
    @discardableResult func applyToComments() -> Int {
        guard let c = wc?.comments else { return 0 }
        var changed: [Annotation] = []
        for r in results where r.done {
            guard let id = r.annotation, var a = c.all.first(where: { $0.id == id }) else { continue }
            a.contents = r.translated; a.richText = nil; a.needsAppearance = true
            changed.append(a)
        }
        guard !changed.isEmpty, c.commit(String(format: L("Translate %d Comments"), changed.count), upserts: changed) else { return 0 }
        status = String(format: L("%d comments translated."), changed.count)
        return changed.count
    }
    func copyAll() { AppModel.shared.gateway.copy(string: translatedText) }
    func copy(_ r: Result) { AppModel.shared.gateway.copy(string: r.translated) }

    /// The translation as a new untitled PDF, one page per translated page.
    @discardableResult func openAsNewPDF() -> PDFFileDocument? {
        let done = results.filter(\.done)
        guard !done.isEmpty else { return nil }
        let title = String(format: L("%@ translated to %@"), wc?.pdfDoc?.displayName ?? L("Document"), Self.name(to))
        let html = AITranslate.html(title: title, language: to, pages: done.map { (max(1, $0.page), $0.translated) }, rightToLeft: AITranslate.isRightToLeft(to))
        guard let data = try? PDFCreate.html(html, info: DocumentInfo(title: title)), let f = try? PDFFile(data: data) else {
            status = L("The new PDF couldn’t be made."); return nil
        }
        let d = ScanImport.openAsNewDocument(f)
        d?.displayName = title
        return d
    }
}

struct AITranslateView: View {
    @ObservedObject var model: AITranslateModel
    var body: some View {
        let content = VStack(alignment: .leading, spacing: 8) {
            HStack {
                Picker(L("From"), selection: $model.from) {
                    Text(model.detected.isEmpty ? L("Detect Language") : String(format: L("Detect (%@)"), AITranslateModel.name(model.detected))).tag("")
                    Divider()
                    ForEach(model.languages, id: \.self) { Text(AITranslateModel.name($0)).tag($0) }
                }
                Button { let f = model.from; if !f.isEmpty { model.from = model.to; model.to = f } } label: { Image(systemName: "arrow.left.arrow.right") }
                    .buttonStyle(.borderless).disabled(model.from.isEmpty).help(L("Swap Languages"))
                Picker(L("To"), selection: $model.to) { ForEach(model.languages, id: \.self) { Text(AITranslateModel.name($0)).tag($0) } }
            }
            HStack {
                Picker(L("Translate"), selection: $model.scope) { ForEach(AITranslateModel.Scope.allCases, id: \.self) { Text($0.title).tag($0) } }.frame(maxWidth: 260)
                Spacer()
                if model.busy { Button(L("Stop"), action: model.stop) } else { Button(L("Translate"), action: model.start).keyboardShortcut(.defaultAction) }
            }
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(model.results) { r in
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                if r.page > 0 { Button(String(format: L("Page %d"), r.page)) { model.wc?.viewer.go(toPage: r.page - 1) }.buttonStyle(.link) }
                                Spacer()
                                if r.done { Button { model.copy(r) } label: { Image(systemName: "doc.on.doc") }.buttonStyle(.borderless).help(L("Copy")) }
                            }
                            if let e = r.error {
                                HStack { Image(systemName: "exclamationmark.triangle").foregroundColor(.orange); Text(e).foregroundColor(.secondary)
                                    if !r.original.isEmpty { Button(L("Try Again")) { model.retry(r.id) }.disabled(model.busy) } }
                            } else {
                                if r.annotation != nil { Text(r.original).font(.caption).foregroundColor(.secondary).lineLimit(2) }
                                Text(r.translated.isEmpty ? "…" : r.translated).textSelection(.enabled)
                                    .environment(\.layoutDirection, AITranslate.isRightToLeft(model.to) ? .rightToLeft : .leftToRight)
                            }
                        }
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
            Divider()
            HStack {
                if model.busy { ProgressView().controlSize(.small) }
                Text(model.status).font(.caption).foregroundColor(.secondary)
                Spacer()
                Button(L("Copy All"), action: model.copyAll).disabled(!model.results.contains(where: \.done))
                if model.results.first?.annotation != nil {
                    Button(L("Apply to Comments")) { model.applyToComments() }.disabled(model.busy || !model.results.contains(where: \.done))
                } else {
                    Button(L("Open as New PDF")) { model.openAsNewPDF() }.disabled(model.busy || !model.results.contains(where: \.done))
                }
            }
            Text(L("Translated on this Mac by Apple’s Translation. macOS may ask to download a language the first time.")).font(.caption2).foregroundColor(.secondary)
        }
        .padding(12)
        .frame(minWidth: 440, minHeight: 380)
        .onAppear { model.loadLanguages() }
        #if canImport(Translation)
        if #available(macOS 15, *) {
            content.translationTask(model.configuration) { session in await model.run(session: session) }
        } else { content }
        #else
        content
        #endif
    }
}

extension DocumentWindowController {
    var translator: AITranslateModel {
        let k = ObjectIdentifier(self)
        if let m = AITranslateModel.models[k] { return m }
        let m = AITranslateModel(wc: self)
        AITranslateModel.models[k] = m
        return m
    }
    /// Tools › AI › Translate… (⌃⌘T).
    @objc func showTranslate(_ s: Any?) {
        guard AITranslateModel.available else { return }
        let m = translator
        if let sel = viewer.pdfView.currentSelection?.string, !sel.trimmingCharacters(in: .whitespaces).isEmpty, sel.count < 4000 { m.scope = .selection }
        DocumentPanel.show("translate", for: self, title: L("Translate"), size: NSSize(width: 480, height: 520)) { AITranslateView(model: m) }
    }
}

extension AITranslateModel {
    static var models: [ObjectIdentifier: AITranslateModel] = [:]
}
