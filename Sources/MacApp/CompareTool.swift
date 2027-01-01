import AppKit
import SwiftUI
import PDFKit
import UniformTypeIdentifiers
import PDFToolboxCore

// MARK: one side

/// One side of a comparison: a file, an open document or an earlier saved version, and its page range (T-A13.1,
/// T-A13.2, T-A13.23).
final class CompareSide: ObservableObject {
    @Published private(set) var name = ""
    @Published private(set) var url: URL?
    @Published var range = ""
    @Published private(set) var revisions: [DocumentRevisions.Revision] = []
    /// Index into `revisions` (the last one is the file as it is now).
    @Published var revision = 0 { didSet { refreshPreview() } }
    @Published private(set) var preview: NSImage?
    @Published private(set) var pageCount = 0
    /// Made from another kind of file (Word, a picture…) before comparing (T-A13.20).
    @Published private(set) var converted = false
    private(set) var bytes: [UInt8] = []
    private(set) var password: String?

    var isEmpty: Bool { bytes.isEmpty }
    var data: Data? {
        guard !bytes.isEmpty else { return nil }
        guard revisions.count > 1, revision < revisions.count else { return Data(bytes) }
        return DocumentRevisions.data(bytes, revisions[revision])
    }
    var isCurrentVersion: Bool { revisions.isEmpty || revision >= revisions.count - 1 }
    var displayName: String {
        guard !isCurrentVersion else { return name }
        return String(format: L("%@ (version %d of %d)"), name, revision + 1, revisions.count)
    }
    func file() -> PDFFile? {
        guard let d = data, let f = try? PDFFile(data: d) else { return nil }
        if f.needsPassword, let pw = password { f.authenticate(password: pw) }
        return f
    }
    func document() -> PDFDocument? {
        guard let d = data, let doc = PDFDocument(data: d) else { return nil }
        if doc.isLocked, let pw = password { doc.unlock(withPassword: pw) }
        return doc
    }
    func pages() throws -> [Int]? {
        let t = range.trimmingCharacters(in: .whitespaces)
        return t.isEmpty ? nil : try PageSelection.evaluate(t, pageCount: pageCount)
    }

    func set(bytes: [UInt8], name: String, url: URL?, password: String?, converted: Bool = false) {
        self.bytes = bytes; self.name = name; self.url = url; self.password = password; self.converted = converted
        revisions = DocumentRevisions.list(bytes)
        revision = max(0, revisions.count - 1)
        pageCount = file()?.pageCount ?? 0
        refreshPreview()
    }
    func clear() {
        bytes = []; name = ""; url = nil; password = nil; revisions = []; revision = 0; preview = nil; pageCount = 0; converted = false; range = ""
    }
    func take(from o: CompareSide) {
        bytes = o.bytes; name = o.name; url = o.url; password = o.password; converted = o.converted
        revisions = o.revisions; revision = o.revision; range = o.range; pageCount = o.pageCount; preview = o.preview
    }
    private func refreshPreview() {
        guard !AppModel.shared.isSelfTest else { return }
        preview = document()?.page(at: 0)?.thumbnail(of: NSSize(width: 120, height: 160), for: .cropBox)
    }
}

// MARK: model

/// The Compare window (M11): pick two versions, compare, look at and save the differences.
final class CompareModel: ObservableObject {
    enum Screen { case setup, results }
    /// Groups the differences list can show or hide (T-A13.17).
    enum Filter: String, CaseIterable, Codable {
        case text, formatting, pictures, comments, pages, appearance, headersFooters
        var title: String {
            switch self {
            case .text: L("Text")
            case .formatting: L("Formatting")
            case .pictures: L("Pictures")
            case .comments: L("Comments")
            case .pages: L("Whole pages")
            case .appearance: L("How pages look")
            case .headersFooters: L("Headers and footers")
            }
        }
    }
    enum Step: Int { case first, previous, next, last }

    let old = CompareSide(), new = CompareSide()
    @Published var settings: CompareSettings
    @Published var screen = Screen.setup
    @Published private(set) var running = false
    @Published var status = ""
    @Published var error = ""
    @Published private(set) var result: DocumentCompare.Result?
    /// Differences the user dismissed (T-A13.40).
    @Published var ignored = Set<Int>()
    @Published var hidden = Set<Filter>()
    @Published var search = ""
    @Published var selected: Int? { didSet { if let s = selected, s != oldValue, let c = result?.changes.first(where: { $0.id == s }) { onShow?(c) } } }
    @Published var showSummary = true
    /// Overlay layout: which page pair is shown.
    @Published var overlayPair = 0
    @Published var overlayColours = false
    private(set) var oldDoc: PDFDocument?, newDoc: PDFDocument?
    private(set) var oldData: Data?, newData: Data?
    private(set) var oldPassword: String?, newPassword: String?
    private var cancelled = false
    /// The page views scroll to a change when it is chosen.
    var onShow: ((DocumentCompare.Change) -> Void)?
    /// The page views redraw their marks.
    var onMarksChanged: (() -> Void)?
    var gateway: SystemGateway { AppModel.shared.gateway }

    init() {
        settings = AppModel.shared.settings.settings.compare
        // The last files, when they are still there (T-A13.1).
        for (side, path, range) in [(old, settings.lastOld, settings.oldRange), (new, settings.lastNew, settings.newRange)] where !path.isEmpty {
            let u = URL(fileURLWithPath: path)
            if FileManager.default.fileExists(atPath: path), let d = try? Data(contentsOf: u), let f = try? PDFFile(data: d), !f.needsPassword {
                side.set(bytes: Array(d), name: u.lastPathComponent, url: u, password: nil); side.range = range
            }
        }
    }

    // MARK: choosing

    static var openDocuments: [PDFFileDocument] { NSDocumentController.shared.documents.compactMap { $0 as? PDFFileDocument }.filter { $0.currentData != nil } }

    /// The open documents fill the sides when nothing is chosen: the front one is the old version, and with exactly
    /// two open, the other is the new one.
    func prefillFromOpenDocuments(front: PDFFileDocument?) {
        let docs = Self.openDocuments
        if let f = front, old.isEmpty { load(old, document: f) }
        if new.isEmpty, docs.count == 2, let other = docs.first(where: { $0 !== front }) { load(new, document: other) }
    }

