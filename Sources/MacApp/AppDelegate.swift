import AppKit
import UniformTypeIdentifiers
import SwiftUI
import PDFKit
import PDFToolboxCore

/// Opens only PDFs; anything else gets a clear message and an offer to open it with its usual app (T-A1.6).
final class ToolboxDocumentController: NSDocumentController {
    override var defaultType: String? { "com.adobe.pdf" }
    override func typeForContents(of url: URL) throws -> String { "com.adobe.pdf" }
    override func documentClass(forType typeName: String) -> AnyClass? { PDFFileDocument.self }
    override var documentClassNames: [String] { [NSStringFromClass(PDFFileDocument.self)] }

    override func openDocument(withContentsOf url: URL, display: Bool, completionHandler: @escaping (NSDocument?, Bool, Error?) -> Void) {
        if ["fdf", "xfdf"].contains(url.pathExtension.lowercased()) { openFormData(url, display: display, completionHandler: completionHandler); return }
        let check = OpenCheck.check(url)
        switch check {
        case .ok, .needsPassword:
            super.openDocument(withContentsOf: url, display: display) { doc, already, err in
                if let w = (doc?.windowControllers.first as? DocumentWindowController), already { w.window?.makeKeyAndOrderFront(nil) }
                completionHandler(doc, already, err)
            }
        case .notPDF:
            let m = OpenCheck.message(check, name: url.lastPathComponent)!
            if AppModel.shared.gateway.alert(m.title, m.detail, buttons: [L("Open with Its App"), L("Cancel")], style: .informational,
                                             suppressionID: PromptCatalog.notPDF, window: nil) == 0 {
                AppModel.shared.gateway.openWithDefaultApp(url)
            }
            completionHandler(nil, false, nil)
        default:
            let m = OpenCheck.message(check, name: url.lastPathComponent)!
            AppModel.shared.gateway.alert(m.title, m.detail, buttons: [L("OK")], style: .warning, suppressionID: nil, window: nil)
            completionHandler(nil, false, nil)
        }
    }
}

extension ToolboxDocumentController {
    /// Self-tests open the named PDF their own way (the test binary has no document types).
    nonisolated(unsafe) static var pdfOpener: ((URL, Bool, @escaping (NSDocument?, Bool, Error?) -> Void) -> Void)?

