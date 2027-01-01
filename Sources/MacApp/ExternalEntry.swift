import AppKit
import PDFToolboxCore

/// Ways in from outside the app (T-A14.24, T-A14.26): the Services menu (Finder's right-click
/// Quick Actions › Services and other apps) and command links `<scheme>://…`. Both only open a tool and fill in files:
/// nothing is processed until the user presses Run, so a link on a web page can never change files by itself.
final class ServicesProvider: NSObject {
    @objc func addToBatch(_ pb: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString?>) {
        let urls = Self.fileURLs(pb)
        guard !urls.isEmpty else { error.pointee = L("No files were given.") as NSString; return }
        ExternalEntry.addToBatch(urls)
    }
    @objc func combineFiles(_ pb: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString?>) {
        let urls = Self.fileURLs(pb)
        guard !urls.isEmpty else { error.pointee = L("No files were given.") as NSString; return }
        ExternalEntry.combine(urls)
    }
    /// Finder › Services › Summarise with AI (W1 "View Summary"): opens the PDF with the assistant summarising it.
    @objc func summariseWithAI(_ pb: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString?>) {
        let urls = Self.fileURLs(pb).filter { $0.pathExtension.lowercased() == "pdf" }
        guard let u = urls.first else { error.pointee = L("No PDF was given.") as NSString; return }
        guard AppModel.shared.aiAvailability.isAvailable else { error.pointee = AppModel.shared.aiAvailability.message as NSString; return }
        ExternalEntry.summarise(u)
    }
    /// Finder › Services › Translate with AI: opens the PDF with its Translate panel.
    @objc func translateWithAI(_ pb: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString?>) {
        guard let u = Self.fileURLs(pb).first(where: { $0.pathExtension.lowercased() == "pdf" }) else { error.pointee = L("No PDF was given.") as NSString; return }
        guard AITranslateModel.available else { error.pointee = L("Translation needs macOS 15 or later.") as NSString; return }
        ExternalEntry.summarise(u, translate: true)
    }
    static func fileURLs(_ pb: NSPasteboard) -> [URL] {
        (pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
    }
}

enum ExternalEntry {
    /// Files handed to Batch Actions: added to its list, the window comes forward.
    static func addToBatch(_ urls: [URL]) {
        AppDelegate.batchModel.add(urls)
        (NSApp.delegate as? AppDelegate)?.showBatchTool(nil)
        if !AppModel.shared.isSelfTest { NSApp.activate(ignoringOtherApps: true) }
    }
    static var selfTestOpened: [NSDocument] = []
    /// Opens a PDF and asks its assistant for a brief summary.
    static func summarise(_ u: URL, translate: Bool = false) {
        let act: (DocumentWindowController) -> Void = { translate ? $0.showTranslate(nil) : $0.aiSummarise(nil) }
        if AppModel.shared.isSelfTest {
            // The self-test app has no document types to open with: make the document directly.
            let d = PDFFileDocument()
            guard (try? d.load(u)) != nil else { return }
            d.makeWindowControllers()
            if let wc = d.windowControllers.first as? DocumentWindowController { act(wc) }
            selfTestOpened.append(d)
            return
        }
        NSDocumentController.shared.openDocument(withContentsOf: u, display: true) { doc, _, _ in
            guard let wc = doc?.windowControllers.first as? DocumentWindowController else { return }
            act(wc)
        }
        if !AppModel.shared.isSelfTest { NSApp.activate(ignoringOtherApps: true) }
    }
    /// Files handed to Merge: added to its list in the order given.
    static func combine(_ urls: [URL]) {
        guard let d = NSApp.delegate as? AppDelegate ?? appDelegateForTests else { return }
        _ = d.mergeModel.add(urls)
        d.showMergeTool(nil)
        if !AppModel.shared.isSelfTest { NSApp.activate(ignoringOtherApps: true) }
    }
    /// The self-test has no running app delegate; it sets one here.
    static var appDelegateForTests: AppDelegate?

    enum Route: Equatable {
        case tool(String)
        case batch(files: [URL], automation: String?)
        case open(URL, page: Int?)
        case merge([URL])
    }

    /// Reads a command link. Known forms:
    /// - `<scheme>://tool/<id>` opens a tool (the ids of the Tools window: merge, split, compress, ocr, batch…);
    /// - `<scheme>://batch?file=<path>&file=…&automation=<name>` fills Batch Actions (and picks a saved automation);
    /// - `<scheme>://merge?file=…&file=…` fills Merge;
    /// - `<scheme>://open?file=<path>&page=<n>` opens a PDF at a page.
    static func route(_ url: URL) -> Route? {
        guard let scheme = url.scheme?.lowercased(), scheme == (AppInfo.urlScheme ?? "").lowercased() || AppModel.shared.isSelfTest,
              let c = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        let q = c.queryItems ?? []
        let files = q.filter { $0.name == "file" }.compactMap(\.value).filter { !$0.isEmpty }
            .map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath) }
        switch (c.host ?? "").lowercased() {
        case "tool":
            let id = url.pathComponents.dropFirst().first ?? ""
            guard ToolCatalog.available.contains(where: { $0.id == id }) else { return nil }
            return .tool(id)
        case "batch": return .batch(files: files, automation: q.first { $0.name == "automation" }?.value)
        case "merge": return .merge(files)
        case "open":
            guard let f = files.first else { return nil }
            return .open(f, page: q.first { $0.name == "page" }?.value.flatMap(Int.init))
        default: return nil
        }
    }

    /// Carries out a command link; an unknown one says so.
    @discardableResult
    static func handle(_ url: URL) -> Bool {
        guard let r = route(url) else {
            AppModel.shared.gateway.alert(L("This link can’t be opened"), String(format: L("“%@” isn’t a command this app knows."), url.absoluteString))
            return false
        }
        let d = NSApp.delegate as? AppDelegate ?? appDelegateForTests
        switch r {
        case .tool(let id): d?.runTool(id)
        case .batch(let files, let name):
            let m = AppDelegate.batchModel
            if let name, let a = m.library.automations.first(where: { $0.name.localizedCaseInsensitiveCompare(name) == .orderedSame }) { m.load(a) }
            addToBatch(files)
        case .merge(let files): combine(files)
        case .open(let f, let page):
            NSDocumentController.shared.openDocument(withContentsOf: f, display: true) { doc, _, _ in
                if let p = page, let wc = doc?.windowControllers.first as? DocumentWindowController { DispatchQueue.main.async { wc.viewer.go(toPage: max(0, p - 1)) } }
            }
        }
        return true
    }
}

extension AppDelegate {
    /// Command links arrive as "get URL" Apple Events.
    func registerCommandLinks() {
        NSAppleEventManager.shared().setEventHandler(self, andSelector: #selector(handleGetURL(_:reply:)),
                                                     forEventClass: AEEventClass(kInternetEventClass), andEventID: AEEventID(kAEGetURL))
        NSApp.servicesProvider = ServicesProvider()
    }
    @objc func handleGetURL(_ e: NSAppleEventDescriptor, reply: NSAppleEventDescriptor) {
        guard let s = e.paramDescriptor(forKeyword: AEKeyword(keyDirectObject))?.stringValue, let u = URL(string: s) else { return }
        ExternalEntry.handle(u)
    }
}