    func choose(_ side: CompareSide) {
        let types: [UTType] = [.pdf, .image, .plainText, .rtf, .html] + OfficeConvert.supportedExtensions.compactMap { UTType(filenameExtension: $0) }
        guard let u = gateway.chooseItems(folders: false, types: types, multiple: false)?.first else { return }
        _ = load(side, url: u)
    }

    /// Reads a file into a side; other kinds of file are made into a PDF first (T-A13.20). Protected files need their
    /// password, and a file whose permissions don't let its text be read needs the owner password (T-A13.4).
    @discardableResult
    func load(_ side: CompareSide, url: URL) -> Bool {
        error = ""
        let name = url.lastPathComponent
        guard let data = try? Data(contentsOf: url) else { error = String(format: L("“%@” can’t be read."), name); return false }
        if (try? PDFFile(data: data)) == nil, url.pathExtension.lowercased() != "pdf" {
            var o = PDFCreate.ConvertOptions(); o.officeHost = gateway
            do {
                guard let made = try PDFCreate.convert(name: name, data: data, options: o).first else { throw PageToolError.noPages }
                side.set(bytes: Array(made.data), name: name, url: url, password: nil, converted: true)
                return true
            } catch {
                self.error = String(format: L("“%@” couldn’t be made into a PDF to compare: %@"), name, error.localizedDescription); return false
            }
        }
        guard let f = try? PDFFile(data: data) else { error = String(format: L("“%@” isn’t a PDF that can be read."), name); return false }
        guard let pw = unlock(f, name: name) else { return false }
        side.set(bytes: Array(data), name: name, url: url, password: pw.isEmpty ? nil : pw)
        return true
    }

    func load(_ side: CompareSide, document d: PDFFileDocument) {
        error = ""
        guard let data = d.currentData, let f = try? PDFFile(data: data) else { return }
        if f.needsPassword, let pw = d.password { f.authenticate(password: pw) }
        guard let pw = unlock(f, name: d.displayName, known: d.password) else { return }
        side.set(bytes: Array(data), name: d.displayName, url: d.fileURL, password: pw.isEmpty ? nil : pw)
    }

    func load(_ side: CompareSide, data: Data, name: String, password: String? = nil) {
        side.set(bytes: Array(data), name: name, url: nil, password: password)
    }

    /// The password the file needs ("" for none), or nil when it can't be used.
    private func unlock(_ f: PDFFile, name: String, known: String? = nil) -> String? {
        var pw = known ?? ""
        if f.needsPassword {
            var detail = String(format: L("“%@” is protected with a password. Type it to compare the file."), name)
            var ok = false
            for _ in 0..<3 {
                guard let typed = gateway.ask(L("Password Required"), detail, placeholder: L("Password"), secure: true, initial: "", okTitle: L("Open")) else { return nil }
                if f.authenticate(password: typed) { pw = typed; ok = true; break }
                detail = L("That password isn’t right. Try again.")
            }
            guard ok else { return nil }
        }
        if let sec = f.security, !sec.isOwner, !sec.canCopy {
            let detail = String(format: L("The security settings of “%@” don’t allow its text to be read, so it can’t be compared. Type the owner password to compare it."), name)
            guard let typed = gateway.ask(L("Owner Password Required"), detail, placeholder: L("Owner password"), secure: true, initial: "", okTitle: L("Compare")),
                  f.authenticate(password: typed), f.security?.isOwner == true else {
                error = String(format: L("The security settings of “%@” don’t allow it to be compared."), name)
                return nil
            }
            pw = typed
        }
        return pw
    }

    /// Exchanges the two sides; after a result it asks to compare again.
    func swap() {
        guard !running else { return }
        if result != nil, screen == .results {
            let a = gateway.alert(L("Swap and compare again?"), L("The old and new versions change places and the comparison runs again."),
                                  buttons: [L("Swap and Compare"), L("Cancel")])
            guard a == 0 else { return }
        }
        let t = CompareSide(); t.take(from: old); old.take(from: new); new.take(from: t)
        objectWillChange.send()
        if screen == .results { run() }
    }

    func loadRecent(_ p: CompareSettings.Pair) {
        for (side, path) in [(old, p.old), (new, p.new)] {
            guard FileManager.default.fileExists(atPath: path) else { error = String(format: L("“%@” isn’t there any more."), (path as NSString).lastPathComponent); return }
            load(side, url: URL(fileURLWithPath: path))
        }
    }

    // MARK: running

    /// The checks before a run, in order; nil when it can go ahead.
    func problemBeforeRun() -> String? {
        if running { return L("A comparison is already running.") }
        if old.isEmpty { return L("Choose the old version first.") }
        if new.isEmpty { return L("Choose the new version to compare it with.") }
        if old.data == new.data, old.range == new.range { return L("Both sides are the same document with the same pages. Choose another version, or other pages.") }
        do { _ = try old.pages(); _ = try new.pages() } catch { return error.localizedDescription }
        return nil
    }

