import AppKit
import PDFKit
import PDFToolboxCore

/// The page grid (T-A2.1, T-A1.82): every page as a thumbnail over the whole window. Click, Shift-click and
/// Cmd-click select; drag pages to move them; drop PDFs or pictures to insert them; Delete removes the selected
/// pages; Copy, Cut and Paste move pages within and between documents; double-click opens a page.
final class PageGridController: NSViewController, NSCollectionViewDataSource, NSCollectionViewDelegate, NSCollectionViewDelegateFlowLayout {
    static let pageType = NSPasteboard.PasteboardType("app.grabwell.pdf.page-index")
    let collection = GridCollectionView()
    private let layout = NSCollectionViewFlowLayout()
    private(set) var document: PDFDocument?
    private var labels: [String] = []
    private var cache: [Int: NSImage] = [:]
    var thumbnailSize: CGFloat = 150 { didSet { layout.itemSize = itemSize; cache = [:]; collection.reloadData() } }

    var onMove: (([Int], Int) -> Void)?
    var onDropFiles: (([URL], Int) -> Void)?
    var onDelete: (([Int]) -> Void)?
    var onCopy: (([Int]) -> Void)?
    var onPaste: ((Int) -> Void)?
    var onOpen: ((Int) -> Void)?
    /// Hover buttons on a thumbnail (T-A2.83): rotate left (-90) or right (90) that page.
    var onRotate: ((Int, Int) -> Void)?
    var menuBuilder: (() -> NSMenu)?

    override func loadView() {
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.documentView = collection
        layout.itemSize = itemSize
        layout.minimumInteritemSpacing = 14
        layout.minimumLineSpacing = 18
        layout.sectionInset = NSEdgeInsets(top: 18, left: 18, bottom: 18, right: 18)
        collection.collectionViewLayout = layout
        collection.dataSource = self
        collection.delegate = self
        collection.isSelectable = true
        collection.allowsMultipleSelection = true
        collection.backgroundColors = [.underPageBackgroundColor]
        collection.register(PageGridItem.self, forItemWithIdentifier: PageGridItem.id)
        collection.registerForDraggedTypes([Self.pageType, .fileURL])
        collection.setDraggingSourceOperationMask(.move, forLocal: true)
        collection.setDraggingSourceOperationMask(.copy, forLocal: false)
        collection.owner = self
        view = scroll
    }

    var itemSize: NSSize { NSSize(width: thumbnailSize, height: thumbnailSize * 1.3 + 22) }

    func show(_ doc: PDFDocument?, labels: [String]) {
        _ = view
        document = doc; self.labels = labels; cache = [:]
        collection.reloadData()
    }

    var selectedPages: [Int] { collection.selectionIndexPaths.map(\.item).sorted() }
    func select(_ pages: [Int]) {
        collection.selectionIndexPaths = Set(pages.filter { $0 < (document?.pageCount ?? 0) }.map { IndexPath(item: $0, section: 0) })
        if let first = pages.first { collection.scrollToItems(at: [IndexPath(item: first, section: 0)], scrollPosition: .nearestHorizontalEdge) }
    }

    func thumbnail(_ i: Int) -> NSImage? {
        if let c = cache[i] { return c }
        guard let p = document?.page(at: i) else { return nil }
        let img = p.thumbnail(of: NSSize(width: thumbnailSize * 2, height: thumbnailSize * 2.6), for: .cropBox)
        cache[i] = img
        return img
    }

    // MARK: data source

    func collectionView(_ cv: NSCollectionView, numberOfItemsInSection s: Int) -> Int { document?.pageCount ?? 0 }

    func collectionView(_ cv: NSCollectionView, itemForRepresentedObjectAt ip: IndexPath) -> NSCollectionViewItem {
        let item = cv.makeItem(withIdentifier: PageGridItem.id, for: ip) as! PageGridItem
        item.picture.image = thumbnail(ip.item)
        let label = ip.item < labels.count ? labels[ip.item] : String(ip.item + 1)
        item.caption.stringValue = label == String(ip.item + 1) ? label : "\(label) (\(ip.item + 1))"
        item.view.setAccessibilityLabel(String(format: L("Page %@"), label))
        item.index = ip.item
        item.grid = self
        return item
    }

    // MARK: drag and drop

    func collectionView(_ cv: NSCollectionView, pasteboardWriterForItemAt ip: IndexPath) -> NSPasteboardWriting? {
        let item = NSPasteboardItem()
        item.setString(String(ip.item), forType: Self.pageType)
        return item
    }

    func collectionView(_ cv: NSCollectionView, validateDrop info: NSDraggingInfo, proposedIndexPath p: AutoreleasingUnsafeMutablePointer<NSIndexPath>,
                        dropOperation op: UnsafeMutablePointer<NSCollectionView.DropOperation>) -> NSDragOperation {
        if op.pointee == .on { op.pointee = .before }
        if info.draggingSource as? NSCollectionView === collection { return .move }
        return info.draggingPasteboard.canReadObject(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) ? .copy : []
    }

    func collectionView(_ cv: NSCollectionView, acceptDrop info: NSDraggingInfo, indexPath: IndexPath, dropOperation: NSCollectionView.DropOperation) -> Bool {
        if info.draggingSource as? NSCollectionView === collection {
            onMove?(selectedPages, indexPath.item)
            return true
        }
        let urls = info.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        guard !urls.isEmpty else { return false }
        onDropFiles?(urls, indexPath.item)
        return true
    }

    // MARK: commands (responder chain)

