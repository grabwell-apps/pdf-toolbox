import AppKit
import PDFKit
import PDFToolboxCore

/// The left side panel (T-A1.37): thumbnails, outline, the user's bookmarks, search results, and the document's
/// named destinations (T-A1.51), attached files (T-A1.44) and article threads (T-A1.52).
final class SidebarController: NSViewController, NSOutlineViewDataSource, NSOutlineViewDelegate, NSTableViewDataSource, NSTableViewDelegate {
    enum Pane: Int, CaseIterable {
        case thumbnails, outline, bookmarks, search, destinations, attachments, articles, comments, fields, signatures
        var title: String {
            switch self {
            case .thumbnails: return L("Thumbnails"); case .outline: return L("Outline"); case .bookmarks: return L("Bookmarks"); case .search: return L("Search")
            case .destinations: return L("Named Destinations"); case .attachments: return L("Attachments"); case .articles: return L("Articles")
            case .comments: return L("Comments")
            case .fields: return L("Fields")
            case .signatures: return L("Signatures")
            }
        }
        var symbol: String {
            switch self {
            case .thumbnails: return "square.grid.2x2"; case .outline: return "list.bullet.indent"; case .bookmarks: return "bookmark"; case .search: return "magnifyingglass"
            case .destinations: return "mappin.and.ellipse"; case .attachments: return "paperclip"; case .articles: return "text.justify.left"
            case .comments: return "text.bubble"
            case .fields: return "list.bullet.rectangle"
            case .signatures: return "signature"
            }
        }
    }
    weak var viewer: ViewerController?
    var documentURL: URL?
    let picker = NSSegmentedControl()
    let thumbnails = PDFThumbnailView()
    let outlineView = NSOutlineView()
    let bookmarksTable = NSTableView()
    let searchTable = NSTableView()
    let destinationsTable = NSTableView()
    let attachmentsTable = NSTableView()
    let articlesTable = NSTableView()
    private(set) var destinations: [CatalogReader.Destination] = []
    private(set) var attachments: [CatalogReader.Attachment] = []
    private(set) var articles: [CatalogReader.Thread] = []
    private let emptyLabel = NSTextField(wrappingLabelWithString: "")
    private var scrolls: [Pane: NSView] = [:]
    private(set) var pane: Pane = .thumbnails
    var searchResults: [PDFSelection] = [] { didSet { searchTable.reloadData(); updateEmpty() } }
    var searchStatus = ""