    /// Starts the comparison. Synchronous in the self-test; otherwise on a background queue with progress.
    func run() {
        if let p = problemBeforeRun() { error = p; return }
        error = ""
        for side in [old, new] {
            if let f = side.file(), CompareReport.isComparisonResult(f) {
                let a = gateway.alert(String(format: L("“%@” is a comparison result"), side.displayName),
                                      L("It already has differences marked from an earlier comparison. Compare it anyway?"),
                                      buttons: [L("Compare"), L("Cancel")])
                if a != 0 { return }
            }
        }
        let big = [old, new].map { s in (try? s.pages())??.count ?? s.pageCount }.max() ?? 0
        if big >= 250, settings.mode != .text || settings.options.styles {
            let a = gateway.alert(L("Large documents"), String(format: L("A side has %d pages. Comparing them may take a while."), big),
                                  buttons: [L("Compare"), L("Cancel")], suppressionID: "compare-large")
            if a != 0 { return }
        }
        var s = settings
        s.options.oldPages = try? old.pages(); s.options.newPages = try? new.pages()
        s.oldRange = old.range; s.newRange = new.range
        if let a = old.url?.path, let b = new.url?.path { s.remember(old: a, new: b) }
        settings = s
        var saved = s; saved.options.oldPages = nil; saved.options.newPages = nil
        AppModel.shared.settings.update { $0.compare = saved }
        let job = Job(old: old.data!, new: new.data!, oldPassword: old.password, newPassword: new.password, settings: s,
                      engine: s.scanText == .fileOnly ? nil : ocrEngine())
        cancelled = false; running = true; status = L("Comparing…")
        if AppModel.shared.isSelfTest { finish(job.run { false }); return }
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let out = job.run { [weak self] in self?.cancelled ?? true }
            DispatchQueue.main.async { self?.finish(out) }
        }
    }

    /// Stops a run; both files stay chosen.
    func stop() { cancelled = true; status = L("Stopping…") }

    private func ocrEngine() -> OCREngine? {
        if let e = AppModel.shared.readTextEngineOverride { return e }
        let langs = AppModel.shared.settings.settings.ocr.options.languages
        return AppModel.shared.ocrLanguages.engine(langs.isEmpty ? ["eng"] : langs, ppi: 300)?.0
    }

    struct Job {
        let old: Data, new: Data
        let oldPassword: String?, newPassword: String?
        let settings: CompareSettings
        let engine: OCREngine?
        enum Outcome { case done(Data, Data, DocumentCompare.Result, String?), stopped, failed(String) }

        func run(stopped: () -> Bool) -> Outcome {
            var a = old, b = new
            var note: String?
            // Text for pages without any (T-A13.27).
            if let engine {
                var o = AppModel.shared.settings.settings.ocr.options
                o.mode = settings.scanText == .always ? .redoAll : .skipText
                o.addTextLayer = true; o.straightenPages = false
                for (i, pw) in [(0, oldPassword), (1, newPassword)] {
                    if stopped() { return .stopped }
                    let d = i == 0 ? a : b
                    guard let f = try? PDFFile(data: d) else { continue }
                    if f.needsPassword, let pw { f.authenticate(password: pw) }
                    if settings.scanText == .automatic, OCRProcessor.pagesWithText(d, password: pw).count == f.pageCount { continue }
                    if let made = try? OCRProcessor.makeSearchable(f, data: d, password: pw, options: o, engine: engine, producer: AppInfo.producer, progress: { _, _ in !stopped() }) {
                        if i == 0 { a = made.data } else { b = made.data }
                    } else { note = L("Text couldn’t be recognised on some pages.") }
                }
            } else if settings.scanText != .fileOnly { note = L("Text recognition isn’t available for the chosen languages.") }
            if stopped() { return .stopped }
            guard let da = PDFDocument(data: a), let db = PDFDocument(data: b) else { return .failed(L("A document couldn’t be opened.")) }
            if da.isLocked, let pw = oldPassword { da.unlock(withPassword: pw) }
            if db.isLocked, let pw = newPassword { db.unlock(withPassword: pw) }
            let fa = try? PDFFile(data: a), fb = try? PDFFile(data: b)
            if let fa, fa.needsPassword, let pw = oldPassword { fa.authenticate(password: pw) }
            if let fb, fb.needsPassword, let pw = newPassword { fb.authenticate(password: pw) }
            var r = DocumentCompare.compare(old: da, new: db, oldFile: fa, newFile: fb, options: settings.options)
            if stopped() { return .stopped }
            if settings.mode == .visual { r.changes.removeAll { ![.pageInserted, .pageDeleted].contains($0.kind) } }
            if settings.mode != .text, let ga = PageRender.document(a, password: oldPassword), let gb = PageRender.document(b, password: newPassword) {
                VisualCompare.add(VisualCompare.compare(old: ga, new: gb, pairs: r.pagePairs, settings: settings.visualInForce), to: &r)
            }
            if stopped() { return .stopped }
            return .done(a, b, r, note)
        }
    }

    private func finish(_ out: Job.Outcome) {
        running = false
        switch out {
        case .stopped:
            status = L("The comparison was stopped. Nothing was made.")
        case .failed(let why):
            status = ""; error = why
        case .done(let a, let b, let r, let note):
            oldData = a; newData = b; oldPassword = old.password; newPassword = new.password
            oldDoc = PDFDocument(data: a); newDoc = PDFDocument(data: b)
            if let p = oldPassword { oldDoc?.unlock(withPassword: p) }
            if let p = newPassword { newDoc?.unlock(withPassword: p) }
            result = r; ignored = []; selected = nil; overlayPair = 0
            hidden = Set(settings.hiddenFilters.compactMap(Filter.init(rawValue:)))
            status = r.isEmpty ? L("No differences were found.") : String(format: L("%d differences"), r.changes.count + r.documentDifferences.count)
            if let note { status += " " + note }
            screen = .results
            onMarksChanged?()
        }
    }

    // MARK: results

    static func filter(for c: DocumentCompare.Change) -> Filter {
        if c.region != .body, [.replaced, .inserted, .deleted, .style].contains(c.kind) { return .headersFooters }
        switch c.kind {
        case .replaced, .inserted, .deleted: return .text
        case .style: return .formatting
        case .picture: return .pictures
        case .comment: return .comments
        case .pageInserted, .pageDeleted: return .pages
        case .appearance: return .appearance
        }
    }

    /// The differences the list shows: not dismissed, not filtered out, matching the search.
    var visible: [DocumentCompare.Change] {
        let q = search.trimmingCharacters(in: .whitespaces).lowercased()
        return (result?.changes ?? []).filter { c in
            !ignored.contains(c.id) && !hidden.contains(Self.filter(for: c))
                && (q.isEmpty || c.summary.lowercased().contains(q) || c.kind.title.lowercased().contains(q))
        }
    }
    /// The result as it stands, for saving and the summary: dismissed differences are left out; kinds only hidden in
    /// the list stay in.
    var shownResult: DocumentCompare.Result? {
        guard var r = result else { return nil }
        r.changes = r.changes.filter { !ignored.contains($0.id) }
        return r
    }
    var position: String {
        let v = visible
        guard !v.isEmpty else { return L("No differences") }
        if let s = selected, let i = v.firstIndex(where: { $0.id == s }) { return String(format: L("%d of %d"), i + 1, v.count) }
        return String(format: L("%d differences"), v.count)
    }

    func go(_ step: Step) {
        let v = visible
        guard !v.isEmpty else { return }
        let i = selected.flatMap { s in v.firstIndex { $0.id == s } }
        let j: Int
        switch step {
        case .first: j = 0
        case .last: j = v.count - 1
        case .next: j = i.map { min(v.count - 1, $0 + 1) } ?? 0
        case .previous: j = i.map { max(0, $0 - 1) } ?? v.count - 1
        }
        selected = v[j].id
    }

    func ignore(_ ids: Set<Int>) {
        guard !ids.isEmpty else { return }
        let v = visible
        let next = v.first { !ids.contains($0.id) && $0.id > (selected ?? -1) }
        ignored.formUnion(ids)
        selected = next?.id
        onMarksChanged?()
    }
    func restoreIgnored() { ignored = []; onMarksChanged?() }

    func setHidden(_ f: Filter, _ hide: Bool) {
        if hide { hidden.insert(f) } else { hidden.remove(f) }
        settings.hiddenFilters = hidden.map(\.rawValue).sorted()
        let keep = settings
        AppModel.shared.settings.update { $0.compare.hiddenFilters = keep.hiddenFilters }
        onMarksChanged?()
    }

    func copy(_ c: DocumentCompare.Change) {
        var lines = ["\(c.kind.title): \(c.summary)"]
        if let p = c.oldPage { lines.append(String(format: L("Old: page %d"), p + 1)) }
        if let p = c.newPage { lines.append(String(format: L("New: page %d"), p + 1)) }
        gateway.copy(string: lines.joined(separator: "\n"))
    }

    func summaryLines() -> [String] {
        guard let r = shownResult else { return [] }
        var out = CompareReport.summaryLines(r, oldName: old.displayName, newName: new.displayName)
        if settings.mode == .text, !settings.options.styles { out.append(L("Text only: formatting changes weren’t looked for.")) }
        if !ignored.isEmpty { out.append(String(format: L("%d differences dismissed"), ignored.count)) }
        return out
    }

    /// The page pairs in order, for the overlay.
    var pairs: [(old: Int, new: Int)] { result?.pagePairs ?? [] }

    // MARK: saving

    private func base(_ s: CompareSide) -> String { ((s.name as NSString).deletingPathExtension as String) }

    /// Both versions with the differences marked as comments (T-A13.18). Returns the files written.
    @discardableResult
    func saveAnnotated() -> [URL] {
        guard let r = shownResult, let a = oldData, let b = newData, let fa = try? PDFFile(data: a), let fb = try? PDFFile(data: b) else { return [] }
        if let p = oldPassword, fa.needsPassword { fa.authenticate(password: p) }
        if let p = newPassword, fb.needsPassword { fb.authenticate(password: p) }
        guard let url = gateway.saveLocation(suggestedName: String(format: L("%@ (compared)"), base(new)) + ".pdf", types: [.pdf]) else { return [] }
        do {
            let subject = settings.markupSubject.isEmpty ? "" : settings.markupSubject + " " + Self.dateText(Date())
            let out = try CompareReport.annotated(old: fa, new: fb, result: r, colours: settings.colours,
                                                  author: AppModel.shared.settings.settings.authorName.isEmpty ? NSFullUserName() : AppModel.shared.settings.settings.authorName,
                                                  producer: AppInfo.producer, subject: subject)
            try out.new.write(to: url)
            let oldURL = OCRSettings.freeURL(next: url.deletingLastPathComponent().appendingPathComponent(String(format: L("%@ (compared)"), base(old)) + ".pdf"), ext: "pdf")
            try out.old.write(to: oldURL)
            gateway.afterSaving([url, oldURL], open: false)
            return [url, oldURL]
        } catch { self.error = error.localizedDescription; return [] }
    }

    /// One report document: a summary page, then the pages side by side (T-A13.44).
    @discardableResult
    func saveReport() -> URL? {
        guard let r = shownResult, let a = oldDoc, let b = newDoc else { return nil }
        guard let url = gateway.saveLocation(suggestedName: String(format: L("Compare result %@"), base(new)) + ".pdf", types: [.pdf]) else { return nil }
        let data = CompareReport.sideBySide(old: a, new: b, result: r, oldName: old.displayName, newName: new.displayName, colours: settings.colours)
        do { try data.write(to: url) } catch { self.error = error.localizedDescription; return nil }
        gateway.afterSaving([url], open: true)
        return url
    }

    /// One page per page pair: old in red, new in blue, both in black (T-A13.10).
    @discardableResult
    func saveOverlay() -> URL? {
        guard let a = oldData, let b = newData, let ga = PageRender.document(a, password: oldPassword), let gb = PageRender.document(b, password: newPassword),
              !pairs.isEmpty else { return nil }
        guard let url = gateway.saveLocation(suggestedName: String(format: L("%@ (overlay)"), base(new)) + ".pdf", types: [.pdf]) else { return nil }
        let data = NSMutableData()
        guard let consumer = CGDataConsumer(data: data as CFMutableData), let ctx = CGContext(consumer: consumer, mediaBox: nil, nil) else { return nil }
        for p in pairs {
            guard let img = VisualCompare.overlay(old: ga, new: gb, oldPage: p.old, newPage: p.new, scale: 2),
                  let page = gb.page(at: p.new + 1) else { continue }
            var box = page.getBoxRect(.cropBox); box.origin = .zero
            ctx.beginPage(mediaBox: &box)
            ctx.interpolationQuality = .high
            ctx.draw(img, in: box)
            ctx.endPage()
        }
        ctx.closePDF()
        do { try (data as Data).write(to: url) } catch { self.error = error.localizedDescription; return nil }
        gateway.afterSaving([url], open: true)
        return url
    }

    static func dateText(_ d: Date) -> String {
        let f = DateFormatter(); f.dateStyle = .short; f.timeStyle = .none
        return f.string(from: d)
    }

    // MARK: marks on the pages

    /// The page marks of the visible differences, for one side (old = false).
    func marks(newSide: Bool) -> [(page: Int, rect: CGRect, colour: NSColor, whole: Bool, id: Int)] {
        guard settings.showMarks else { return [] }
        var out: [(Int, CGRect, NSColor, Bool, Int)] = []
        for c in visible {
            let colour = NSColor(hex: settings.colours.hex(c.kind))
            for (page, rs) in newSide ? c.newRects : c.oldRects {
                for r in rs where r.width > 0 { out.append((page, r, colour, [.pageInserted, .pageDeleted].contains(c.kind), c.id)) }
            }
        }
        return out.map { (page: $0.0, rect: $0.1, colour: $0.2, whole: $0.3, id: $0.4) }
    }
}

