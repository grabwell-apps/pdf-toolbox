import AppKit
import PDFKit
import PDFToolboxCore

/// Connects the Shortcuts and Siri actions (ShortcutsActions.swift) to the app's jobs (M21). Results go into a new
/// temporary folder; Shortcuts passes them on or saves them where the shortcut says.
enum ShortcutsJobs {
    /// Called at launch (and by the self-test).
    static func connect() {
        ShortcutsBridge.run = { job, files, options in try await run(job, files, options) }
    }

    static func outputFolder() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("Shortcuts-" + UUID().uuidString, isDirectory: true)
    }

    static func context(_ options: [String: String]) -> BatchContext {
        var c = BatchContext(producer: AppInfo.producer)
        let pw = options["password"]
        c.password = { _ in pw }
        return c
    }

    /// One job; runs off the main thread except for what opens windows.
    static func run(_ job: String, _ files: [URL], _ options: [String: String]) async throws -> ShortcutsOutput {
        let folder = outputFolder()
        let ctx = context(options)
        let first = files[0]
        func steps(_ s: [BatchStep]) throws -> ShortcutsOutput { .files(try QuickJobs.run(first, steps: s, folder: folder, context: ctx)) }
        switch job {
        case "combine":
            return .files([try QuickJobs.combine(files, folder: folder, name: options["name"], producer: AppInfo.producer, password: { _ in options["password"] })])
        case "split":
            return try steps([.split(everyPages: max(1, Int(options["every"] ?? "1") ?? 1))])
        case "insert":
            return .files([try QuickJobs.insert(Array(files.dropFirst()), into: first, after: Int(options["after"] ?? "0") ?? 0, folder: folder,
                                                producer: AppInfo.producer, password: { _ in options["password"] })])
        case "delete": return try steps([.deletePages(options["pages"] ?? "")])
        case "extract": return try steps([.keepPages(options["pages"] ?? "")])
        case "rotate": return try steps([.rotate(degrees: Int(options["degrees"] ?? "90") ?? 90, pages: options["pages"] ?? "")])
        case "text": return .text(try QuickJobs.text(first, pages: options["pages"] ?? "", password: options["password"]))
        case "find": return .numbers(try QuickJobs.find(options["text"] ?? "", in: first, password: options["password"]))
        case "images":
            var e = BatchExport(BatchExport.Format(rawValue: options["format"] ?? "png") ?? .png)
            e.dpi = Double(options["ppi"] ?? "150").map { min(600, max(36, $0)) } ?? 150
            return try steps([.export(e)])
        case "ocr":
            var c = ctx
            let o = AppModel.shared.settings.settings.ocr.options
            let langs = o.languages.isEmpty ? ["eng"] : o.languages
            guard let (engine, codes) = AppModel.shared.readTextEngineOverride.map({ ($0, langs) }) ?? AppModel.shared.ocrLanguages.engine(langs, ppi: Int(o.dpi)) else {
                throw QuickJobs.Problem(L("The chosen reading languages need data that isn’t on this Mac yet. Make one document searchable in the app first."))
            }
            c.ocrEngine = engine
            var opts = o; opts.languages = codes
            return .files(try QuickJobs.run(first, steps: [.makeSearchable(opts)], folder: folder, context: c))
        case "compress": return try steps([.compress(PDFOptimizer.Options())])
        case "automation":
            let lib = AutomationLibrary(url: AppModel.shared.dataFolder.appendingPathComponent("Automations.json"))
            guard let a = lib.automations.first(where: { $0.name.caseInsensitiveCompare(options["automation"] ?? "") == .orderedSame }) else {
                throw QuickJobs.Problem(String(format: L("There is no automation called “%@”. Saved ones: %@."), options["automation"] ?? "", lib.automations.map(\.name).joined(separator: ", ")))
            }
            var out: [URL] = []
            for f in files { out += try QuickJobs.run(f, steps: a.steps.filter(\.enabled).map(\.step), folder: folder, context: ctx) }
            return .files(out)
        case "summarise":
            guard let engine = AppModel.shared.aiEngine, AppModel.shared.aiAvailability.isAvailable else {
                throw QuickJobs.Problem(AppModel.shared.aiAvailability.message)
            }
            guard let doc = PDFDocument(url: first) else { throw QuickJobs.Problem(L("The file is damaged or isn’t a PDF.")) }
            if doc.isLocked { guard let pw = options["password"], doc.unlock(withPassword: pw) else { throw QuickJobs.Problem(L("The PDF has a password.")) } }
            let ai = AIDocument.read(doc, title: first.deletingPathExtension().lastPathComponent, pages: Array(0..<min(doc.pageCount, 500)))
            return .text(try await AITasks.summarise(ai, kind: .brief, engine: engine).text)
        case "open":
            await MainActor.run { open(first, page: options["page"].flatMap(Int.init), find: options["find"]) }
            return .none
        case "markup":
            return .files([try await markUp(first)])
        default:
            throw QuickJobs.Problem(String(format: L("Unknown action: %@"), job))
        }
    }

    /// Opens the PDF at a page (from 1) or at the first place the text is found (Siri: "open a PDF or find text
    /// in it").
    @MainActor
    static func open(_ url: URL, page: Int?, find: String?) {
        let go: (DocumentWindowController) -> Void = { wc in
            if let page { wc.viewer.go(toPage: max(0, page - 1)) }
            if let find, !find.isEmpty { wc.findNow(find) }
        }
        if AppModel.shared.isSelfTest {
            let d = PDFFileDocument()
            guard (try? d.load(url)) != nil else { return }
            d.makeWindowControllers()
            if let wc = d.windowControllers.first as? DocumentWindowController { go(wc) }
            ExternalEntry.selfTestOpened.append(d)
            return
        }
        NSDocumentController.shared.openDocument(withContentsOf: url, display: true) { doc, _, _ in
            if let wc = doc?.windowControllers.first as? DocumentWindowController { go(wc) }
        }
        NSApp.activate(ignoringOtherApps: true)
    }

    /// A copy opened with the comment tools; returns the copy once its window closes (T-A8.6).
    static func markUp(_ url: URL) async throws -> URL {
        let folder = outputFolder()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let copy = folder.appendingPathComponent(url.lastPathComponent)
        try FileManager.default.copyItem(at: url, to: copy)
        return try await withCheckedThrowingContinuation { (k: CheckedContinuation<URL, Error>) in
            DispatchQueue.main.async {
                let finish: (DocumentWindowController) -> Void = { wc in
                    wc.comments.setTool(.highlight)
                    var token: NSObjectProtocol?
                    token = NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: wc.window, queue: .main) { _ in
                        token.map(NotificationCenter.default.removeObserver)
                        k.resume(returning: copy)
                    }
                    if AppModel.shared.isSelfTest { markUpWindowForTests = wc }
                }
                if AppModel.shared.isSelfTest {
                    let d = PDFFileDocument()
                    guard (try? d.load(copy)) != nil else { k.resume(throwing: QuickJobs.Problem(L("The file is damaged or isn’t a PDF."))); return }
                    d.makeWindowControllers()
                    if let wc = d.windowControllers.first as? DocumentWindowController { finish(wc) }
                    ExternalEntry.selfTestOpened.append(d)
                    return
                }
                NSDocumentController.shared.openDocument(withContentsOf: copy, display: true) { doc, _, error in
                    guard let wc = doc?.windowControllers.first as? DocumentWindowController else {
                        k.resume(throwing: error ?? QuickJobs.Problem(L("The file is damaged or isn’t a PDF."))); return
                    }
                    finish(wc)
                }
                NSApp.activate(ignoringOtherApps: true)
            }
        }
    }
    /// The self-test closes the mark-up window itself.
    static var markUpWindowForTests: DocumentWindowController?
}