    @objc func delete(_ sender: Any?) { if !selectedPages.isEmpty { onDelete?(selectedPages) } }
    @objc func copy(_ sender: Any?) { if !selectedPages.isEmpty { onCopy?(selectedPages) } }
    @objc func cut(_ sender: Any?) { let s = selectedPages; guard !s.isEmpty else { return }; onCopy?(s); onDelete?(s) }
    @objc func paste(_ sender: Any?) { onPaste?((selectedPages.last.map { $0 + 1 }) ?? (document?.pageCount ?? 0)) }
    @objc override func selectAll(_ sender: Any?) { collection.selectAll(sender) }

    func opened(_ i: Int) { onOpen?(i) }
}

final class GridCollectionView: NSCollectionView {
    weak var owner: PageGridController?
    override func keyDown(with e: NSEvent) {
        if e.keyCode == 51 || e.keyCode == 117 { owner?.delete(nil); return }
        if e.keyCode == 36, let first = owner?.selectedPages.first { owner?.opened(first); return }
        super.keyDown(with: e)
    }
    override func mouseDown(with e: NSEvent) {
        super.mouseDown(with: e)
        if e.clickCount == 2, let ip = indexPathForItem(at: convert(e.locationInWindow, from: nil)) { owner?.opened(ip.item) }
    }
    override func menu(for event: NSEvent) -> NSMenu? {
        if let ip = indexPathForItem(at: convert(event.locationInWindow, from: nil)), !selectionIndexPaths.contains(ip) {
            selectionIndexPaths = [ip]
        }
        return owner?.menuBuilder?()
    }
}

final class PageGridItem: NSCollectionViewItem {
    static let id = NSUserInterfaceItemIdentifier("PageGridItem")
    let picture = NSImageView()
    let caption = NSTextField(labelWithString: "")
    var index = 0
    weak var grid: PageGridController?
    /// Rotate left, rotate right and delete, shown while the pointer is over the thumbnail (T-A2.83).
    let hoverBar = NSStackView()
    private var tracking: NSTrackingArea?

    func makeHoverBar() {
        func b(_ symbol: String, _ tip: String, _ action: Selector) -> NSButton {
            let x = NSButton(image: NSImage(systemSymbolName: symbol, accessibilityDescription: tip) ?? NSImage(), target: self, action: action)
            x.bezelStyle = .circular; x.isBordered = true; x.toolTip = tip; x.setAccessibilityLabel(tip)
            return x
        }
        hoverBar.orientation = .horizontal; hoverBar.spacing = 4
        hoverBar.addArrangedSubview(b("rotate.left", L("Rotate Left"), #selector(rotateLeft)))
        hoverBar.addArrangedSubview(b("rotate.right", L("Rotate Right"), #selector(rotateRight)))
        hoverBar.addArrangedSubview(b("trash", L("Delete Page"), #selector(deletePage)))
        hoverBar.isHidden = true
    }
    @objc func rotateLeft() { grid?.onRotate?(index, -90) }
    @objc func rotateRight() { grid?.onRotate?(index, 90) }
    /// Delete is offered only when this page is the whole selection or nothing is selected.
    @objc func deletePage() { grid?.onDelete?([index]) }
    func showHover(_ on: Bool) {
        let sel = grid?.selectedPages ?? []
        hoverBar.isHidden = !on
        (hoverBar.arrangedSubviews.last as? NSButton)?.isHidden = !(sel.isEmpty || sel == [index]) || (grid?.document?.pageCount ?? 0) < 2
    }
    override func viewDidLayout() {
        super.viewDidLayout()
        if let t = tracking { view.removeTrackingArea(t) }
        tracking = NSTrackingArea(rect: view.bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow], owner: self)
        view.addTrackingArea(tracking!)
    }
    override func mouseEntered(with event: NSEvent) { showHover(true) }
    override func mouseExited(with event: NSEvent) { showHover(false) }

    override func loadView() {
        let v = NSView()
        v.wantsLayer = true
        v.layer?.cornerRadius = 6
        picture.imageScaling = .scaleProportionallyUpOrDown
        picture.wantsLayer = true
        picture.layer?.shadowOpacity = 0.25; picture.layer?.shadowRadius = 2; picture.layer?.shadowOffset = CGSize(width: 0, height: -1)
        caption.alignment = .center
        caption.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        caption.textColor = .secondaryLabelColor
        makeHoverBar()
        for s in [picture, caption, hoverBar] { s.translatesAutoresizingMaskIntoConstraints = false; v.addSubview(s) }
        NSLayoutConstraint.activate([
            picture.topAnchor.constraint(equalTo: v.topAnchor, constant: 4),
            picture.leadingAnchor.constraint(equalTo: v.leadingAnchor, constant: 4),
            picture.trailingAnchor.constraint(equalTo: v.trailingAnchor, constant: -4),
            picture.bottomAnchor.constraint(equalTo: caption.topAnchor, constant: -4),
            caption.leadingAnchor.constraint(equalTo: v.leadingAnchor),
            caption.trailingAnchor.constraint(equalTo: v.trailingAnchor),
            caption.bottomAnchor.constraint(equalTo: v.bottomAnchor, constant: -2),
            hoverBar.centerXAnchor.constraint(equalTo: picture.centerXAnchor),
            hoverBar.bottomAnchor.constraint(equalTo: picture.bottomAnchor, constant: -6),
        ])
        view = v
    }

    override var isSelected: Bool {
        didSet {
            view.layer?.backgroundColor = isSelected ? NSColor.selectedContentBackgroundColor.withAlphaComponent(0.25).cgColor : nil
            view.layer?.borderWidth = isSelected ? 2 : 0
            view.layer?.borderColor = NSColor.controlAccentColor.cgColor
        }
    }
}