// MARK: views

struct CompareView: View {
    @ObservedObject var model: CompareModel
    var body: some View {
        Group {
            switch model.screen {
            case .setup: CompareSetupView(model: model)
            case .results: CompareResultsView(model: model)
            }
        }.frame(minWidth: 720, minHeight: 520)
    }
}

struct CompareSidePicker: View {
    let title: String
    @ObservedObject var side: CompareSide
    @ObservedObject var model: CompareModel
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.headline)
            HStack(alignment: .top, spacing: 10) {
                ZStack {
                    RoundedRectangle(cornerRadius: 4).fill(Color(nsColor: .controlBackgroundColor)).frame(width: 90, height: 120)
                    if let p = side.preview { Image(nsImage: p).resizable().scaledToFit().frame(width: 86, height: 116) }
                    else if side.isEmpty { Image(systemName: "doc").font(.largeTitle).foregroundStyle(.secondary) }
                }
                .onDrop(of: [.fileURL], isTargeted: nil) { items in
                    _ = items.first?.loadObject(ofClass: URL.self) { u, _ in if let u { DispatchQueue.main.async { model.load(side, url: u) } } }
                    return true
                }
                VStack(alignment: .leading, spacing: 6) {
                    Text(side.isEmpty ? L("No document chosen") : side.name).lineLimit(2).truncationMode(.middle)
                    if !side.isEmpty {
                        Text(String(format: L("%d pages"), side.pageCount) + (side.converted ? " · " + L("made into a PDF") : "")).font(.caption).foregroundStyle(.secondary)
                    }
                    Menu(side.isEmpty ? L("Choose") : L("Change")) {
                        let open = CompareModel.openDocuments
                        if !open.isEmpty {
                            Section(L("Open Documents")) {
                                ForEach(open, id: \.self) { d in Button(d.displayName) { model.load(side, document: d) } }
                            }
                        }
                        let recent = AppModel.shared.library.recent().prefix(10)
                        if !recent.isEmpty {
                            Section(L("Recent Files")) {
                                ForEach(Array(recent), id: \.path) { e in Button(e.name) { model.load(side, url: URL(fileURLWithPath: e.path)) } }
                            }
                        }
                        Divider()
                        Button(L("Choose File…")) { model.choose(side) }
                    }.fixedSize()
                    if side.revisions.count > 1 {
                        Picker(L("Version"), selection: $side.revision) {
                            ForEach(side.revisions.indices, id: \.self) { i in
                                Text(i == side.revisions.count - 1 ? String(format: L("%d (as it is now)"), i + 1) : "\(i + 1)").tag(i)
                            }
                        }.fixedSize().help(L("Earlier saved versions inside this file"))
                    }
                }
            }
            TextField(L("Pages (all)"), text: $side.range).textFieldStyle(.roundedBorder)
                .help(L("Pages to compare, like 1-5, 8 or ^3-^1 for the last three. Empty compares every page."))
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct CompareSetupView: View {
    @ObservedObject var model: CompareModel
    @State private var showColours = false
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 16) {
                CompareSidePicker(title: L("Old version"), side: model.old, model: model)
                Button { model.swap() } label: { Image(systemName: "arrow.left.arrow.right") }
                    .help(L("Swap the old and new versions")).padding(.top, 60)
                CompareSidePicker(title: L("New version"), side: model.new, model: model)
            }
            Form {
                Picker(L("Compare"), selection: $model.settings.mode) { ForEach(CompareSettings.Mode.allCases, id: \.self) { Text($0.title).tag($0) } }
                if model.settings.mode != .visual {
                    Section(L("Text")) {
                        Toggle(L("Report formatting changes (font, size, colour)"), isOn: $model.settings.options.styles)
                        Toggle(L("Find punctuation differences"), isOn: $model.settings.options.punctuation)
                        Toggle(L("Find one-letter (spelling) differences"), isOn: $model.settings.options.spelling)
                        Toggle(L("Ignore capital letters"), isOn: $model.settings.options.ignoreCase)
                        Toggle(L("Look-alike characters count (curly quotes, dashes, ligatures)"), isOn: $model.settings.options.exactCharacters)
                        Toggle(L("Ignore headers and footers"), isOn: $model.settings.options.ignoreHeadersFooters)
                        Toggle(L("Pictures"), isOn: $model.settings.options.pictures)
                        Toggle(L("Comments"), isOn: $model.settings.options.comments)
                        Toggle(L("Form field values"), isOn: $model.settings.options.formValues)
                        Picker(L("Scanned pages"), selection: $model.settings.scanText) { ForEach(CompareSettings.ScanText.allCases, id: \.self) { Text($0.title).tag($0) } }
                    }
                }
                if model.settings.mode != .text {
                    Section(L("How pages look")) {
                        Picker(L("Documents"), selection: $model.settings.preset) { ForEach(CompareSettings.Preset.allCases, id: \.self) { Text($0.title).tag($0) } }
                        if model.settings.preset == .custom {
                            Stepper(String(format: L("Grid cell: %d pixels"), model.settings.visual.cell), value: $model.settings.visual.cell, in: 2...40)
                            Stepper(String(format: L("Colour tolerance: %d"), model.settings.visual.tolerance), value: $model.settings.visual.tolerance, in: 4...200, step: 4)
                            Stepper(String(format: L("Pixels a cell needs: %d"), model.settings.visual.minPixels), value: $model.settings.visual.minPixels, in: 1...100)
                        }
                    }
                }
                DisclosureGroup(L("Colours and marks"), isExpanded: $showColours) {
                    CompareColoursView(settings: $model.settings)
                }
            }.formStyle(.grouped)
            HStack {
                if !model.settings.recentPairs.isEmpty {
                    Menu(L("Recent Comparisons")) {
                        ForEach(model.settings.recentPairs, id: \.date) { p in
                            Button("\((p.old as NSString).lastPathComponent) ↔ \((p.new as NSString).lastPathComponent)") { model.loadRecent(p) }
                        }
                    }.fixedSize()
                }
                if !model.error.isEmpty { Text(model.error).foregroundStyle(.red).font(.callout).lineLimit(3) }
                else { Text(model.status).foregroundStyle(.secondary).font(.callout) }
                Spacer()
                if model.running {
                    ProgressView().controlSize(.small)
                    Button(L("Stop")) { model.stop() }
                }
                if model.result != nil, !model.running { Button(L("Show Last Results")) { model.screen = .results } }
                Button(L("Compare")) { model.run() }.keyboardShortcut(.defaultAction).disabled(model.running || model.old.isEmpty || model.new.isEmpty)
            }
        }.padding(16)
    }
}