    /// Opening an FDF or XFDF file: opens the PDF it names (or asks for it) and fills its form from the file (T-A5.94).
    func openFormData(_ url: URL, display: Bool = true, completionHandler: @escaping (NSDocument?, Bool, Error?) -> Void) {
        let gw = AppModel.shared.gateway
        guard let data = try? Data(contentsOf: url) else { completionHandler(nil, false, nil); return }
        let format: FormData.Format = url.pathExtension.lowercased() == "xfdf" ? .xfdf : .fdf
        var pdf = FormData.namedPDF(data, format: format).map { FormData.resolvePDF($0, relativeTo: url) }
        if let p = pdf, !FileManager.default.fileExists(atPath: p.path) { pdf = nil }
        if pdf == nil {
            let named = FormData.namedPDF(data, format: format)
            let detail = named.map { String(format: L("The form “%@” it was made for can’t be found. Choose the PDF to fill in."), $0) }
                ?? L("The file doesn’t say which PDF it belongs to. Choose the PDF to fill in.")
            guard gw.alert(String(format: L("Fill in a form with “%@”?"), url.lastPathComponent), detail, buttons: [L("Choose PDF…"), L("Cancel")],
                           style: .informational, suppressionID: nil, window: nil) == 0,
                  let picked = gw.chooseItems(folders: false, types: [.pdf], multiple: false)?.first else {
                completionHandler(nil, false, nil); return
            }
            pdf = picked
        }
        let opener = Self.pdfOpener ?? { [weak self] u, show, done in self?.openDocument(withContentsOf: u, display: show, completionHandler: done) }
        opener(pdf!, display) { doc, already, err in
            if let doc, doc.windowControllers.isEmpty { doc.makeWindowControllers() }
            if let wc = doc?.windowControllers.first as? DocumentWindowController {
                if wc.forms.hasFields { _ = wc.importFormData(from: url) }
                else { gw.alert(L("No fields were filled"), L("The PDF has no form fields."), buttons: [L("OK")], style: .warning, suppressionID: nil, window: wc.window) }
            }
            completionHandler(doc, already, err)
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, NSMenuDelegate {
    var startWindow: NSWindow?
    var searchWindow: NSWindow?
    let searchModel = FolderSearchModel()
    let startModel = StartModel()
    var settingsWindow: NSWindow?
    let settingsModel = SettingsModel()
    var helpWindow: NSWindow?
    var palette: PalettePanel?
    let paletteModel = CommandPaletteModel()
    private var menuCommands: [String: NSMenuItem] = [:]

    func applicationWillFinishLaunching(_ n: Notification) {
        _ = ToolboxDocumentController()   // becomes the shared document controller
        NSApp.mainMenu = MainMenu.build(target: self)
        MainMenu.updateAI(NSApp.mainMenu)
        NSWindow.allowsAutomaticWindowTabbing = true
        registerCommandLinks()
    }

    /// The PDF to open at every start (Settings › General, T-A1.86), when it still exists.
    static func startupFileURL(_ s: AppSettings) -> URL? {
        guard !s.startupFile.isEmpty, FileManager.default.fileExists(atPath: s.startupFile) else { return nil }
        return URL(fileURLWithPath: s.startupFile)
    }

    /// The document windows, one per tab group.
    var documentWindows: [NSWindow] {
        var seen = Set<ObjectIdentifier>(), out: [NSWindow] = []
        for w in NSDocumentController.shared.documents.flatMap(\.windowControllers).compactMap(\.window) {
            let lead = w.tabGroup?.selectedWindow ?? w
            if seen.insert(ObjectIdentifier(lead)).inserted { out.append(lead) }
        }
        return out
    }

    /// The Dock menu (T-A15.115): recent files, then quick tasks.
    func applicationDockMenu(_ sender: NSApplication) -> NSMenu? {
        let m = NSMenu()
        for e in AppModel.shared.library.recent().prefix(8) {
            let i = m.addItem(withTitle: e.name, action: #selector(openDockRecent(_:)), keyEquivalent: ""); i.target = self; i.representedObject = e.path
        }
        if !m.items.isEmpty { m.addItem(.separator()) }
        for (t, id) in [(L("Merge PDFs…"), "merge"), (L("Split a PDF…"), "split"), (L("Protect or Unlock Files…"), "protect")] {
            let i = m.addItem(withTitle: t, action: #selector(dockTool(_:)), keyEquivalent: ""); i.target = self; i.representedObject = id
        }
        return m
    }
    @objc func openDockRecent(_ s: NSMenuItem) {
        guard let p = s.representedObject as? String else { return }
        NSDocumentController.shared.openDocument(withContentsOf: URL(fileURLWithPath: p), display: true) { _, _, _ in }
    }
    @objc func dockTool(_ s: NSMenuItem) { if let id = s.representedObject as? String { runTool(id) } }

    /// Window › Cascade / Tile Horizontally / Tile Vertically (T-A1.88).
    @objc func arrangeDocumentWindows(_ s: Any?) {
        let mode = [WindowArrangement.cascade, .tileHorizontally, .tileVertically][max(0, min(2, (s as? NSMenuItem)?.tag ?? 0))]
        let wins = documentWindows
        guard let area = (wins.first?.screen ?? NSScreen.main)?.visibleFrame else { return }
        for (w, f) in zip(wins, mode.frames(count: wins.count, in: area)) {
            w.setFrame(NSRect(origin: f.origin, size: NSSize(width: max(f.width, w.minSize.width), height: max(f.height, w.minSize.height))), display: true)
        }
    }

    /// Window › Close All Documents: each document with changes asks as usual.
    @objc func closeAllDocumentWindows(_ s: Any?) {
        NSDocumentController.shared.closeAllDocuments(withDelegate: nil, didCloseAllSelector: nil, contextInfo: nil)
    }

    func applicationDidFinishLaunching(_ n: Notification) {
        wireModels()
        AppDelegate.watchFolders.start()
        // Shortcuts and Siri actions (M21).
        ShortcutsJobs.connect()
        // Printed documents sent from the print dialog's PDF menu (M19).
        if !AppModel.shared.isSelfTest { PrintAssistantModel.shared.startWatching() }
        AppModel.shared.settings.onChange = { [weak self] _ in self?.settingsChanged() }
        applyAutosave()
        // Started to open files (Finder, `open`, drag to the Dock): those documents may still be loading here, so the
        // start window ("when no document is open") stays closed.
        let openingFiles = (n.userInfo?[NSApplication.launchIsDefaultUserInfoKey] as? Bool) == false
        DispatchQueue.main.async {
            if let u = Self.startupFileURL(AppModel.shared.settings.settings) {
                NSDocumentController.shared.openDocument(withContentsOf: u, display: true) { _, _, _ in }
            } else if !openingFiles, NSDocumentController.shared.documents.isEmpty, AppModel.shared.settings.settings.showStartWindowAtLaunch { self.showStartWindow(nil) }
        }
        if Updates.isDue(AppModel.shared.settings.settings.updateFrequency, last: AppModel.shared.settings.settings.lastUpdateCheck) {
            DispatchQueue.main.asyncAfter(deadline: .now() + 5) { self.checkForUpdates(automatic: true) }
        }
    }

    func applicationShouldOpenUntitledFile(_ s: NSApplication) -> Bool { false }
    func applicationShouldHandleReopen(_ s: NSApplication, hasVisibleWindows: Bool) -> Bool {
        if !hasVisibleWindows { showStartWindow(nil) }
        return true
    }
    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool { true }

    func wireModels() {
        startModel.openPanel = { NSDocumentController.shared.openDocument(nil) }
        startModel.openURLPrompt = { [weak self] in self?.openFromWebAddress(nil) }
        startModel.openFiles = { [weak self] urls in self?.open(urls) }
        startModel.runTool = { [weak self] id in self?.runTool(id) }
        startModel.runCommand = { [weak self] c in self?.run(c) }
        startModel.commandItems = { [weak self] in self?.commandItems() ?? [] }
        paletteModel.items = { [weak self] in self?.commandItems() ?? [] }
        paletteModel.run = { [weak self] c in self?.run(c) }
        settingsModel.checkNow = { [weak self] in self?.checkForUpdates(automatic: false) }
        searchModel.openHit = { hit, text in
            NSDocumentController.shared.openDocument(withContentsOf: hit.url, display: true) { doc, _, _ in
                guard let wc = doc?.windowControllers.first as? DocumentWindowController else { return }
                wc.viewer.go(toPage: hit.page)
                wc.searchField.stringValue = text
                wc.find(text)
            }
        }
    }

    func open(_ urls: [URL]) {
        for u in urls { NSDocumentController.shared.openDocument(withContentsOf: u, display: true) { _, _, _ in } }
    }

    /// Recovery copies (T-A15.34, T-A16.13): macOS keeps them outside the user's files and offers them after a crash.
    func applyAutosave() {
        let m = AppModel.shared.settings.settings.autosaveMinutes
        NSDocumentController.shared.autosavingDelay = m > 0 ? TimeInterval(m * 60) : 0
    }

    func settingsChanged() {
        applyAutosave()
        MainMenu.updateAI(NSApp.mainMenu)
        for d in NSDocumentController.shared.documents {
            for wc in d.windowControllers { (wc as? DocumentWindowController)?.settingsChanged() }
        }
        settingsModel.reload()
    }

    // MARK: windows

    @objc func newFromScanner(_ s: Any?) { ScannerWindowController.show(into: nil) }
    @objc func showStartWindow(_ s: Any?) {
        if startWindow == nil {
            let w = NSWindow(contentViewController: NSHostingController(rootView: StartView(model: startModel)))
            w.title = AppInfo.name
            w.setContentSize(NSSize(width: 900, height: 600))
            w.contentMinSize = NSSize(width: 680, height: 460)
            w.setFrameAutosaveName("StartWindow")
            w.isReleasedWhenClosed = false
            startWindow = w
        }
        startWindow?.makeKeyAndOrderFront(nil)
    }

    @objc func showSettings(_ s: Any?) {
        if settingsWindow == nil {
            let w = NSWindow(contentViewController: NSHostingController(rootView: SettingsView(model: settingsModel)))
            w.title = L("Settings"); w.isReleasedWhenClosed = false
            w.styleMask.insert(.resizable)
            // First time: a roomy size (the smallest one cuts the tab names); later where the user left it.
            if !w.setFrameUsingName("SettingsWindow") { w.setContentSize(NSSize(width: 880, height: 640)); w.center() }
            w.setFrameAutosaveName("SettingsWindow")
            settingsWindow = w
        }
        settingsModel.reload()
        settingsWindow?.makeKeyAndOrderFront(nil)
    }

    @objc func showHelp(_ s: Any?) {
        if helpWindow == nil {
            let w = NSWindow(contentViewController: NSHostingController(rootView: HelpView()))
            w.title = L("{app} Help"); w.isReleasedWhenClosed = false; w.styleMask.insert(.resizable)
            w.setFrameAutosaveName("HelpWindow")
            helpWindow = w
        }
        helpWindow?.makeKeyAndOrderFront(nil)
    }

    @objc func showAbout(_ s: Any?) {
        var credits = L("Free and open source (MIT licence). Documents never leave your Mac.")
        if let h = AppInfo.homePage { credits += "\n" + h.absoluteString }
        NSApp.orderFrontStandardAboutPanel(options: [.credits: NSAttributedString(string: credits, attributes: [.font: NSFont.systemFont(ofSize: 11)]),
                                                     .applicationName: AppInfo.name])
    }

    @objc func reportProblem(_ s: Any?) {
        if let r = AppInfo.repository { AppModel.shared.gateway.open(r.appendingPathComponent("issues")) }
    }
    @objc func openWebsite(_ s: Any?) { if let h = AppInfo.homePage { AppModel.shared.gateway.open(h) } }

    @objc func showCommandPalette(_ s: Any?) {
        if palette == nil {
            let p = PalettePanel(contentRect: NSRect(x: 0, y: 0, width: 520, height: 60), styleMask: [.titled, .fullSizeContentView],
                                 backing: .buffered, defer: true)
            p.titleVisibility = .hidden; p.titlebarAppearsTransparent = true; p.isFloatingPanel = true
            p.hidesOnDeactivate = true; p.isReleasedWhenClosed = false
            p.contentViewController = NSHostingController(rootView: CommandPaletteView(model: paletteModel, close: { [weak p] in p?.orderOut(nil) }))
            palette = p
        }
        paletteModel.query = ""; paletteModel.selection = 0
        palette?.center()
        palette?.makeKeyAndOrderFront(nil)
    }

    // MARK: search across many PDFs (T-A1.56)

    @objc func showFolderSearch(_ s: Any?) {
        if searchWindow == nil {
            let w = NSWindow(contentViewController: NSHostingController(rootView: FolderSearchView(model: searchModel)))
            w.title = L("Search in Many PDFs"); w.isReleasedWhenClosed = false; w.styleMask.insert(.resizable)
            w.setFrameAutosaveName("FolderSearchWindow")
            searchWindow = w
        }
        if let sel = (NSApp.mainWindow?.windowController as? DocumentWindowController)?.viewer.pdfView.currentSelection?.string,
           !sel.isEmpty, searchModel.text.isEmpty { searchModel.text = sel }
        searchWindow?.makeKeyAndOrderFront(nil)
    }

    // MARK: named sessions (T-A15.9)

    /// The open documents with their current pages, front window first.
    func currentSession(named name: String) -> SavedSession {
        var files: [SavedSession.File] = []
        let ordered = NSApp.orderedWindows.compactMap { $0.windowController as? DocumentWindowController }
        let rest = NSDocumentController.shared.documents.flatMap { $0.windowControllers.compactMap { $0 as? DocumentWindowController } }
        for wc in ordered + rest {
            guard let u = wc.pdfDoc?.fileURL, !files.contains(where: { $0.path == u.path }) else { continue }
            files.append(.init(path: u.path, bookmark: try? u.bookmarkData(), page: wc.viewer.currentPageIndex))
        }
        return SavedSession(name: name, saved: Date(), files: files)
    }

    @objc func saveSession(_ s: Any?) {
        let current = currentSession(named: "")
        guard !current.files.isEmpty else {
            AppModel.shared.gateway.alert(L("No documents are open"), L("A session remembers the documents you have open. Open some PDFs first."))
            return
        }
        guard let name = AppModel.shared.gateway.ask(L("Save Session"), String(format: L("%d documents and their pages will be remembered."), current.files.count),
                                                     placeholder: L("Session name"), secure: false, initial: "", okTitle: L("Save"))?
            .trimmingCharacters(in: .whitespaces), !name.isEmpty else { return }
        var session = current; session.name = name
        AppModel.shared.sessions.save(session)
    }

    @objc func saveSessionToFile(_ s: Any?) {
        let session = currentSession(named: L("Session"))
        guard !session.files.isEmpty,
              let u = AppModel.shared.gateway.saveLocation(suggestedName: L("Session") + ".pdfsession", types: [.json]) else { return }
        try? SessionStore.fileData(session).write(to: u, options: .atomic)
    }

    @objc func openSessionFile(_ s: Any?) {
        guard let u = AppModel.shared.gateway.chooseItems(folders: false, types: [.json, .data], multiple: false)?.first else { return }
        guard let d = try? Data(contentsOf: u), let session = try? SessionStore.read(fileData: d) else {
            AppModel.shared.gateway.alert(L("This isn’t a session file"), L("Choose a file saved with File > Sessions > Save Session to File."))
            return
        }
        open(session)
    }

    @objc func openSavedSession(_ i: NSMenuItem) {
        if let name = i.representedObject as? String, let session = AppModel.shared.sessions.sessions.first(where: { $0.name == name }) { open(session) }
    }
    @objc func deleteSavedSession(_ i: NSMenuItem) {
        if let name = i.representedObject as? String { AppModel.shared.sessions.remove(name) }
    }

    /// Opens every file of a session at its page; files that went missing are listed afterwards.
    func open(_ session: SavedSession) {
        var missing: [String] = []
        for f in session.files {
            var url = URL(fileURLWithPath: f.path)
            if !FileManager.default.fileExists(atPath: f.path), let b = f.bookmark {
                var stale = false
                if let r = try? URL(resolvingBookmarkData: b, bookmarkDataIsStale: &stale) { url = r }
            }
            guard FileManager.default.fileExists(atPath: url.path) else { missing.append((f.path as NSString).lastPathComponent); continue }
            NSDocumentController.shared.openDocument(withContentsOf: url, display: true) { doc, _, _ in
                (doc?.windowControllers.first as? DocumentWindowController)?.viewer.go(toPage: f.page)
            }
        }
        if !missing.isEmpty {
            AppModel.shared.gateway.alert(L("Some files of this session can’t be found"), missing.joined(separator: "\n"))
        }
    }

    /// Apps that open PDFs, for File > Open With (T-A15.15); this app itself is left out.
    func openWithApps(for url: URL) -> [URL] {
        let me = Bundle.main.bundleURL.standardizedFileURL
        return NSWorkspace.shared.urlsForApplications(toOpen: url).filter { $0.standardizedFileURL != me }
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
    }
    @objc func openWithApp(_ i: NSMenuItem) {
        guard let app = i.representedObject as? URL,
              let url = (NSApp.mainWindow?.windowController as? DocumentWindowController)?.pdfDoc?.fileURL else { return }
        AppModel.shared.gateway.open(url, withApp: app)
    }

    /// Fills File > Sessions and File > Open With each time they open.
    func menuNeedsUpdate(_ menu: NSMenu) {
        if menu.identifier?.rawValue == "openwith" {
            menu.removeAllItems()
            guard let url = (NSApp.mainWindow?.windowController as? DocumentWindowController)?.pdfDoc?.fileURL else {
                let i = NSMenuItem(title: L("Open a Document First"), action: nil, keyEquivalent: ""); i.isEnabled = false; menu.addItem(i); return
            }
            for app in openWithApps(for: url) {
                let i = NSMenuItem(title: FileManager.default.displayName(atPath: app.path), action: #selector(openWithApp(_:)), keyEquivalent: "")
                i.target = self; i.representedObject = app
                i.image = NSWorkspace.shared.icon(forFile: app.path); i.image?.size = NSSize(width: 16, height: 16)
                menu.addItem(i)
            }
            return
        }
        guard menu.identifier?.rawValue == "sessions" else { return }
        while menu.items.count > 4 { menu.removeItem(at: 4) }
        let list = AppModel.shared.sessions.list
        menu.addItem(.separator())
        if list.isEmpty { let i = NSMenuItem(title: L("No Saved Sessions"), action: nil, keyEquivalent: ""); i.isEnabled = false; menu.addItem(i); return }
        for sess in list {
            let i = NSMenuItem(title: "\(sess.name) (\(sess.files.count))", action: #selector(openSavedSession(_:)), keyEquivalent: "")
            i.target = self; i.representedObject = sess.name
            menu.addItem(i)
        }
        let del = NSMenu(title: L("Delete Session"))
        for sess in list {
            let i = NSMenuItem(title: sess.name, action: #selector(deleteSavedSession(_:)), keyEquivalent: "")
            i.target = self; i.representedObject = sess.name
            del.addItem(i)
        }
        let di = NSMenuItem(title: L("Delete Session"), action: nil, keyEquivalent: ""); di.submenu = del
        menu.addItem(.separator()); menu.addItem(di)
    }

    // MARK: open from a web address (T-A1.3)

    @objc func openFromWebAddress(_ s: Any?) {
        guard let text = AppModel.shared.gateway.ask(L("Open from Web Address"), L("Type or paste the address of a PDF."),
                                                     placeholder: "https://", secure: false, initial: "", okTitle: L("Open")),
              let url = URL(string: text.trimmingCharacters(in: .whitespaces)), ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { return }
        WebDownload(url: url, folder: AppModel.shared.dataFolder.appendingPathComponent("Downloads")).start { [weak self] result in
            switch result {
            case .success(let file): self?.open([file])
            case .failure(let e):
                AppModel.shared.gateway.alert(L("The PDF couldn’t be downloaded"), e.localizedDescription, buttons: [L("OK")],
                                              style: .warning, suppressionID: nil, window: nil)
            }
        }
    }

    // MARK: tools and commands

    func runTool(_ id: String) {
        switch id {
        case "open": NSDocumentController.shared.openDocument(nil)
        case "openURL": openFromWebAddress(nil)
        case "slideshow":
            if let wc = NSApp.mainWindow?.windowController as? DocumentWindowController { wc.startSlideshowFromBeginning(nil) }
            else {
                AppModel.shared.gateway.alert(L("Open a PDF first"), L("The slideshow shows the document in the front window. Open a PDF, then choose Slideshow."))
            }
        case "merge": showMergeTool(nil)
        case "compare": showCompareTool(nil)
        case "batch": showBatchTool(nil)
        case "forms":
            // With a document in front: form editing; otherwise the Forms tool (populate, collect).
            if let wc = NSApp.mainWindow?.windowController as? DocumentWindowController { if wc.forms.mode == .fill { wc.togglePrepareForm(nil) } }
            else { showFormsTool(nil) }
        case "split": showSplitTool(nil)
        case "protect", "unlock":
            // The front document gets the dialog; with none open, the many-files tool.
            if let wc = NSApp.mainWindow?.windowController as? DocumentWindowController {
                id == "protect" ? wc.changeProtection(nil) : wc.removeProtection(nil)
            } else {
                fileSecurityModel.mode = id == "protect" ? .protect : .unlock
                showFileSecurityTool(nil)
            }
        case "metadata":
            if let wc = NSApp.mainWindow?.windowController as? DocumentWindowController { wc.showProperties(nil) } else { showMetadataTable(nil) }
        case "fromImages", "fromOffice": newFromFiles(nil)
        case "extract", "organise", "nup", "ocr", "compress", "sign", "watermark", "pageNumbers", "toImages", "toOffice", "pdfa", "redact", "edit", "ai", "measure":
            // These work on one document: the front one, or a PDF the user picks.
            let act: (DocumentWindowController) -> Void = { wc in
                switch id {
                case "extract": wc.extractPagesDialog(nil)
                case "organise": wc.showGrid(true)
                case "ocr": wc.makeSearchable(nil)
                case "compress": wc.reduceFileSize(nil)
                case "sign": wc.signToolFromCatalog()
                case "watermark": wc.addWatermark(nil)
                case "pageNumbers": wc.addPageNumbers(nil)
                case "toImages": wc.exportDocument(ExportFormat.images)
                case "toOffice": wc.exportDocument(ExportFormat.word)
                case "pdfa": wc.checkStandards(nil)
                case "redact": wc.markAreaForRedaction(nil)
                case "edit": if !wc.content.active { wc.toggleContentEditing(nil) }
                case "ai": wc.showAIAssistant(nil)
                case "measure": wc.showMeasurements(nil)
                default: wc.sheetLayoutDialog(nil)
                }
            }
            if let wc = NSApp.mainWindow?.windowController as? DocumentWindowController { act(wc); return }
            guard let u = AppModel.shared.gateway.chooseItems(folders: false, types: [.pdf], multiple: false)?.first else { return }
            NSDocumentController.shared.openDocument(withContentsOf: u, display: true) { doc, _, _ in
                if let wc = doc?.windowControllers.first as? DocumentWindowController { DispatchQueue.main.async { act(wc) } }
            }
        default: break
        }
    }

    let populateFormsModel = PopulateFormsModel()
    let collectFormDataModel = CollectFormDataModel()
    @objc func showFormsTool(_ s: Any?) {
        ToolWindow.show(id: "forms", title: L("Forms"), size: NSSize(width: 640, height: 760)) {
            FormsToolView(populate: populateFormsModel, collect: collectFormDataModel)
        }
    }
    /// Forms > Populate Forms…: the front form is the template.
    @objc func populateForms(_ s: Any?) {
        if let u = (NSApp.mainWindow?.windowController as? DocumentWindowController)?.pdfDoc?.fileURL, populateFormsModel.template != u { populateFormsModel.setTemplate(u) }
        showFormsTool(nil)
    }
    @objc func collectFormData(_ s: Any?) {
        if let u = (NSApp.mainWindow?.windowController as? DocumentWindowController)?.pdfDoc?.fileURL { collectFormDataModel.add([u]) }
        showFormsTool(nil)
    }

    let fileSecurityModel = FileSecurityModel()
    let metadataTableModel = MetadataTableModel()
    @objc func showFileSecurityTool(_ s: Any?) {
        ToolWindow.show(id: "fileSecurity", title: L("Protect or Unlock Files"), size: NSSize(width: 640, height: 620)) { FileSecurityView(model: fileSecurityModel) }
    }
    @objc func showMetadataTable(_ s: Any?) {
        ToolWindow.show(id: "metadataTable", title: L("Metadata of Many Files"), size: NSSize(width: 820, height: 520)) { MetadataTableView(model: metadataTableModel) }
    }
    let mergeModel = MergeModel()
    let splitModel = SplitModel()
    @objc func showMergeTool(_ s: Any?) {
        ToolWindow.show(id: "merge", title: L("Merge"), size: NSSize(width: 720, height: 640)) { MergeView(model: mergeModel) }
    }
    @objc func showSplitTool(_ s: Any?) {
        if splitModel.file == nil, let d = NSApp.mainWindow?.windowController as? DocumentWindowController, let u = d.pdfDoc?.fileURL { splitModel.choose(u) }
        ToolWindow.show(id: "split", title: L("Split"), size: NSSize(width: 680, height: 640)) { SplitView(model: splitModel) }
    }

    /// Tools, menu commands, settings and recent files, for ⌘K and the start window's search.
    func commandItems() -> [CommandItem] {
        var items = ToolCatalog.available.map { CommandItem(id: "tool:" + $0.id, title: $0.title, kind: .tool, keywords: $0.keywords) }
        menuCommands = [:]
        func walk(_ m: NSMenu, path: [String]) {
            for i in m.items where !i.isSeparatorItem && !i.isHidden {
                if let sub = i.submenu { if sub.title != "Services" { walk(sub, path: path + [i.title]) }; continue }
                guard i.action != nil, !i.title.isEmpty else { continue }
                let id = "menu:" + (path + [i.title]).joined(separator: "/")
                menuCommands[id] = i
                items.append(CommandItem(id: id, title: i.title, kind: .command, keywords: path))
            }
        }
        if let m = NSApp.mainMenu { walk(m, path: []) }
        items += [("Settings: open in tabs or windows", "General"), ("Settings: page colours", "Viewing"), ("Settings: default zoom and layout", "Viewing"),
                  ("Settings: where tools save results", "Tools"), ("Settings: read-aloud voice", "Read Aloud"), ("Settings: update checks", "Updates")]
            .map { CommandItem(id: "setting:" + $0.1, title: L($0.0), kind: .setting) }
        items += AppModel.shared.library.recent().prefix(20).map { CommandItem(id: "file:" + $0.path, title: $0.name, kind: .file) }
        return items
    }

    func run(_ c: CommandItem) {
        let parts = c.id.split(separator: ":", maxSplits: 1).map(String.init)
        guard parts.count == 2 else { return }
        switch parts[0] {
        case "tool": runTool(parts[1])
        case "setting": showSettings(nil)
        case "file": open([URL(fileURLWithPath: parts[1])])
        case "menu":
            if let i = menuCommands[c.id], let a = i.action { NSApp.sendAction(a, to: i.target, from: i) }
        default: break
        }
    }

    // MARK: updates (T-A15.50)

    @objc func checkForUpdatesMenu(_ s: Any?) { checkForUpdates(automatic: false) }

    func checkForUpdates(automatic: Bool) {
        guard let feed = AppInfo.updateFeed else {
            if !automatic { AppModel.shared.gateway.alert(L("Update checks are off in this build"), "") }
            return
        }
        var req = URLRequest(url: feed); req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        req.setValue("GrabwellApp", forHTTPHeaderField: "User-Agent")
        URLSession.shared.dataTask(with: req) { data, _, err in
            DispatchQueue.main.async {
                AppModel.shared.settings.update { $0.lastUpdateCheck = Date() }
                guard let data, err == nil else {
                    if !automatic { AppModel.shared.gateway.alert(L("Couldn’t check for updates"), err?.localizedDescription ?? "") }
                    return
                }
                let s = AppModel.shared.settings.settings
                switch Updates.outcome(current: AppInfo.version, newest: Updates.newest(in: data), skipped: automatic ? s.skippedVersion : nil) {
                case .upToDate, .skipped:
                    if !automatic { AppModel.shared.gateway.alert(L("{app} is up to date"), String(format: L("Version %@ is the newest."), AppInfo.version)) }
                case .available(let r):
                    let b = AppModel.shared.gateway.alert(String(format: L("Version %@ is available"), r.version),
                                                          String(format: L("You have version %@.\n\n%@"), AppInfo.version, String(r.notes.prefix(600))),
                                                          buttons: [L("Download"), L("Later"), L("Skip This Version")], style: .informational,
                                                          suppressionID: automatic ? PromptCatalog.updateAvailable : nil, window: nil)
                    if b == 0, let u = r.dmg ?? r.page { AppModel.shared.gateway.open(u) }
                    if b == 2 { AppModel.shared.settings.update { $0.skippedVersion = r.version } }
                }
            }
        }.resume()
    }
}

/// Downloads a PDF from a web address into the app's downloads folder, asking for a user name and password when the
/// site wants them.
final class WebDownload: NSObject, URLSessionTaskDelegate {
    let url: URL, folder: URL
    private var session: URLSession?
    init(url: URL, folder: URL) { self.url = url; self.folder = folder }
    private static var running: [WebDownload] = []

    func start(_ done: @escaping (Result<URL, Error>) -> Void) {
        Self.running.append(self)
        let s = URLSession(configuration: .ephemeral, delegate: self, delegateQueue: .main)
        session = s
        s.downloadTask(with: url) { tmp, resp, err in
            defer { Self.running.removeAll { $0 === self } }
            if let err { DispatchQueue.main.async { done(.failure(err)) }; return }
            guard let tmp else { return }
            try? FileManager.default.createDirectory(at: self.folder, withIntermediateDirectories: true)
            var name = resp?.suggestedFilename ?? self.url.lastPathComponent
            if name.isEmpty { name = "download.pdf" }
            if !name.lowercased().hasSuffix(".pdf") { name += ".pdf" }
            let base = (name as NSString).deletingPathExtension
            let dest = OutputNaming.freeURL(directory: self.folder, base: base, suffix: nil)
            do { try FileManager.default.moveItem(at: tmp, to: dest); DispatchQueue.main.async { done(.success(dest)) } }
            catch { DispatchQueue.main.async { done(.failure(error)) } }
        }.resume()
    }

    func urlSession(_ s: URLSession, task: URLSessionTask, didReceive ch: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        let m = ch.protectionSpace.authenticationMethod
        guard m == NSURLAuthenticationMethodHTTPBasic || m == NSURLAuthenticationMethodHTTPDigest, ch.previousFailureCount < 3 else {
            return completionHandler(.performDefaultHandling, nil)
        }
        let host = ch.protectionSpace.host
        guard let user = AppModel.shared.gateway.ask(L("Sign In"), String(format: L("%@ asks for a user name and password."), host),
                                                     placeholder: L("User name"), secure: false, initial: "", okTitle: L("Next")),
              let pw = AppModel.shared.gateway.ask(L("Sign In"), String(format: L("Password for %@ at %@"), user, host),
                                                   placeholder: L("Password"), secure: true, initial: "", okTitle: L("Sign In")) else {
            return completionHandler(.cancelAuthenticationChallenge, nil)
        }
        completionHandler(.useCredential, URLCredential(user: user, password: pw, persistence: .forSession))
    }
}