    override func loadView() {
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 220, height: 600))
        picker.segmentCount = Pane.allCases.count
        for p in Pane.allCases {
            picker.setImage(NSImage(systemSymbolName: p.symbol, accessibilityDescription: p.title), forSegment: p.rawValue)
            picker.setToolTip(p.title, forSegment: p.rawValue)
            picker.setWidth(26, forSegment: p.rawValue)
        }
        picker.selectedSegment = 0
        picker.target = self; picker.action = #selector(paneChosen)
        picker.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(picker)

        thumbnails.thumbnailSize = CGSize(width: 120, height: 160)
        thumbnails.backgroundColor = .clear
        scrolls[.thumbnails] = thumbnails

        let col = NSTableColumn(identifier: .init("title")); col.resizingMask = .autoresizingMask
        outlineView.addTableColumn(col); outlineView.outlineTableColumn = col
        outlineView.headerView = nil; outlineView.dataSource = self; outlineView.delegate = self
        outlineView.target = self; outlineView.action = #selector(outlineClicked)
        scrolls[.outline] = wrap(outlineView)

        for (t, id) in [(bookmarksTable, "bm"), (searchTable, "sr"), (destinationsTable, "nd"), (attachmentsTable, "at"), (articlesTable, "ar")] {
            let c = NSTableColumn(identifier: .init(id)); c.resizingMask = .autoresizingMask
            t.addTableColumn(c); t.headerView = nil; t.dataSource = self; t.delegate = self
            t.target = self; t.action = #selector(tableClicked(_:)); t.usesAutomaticRowHeights = true
        }
        bookmarksTable.menu = bookmarkMenu()
        scrolls[.bookmarks] = wrap(bookmarksTable)
        scrolls[.search] = wrap(searchTable)
        scrolls[.destinations] = wrap(destinationsTable)
        scrolls[.attachments] = wrap(attachmentsTable)
        scrolls[.articles] = wrap(articlesTable)
        attachmentsTable.doubleAction = #selector(saveAttachment)
        attachmentsTable.menu = attachmentMenu()

        emptyLabel.translatesAutoresizingMaskIntoConstraints = false
        emptyLabel.textColor = .secondaryLabelColor; emptyLabel.alignment = .center
        for v in scrolls.values {
            v.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(v)
            NSLayoutConstraint.activate([v.topAnchor.constraint(equalTo: picker.bottomAnchor, constant: 8),
                                         v.leadingAnchor.constraint(equalTo: root.leadingAnchor),
                                         v.trailingAnchor.constraint(equalTo: root.trailingAnchor),
                                         v.bottomAnchor.constraint(equalTo: root.bottomAnchor)])
        }
        root.addSubview(emptyLabel)
        NSLayoutConstraint.activate([
            picker.topAnchor.constraint(equalTo: root.safeAreaLayoutGuide.topAnchor, constant: 8),
            picker.centerXAnchor.constraint(equalTo: root.centerXAnchor),
            emptyLabel.centerYAnchor.constraint(equalTo: root.centerYAnchor),
            emptyLabel.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 16),
            emptyLabel.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -16),
            root.widthAnchor.constraint(greaterThanOrEqualToConstant: 200),
        ])
        view = root
        show(.thumbnails)
    }

    /// The comment list (M4) is made by the window's comment controller and placed here.
    func installCommentsPane(_ v: NSView) { installPane(v, as: .comments) }

    /// Puts a ready-made view in a pane (comments, fields).
    func installPane(_ v: NSView, as p: Pane) {
        _ = view
        guard scrolls[p] == nil else { return }
        v.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(v, positioned: .below, relativeTo: emptyLabel)
        NSLayoutConstraint.activate([v.topAnchor.constraint(equalTo: picker.bottomAnchor, constant: 8),
                                     v.leadingAnchor.constraint(equalTo: view.leadingAnchor),
                                     v.trailingAnchor.constraint(equalTo: view.trailingAnchor),
                                     v.bottomAnchor.constraint(equalTo: view.bottomAnchor)])
        scrolls[p] = v
        v.isHidden = pane != p
    }

    private func wrap(_ v: NSView) -> NSScrollView {
        let s = NSScrollView(); s.documentView = v; s.hasVerticalScroller = true; s.drawsBackground = false
        (v as? NSTableView)?.backgroundColor = .clear
        return s
    }

    func attach(_ viewer: ViewerController, url: URL?) {
        self.viewer = viewer; documentURL = url
        _ = view
        thumbnails.pdfView = viewer.pdfView
        outlineView.reloadData()
        bookmarksTable.reloadData()
        if let ref = viewer.pdfView.document?.documentRef {
            destinations = CatalogReader.namedDestinations(ref)
            attachments = CatalogReader.attachments(ref)
            articles = CatalogReader.threads(ref)
        }
        [destinationsTable, attachmentsTable, articlesTable].forEach { $0.reloadData() }
        if viewer.pdfView.document?.outlineRoot != nil { outlineView.expandItem(nil, expandChildren: false) }
        updateEmpty()
    }

    @objc private func paneChosen() { show(Pane(rawValue: picker.selectedSegment) ?? .thumbnails) }

    func show(_ p: Pane) {
        pane = p
        picker.selectedSegment = p.rawValue
        for (k, v) in scrolls { v.isHidden = k != p }
        if p == .bookmarks { bookmarksTable.reloadData() }
        updateEmpty()
    }

    private func updateEmpty() {
        var text = ""
        switch pane {
        case .outline where (viewer?.pdfView.document?.outlineRoot?.numberOfChildren ?? 0) == 0: text = L("This document has no outline.")
        case .bookmarks where bookmarks.isEmpty: text = L("No bookmarks yet. Choose Go > Add Bookmark (⌘D) to mark the current page.")
        case .search where searchResults.isEmpty: text = searchStatus.isEmpty ? L("Type in the search field to find text.") : searchStatus
        case .destinations where destinations.isEmpty: text = L("This document has no named destinations.")
        case .attachments where attachments.isEmpty: text = L("No files are attached to this document.")
        case .articles where articles.isEmpty: text = L("This document has no article threads.")
        default: break
        }
        emptyLabel.stringValue = text
        emptyLabel.isHidden = text.isEmpty
    }

    // MARK: outline

    func outlineView(_ o: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        ((item as? PDFOutline) ?? viewer?.pdfView.document?.outlineRoot)?.numberOfChildren ?? 0
    }
    func outlineView(_ o: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
        ((item as? PDFOutline) ?? viewer!.pdfView.document!.outlineRoot!).child(at: index)!
    }
    func outlineView(_ o: NSOutlineView, isItemExpandable item: Any) -> Bool { ((item as? PDFOutline)?.numberOfChildren ?? 0) > 0 }
    func outlineView(_ o: NSOutlineView, viewFor c: NSTableColumn?, item: Any) -> NSView? {
        let t = NSTextField(labelWithString: (item as? PDFOutline)?.label ?? "")
        t.lineBreakMode = .byTruncatingTail
        t.toolTip = t.stringValue
        return t
    }
    @objc private func outlineClicked() {
        guard let o = outlineView.item(atRow: outlineView.clickedRow) as? PDFOutline else { return }
        if let d = o.destination ?? (o.action as? PDFActionGoTo)?.destination { viewer?.pdfView.go(to: d); viewer?.flash(d) }
        else if let a = o.action { viewer?.pdfView.perform(a) }
    }

    // MARK: bookmarks (T-A1.41) and search results (T-A1.55)

    var bookmarks: [PageBookmark] { documentURL.map { AppModel.shared.library.bookmarks(of: $0) } ?? [] }

    func numberOfRows(in t: NSTableView) -> Int {
        switch t {
        case bookmarksTable: return bookmarks.count
        case destinationsTable: return destinations.count
        case attachmentsTable: return attachments.count
        case articlesTable: return articles.count
        default: return searchResults.count
        }
    }

    static func sizeText(_ n: Int?) -> String { n.map { ByteCountFormatter.string(fromByteCount: Int64($0), countStyle: .file) } ?? "" }

    func tableView(_ t: NSTableView, viewFor c: NSTableColumn?, row: Int) -> NSView? {
        if t === destinationsTable {
            let d = destinations[row]
            return label("\(d.name)  —  " + String(format: L("page %d"), d.page + 1))
        }
        if t === attachmentsTable {
            let a = attachments[row]
            var parts = [a.name]
            if let s = a.size { parts.append(Self.sizeText(s)) }
            if let p = a.page { parts.append(String(format: L("on page %d"), p + 1)) }
            let f = label(parts.joined(separator: "  ·  "))
            f.toolTip = a.description.isEmpty ? a.name : a.description
            return f
        }
        if t === articlesTable {
            let a = articles[row]
            return label("\(a.title)  —  " + String(format: L("%d parts"), a.beads.count))
        }
        if t === bookmarksTable {
            let b = bookmarks[row]
            let f = NSTextField(labelWithString: "\(b.title)  —  " + String(format: L("page %d"), b.page + 1))
            f.lineBreakMode = .byTruncatingTail
            return f
        }
        let s = searchResults[row]
        let page = s.pages.first.map { (viewer?.pdfView.document?.index(for: $0) ?? 0) + 1 } ?? 0
        let ctx = s.copy() as! PDFSelection
        ctx.extendForLineBoundaries()
        let f = NSTextField(wrappingLabelWithString: String(format: L("Page %d: "), page) + (ctx.string ?? "").replacingOccurrences(of: "\n", with: " "))
        f.maximumNumberOfLines = 3
        return f
    }

    @objc private func tableClicked(_ t: NSTableView) {
        let r = t.clickedRow
        guard r >= 0 else { return }
        if t === bookmarksTable { viewer?.go(toPage: bookmarks[r].page) }
        else if t === destinationsTable { viewer?.go(toPage: destinations[r].page) }
        else if t === articlesTable { if let p = articles[r].beads.first { viewer?.go(toPage: p) } }
        else if t === attachmentsTable { if let p = attachments[r].page { viewer?.go(toPage: p) } }
        else {
            let s = searchResults[r]
            viewer?.pdfView.setCurrentSelection(s, animate: true)
            viewer?.pdfView.go(to: s)
        }
    }

    private func label(_ s: String) -> NSTextField {
        let f = NSTextField(labelWithString: s); f.lineBreakMode = .byTruncatingTail; return f
    }

    // MARK: attachments: save a copy, or open it after a warning (T-A1.44)

    private func attachmentMenu() -> NSMenu {
        let m = NSMenu()
        m.addItem(withTitle: L("Save Attachment…"), action: #selector(saveAttachment), keyEquivalent: "").target = self
        m.addItem(withTitle: L("Open Attachment"), action: #selector(openAttachment), keyEquivalent: "").target = self
        return m
    }
    private func attachmentData(_ row: Int) -> (CatalogReader.Attachment, Data)? {
        guard row >= 0, row < attachments.count, let ref = viewer?.pdfView.document?.documentRef else { return nil }
        let all = CatalogReader.attachments(ref, withData: true)
        guard row < all.count, let d = all[row].data else {
            AppModel.shared.gateway.alert(L("This attachment can’t be read"), L("Its data is stored in a way {app} doesn’t read yet."))
            return nil
        }
        return (all[row], d)
    }
    /// The attachment's own name without folders, so it can't be written outside the chosen place.
    static func safeName(_ n: String) -> String {
        let last = (n as NSString).lastPathComponent.replacingOccurrences(of: ":", with: "-")
        return last.isEmpty || last == "." || last == ".." ? "attachment" : last
    }
    @objc func saveAttachment() {
        let row = attachmentsTable.clickedRow >= 0 ? attachmentsTable.clickedRow : attachmentsTable.selectedRow
        guard let (a, d) = attachmentData(row),
              let u = AppModel.shared.gateway.saveLocation(suggestedName: Self.safeName(a.name), types: []) else { return }
        try? d.write(to: u, options: .atomic)
    }
    @objc func openAttachment() {
        let row = attachmentsTable.clickedRow >= 0 ? attachmentsTable.clickedRow : attachmentsTable.selectedRow
        guard let (a, d) = attachmentData(row) else { return }
        guard AttachmentSafety.mayOpen(a.name) else {
            if AppModel.shared.gateway.alert(String(format: L("“%@” can’t be opened from the PDF"), Self.safeName(a.name)),
                                             L("Files of this type can run programs. Save it, check it, and open it yourself only if you trust it."),
                                             buttons: [L("Save…"), L("Cancel")], style: .warning) == 0 { saveAttachment() }
            return
        }
        guard AppModel.shared.gateway.alert(String(format: L("Open “%@”?"), Self.safeName(a.name)),
                                            L("Files attached to a PDF can be harmful. Open it only if you trust where the document came from."),
                                            buttons: [L("Open"), L("Cancel")], style: .warning) == 0 else { return }
        let folder = AppModel.shared.dataFolder.appendingPathComponent("Attachments", isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let u = folder.appendingPathComponent(Self.safeName(a.name))
        do { try d.write(to: u, options: .atomic); AppModel.shared.gateway.openWithDefaultApp(u) }
        catch { AppModel.shared.gateway.alert(L("The attachment couldn’t be opened"), error.localizedDescription) }
    }

    private func bookmarkMenu() -> NSMenu {
        let m = NSMenu()
        m.addItem(withTitle: L("Rename…"), action: #selector(renameBookmark), keyEquivalent: "").target = self
        m.addItem(withTitle: L("Remove"), action: #selector(removeBookmark), keyEquivalent: "").target = self
        return m
    }
    @objc func renameBookmark() {
        let r = bookmarksTable.clickedRow
        guard r >= 0, let url = documentURL else { return }
        let b = bookmarks[r]
        if let t = AppModel.shared.gateway.ask(L("Rename Bookmark"), "", placeholder: "", secure: false, initial: b.title, okTitle: L("Rename")),
           !t.trimmingCharacters(in: .whitespaces).isEmpty {
            AppModel.shared.library.renameBookmark(url, id: b.id, title: t)
            bookmarksTable.reloadData()
        }
    }
    @objc func removeBookmark() {
        let r = bookmarksTable.clickedRow
        guard r >= 0, let url = documentURL else { return }
        AppModel.shared.library.removeBookmark(url, id: bookmarks[r].id)
        bookmarksTable.reloadData(); updateEmpty()
    }
}