struct CompareColoursView: View {
    @Binding var settings: CompareSettings
    func binding(_ k: WritableKeyPath<CompareReport.Colours, String>) -> Binding<Color> {
        Binding(get: { Color(hex: settings.colours[keyPath: k]) },
                set: { settings.colours[keyPath: k] = $0.hexString })
    }
    var body: some View {
        ColorPicker(L("Inserted"), selection: binding(\.inserted), supportsOpacity: false)
        ColorPicker(L("Deleted"), selection: binding(\.deleted), supportsOpacity: false)
        ColorPicker(L("Replaced"), selection: binding(\.replaced), supportsOpacity: false)
        ColorPicker(L("Formatting"), selection: binding(\.style), supportsOpacity: false)
        ColorPicker(L("Pictures, comments and looks"), selection: binding(\.other), supportsOpacity: false)
        Button(L("Standard Colours")) { settings.colours = CompareReport.Colours() }
        TextField(L("Subject of saved marks"), text: $settings.markupSubject).help(L("Saved marks get this subject and the date, so one run’s marks group together in the comments list."))
    }
}

struct CompareResultsView: View {
    @ObservedObject var model: CompareModel
    var body: some View {
        VStack(spacing: 0) {
            toolbar.padding(8)
            Divider()
            if let r = model.result, r.textless || r.noResemblance { banner(r).padding(8); Divider() }
            HSplitView {
                pages.frame(minWidth: 380, maxWidth: .infinity, maxHeight: .infinity)
                CompareListView(model: model).frame(minWidth: 260, idealWidth: 300, maxWidth: 420)
            }
        }
    }

