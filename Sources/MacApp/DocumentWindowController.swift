import AppKit
import PDFKit
import PDFToolboxCore

/// A document window (T-A16.1): sidebar, page area, toolbar; native tabs when "Open documents in: tabs" is set.
final class DocumentWindowController: NSWindowController, NSToolbarDelegate, NSSearchFieldDelegate, PDFDocumentDelegate,
                                      NSSharingServicePickerToolbarItemDelegate, NSWindowDelegate, NSMenuItemValidation {
    let viewer = ViewerController()
    let sidebar = SidebarController()
    let split = NSSplitViewController()
    var sidebarItem: NSSplitViewItem!
    /// The commenting layer (M4).
    lazy var comments = CommentController(window: self)
    /// The forms layer (M5).
    lazy var forms = FormController(window: self)
    lazy var content = ContentEditController(window: self)
    /// Certificate signatures of this document (M6).
    lazy var signatures = SignatureController(window: self)
    /// The hand-signature chooser menu, kept for the self-test instead of shown.
    var handMenuForTest: NSMenu?
    let searchField = NSSearchField()
    let pageField = NSTextField()
    var pendingResults: [PDFSelection] = []
    private(set) var resultIndex = -1
    var matchCase = false
    var wholeWords = false
    /// Find ignores accents (é = e) and treats full- and half-width characters alike (T-A1.106).
    var ignoreAccents = true
    var ignoreWidth = true
    var findOptions: NSString.CompareOptions {
        var o: NSString.CompareOptions = matchCase ? [] : [.caseInsensitive]
        if ignoreAccents { o.insert(.diacriticInsensitive) }
        if ignoreWidth { o.insert(.widthInsensitive) }
        return o
    }
    var pdfDoc: PDFFileDocument? { document as? PDFFileDocument }
    /// The page grid (M2), shown over the page area when View > Page Grid is on.
    let pageGrid = PageGridController()

    static let minSize = NSSize(width: 640, height: 420)

    convenience init(document: PDFFileDocument) {
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1000, height: 760),
                         styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: true)
        w.contentMinSize = Self.minSize
        w.tabbingIdentifier = "pdf-document"
        w.tabbingMode = AppModel.shared.settings.settings.openIn == .tab ? .preferred : .disallowed
        self.init(window: w)
        // First window: 60% × 80% of the screen, centred (T-A16.12); later the last size and place.
        if let s = NSScreen.main?.visibleFrame {
            w.setFrame(NSRect(x: 0, y: 0, width: max(Self.minSize.width, s.width * 0.6), height: max(Self.minSize.height, s.height * 0.8)), display: false)
            w.center()
        }
        windowFrameAutosaveName = "PDFDocumentWindow"
        w.delegate = self
        sidebarItem = NSSplitViewItem(sidebarWithViewController: sidebar)
        sidebarItem.minimumThickness = 170; sidebarItem.maximumThickness = 420
        split.addSplitViewItem(sidebarItem)
        let main = NSSplitViewItem(viewController: viewer)
        main.minimumThickness = 360
        split.addSplitViewItem(main)
        split.splitView.autosaveName = "PDFDocumentSplit"
        w.contentViewController = split
        w.setContentSize(w.frame.size)
        let tb = NSToolbar(identifier: "PDFDocumentToolbar")
        tb.delegate = self; tb.displayMode = .iconOnly; tb.allowsUserCustomization = true; tb.autosavesConfiguration = true
        w.toolbar = tb
        w.toolbarStyle = .unified
    }

    /// AppKit attaches the document after the controller is made: show it then.
    override var document: AnyObject? {
        didSet { if document != nil, viewer.pdfView.document == nil { loadDocument() } }
    }

    func loadDocument() {
        guard let d = pdfDoc, let pdf = d.pdf else { return }
        // A protected document is shown only after it is unlocked with its password.
        if pdf.isLocked { return }
        pdf.delegate = self
        viewer.show(pdf, documentURL: d.fileURL)
        sidebar.attach(viewer, url: d.fileURL)
        setupComments()
        setupForms()
        setupContentEditing()
        setupSignatures()
        viewer.onPageChange = { [weak self] in self?.updatePageField(); self?.navigatorRefresh() }
        d.onPagesChanged = { [weak self] in self?.pagesChanged() }
        updatePageField()
        refreshNotices()
        if let url = d.fileURL { AppModel.shared.library.opened(url, pageCount: pdf.pageCount) }
    }

    override func windowTitle(forDocumentDisplayName displayName: String) -> String {
        if let t = pdfDoc?.pdf?.documentAttributes?[PDFDocumentAttribute.titleAttribute] as? String, !t.isEmpty, t != displayName {
            return displayName
        }
        return displayName
    }

    /// Asks for the open password of a locked PDF. Cancelling closes the document; there is no way around it.
    func askPasswordIfNeeded() -> Bool {
        guard let d = pdfDoc, d.needsPassword else { return true }
        if d.unlockWithSessionPasswords() { loadDocument(); return true }
        var detail = String(format: L("“%@” is protected with a password. Type it to open the document."), d.displayName)
        for _ in 0..<5 {
            guard let pw = AppModel.shared.gateway.ask(L("Password Required"), detail, placeholder: L("Password"), secure: true,
                                                       initial: "", okTitle: L("Open")) else { return false }
            if d.unlock(pw) { loadDocument(); return true }
            detail = L("That password isn’t right. Try again.")
        }
        return false
    }

    override func showWindow(_ sender: Any?) {
        super.showWindow(sender)
        if !askPasswordIfNeeded() { pdfDoc?.close() }
    }

    // MARK: toolbar (T-A15.10)

    static let ids: [NSToolbarItem.Identifier] = [.toggleSidebar, .sidebarTrackingSeparator, .init("nav"), .init("page"),
                                                   .init("zoom"), .init("layout"), .init("tool"), .init("annotate"), .flexibleSpace, .init("rotate"),
                                                   .init("share"), .init("search")]
    func toolbarDefaultItemIdentifiers(_ t: NSToolbar) -> [NSToolbarItem.Identifier] { Self.ids }
    func toolbarAllowedItemIdentifiers(_ t: NSToolbar) -> [NSToolbarItem.Identifier] {
        Self.ids + [.init("print"), .init("theme"), .init("speak"), .space, .init("slideshow")]
    }

    func toolbar(_ t: NSToolbar, itemForItemIdentifier id: NSToolbarItem.Identifier, willBeInsertedIntoToolbar: Bool) -> NSToolbarItem? {
        func button(_ symbol: String, _ label: String, _ action: Selector) -> NSToolbarItem {
            let i = NSToolbarItem(itemIdentifier: id)
            i.image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)
            i.label = label; i.toolTip = label; i.action = action; i.target = self; i.isBordered = true
            return i
        }
        switch id.rawValue {
        case "nav":
            let g = NSToolbarItemGroup(itemIdentifier: id, images: [NSImage(systemSymbolName: "chevron.up", accessibilityDescription: L("Previous Page"))!,
                                                                    NSImage(systemSymbolName: "chevron.down", accessibilityDescription: L("Next Page"))!],
                                       selectionMode: .momentary, labels: [L("Previous"), L("Next")], target: self, action: #selector(navClicked(_:)))
            g.label = L("Page")
            return g
        case "page":
            let i = NSToolbarItem(itemIdentifier: id)
            pageField.placeholderString = L("Page")
            pageField.alignment = .center
            pageField.target = self; pageField.action = #selector(pageTyped)
            pageField.widthAnchor.constraint(equalToConstant: 90).isActive = true
            i.view = pageField; i.label = L("Go to Page")
            return i
        case "zoom":
            let g = NSToolbarItemGroup(itemIdentifier: id, images: [NSImage(systemSymbolName: "minus.magnifyingglass", accessibilityDescription: L("Zoom Out"))!,
                                                                    NSImage(systemSymbolName: "plus.magnifyingglass", accessibilityDescription: L("Zoom In"))!],
                                       selectionMode: .momentary, labels: [L("Zoom Out"), L("Zoom In")], target: self, action: #selector(zoomClicked(_:)))
            g.label = L("Zoom")
            return g
        case "layout":
            let i = NSMenuToolbarItem(itemIdentifier: id)
            i.image = NSImage(systemSymbolName: "rectangle.split.2x1", accessibilityDescription: L("Layout"))
            i.label = L("Layout"); i.showsIndicator = true
            let m = NSMenu()
            for l in PageLayout.allCases { let it = m.addItem(withTitle: l.title, action: #selector(chooseLayout(_:)), keyEquivalent: ""); it.target = self; it.representedObject = l.rawValue }
            m.addItem(.separator())
            for z in ZoomMode.allCases where z != .custom { let it = m.addItem(withTitle: z.title, action: #selector(chooseZoom(_:)), keyEquivalent: ""); it.target = self; it.representedObject = z.rawValue }
            i.menu = m
            return i
        case "theme":
            let i = NSMenuToolbarItem(itemIdentifier: id)
            i.image = NSImage(systemSymbolName: "circle.lefthalf.filled", accessibilityDescription: L("Page Colours"))
            i.label = L("Page Colours")
            let m = NSMenu()
            for th in ReadingTheme.allCases { let it = m.addItem(withTitle: th.title, action: #selector(chooseTheme(_:)), keyEquivalent: ""); it.target = self; it.representedObject = th.rawValue }
            i.menu = m
            return i
        case "tool":
            let g = NSToolbarItemGroup(itemIdentifier: id, images: [NSImage(systemSymbolName: "character.cursor.ibeam", accessibilityDescription: L("Select Text"))!,
                                                                    NSImage(systemSymbolName: "hand.raised", accessibilityDescription: L("Hand"))!,
                                                                    NSImage(systemSymbolName: "plus.magnifyingglass", accessibilityDescription: L("Zoom Tool"))!,
                                                                    NSImage(systemSymbolName: "camera.viewfinder", accessibilityDescription: L("Snapshot"))!],
                                       selectionMode: .selectOne, labels: [L("Select"), L("Hand"), L("Zoom"), L("Snapshot")], target: self, action: #selector(toolClicked(_:)))
            g.label = L("Tool"); g.selectedIndex = viewer.pdfView.tool.rawValue
            toolGroup = g
            return g
        case "annotate": return annotateToolbarItem(id)
        case "rotate": return button("rotate.right", L("Rotate View"), #selector(rotateViewRight(_:)))
        case "print": return button("printer", L("Print"), #selector(NSDocument.printDocument(_:)))
        case "speak": return button("speaker.wave.2", L("Read Aloud"), #selector(toggleSpeaking(_:)))
        case "slideshow": return button("play.rectangle", L("Slideshow"), #selector(startSlideshow(_:)))
        case "share":
            let i = NSSharingServicePickerToolbarItem(itemIdentifier: id)
            i.delegate = self; i.label = L("Share")
            return i
        case "search":
            let i = NSSearchToolbarItem(itemIdentifier: id)
            searchField.placeholderString = L("Search")
            searchField.delegate = self
            searchField.target = self; searchField.action = #selector(searchSubmitted)
            searchField.sendsWholeSearchString = true
            searchField.searchMenuTemplate = searchMenu()
            i.searchField = searchField
            i.label = L("Search")
            return i
        default: return nil
        }
    }

    func items(for item: NSSharingServicePickerToolbarItem) -> [Any] { pdfDoc?.fileURL.map { [$0] } ?? [] }

    // MARK: navigation

    @objc func navClicked(_ g: NSToolbarItemGroup) { g.selectedIndex == 0 ? previousPage(nil) : nextPage(nil) }
    @objc func previousPage(_ s: Any?) { viewer.pdfView.goToPreviousPage(s) }
    @objc func nextPage(_ s: Any?) { viewer.pdfView.goToNextPage(s) }
    @objc func firstPage(_ s: Any?) { viewer.pdfView.goToFirstPage(s) }
    @objc func lastPage(_ s: Any?) { viewer.pdfView.goToLastPage(s) }
    @objc func goBack(_ s: Any?) { viewer.pdfView.goBack(s) }
    @objc func goForward(_ s: Any?) { viewer.pdfView.goForward(s) }

    func updatePageField() { pageField.stringValue = viewer.pageLabelText() }

    @objc func pageTyped() { goToPage(text: pageField.stringValue) }

    /// Accepts a page number or a page label ("iv") (T-A1.27, T-A1.29).
    @discardableResult
    func goToPage(text: String) -> Bool {
        guard let doc = viewer.pdfView.document else { return false }
        let t = text.trimmingCharacters(in: .whitespaces)
        let first = t.split(whereSeparator: { $0 == " " }).first.map(String.init) ?? t
        if let n = Int(first), n >= 1, n <= doc.pageCount { viewer.go(toPage: n - 1); return true }
        for i in 0..<doc.pageCount where doc.page(at: i)?.label?.lowercased() == first.lowercased() { viewer.go(toPage: i); return true }
        NSSound.beep(); updatePageField()
        return false
    }

    @objc func goToPageDialog(_ s: Any?) {
        let n = viewer.pageCount
        if let t = AppModel.shared.gateway.ask(L("Go to Page"), String(format: L("Type a page number (1–%d) or a page label."), n),
                                               placeholder: "", secure: false, initial: "", okTitle: L("Go")) {
            goToPage(text: t)
        }
    }

    // MARK: zoom and layout

    @objc func zoomClicked(_ g: NSToolbarItemGroup) { viewer.zoom(in: g.selectedIndex == 1) }
    @objc func zoomIn(_ s: Any?) { viewer.zoom(in: true) }
    @objc func zoomOut(_ s: Any?) { viewer.zoom(in: false) }
    @objc func actualSize(_ s: Any?) { viewer.setZoom(.actualSize) }
    @objc func fitPage(_ s: Any?) { viewer.setZoom(.fitPage) }
    @objc func fitWidth(_ s: Any?) { viewer.setZoom(.fitWidth) }
    @objc func fitHeight(_ s: Any?) { viewer.setZoom(.fitHeight) }
    @objc func chooseZoom(_ i: NSMenuItem) { if let r = i.representedObject as? String, let z = ZoomMode(rawValue: r) { viewer.setZoom(z) } }
    @objc func chooseLayout(_ i: NSMenuItem) { if let r = i.representedObject as? String, let l = PageLayout(rawValue: r) { viewer.apply(layout: l) } }
    @objc func toggleRightToLeft(_ s: Any?) { viewer.setRightToLeft(!viewer.rightToLeft) }
    @objc func rotateViewRight(_ s: Any?) { viewer.rotateView(clockwise: true) }
    @objc func rotateViewLeft(_ s: Any?) { viewer.rotateView(clockwise: false) }
    weak var toolGroup: NSToolbarItemGroup?
    @objc func toolClicked(_ g: NSToolbarItemGroup) { setTool(ToolboxPDFView.Tool(rawValue: g.selectedIndex) ?? .select) }
    func setTool(_ t: ToolboxPDFView.Tool) {
        viewer.pdfView.tool = t
        viewer.secondView?.tool = t
        if let g = toolGroup { g.selectedIndex = t.rawValue < g.subitems.count ? t.rawValue : -1 }
        if t == .snapshot { viewer.showTip(L("Drag over the page to copy that area as a picture.")) }
        if t == .zoom { viewer.showTip(L("Click to zoom in, Option-click to zoom out, or drag around an area.")) }
        if t == .readText { viewer.showTip(L("Drag over text, in a scan or a picture, to copy it as text.")) }
    }
    /// Single-key accelerators (Settings › General): letters pick viewer and comment tools.
    func toolKey(_ k: String) -> Bool {
        let viewerTools: [String: ToolboxPDFView.Tool] = ["v": .select, "h": .hand, "z": .zoom, "g": .snapshot]
        let commentTools: [String: CommentTool] = ["s": .note, "u": .highlight, "t": .typewriter, "r": .rectangle, "p": .pen]
        if let t = viewerTools[k] { comments.setTool(nil); setTool(t); return true }
        if let t = commentTools[k] { comments.setTool(t); return true }
        return false
    }
    @objc func useHandTool(_ s: Any?) { setTool(.hand) }
    @objc func useSelectTool(_ s: Any?) { setTool(.select) }
    @objc func useZoomTool(_ s: Any?) { setTool(.zoom) }
    @objc func useSnapshotTool(_ s: Any?) { setTool(.snapshot) }
    @objc func useReadTextTool(_ s: Any?) { setTool(.readText) }

    // MARK: viewing extras (T-A1.18, T-A1.20, T-A1.21, T-A1.22, T-A1.34, T-A1.74, T-A1.75)

    @objc func toggleLoupe(_ s: Any?) { viewer.pdfView.toggleLoupe() }
    @objc func toggleSplit(_ s: Any?) { viewer.toggleSplit() }
    @objc func toggleAutoscroll(_ s: Any?) { viewer.pdfView.isAutoscrolling ? viewer.pdfView.stopAutoscroll() : viewer.pdfView.startAutoscroll() }
    @objc func toggleDimmer(_ s: Any?) { viewer.dimmerOn.toggle() }
    @objc func toggleCrosshair(_ s: Any?) { viewer.pdfView.showCrosshair.toggle() }
    @objc func toggleReadingRuler(_ s: Any?) { viewer.pdfView.showReadingRuler.toggle() }
    /// Window › Float on Top (T-A16.25): this window stays above other apps' windows.
    @objc func toggleFloatOnTop(_ s: Any?) { window?.level = window?.level == .floating ? .normal : .floating }
    /// View › Text View (T-A1.113, T-A1.112): the document's text in a window of its own.
    @objc func showTextView(_ s: Any?) {
        guard let d = viewer.pdfView.document else { return }
        if textView == nil { textView = TextViewWindow(document: d, title: window?.title ?? "") }
        textView?.showWindow(nil)
    }
    /// Edit › Copy Snapshot Area as Text (T-A1.121): the text inside the area last drawn with the snapshot tool.
    @objc func copyAreaText(_ s: Any?) {
        guard let area = viewer.lastSnapshotArea, let page = viewer.pdfView.document?.page(at: area.page) else { return }
        let t = (page.selection(for: area.rect)?.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if t.isEmpty { viewer.showTip(L("There’s no text in that area. Scanned pages need text recognition first.")); return }
        AppModel.shared.gateway.copy(string: t)
        viewer.showTip(L("Text copied."))
    }

    /// File › Open Next / Previous File in Folder (T-A1.95): the neighbouring PDF replaces this one; unsaved changes
    /// are offered for saving first.
    @objc func openNeighbourFile(_ s: Any?) {
        let forward = (s as? NSMenuItem)?.tag != 1
        guard let d = pdfDoc, let url = d.fileURL, let next = FileLibrary.neighbour(of: url, forward: forward) else { return }
        let replace = {
            let opener = ToolboxDocumentController.pdfOpener ?? { u, show, done in
                NSDocumentController.shared.openDocument(withContentsOf: u, display: show, completionHandler: done)
            }
            opener(next, true) { doc, _, _ in if doc != nil, doc !== d { d.close() } }
        }
        if d.isDocumentEdited {
            let r = AppModel.shared.gateway.alert(String(format: L("Save the changes to “%@” before opening “%@”?"), d.displayName, next.lastPathComponent),
                                                  L("If you don’t save, your changes are lost."),
                                                  buttons: [L("Save"), L("Don’t Save"), L("Cancel")], window: window)
            if r == 2 { return }
            if r == 0 {
                d.save(to: url, ofType: d.fileType ?? "com.adobe.pdf", for: .saveOperation) { err in if err == nil { replace() } }
                return
            }
        }
        replace()
    }
    @objc func togglePageBoxes(_ s: Any?) { AppModel.shared.settings.update { $0.showPageBoxes.toggle() } }
    var navigatorPanel: NSPanel?
    @objc func toggleNavigator(_ s: Any?) {
        if let p = navigatorPanel, p.isVisible { p.orderOut(nil); return }
        let p = navigatorPanel ?? {
            let p = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 220, height: 280), styleMask: [.titled, .closable, .resizable, .utilityWindow],
                            backing: .buffered, defer: true)
            p.title = L("Pan and Zoom"); p.isFloatingPanel = true; p.hidesOnDeactivate = true; p.isReleasedWhenClosed = false
            p.contentMinSize = NSSize(width: 140, height: 160)
            let v = NavigatorView(); v.pdfView = viewer.pdfView
            p.contentView = v
            if let w = window { p.setFrameTopLeftPoint(NSPoint(x: w.frame.maxX - 240, y: w.frame.maxY - 80)) }
            navigatorPanel = p
            return p
        }()
        if AppModel.shared.isSelfTest { return }
        p.orderFront(nil)
    }
    func navigatorRefresh() { navigatorPanel?.contentView?.needsDisplay = true }

    @objc func copyPageAsImage(_ s: Any?) { if let img = viewer.pageImage() { AppModel.shared.gateway.copy(image: img) } }
    @objc func savePageAsImage(_ s: Any?) {
        guard let img = viewer.pageImage() else { return }
        let base = (pdfDoc?.displayName as NSString?)?.deletingPathExtension ?? "page"
        save(img, name: String(format: "%@ - %@ %d.png", base, L("page"), viewer.currentPageIndex + 1))
    }
    @objc func saveSnapshot(_ s: Any?) {
        guard let img = viewer.lastSnapshot else { return }
        save(img, name: L("Snapshot.png"))
    }
    func save(_ img: NSImage, name: String) {
        guard let u = AppModel.shared.gateway.saveLocation(suggestedName: name, types: [.png]), let d = Snapshot.png(img) else { return }
        do { try d.write(to: u, options: .atomic) }
        catch { AppModel.shared.gateway.alert(L("The picture couldn’t be saved"), error.localizedDescription) }
    }
    @objc func searchWebForSelection(_ s: Any?) {
        if let first = viewer.pdfView.webSearchItems().first { viewer.pdfView.searchWeb(first) }
    }

    @objc func chooseTheme(_ i: NSMenuItem) {
        guard let r = i.representedObject as? String, let th = ReadingTheme(rawValue: r) else { return }
        AppModel.shared.settings.update { $0.readingTheme = th }
    }

    @objc func toggleSidebarPane(_ i: NSMenuItem) {
        guard let p = SidebarController.Pane(rawValue: i.tag) else { return }
        if sidebarItem.isCollapsed { sidebarItem.animator().isCollapsed = false }
        sidebar.show(p)
    }
    @objc func toggleStatusBar(_ s: Any?) { AppModel.shared.settings.update { $0.showStatusBar.toggle() } }

    // MARK: bookmarks (T-A1.41)

    @objc func addBookmark(_ s: Any?) {
        guard let url = pdfDoc?.fileURL else { return }
        let i = viewer.currentPageIndex
        let suggested = viewer.pdfView.currentPage?.label.map { String(format: L("Page %@"), $0) } ?? String(format: L("Page %d"), i + 1)
        guard let t = AppModel.shared.gateway.ask(L("Add Bookmark"), String(format: L("A bookmark for page %d, kept by {app} (the file isn’t changed)."), i + 1),
                                                  placeholder: suggested, secure: false, initial: suggested, okTitle: L("Add")) else { return }
        AppModel.shared.library.addBookmark(url, page: i, title: t.isEmpty ? suggested : t)
        sidebar.show(.bookmarks)
    }

    // MARK: find (T-A1.55)

    private func searchMenu() -> NSMenu {
        let m = NSMenu()
        let a = m.addItem(withTitle: L("Match Case"), action: #selector(toggleMatchCase(_:)), keyEquivalent: ""); a.target = self
        let b = m.addItem(withTitle: L("Whole Words"), action: #selector(toggleWholeWords(_:)), keyEquivalent: ""); b.target = self
        let c1 = m.addItem(withTitle: L("Ignore Accents"), action: #selector(toggleIgnoreAccents(_:)), keyEquivalent: ""); c1.target = self
        let c2 = m.addItem(withTitle: L("Treat Full- and Half-Width Alike"), action: #selector(toggleIgnoreWidth(_:)), keyEquivalent: ""); c2.target = self
        let pat = m.addItem(withTitle: L("Find Text That Looks Like"), action: nil, keyEquivalent: "")
        pat.submenu = NSMenu()
        for p in TextPattern.allCases {
            let i = pat.submenu!.addItem(withTitle: p.title, action: #selector(findPatternMenu(_:)), keyEquivalent: ""); i.target = self; i.representedObject = p.rawValue
        }
        m.addItem(.separator())
        let r = m.addItem(withTitle: L("Recent Searches"), action: nil, keyEquivalent: ""); r.tag = NSSearchField.recentsTitleMenuItemTag
        let ri = m.addItem(withTitle: "", action: nil, keyEquivalent: ""); ri.tag = NSSearchField.recentsMenuItemTag
        let c = m.addItem(withTitle: L("Clear Recent Searches"), action: nil, keyEquivalent: ""); c.tag = NSSearchField.clearRecentsMenuItemTag
        return m
    }
    @objc func toggleMatchCase(_ s: Any?) { matchCase.toggle(); searchSubmitted() }
    @objc func toggleWholeWords(_ s: Any?) { wholeWords.toggle(); searchSubmitted() }
    @objc func toggleIgnoreAccents(_ s: Any?) { ignoreAccents.toggle(); searchSubmitted() }
    @objc func toggleIgnoreWidth(_ s: Any?) { ignoreWidth.toggle(); searchSubmitted() }
    @objc func findPatternMenu(_ s: Any?) {
        guard let p = ((s as? NSMenuItem)?.representedObject as? String).flatMap(TextPattern.init) else { return }
        findPattern(p)
    }

    /// Every place in the document whose text looks like `p` (T-A1.108), listed like search results.
    func findPattern(_ p: TextPattern) {
        guard let doc = viewer.pdfView.document else { return }
        if doc.isFinding { doc.cancelFindString() }
        var found: [PDFSelection] = []
        for i in 0..<doc.pageCount {
            guard let page = doc.page(at: i), let text = page.string else { continue }
            for r in p.matches(in: text) { if let sel = page.selection(for: r) { found.append(sel) } }
        }
        searchField.stringValue = ""
        sidebar.show(.search)
        pendingResults = found
        finishFind()
        sidebar.searchStatus = found.isEmpty ? String(format: L("No %@ found."), p.title.lowercased()) : String(format: L("%d found: %@"), found.count, p.title)
    }

    @objc func searchSubmitted() { find(searchField.stringValue) }

    func find(_ text: String) {
        guard let doc = viewer.pdfView.document else { return }
        if doc.isFinding { doc.cancelFindString() }
        pendingResults = []; resultIndex = -1
        sidebar.searchResults = []
        let q = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { sidebar.searchStatus = ""; return }
        sidebar.searchStatus = L("Searching…")
        sidebar.show(.search)
        doc.beginFindString(q, withOptions: findOptions)
    }

    /// The same search done at once (the self-test, and very small documents).
    func findNow(_ text: String) {
        guard let doc = viewer.pdfView.document else { return }
        let q = text.trimmingCharacters(in: .whitespacesAndNewlines)
        pendingResults = q.isEmpty ? [] : doc.findString(q, withOptions: findOptions)
            .filter { !wholeWords || Self.isWholeWord($0) }
        finishFind()
    }

    func didMatchString(_ instance: PDFSelection) {
        if wholeWords, !Self.isWholeWord(instance) { return }
        pendingResults.append(instance)
    }
    func documentDidEndDocumentFind(_ notification: Notification) { finishFind() }

    /// Also called directly by the self-test, which searches synchronously.
    func finishFind() {
        sidebar.searchStatus = pendingResults.isEmpty ? L("Not found.") : ""
        sidebar.searchResults = pendingResults
        if !pendingResults.isEmpty { resultIndex = -1; findNext(nil) }
        else { offerOCRBecauseNothingFound() }
    }

    /// Nothing found in a scan: its text can't be found until it is made searchable (T-A4.23). One "don't ask
    /// again" covers every such prompt.
    func offerOCRBecauseNothingFound() {
        guard AppModel.shared.settings.settings.ocr.offerOnScans, let d = pdfDoc, let pdf = d.pdf, let f = try? d.pdfFile(),
              DocumentNotice.looksScanned(f, texts: (0..<min(10, pdf.pageCount)).map { pdf.page(at: $0)?.string ?? "" }) else { return }
        let r = AppModel.shared.gateway.alert(L("This document looks scanned"),
            L("Its pages are pictures, so words in them can’t be found until the document is made searchable."),
            buttons: [L("Make Searchable…"), L("Not Now")], style: .informational, suppressionID: "offer-ocr", window: window)
        if r == 0 { makeSearchable(nil) }
    }

    /// True when the match isn't part of a longer word: the characters just before and after it aren't letters or digits.
    static func isWholeWord(_ s: PDFSelection) -> Bool {
        guard let found = s.string, !found.isEmpty else { return true }
        let ext = s.copy() as! PDFSelection
        ext.extend(atStart: 1); ext.extend(atEnd: 1)
        return wholeWord(found: found, around: ext.string ?? found)
    }
    /// `around` is the match with up to one extra character on each side.
    static func wholeWord(found: String, around: String) -> Bool {
        guard let r = around.range(of: found) else { return true }
        func wordChar(_ c: Character?) -> Bool { guard let c else { return false }; return c.isLetter || c.isNumber }
        let before = r.lowerBound > around.startIndex ? around[around.index(before: r.lowerBound)] : nil
        let after = r.upperBound < around.endIndex ? around[r.upperBound] : nil
        return !wordChar(before) && !wordChar(after)
    }

    var results: [PDFSelection] { sidebar.searchResults }

    @objc func findNext(_ s: Any?) { stepResult(1) }
    @objc func findPrevious(_ s: Any?) { stepResult(-1) }
    private func stepResult(_ d: Int) {
        let r = results
        guard !r.isEmpty else { NSSound.beep(); return }
        resultIndex = (resultIndex + d + r.count) % r.count
        viewer.pdfView.setCurrentSelection(r[resultIndex], animate: true)
        viewer.pdfView.go(to: r[resultIndex])
    }
    @objc func useSelectionForFind(_ s: Any?) {
        guard let t = viewer.pdfView.currentSelection?.string, !t.isEmpty else { NSSound.beep(); return }
        searchField.stringValue = t
        window?.makeFirstResponder(searchField)
    }
    @objc func performFindPanelAction(_ s: Any?) { window?.makeFirstResponder(searchField) }

    // MARK: read aloud, slideshow, files

    /// Edit › Speech › Save as Audio File… (T-A1.116): the whole document (or the selection) spoken into a file.
    @objc func saveSpeechAsAudio(_ s: Any?) {
        guard let d = pdfDoc, let doc = viewer.pdfView.document else { return }
        if let sec = try? d.pdfFile().security, !sec.isOwner, !sec.canExtractForAccessibility {
            AppModel.shared.gateway.alert(L("This document can’t be read aloud"), L("Its permissions don’t allow screen readers or reading aloud."), window: window); return
        }
        let text = viewer.pdfView.currentSelection?.string.flatMap { $0.isEmpty ? nil : $0 }
            ?? (0..<doc.pageCount).compactMap { doc.page(at: $0)?.string }.joined(separator: "\n\n")
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            AppModel.shared.gateway.alert(L("There’s no text to read"), L("These pages have no text layer."), window: window); return
        }
        let base = (d.displayName as NSString).deletingPathExtension
        guard let url = AppModel.shared.gateway.saveLocation(suggestedName: base + ".aiff", types: [.aiff]) else { return }
        ReadAloud.shared.save(text, to: url) { ok in
            if !ok { AppModel.shared.gateway.alert(L("The audio file couldn’t be made"), url.lastPathComponent, window: self.window) }
            else { AppModel.shared.gateway.afterSaving([url], open: false) }
        }
    }
    @objc func toggleSpeaking(_ s: Any?) { ReadAloud.shared.isSpeaking ? ReadAloud.shared.stop() : startSpeaking(s) }
    @objc func startSpeaking(_ s: Any?) {
        guard let doc = viewer.pdfView.document else { return }
        // Read Out Loud follows the accessibility permission.
        if let sec = try? pdfDoc?.pdfFile().security, !sec.isOwner, !sec.canExtractForAccessibility {
            AppModel.shared.gateway.alert(L("This document can’t be read aloud"),
                                          L("Its permissions don’t allow screen readers or reading aloud. Enter the permissions password to read it."),
                                          buttons: [L("OK")], style: .warning, suppressionID: nil, window: window)
            return
        }
        if let sel = viewer.pdfView.currentSelection?.string, !sel.isEmpty { ReadAloud.shared.speak(sel); return }
        ReadAloud.shared.speak(document: doc, fromPage: viewer.currentPageIndex) { [weak self] page in self?.viewer.go(toPage: page) }
    }
    @objc func pauseSpeaking(_ s: Any?) { ReadAloud.shared.togglePause() }
    @objc func stopSpeaking(_ s: Any?) { ReadAloud.shared.stop() }

    var slideshow: SlideshowController?
    var textView: TextViewWindow?
    @objc func startSlideshow(_ s: Any?) {
        guard let d = pdfDoc?.pdf else { return }
        slideshow = SlideshowController(document: d, startPage: viewer.currentPageIndex)
        slideshow?.onEnd = { [weak self] page in self?.viewer.go(toPage: page); self?.slideshow = nil }
        slideshow?.present()
    }
    @objc func startSlideshowFromBeginning(_ s: Any?) {
        guard let d = pdfDoc?.pdf else { return }
        slideshow = SlideshowController(document: d, startPage: 0)
        slideshow?.onEnd = { [weak self] page in self?.viewer.go(toPage: page); self?.slideshow = nil }
        slideshow?.present()
    }

    @objc func showInFinder(_ s: Any?) { if let u = pdfDoc?.fileURL { AppModel.shared.gateway.reveal([u]) } }
    @objc func copyFilePath(_ s: Any?) {
        guard let u = pdfDoc?.fileURL else { return }
        AppModel.shared.gateway.copy(string: u.path)
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        // AI commands: shown but greyed while Apple Intelligence is off or the model is getting ready (the panel
        // says why and offers System Settings).
        case #selector(aiSummarise(_:)), #selector(aiExplainSelection(_:)), #selector(aiRewriteSelection(_:)), #selector(aiSummariseSelection(_:)),
             #selector(aiHighlightKeySentences(_:)), #selector(aiSuggestBookmarks(_:)), #selector(aiRedactByDescription(_:)), #selector(aiSplitByMeaning(_:)):
            return AppModel.shared.aiAvailability.isAvailable
        case #selector(aiRemoveKeyHighlights(_:)):
            return comments.all.contains { $0.subject == AIAssistantModel.keyPointSubject }
        case #selector(showTranslate(_:)): return AITranslateModel.available
        case #selector(toggleContentEditing(_:)): item.state = content.active ? .on : .off
        case #selector(toggleEditTextInPlace(_:)): item.state = AppModel.shared.settings.settings.contentText.inPlace ? .on : .off
        case #selector(toggleEditLines(_:)): item.state = AppModel.shared.settings.settings.contentText.lines ? .on : .off
        case #selector(editSelectedTextInDialog(_:)), #selector(copyTextStyle(_:)), #selector(applyTextStyle(_:)), #selector(applyDefaultTextStyle(_:)):
            return content.active && content.selectedObjects.contains { $0.kind == .text } && (item.action != #selector(applyTextStyle(_:)) || content.copiedStyle != nil)
        case #selector(toggleMatchCase(_:)): item.state = matchCase ? .on : .off
        case #selector(toggleWholeWords(_:)): item.state = wholeWords ? .on : .off
        case #selector(toggleIgnoreAccents(_:)): item.state = ignoreAccents ? .on : .off
        case #selector(toggleIgnoreWidth(_:)): item.state = ignoreWidth ? .on : .off
        case #selector(chooseLayout(_:)): item.state = (item.representedObject as? String) == viewer.layout.rawValue ? .on : .off
        case #selector(chooseZoom(_:)): item.state = (item.representedObject as? String) == viewer.zoomMode.rawValue ? .on : .off
        case #selector(chooseTheme(_:)): item.state = (item.representedObject as? String) == AppModel.shared.settings.settings.readingTheme.rawValue ? .on : .off
        case #selector(toggleRightToLeft(_:)): item.state = viewer.rightToLeft ? .on : .off
        case #selector(toggleStatusBar(_:)): item.state = AppModel.shared.settings.settings.showStatusBar ? .on : .off
        case #selector(useHandTool(_:)): item.state = viewer.pdfView.tool == .hand ? .on : .off
        case #selector(useSelectTool(_:)): item.state = viewer.pdfView.tool == .select ? .on : .off
        case #selector(useZoomTool(_:)): item.state = viewer.pdfView.tool == .zoom ? .on : .off
        case #selector(useSnapshotTool(_:)): item.state = viewer.pdfView.tool == .snapshot ? .on : .off
        case #selector(useReadTextTool(_:)): item.state = viewer.pdfView.tool == .readText ? .on : .off
        case #selector(toggleSplit(_:)): item.state = viewer.isSplit ? .on : .off
        case #selector(toggleLoupe(_:)): item.state = viewer.pdfView.loupe.isHidden ? .off : .on
        case #selector(toggleAutoscroll(_:)): item.state = viewer.pdfView.isAutoscrolling ? .on : .off
        case #selector(toggleDimmer(_:)): item.state = viewer.dimmerOn ? .on : .off; return true
        case #selector(toggleCrosshair(_:)): item.state = viewer.pdfView.showCrosshair ? .on : .off; return true
        case #selector(toggleReadingRuler(_:)): item.state = viewer.pdfView.showReadingRuler ? .on : .off; return true
        case #selector(toggleFloatOnTop(_:)): item.state = window?.level == .floating ? .on : .off; return true
        case #selector(copyAreaText(_:)): return viewer.lastSnapshotArea != nil
        case #selector(addPageNumbers(_:)), #selector(addBatesNumbers(_:)), #selector(addBackground(_:)):
            // One numbering (and one background) per document: when ours is there, the item edits it (T-A10.16).
            let kind: MarkKind = item.action == #selector(addPageNumbers(_:)) ? .pageNumbers : item.action == #selector(addBatesNumbers(_:)) ? .bates : .background
            let ours = pdfDoc?.foundMarks().first { $0.kind == kind && $0.settings != nil } != nil
            item.title = Self.pageMarkMenuTitle(kind, editing: ours)
            return pdfDoc != nil
        case #selector(openNeighbourFile(_:)):
            guard let u = pdfDoc?.fileURL else { return false }
            return FileLibrary.neighbour(of: u, forward: item.tag != 1) != nil
        case #selector(togglePageBoxes(_:)): item.state = AppModel.shared.settings.settings.showPageBoxes ? .on : .off
        case #selector(toggleNavigator(_:)): item.state = navigatorPanel?.isVisible == true ? .on : .off
        case #selector(saveSnapshot(_:)): return viewer.lastSnapshot != nil
        case #selector(searchWebForSelection(_:)): return !viewer.pdfView.webSearchItems().isEmpty
        case #selector(goBack(_:)): return viewer.pdfView.canGoBack
        case #selector(goForward(_:)): return viewer.pdfView.canGoForward
        case #selector(previousPage(_:)), #selector(firstPage(_:)): return viewer.pdfView.canGoToPreviousPage
        case #selector(nextPage(_:)), #selector(lastPage(_:)): return viewer.pdfView.canGoToNextPage
        case #selector(findNext(_:)), #selector(findPrevious(_:)): return !results.isEmpty
        case #selector(addBookmark(_:)), #selector(showInFinder(_:)), #selector(copyFilePath(_:)): return pdfDoc?.fileURL != nil
        case #selector(pauseSpeaking(_:)), #selector(stopSpeaking(_:)): return ReadAloud.shared.isSpeaking
        case #selector(toggleSpeaking(_:)): item.title = ReadAloud.shared.isSpeaking ? L("Stop Speaking") : L("Start Speaking")
        default:
            if let v = validateFormItem(item) { return v }
            if let v = validateCommentItem(item) { return v }
            if let v = validatePageItem(item) { return v }
            if let v = validateDocumentItem(item) { return v }
        }
        return true
    }

    /// Settings changed elsewhere (Settings window, another document's menu): apply what affects the view.
    private var lastPageBoxes = AppModel.shared.settings.settings.showPageBoxes
    func settingsChanged() {
        viewer.applyTheme()
        viewer.applyStatusBarSetting()
        if lastPageBoxes != AppModel.shared.settings.settings.showPageBoxes {
            lastPageBoxes = AppModel.shared.settings.settings.showPageBoxes
            viewer.applyPageBoxes()
        }
        viewer.showIndicator()
        if viewer.dimmerOn { viewer.applyPageBoxes() }
        forms.settingsChanged()
        window?.tabbingMode = AppModel.shared.settings.settings.openIn == .tab ? .preferred : .disallowed
    }
}