    var toolbar: some View {
        HStack(spacing: 8) {
            Button { model.screen = .setup } label: { Label(L("New Comparison"), systemImage: "chevron.left") }
            Button { model.swap() } label: { Image(systemName: "arrow.left.arrow.right") }.help(L("Swap the old and new versions and compare again"))
            // Keys: ⌘\ side by side, ⌘/ switches between the old and the new version.
            Button("") { model.settings.layout = .sideBySide }.keyboardShortcut("\\", modifiers: .command).opacity(0).frame(width: 0)
            Button("") { model.settings.layout = model.settings.layout == .oldOnly ? .newOnly : .oldOnly }.keyboardShortcut("/", modifiers: .command).opacity(0).frame(width: 0)
            Picker("", selection: $model.settings.layout) { ForEach(CompareSettings.Layout.allCases, id: \.self) { Text($0.title).tag($0) } }
                .labelsHidden().fixedSize()
            Toggle(L("Link Scrolling"), isOn: $model.settings.linkScrolling).toggleStyle(.checkbox)
            Toggle(L("Show Differences"), isOn: Binding(get: { model.settings.showMarks }, set: { model.settings.showMarks = $0; model.onMarksChanged?() })).toggleStyle(.checkbox)
            if model.settings.layout == .overlay {
                Slider(value: $model.settings.overlayBlend, in: 0...1) { Text(L("Old ↔ New")) }.frame(width: 140)
                Toggle(L("Colour Differences"), isOn: $model.overlayColours).toggleStyle(.checkbox)
            }
            Spacer()
            Button { model.go(.first) } label: { Image(systemName: "backward.end") }.help(L("First Difference"))
            Button { model.go(.previous) } label: { Image(systemName: "chevron.up") }.help(L("Previous Difference (⌥⌘↑)")).keyboardShortcut(.upArrow, modifiers: [.command, .option])
            Text(model.position).monospacedDigit().frame(minWidth: 90)
            Button { model.go(.next) } label: { Image(systemName: "chevron.down") }.help(L("Next Difference (⌥⌘↓)")).keyboardShortcut(.downArrow, modifiers: [.command, .option])
            Button { model.go(.last) } label: { Image(systemName: "forward.end") }.help(L("Last Difference"))
            Menu(L("Save")) {
                Button(L("Copies with Differences Marked…")) { model.saveAnnotated() }
                Button(L("Side-by-Side Report…")) { model.saveReport() }
                Button(L("Overlay of the Pages…")) { model.saveOverlay() }
            }.fixedSize()
        }
    }

    func banner(_ r: DocumentCompare.Result) -> some View {
        HStack {
            Image(systemName: "exclamationmark.triangle")
            Text(r.textless ? L("Neither document has text to compare. Recognise the text, or compare what the pages look like.")
                            : L("No resemblances were found: the two documents have no text in common."))
            Spacer()
            if r.textless {
                Button(L("Recognise Text and Compare")) { model.settings.scanText = .automatic; model.run() }
                Button(L("Compare Looks")) { model.settings.mode = .visual; model.run() }
            }
        }.font(.callout)
    }

    @ViewBuilder var pages: some View {
        switch model.settings.layout {
        case .sideBySide: HSplitView { ComparePDFView(model: model, newSide: false); ComparePDFView(model: model, newSide: true) }
        case .stacked: VSplitView { ComparePDFView(model: model, newSide: false); ComparePDFView(model: model, newSide: true) }
        case .oldOnly: ComparePDFView(model: model, newSide: false)
        case .newOnly: ComparePDFView(model: model, newSide: true)
        case .overlay: CompareOverlayView(model: model)
        }
    }
}

struct CompareListView: View {
    @ObservedObject var model: CompareModel
    @State private var selection = Set<Int>()
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                TextField(L("Search differences"), text: $model.search).textFieldStyle(.roundedBorder)
                Menu {
                    ForEach(CompareModel.Filter.allCases, id: \.self) { f in
                        Toggle(f.title, isOn: Binding(get: { !model.hidden.contains(f) }, set: { model.setHidden(f, !$0) }))
                    }
                    Divider()
                    Button(L("Show All")) { CompareModel.Filter.allCases.forEach { model.setHidden($0, false) } }
                    Button(L("Hide All")) { CompareModel.Filter.allCases.forEach { model.setHidden($0, true) } }
                } label: { Image(systemName: "line.3.horizontal.decrease.circle") }.fixedSize().help(L("Kinds of difference to show"))
                Button { model.showSummary.toggle() } label: { Image(systemName: "list.bullet.rectangle") }.help(L("Summary"))
            }
            if model.showSummary {
                ScrollView {
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(Array(model.summaryLines().enumerated()), id: \.offset) { Text($0.element).font(.caption) }
                        if !model.visible.isEmpty {
                            Button(String(format: L("Go to First Difference (page %d)"), (model.visible[0].newPage ?? model.visible[0].oldPage ?? 0) + 1)) { model.go(.first) }
                                .controlSize(.small).padding(.top, 4)
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }.frame(maxHeight: 170)
                Divider()
            }
            List(selection: $selection) {
                ForEach(groups, id: \.page) { g in
                    Section(String(format: L("Page %d"), g.page + 1)) {
                        ForEach(g.items) { c in row(c).tag(c.id).contextMenu { menu(c) } }
                    }
                }
            }
            .onChange(of: selection) { _, s in if s.count == 1 { model.selected = s.first } }
            .onChange(of: model.selected) { _, s in if let s, !selection.contains(s) { selection = [s] } }
            .onDeleteCommand { model.ignore(selection) }
            if !model.ignored.isEmpty {
                HStack {
                    Text(String(format: L("%d dismissed"), model.ignored.count)).font(.caption).foregroundStyle(.secondary)
                    Button(L("Bring Back")) { model.restoreIgnored() }.controlSize(.small)
                }
            }
        }.padding(8)
    }

    var groups: [(page: Int, items: [DocumentCompare.Change])] {
        var out: [(page: Int, items: [DocumentCompare.Change])] = []
        for c in model.visible {
            let p = c.newPage ?? c.oldPage ?? 0
            if out.last?.page == p { out[out.count - 1].items.append(c) } else { out.append((p, [c])) }
        }
        return out
    }

    func row(_ c: DocumentCompare.Change) -> some View {
        HStack(alignment: .top, spacing: 6) {
            RoundedRectangle(cornerRadius: 2).fill(Color(nsColor: NSColor(hex: model.settings.colours.hex(c.kind)))).frame(width: 4)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 4) {
                    Text(c.kind.title).font(.caption.bold())
                    if c.region != .body { Text(c.region == .header ? L("Header") : L("Footer")).font(.caption2).padding(.horizontal, 3).background(.quaternary, in: Capsule()) }
                    Spacer()
                    if let p = c.oldPage { Text(String(format: L("Old %d"), p + 1)).font(.caption2).foregroundStyle(.secondary) }
                    if let p = c.newPage { Text(String(format: L("New %d"), p + 1)).font(.caption2).foregroundStyle(.secondary) }
                }
                Text(c.summary).font(.callout).lineLimit(3)
            }
        }
    }

    @ViewBuilder func menu(_ c: DocumentCompare.Change) -> some View {
        Button(L("Show")) { model.selected = c.id }
        Button(L("Copy")) { model.copy(c) }
        Button(L("Dismiss")) { model.ignore(selection.contains(c.id) ? selection : [c.id]) }
    }
}

/// One side's pages, with the differences drawn on them; scrolls with the other side when linked (T-A13.15).
struct ComparePDFView: NSViewRepresentable {
    @ObservedObject var model: CompareModel
    let newSide: Bool

    func makeCoordinator() -> CompareViewLink.Side { CompareViewLink.shared(for: model).side(newSide) }

    func makeNSView(context: Context) -> PDFView {
        let v = PDFView()
        v.autoScales = true
        v.displayMode = .singlePageContinuous
        v.displaysPageBreaks = true
        v.backgroundColor = .underPageBackgroundColor
        context.coordinator.attach(v, document: newSide ? model.newDoc : model.oldDoc)
        return v
    }
    func updateNSView(_ v: PDFView, context: Context) {
        context.coordinator.refresh()
    }
}

/// Keeps the two page views together: marks, scrolling to a difference, linked scrolling by page pairs.
final class CompareViewLink {
    private static var links: [ObjectIdentifier: CompareViewLink] = [:]
    static func shared(for m: CompareModel) -> CompareViewLink {
        if let l = links[ObjectIdentifier(m)] { return l }
        let l = CompareViewLink(model: m); links[ObjectIdentifier(m)] = l; return l
    }
    weak var model: CompareModel?
    lazy var old = Side(link: self, newSide: false)
    lazy var new = Side(link: self, newSide: true)
    private var syncing = false

    init(model: CompareModel) {
        self.model = model
        model.onShow = { [weak self] c in self?.show(c) }
        model.onMarksChanged = { [weak self] in self?.old.refresh(force: true); self?.new.refresh(force: true) }
    }
    func side(_ n: Bool) -> Side { n ? new : old }

    func show(_ c: DocumentCompare.Change) {
        for s in [old, new] {
            guard let v = s.view, let doc = v.document else { continue }
            let p = s.newSide ? c.newPage : c.oldPage
            guard let p, let page = doc.page(at: p) else { continue }
            let rect = (s.newSide ? c.newRects[p] : c.oldRects[p])?.reduce(CGRect.null) { $0.union($1) }
            syncing = true
            if let rect, !rect.isNull { v.go(to: rect.insetBy(dx: -40, dy: -60), on: page); v.setCurrentSelection(page.selection(for: rect), animate: true) }
            else { v.go(to: page) }
            syncing = false
        }
    }

    /// The other side follows: the paired page at the same place.
    func scrolled(_ from: Side) {
        guard !syncing, let m = model, m.settings.linkScrolling, let v = from.view, let other = (from.newSide ? old : new).view,
              let page = v.currentPage, let doc = v.document, let otherDoc = other.document else { return }
        let i = doc.index(for: page)
        let pairs = m.pairs
        let j = from.newSide ? pairs.first { $0.new == i }?.old : pairs.first { $0.old == i }?.new
        guard let j, let target = otherDoc.page(at: j) else { return }
        let top = v.convert(CGPoint(x: v.bounds.midX, y: v.bounds.maxY), to: page)
        syncing = true
        other.go(to: CGRect(x: 0, y: top.y - 1, width: 1, height: 1), on: target)
        syncing = false
    }

    final class Side: NSObject {
        unowned let link: CompareViewLink
        let newSide: Bool
        weak var view: PDFView?
        private var drawn: [PDFAnnotation] = []
        private var lastKey = ""
        init(link: CompareViewLink, newSide: Bool) { self.link = link; self.newSide = newSide }

        func attach(_ v: PDFView, document: PDFDocument?) {
            view = v
            v.document = document
            NotificationCenter.default.addObserver(self, selector: #selector(changed), name: .PDFViewPageChanged, object: v)
            DispatchQueue.main.async { [weak self, weak v] in
                guard let self, let clip = v?.documentView?.enclosingScrollView?.contentView else { return }
                clip.postsBoundsChangedNotifications = true
                NotificationCenter.default.addObserver(self, selector: #selector(self.changed), name: NSView.boundsDidChangeNotification, object: clip)
            }
            refresh(force: true)
        }
        @objc func changed(_ n: Notification) { link.scrolled(self) }

        /// Draws the marks again when what they show changed.
        func refresh(force: Bool = false) {
            guard let m = link.model, let v = view else { return }
            let doc = newSide ? m.newDoc : m.oldDoc
            if v.document !== doc { v.document = doc; drawn = []; lastKey = "" }
            let marks = m.marks(newSide: newSide)
            let key = "\(marks.count)|\(m.ignored.count)|\(m.hidden.count)|\(m.settings.showMarks)|\(m.settings.colours.hex(.inserted))"
            guard force || key != lastKey, let doc else { return }
            lastKey = key
            for a in drawn { a.page?.removeAnnotation(a) }
            drawn = []
            for mk in marks {
                guard let page = doc.page(at: mk.page) else { continue }
                let a: PDFAnnotation
                if mk.whole {
                    a = PDFAnnotation(bounds: page.bounds(for: .cropBox).insetBy(dx: 3, dy: 3), forType: .square, withProperties: nil)
                    let b = PDFBorder(); b.lineWidth = 6; a.border = b
                    a.color = mk.colour
                } else {
                    a = PDFAnnotation(bounds: mk.rect.insetBy(dx: -1, dy: -1), forType: .square, withProperties: nil)
                    let b = PDFBorder(); b.lineWidth = 1; a.border = b
                    a.color = mk.colour
                    a.interiorColor = mk.colour.withAlphaComponent(0.25)
                }
                a.userName = CompareReport.markPrefix
                a.shouldPrint = false
                page.addAnnotation(a)
                drawn.append(a)
            }
            // Pages with no counterpart are dimmed, saying why.
            let paired = Set(m.pairs.map { newSide ? $0.new : $0.old })
            for i in 0..<doc.pageCount where !paired.contains(i) {
                guard let page = doc.page(at: i) else { continue }
                let box = page.bounds(for: .cropBox)
                let a = PDFAnnotation(bounds: CGRect(x: box.minX + 10, y: box.maxY - 40, width: box.width - 20, height: 30), forType: .freeText, withProperties: nil)
                a.contents = newSide ? L("This page has no counterpart in the old version.") : L("This page has no counterpart in the new version.")
                a.font = NSFont.boldSystemFont(ofSize: 12); a.fontColor = .white
                a.color = NSColor.black.withAlphaComponent(0.55)
                a.alignment = .center
                a.userName = CompareReport.markPrefix; a.shouldPrint = false
                page.addAnnotation(a); drawn.append(a)
            }
            v.setNeedsDisplay(v.bounds)
        }
    }
}

/// The two pages laid on top of each other: the new page fades over the old one, or the differences in colour
/// (old only red, new only blue) (T-A13.9, T-A13.10).
struct CompareOverlayView: View {
    @ObservedObject var model: CompareModel
    var body: some View {
        VStack {
            HStack {
                Button { model.overlayPair = max(0, model.overlayPair - 1) } label: { Image(systemName: "chevron.left") }.disabled(model.overlayPair == 0)
                Text(pairTitle).monospacedDigit()
                Button { model.overlayPair = min(model.pairs.count - 1, model.overlayPair + 1) } label: { Image(systemName: "chevron.right") }
                    .disabled(model.overlayPair >= model.pairs.count - 1)
            }.padding(.top, 6)
            GeometryReader { g in
                ZStack {
                    Color(nsColor: .underPageBackgroundColor)
                    if model.overlayColours, let img = colourImage {
                        Image(decorative: img, scale: 1).resizable().scaledToFit()
                    } else {
                        if let a = image(false, g.size) { Image(nsImage: a).resizable().scaledToFit() }
                        if let b = image(true, g.size) { Image(nsImage: b).resizable().scaledToFit().opacity(model.settings.overlayBlend) }
                    }
                }
            }
        }
    }
    var pair: (old: Int, new: Int)? { model.pairs.indices.contains(model.overlayPair) ? model.pairs[model.overlayPair] : nil }
    var pairTitle: String {
        guard let p = pair else { return L("No pages to lay over each other") }
        return String(format: L("Old page %d over new page %d"), p.old + 1, p.new + 1)
    }
    func image(_ newSide: Bool, _ size: CGSize) -> NSImage? {
        guard let p = pair, let page = (newSide ? model.newDoc : model.oldDoc)?.page(at: newSide ? p.new : p.old) else { return nil }
        return page.thumbnail(of: NSSize(width: max(200, size.width * 2), height: max(200, size.height * 2)), for: .cropBox)
    }
    var colourImage: CGImage? {
        guard let p = pair, let a = model.oldData, let b = model.newData,
              let ga = PageRender.document(a, password: model.oldPassword), let gb = PageRender.document(b, password: model.newPassword) else { return nil }
        return VisualCompare.overlay(old: ga, new: gb, oldPage: p.old, newPage: p.new)
    }
}

// MARK: entry points

extension AppDelegate {
    static let compareModel = CompareModel()

    /// Tools › Compare Documents (T-A13.21): the front document is the old version when nothing is chosen yet.
    @objc func showCompareTool(_ s: Any?) {
        let m = Self.compareModel
        if m.old.isEmpty || m.new.isEmpty { m.prefillFromOpenDocuments(front: (NSApp.mainWindow?.windowController as? DocumentWindowController)?.pdfDoc) }
        Self.openCompareWindow()
    }
    static func openCompareWindow() {
        ToolWindow.show(id: "compare", title: L("Compare Documents"), size: NSSize(width: 1100, height: 760)) { CompareView(model: compareModel) }
    }
}

extension DocumentWindowController {
    /// File › Compare With: this document is the old version; the user picks the new one (T-A13.21).
    @objc func compareWithThis(_ s: Any?) {
        guard let d = pdfDoc else { return }
        let m = AppDelegate.compareModel
        m.screen = .setup
        m.load(m.old, document: d)
        // Always asks for the other version; a cancelled choice keeps the previous one unless it is this document.
        m.choose(m.new)
        if m.new.url == d.fileURL, m.new.range == m.old.range { m.new.clear() }
        AppDelegate.openCompareWindow()
    }

    /// The document as it was signed against how it is now (T-A6.66).
    func compareWithSignedVersion(_ info: SignatureInfo) {
        guard let d = pdfDoc, let f = try? d.pdfFile(), let data = PDFSigner.signedVersion(f, info) else { return }
        let m = AppDelegate.compareModel
        m.screen = .setup
        m.load(m.old, data: data, name: String(format: L("%@ (signed version)"), d.displayName), password: d.password)
        m.load(m.new, document: d)
        AppDelegate.openCompareWindow()
        m.run()
    }
}
