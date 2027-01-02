import AppKit
import PDFKit
import CoreImage
import PDFToolboxCore

/// The page area of a document window: the PDF view, the page number over the page, and the status bar.
final class ViewerController: NSViewController, PDFViewDelegate, PDFPageOverlayViewProvider {
    let pdfView = ToolboxPDFView()
    /// The same document in a second pane (View > Split Window, T-A1.18), scrolling and zooming on its own.
    private(set) var secondView: ToolboxPDFView?
    let panes = NSSplitView()
    private let tipLabel = NSTextField(labelWithString: "")
    /// The tip's distance from the top; it moves down past the info bars so none of it is hidden behind them.
    private var tipTop: NSLayoutConstraint!
    private var tipTimer: Timer?
    /// The last snapshot taken, for Edit > Save Snapshot.
    private(set) var lastSnapshot: NSImage?
    /// The area last drawn with the snapshot tool: page index and rectangle in the page's own coordinates.
    var lastSnapshotArea: (page: Int, rect: CGRect)?
    private(set) var lastFlash: (page: Int, rect: CGRect)?
    private let indicator = NSTextField(labelWithString: "")
    private let statusBar = NSTextField(labelWithString: "")
    private let statusHolder = NSView()
    private var fadeTimer: Timer?
    private(set) var layout: PageLayout = .continuous
    private(set) var zoomMode: ZoomMode = .fitWidth
    private(set) var rightToLeft = false
    private(set) var viewRotation = 0  // view only, in quarter turns (T-A1.17)
    var settings: AppSettings { AppModel.shared.settings.settings }
    var onPageChange: (() -> Void)?

    override func loadView() {
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
        tipTop = tipLabel.topAnchor.constraint(equalTo: root.safeAreaLayoutGuide.topAnchor, constant: 12)
        pdfView.translatesAutoresizingMaskIntoConstraints = false
        pdfView.delegate = self
        pdfView.backgroundColor = .underPageBackgroundColor
        pdfView.displaysPageBreaks = true
        pdfView.enableDataDetectors = true   // T-A1.67: web addresses in page text become links
        indicator.translatesAutoresizingMaskIntoConstraints = false
        indicator.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        indicator.textColor = .white
        indicator.wantsLayer = true
        indicator.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.55).cgColor
        indicator.layer?.cornerRadius = 6
        indicator.alignment = .center
        indicator.alphaValue = 0
        statusHolder.translatesAutoresizingMaskIntoConstraints = false
        statusBar.translatesAutoresizingMaskIntoConstraints = false
        statusBar.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        statusBar.textColor = .secondaryLabelColor
        statusBar.lineBreakMode = .byTruncatingTail
        statusHolder.addSubview(statusBar)
        panes.translatesAutoresizingMaskIntoConstraints = false
        panes.isVertical = false
        panes.dividerStyle = .thin
        panes.addArrangedSubview(pdfView)
        tipLabel.translatesAutoresizingMaskIntoConstraints = false
        tipLabel.font = .systemFont(ofSize: 12, weight: .medium)
        tipLabel.textColor = .white
        tipLabel.wantsLayer = true
        tipLabel.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.65).cgColor
        tipLabel.layer?.cornerRadius = 6
        tipLabel.alignment = .center
        tipLabel.alphaValue = 0
        root.addSubview(panes); root.addSubview(indicator); root.addSubview(statusHolder); root.addSubview(tipLabel)
        NSLayoutConstraint.activate([
            panes.topAnchor.constraint(equalTo: root.topAnchor),
            panes.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            panes.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            panes.bottomAnchor.constraint(equalTo: statusHolder.topAnchor),
            tipLabel.centerXAnchor.constraint(equalTo: root.centerXAnchor),
            tipTop,
            tipLabel.widthAnchor.constraint(lessThanOrEqualTo: root.widthAnchor, constant: -40),
            statusHolder.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            statusHolder.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            statusHolder.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            statusBar.leadingAnchor.constraint(equalTo: statusHolder.leadingAnchor, constant: 10),
            statusBar.trailingAnchor.constraint(lessThanOrEqualTo: statusHolder.trailingAnchor, constant: -10),
            statusBar.centerYAnchor.constraint(equalTo: statusHolder.centerYAnchor),
            indicator.centerXAnchor.constraint(equalTo: pdfView.centerXAnchor),
            indicator.bottomAnchor.constraint(equalTo: pdfView.bottomAnchor, constant: -16),
            indicator.widthAnchor.constraint(greaterThanOrEqualToConstant: 90),
        ])
        statusHeight = statusHolder.heightAnchor.constraint(equalToConstant: 22)
        statusHeight?.isActive = true
        view = root
        pdfView.onPointer = { [weak self] page, point in self?.updateStatus(pointer: point, page: page) }
        pdfView.onTip = { [weak self] t in self?.showTip(t) }
        pdfView.onSnapshot = { [weak self] page, rect in self?.takeSnapshot(page, rect) }
        pdfView.onReadText = { [weak self] page, rect in self?.readText(page, rect) }
        pdfView.pageOverlayViewProvider = self
        NotificationCenter.default.addObserver(self, selector: #selector(annotationHit(_:)), name: .PDFViewAnnotationHit, object: pdfView)
        NotificationCenter.default.addObserver(self, selector: #selector(pageChanged), name: .PDFViewPageChanged, object: pdfView)
        NotificationCenter.default.addObserver(self, selector: #selector(frameChanged), name: NSView.frameDidChangeNotification, object: pdfView)
        pdfView.postsFrameChangedNotifications = true
    }
    private var statusHeight: NSLayoutConstraint?

    // MARK: document

    func show(_ doc: PDFDocument, documentURL: URL?) {
        _ = view
        pdfView.document = doc
        var lay = settings.defaultLayout, zoom = settings.defaultZoom
        if settings.respectDocumentView, let asked = PageLayout.fromDocument(Self.catalogName(doc, "PageLayout")) { lay = asked }
        // Each file reopens with the layout and zoom it had when it closed (T-A15.102).
        let last = settings.restoreLastPage ? documentURL.flatMap { AppModel.shared.library.entry(for: $0) } : nil
        if let l = last?.lastLayout.flatMap(PageLayout.init(rawValue:)) { lay = l }
        if let z = last?.lastZoom.flatMap(ZoomMode.init(rawValue:)) { zoom = z }
        apply(layout: lay)
        if zoom == .custom, let s = last?.lastScale { setScale(CGFloat(s)) } else { setZoom(zoom) }
        applyTheme()
        applyStatusBarSetting()
        if settings.restoreLastPage, let url = documentURL, let p = AppModel.shared.library.lastPage(of: url), p > 0, p < doc.pageCount,
           let page = doc.page(at: p) {
            pdfView.go(to: page)
        }
        if let s = pdfView.documentView?.enclosingScrollView?.contentView {
            s.postsBoundsChangedNotifications = true
            NotificationCenter.default.addObserver(self, selector: #selector(scrolled), name: NSView.boundsDidChangeNotification, object: s)
        }
        pageChanged()
    }

    /// Shows a changed version of the document, keeping the zoom and layout, at `page`.
    func replace(_ doc: PDFDocument, page: Int) {
        let auto = pdfView.autoScales, scale = pdfView.scaleFactor
        pdfView.document = doc
        pdfView.autoScales = auto
        if !auto { pdfView.scaleFactor = scale }
        if doc.pageCount > 0 { go(toPage: max(0, min(page, doc.pageCount - 1))) }
        applyTheme()
        pageChanged()
    }

    /// Swaps in a changed copy of the same document without moving the view: same page, same place on it, same zoom.
    func replaceKeepingView(_ doc: PDFDocument) {
        quietScrollUntil = Date().addingTimeInterval(0.5)
        let auto = pdfView.autoScales, scale = pdfView.scaleFactor
        let dest = pdfView.currentDestination
        let pageIndex = dest?.page.flatMap { pdfView.document?.index(for: $0) }
        // The scrolled position itself: going back to `currentDestination` drifts a little on every change.
        let samePages = pdfView.document.map { old in old.pageCount == doc.pageCount && (0..<doc.pageCount).allSatisfy {
            old.page(at: $0)?.bounds(for: pdfView.displayBox) == doc.page(at: $0)?.bounds(for: pdfView.displayBox) } } ?? false
        let origin = pdfView.documentView?.enclosingScrollView?.contentView.bounds.origin
        pdfView.document = doc
        pdfView.autoScales = auto
        if !auto { pdfView.scaleFactor = scale }
        if samePages, let o = origin, let clip = pdfView.documentView?.enclosingScrollView?.contentView {
            pdfView.layoutDocumentView()
            clip.scroll(to: o)
            clip.enclosingScrollView?.reflectScrolledClipView(clip)
        } else if let d = dest, let i = pageIndex, i < doc.pageCount, let p = doc.page(at: i) {
            pdfView.go(to: PDFDestination(page: p, at: d.point))
        }
        applyTheme()
        pageChanged()
    }

    /// A name from the document catalogue (e.g. /PageLayout), read with CoreGraphics.
    static func catalogName(_ doc: PDFDocument, _ key: String) -> String? {
        guard let cat = doc.documentRef?.catalog else { return nil }
        var name: UnsafePointer<Int8>?
        guard CGPDFDictionaryGetName(cat, key, &name), let n = name else { return nil }
        return String(cString: n)
    }

    var currentPageIndex: Int {
        guard let d = pdfView.document, let p = pdfView.currentPage else { return 0 }
        return d.index(for: p)
    }
    var pageCount: Int { pdfView.document?.pageCount ?? 0 }

    // MARK: layout and zoom (T-A1.13, T-A1.14, T-A1.17)

    func apply(layout l: PageLayout) {
        layout = l
        switch l {
        case .singlePage: pdfView.displayMode = .singlePage
        case .continuous, .horizontal: pdfView.displayMode = .singlePageContinuous
        case .twoPages, .twoPagesCover: pdfView.displayMode = .twoUp
        case .twoPagesContinuous, .twoPagesCoverContinuous: pdfView.displayMode = .twoUpContinuous
        }
        pdfView.displaysAsBook = l.cover
        pdfView.displayDirection = l == .horizontal ? .horizontal : .vertical
        pdfView.displaysRTL = rightToLeft
        refit()
    }

    func setRightToLeft(_ on: Bool) { rightToLeft = on; pdfView.displaysRTL = on; refit() }

    func setZoom(_ mode: ZoomMode) { zoomMode = mode; refit() }

    func zoom(in zoomIn: Bool) {
        zoomMode = .custom
        pdfView.scaleFactor = ZoomMode.next(after: pdfView.scaleFactor, zoomIn: zoomIn)
        showIndicator()
    }

    func setScale(_ s: CGFloat) { zoomMode = .custom; pdfView.scaleFactor = max(0.1, min(64, s)) }

    /// Size of what one screen of the layout shows: one page, or two side by side, turned by the view rotation.
    func layoutUnitSize() -> CGSize {
        guard let page = pdfView.currentPage ?? pdfView.document?.page(at: 0) else { return .zero }
        var b = page.bounds(for: pdfView.displayBox).size
        if (page.rotation / 90 + viewRotation) % 2 != 0 { b = CGSize(width: b.height, height: b.width) }
        if layout.twoUp { b.width *= 2 }
        return b
    }

    func refit() {
        guard zoomMode != .custom, pdfView.document != nil else { return }
        let viewSize = pdfView.bounds.size == .zero ? CGSize(width: 800, height: 600) : pdfView.bounds.size
        if var s = ZoomMode.scale(zoomMode, page: layoutUnitSize(), view: viewSize, margin: 16) {
            if zoomMode == .actualSize, settings.actualSizeIsPhysical, let p = physicalScale() { s *= p }
            pdfView.scaleFactor = max(0.1, min(64, s))
        }
    }

    @objc private func frameChanged() { refit() }

    /// The zoom at which one inch of the page is one inch on this screen (T-A1.25), from the display's size.
    func physicalScale() -> CGFloat? {
        guard let screen = view.window?.screen ?? NSScreen.main,
              let id = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID else { return nil }
        let mm = CGDisplayScreenSize(id)
        return PhysicalScale.scale(pointsWide: screen.frame.width, millimetresWide: mm.width).map { CGFloat($0) }
    }

    // MARK: split window (T-A1.18)

    var isSplit: Bool { secondView != nil }
    func toggleSplit() {
        if let v = secondView { v.removeFromSuperview(); secondView = nil; return }
        let v = ToolboxPDFView()
        v.document = pdfView.document
        v.displayMode = pdfView.displayMode
        v.displaysPageBreaks = true
        v.backgroundColor = pdfView.backgroundColor
        v.scaleFactor = pdfView.scaleFactor
        v.contentFilters = pdfView.contentFilters
        v.onTip = { [weak self] t in self?.showTip(t) }
        v.onSnapshot = { [weak self] page, rect in self?.takeSnapshot(page, rect) }
        v.onReadText = { [weak self] page, rect in self?.readText(page, rect) }
        panes.addArrangedSubview(v)
        panes.adjustSubviews()
        if let p = pdfView.currentPage { v.go(to: p) }
        secondView = v
    }

    // MARK: tips, snapshots, link targets

    func showTip(_ text: String) {
        if text.isEmpty { tipTimer?.invalidate(); tipLabel.alphaValue = 0; return }
        tipLabel.stringValue = "  " + text + "  "
        let bars = view.subviews.first { $0.identifier == Self.infoStackID } as? NSStackView
        tipTop.constant = 12 + ((bars?.arrangedSubviews.isEmpty ?? true) ? 0 : bars!.fittingSize.height + 6)
        tipLabel.alphaValue = 1
        tipTimer?.invalidate()
        tipTimer = Timer.scheduledTimer(withTimeInterval: 3, repeats: false) { [weak self] _ in
            NSAnimationContext.runAnimationGroup { $0.duration = 0.4; self?.tipLabel.animator().alphaValue = 0 }
        }
    }
    var tipText: String { tipLabel.alphaValue > 0 ? tipLabel.stringValue.trimmingCharacters(in: .whitespaces) : "" }

    /// The text the last Read Text in Area found.
    var lastReadText: String?

    func takeSnapshot(_ page: PDFPage, _ rect: CGRect) {
        guard let img = Snapshot.image(of: page, rect: rect, box: pdfView.displayBox, dpi: settings.snapshotDPI) else { return }
        lastSnapshot = img
        if let d = pdfView.document { lastSnapshotArea = (d.index(for: page), rect) }
        AppModel.shared.gateway.copy(image: img)
        showTip(L("Snapshot copied. Choose Edit > Save Snapshot… to keep it as a file."))
    }
    /// Read Text in Area (T-A4.14, T-A4.19): recognises the text in the dragged area at 300 ppi with the OCR
    /// languages and copies it. Works on scans and on pictures inside any page.
    func readText(_ page: PDFPage, _ rect: CGRect) {
        guard let img = Snapshot.image(of: page, rect: rect, box: pdfView.displayBox, dpi: 300),
              let cg = img.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return }
        let langs = AppModel.shared.settings.settings.ocr.options.languages
        let ids = langs.isEmpty ? ["eng"] : langs
        let picked: (OCREngine, [String])? = AppModel.shared.readTextEngineOverride.map { ($0, ids) } ?? AppModel.shared.ocrLanguages.engine(ids, ppi: 300)
        guard let (engine, codes) = picked else {
            showTip(L("These OCR languages need their language data first: choose Tools > Make Searchable… once."))
            return
        }
        showTip(L("Reading the text…"))
        let finish: (Result<[OCRLine], Error>) -> Void = { [weak self] r in
            guard let self else { return }
            let text = ((try? r.get()) ?? []).map(\.text).joined(separator: "\n")
            self.lastReadText = text
            if text.isEmpty { self.showTip(L("No text found in that area.")); return }
            AppModel.shared.gateway.copy(string: text)
            self.showTip(String(format: L("Text copied (%d words)."), text.split(whereSeparator: \.isWhitespace).count))
        }
        if AppModel.shared.isSelfTest { finish(Result { try engine.recognize(cg, languages: codes) }); return }
        DispatchQueue.global(qos: .userInitiated).async {
            let r = Result { try engine.recognize(cg, languages: codes) }
            DispatchQueue.main.async { finish(r) }
        }
    }

    /// The whole current page as a picture.
    func pageImage() -> NSImage? {
        guard let p = pdfView.currentPage else { return nil }
        return Snapshot.image(of: p, rect: p.bounds(for: pdfView.displayBox), box: pdfView.displayBox, dpi: settings.snapshotDPI)
    }

    @objc private func annotationHit(_ n: Notification) {
        guard settings.highlightLinkTargets, let a = n.userInfo?["PDFAnnotationHit"] as? PDFAnnotation,
              let d = (a.action as? PDFActionGoTo)?.destination ?? a.destination else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in self?.flash(d) }
    }
    /// Briefly marks where a jump landed (T-A1.32): a band across the page at the destination.
    func flash(_ d: PDFDestination) {
        guard settings.highlightLinkTargets, let page = d.page, let doc = pdfView.document else { return }
        let b = page.bounds(for: pdfView.displayBox)
        var y = d.point.y
        if y == kPDFDestinationUnspecifiedValue || y > b.maxY { y = b.maxY }
        let r = CGRect(x: b.minX, y: max(b.minY, y - 36), width: b.width, height: 36)
        lastFlash = (doc.index(for: page), r)
        let vr = pdfView.convert(r, from: page)
        let band = NSView(frame: vr)
        band.wantsLayer = true
        band.layer?.backgroundColor = NSColor.systemYellow.withAlphaComponent(0.35).cgColor
        pdfView.addSubview(band)
        NSAnimationContext.runAnimationGroup({ c in c.duration = 1.2; band.animator().alphaValue = 0 }, completionHandler: { band.removeFromSuperview() })
    }

    // MARK: page boxes overlay (T-A1.22)

    func applyPageBoxes() {
        // The overlay provider is asked again for each page when the views are laid out afresh.
        pdfView.pageOverlayViewProvider = nil
        pdfView.pageOverlayViewProvider = self
        pdfView.layoutDocumentView()
    }
    /// Every page gets one overlay: the page boxes when that setting is on, and the commenting layer (selection,
    /// shapes being drawn, grid and guides).
    weak var comments: CommentController?
    weak var forms: FormController?
    weak var content: ContentEditController?
    /// View › Dimmer (T-A1.114), per window.
    var dimmerOn = false { didSet { applyPageBoxes() } }
    func pdfView(_ view: PDFView, overlayViewFor page: PDFPage) -> NSView? {
        guard settings.showPageBoxes || comments != nil || forms != nil || dimmerOn else { return nil }
        let o = PageBoxesOverlay()
        o.page = page; o.box = view.displayBox
        o.showBoxes = settings.showPageBoxes
        o.dimmer = dimmerOn ? CGFloat(max(0, min(1, settings.dimmerAmount))) : 0
        o.comments = comments
        o.forms = forms
        o.content = content
        comments?.register(o, for: page)
        forms?.register(o, for: page)
        return o
    }
    func pdfView(_ pdfView: PDFView, willEndDisplayingOverlayView overlayView: NSView, for page: PDFPage) {
        comments?.unregister(page)
    }

    /// Turns every page of the view (not the file) a quarter turn.
    func rotateView(clockwise: Bool) {
        guard let doc = pdfView.document else { return }
        viewRotation = (viewRotation + (clockwise ? 1 : 3)) % 4
        let current = pdfView.currentPage
        for i in 0..<doc.pageCount { if let p = doc.page(at: i) { p.rotation = (p.rotation + (clockwise ? 90 : 270)) % 360 } }
        pdfView.layoutDocumentView()
        if let c = current { pdfView.go(to: c) }
        refit()
    }
    /// The rotation the file had before view rotation, for saving (view rotation is never written).
    func undoViewRotationForSaving(_ body: () throws -> Void) rethrows {
        guard viewRotation != 0, let doc = pdfView.document else { return try body() }
        let turns = viewRotation
        for i in 0..<doc.pageCount { if let p = doc.page(at: i) { p.rotation = (p.rotation + 360 - 90 * turns) % 360 } }
        defer { for i in 0..<doc.pageCount { if let p = doc.page(at: i) { p.rotation = (p.rotation + 90 * turns) % 360 } } }
        try body()
    }

    // MARK: navigation (T-A1.27, T-A1.28)

    func go(toPage i: Int) {
        guard let d = pdfView.document, i >= 0, i < d.pageCount, let p = d.page(at: i) else { return }
        pdfView.go(to: p)
    }

    // MARK: reading themes (T-A1.59, T-A1.60)

    func applyTheme() {
        let s = settings
        pdfView.wantsLayer = true
        guard let (m, b) = s.readingTheme.matrix(text: s.customText, paper: s.customPaper) else {
            pdfView.contentFilters = []; secondView?.contentFilters = []; return
        }
        pdfView.layerUsesCoreImageFilters = true
        let f = CIFilter(name: "CIColorMatrix")!
        f.setDefaults()
        f.setValue(CIVector(x: m[0], y: m[1], z: m[2], w: 0), forKey: "inputRVector")
        f.setValue(CIVector(x: m[3], y: m[4], z: m[5], w: 0), forKey: "inputGVector")
        f.setValue(CIVector(x: m[6], y: m[7], z: m[8], w: 0), forKey: "inputBVector")
        f.setValue(CIVector(x: 0, y: 0, z: 0, w: 1), forKey: "inputAVector")
        f.setValue(CIVector(x: b[0], y: b[1], z: b[2], w: 0), forKey: "inputBiasVector")
        let clamp = CIFilter(name: "CIColorClamp")!
        clamp.setDefaults()
        pdfView.contentFilters = [f, clamp]
        secondView?.contentFilters = pdfView.contentFilters
    }

    // MARK: page indicator (T-A1.30, T-A16.17) and status bar (T-A16.2)

    @objc private func pageChanged() {
        indicator.stringValue = "  " + pageLabelText() + "  "
        if settings.pageIndicator == .always { indicator.alphaValue = 1 }
        updateStatus(pointer: nil, page: nil)
        onPageChange?()
    }
    @objc private func scrolled() {
        // Swapping in the changed document after an edit scrolls back to the same place: not a page move to show.
        if let q = quietScrollUntil, Date() < q { return }
        showIndicator()
    }
    private var quietScrollUntil: Date?

    func showIndicator() {
        switch settings.pageIndicator {
        case .never: indicator.alphaValue = 0
        case .always: indicator.alphaValue = 1
        case .automatic:
            indicator.alphaValue = 1
            fadeTimer?.invalidate()
            fadeTimer = Timer.scheduledTimer(withTimeInterval: PageIndicator.fadeDelay, repeats: false) { [weak self] _ in
                NSAnimationContext.runAnimationGroup { $0.duration = 0.4; self?.indicator.animator().alphaValue = 0 }
            }
        }
    }
    var indicatorVisible: Bool { indicator.alphaValue > 0 }

    /// "3 of 12", or "iii (3 of 12)" when the page has a label that differs from its number (T-A1.29).
    func pageLabelText() -> String {
        let n = pageCount, i = currentPageIndex
        guard n > 0 else { return "" }
        let label = pdfView.currentPage?.label
        if let l = label, l != String(i + 1) { return String(format: L("%@ (%d of %d)"), l, i + 1, n) }
        return String(format: L("%d of %d"), i + 1, n)
    }

    func applyStatusBarSetting() {
        statusHolder.isHidden = !settings.showStatusBar
        statusHeight?.constant = settings.showStatusBar ? 22 : 0
    }

    private(set) var statusText = ""
    func updateStatus(pointer: CGPoint?, page: PDFPage?) {
        guard let p = page ?? pdfView.currentPage else { statusBar.stringValue = ""; return }
        let b = p.bounds(for: .cropBox)
        let mm = { (v: CGFloat) in String(format: "%.0f", v * 25.4 / 72) }
        var t = String(format: L("Page %@ · %@ × %@ mm (%.0f × %.0f pt)"), pageLabelText(), mm(b.width), mm(b.height), b.width, b.height)
        if let pt = pointer { t += String(format: L("  ·  pointer %.0f, %.0f pt"), pt.x - b.minX, pt.y - b.minY) }
        t += String(format: L("  ·  %.0f%%"), pdfView.scaleFactor * 100)
        statusText = t
        statusBar.stringValue = t
    }

    // MARK: links (T-A1.66)

    /// Where a link to another PDF file leads: an existing PDF, with a relative path taken from the folder of the
    /// document the link is in. Anything else (other kinds of file, missing files) is nil: such links never run.
    static func remotePDF(_ url: URL, base: URL?) -> URL? {
        if url.isFileURL, url.path.hasPrefix("/") { return remotePDF(named: url.path, base: base) }
        return remotePDF(named: url.relativePath.removingPercentEncoding ?? url.relativePath, base: base)
    }

    /// The same for a file name as the link stores it: absolute, or relative to the document's folder.
    static func remotePDF(named name: String, base: URL?) -> URL? {
        guard !name.isEmpty else { return nil }
        var target: URL
        if name.hasPrefix("/") { target = URL(fileURLWithPath: name) }
        else if let base { target = base.appendingPathComponent(name) } else { return nil }
        target = target.standardizedFileURL
        var dir: ObjCBool = false
        guard target.pathExtension.lowercased() == "pdf", FileManager.default.fileExists(atPath: target.path, isDirectory: &dir), !dir.boolValue else { return nil }
        return target
    }

    /// The file a link to another PDF names, read from the file: the clicked link is found by its action.
    static func linkedFileName(of action: PDFAction, in doc: PDFDocument, file: PDFFile?) -> String? {
        guard let file else { return nil }
        for i in 0..<doc.pageCount {
            guard let page = doc.page(at: i), let a = page.annotations.first(where: { $0.action === action }) else { continue }
            let r = a.bounds
            for l in LinkTools.list(file, pages: [i]) {
                if case .file(let name, _) = l.action, abs(l.rect.minX - r.minX) < 1, abs(l.rect.minY - r.minY) < 1,
                   abs(l.rect.width - r.width) < 1, abs(l.rect.height - r.height) < 1 { return name }
            }
        }
        return nil
    }

    /// A link to another PDF file: it opens here, at the page the link names.
    func pdfViewOpenPDF(_ sender: PDFView, forRemoteGoToAction action: PDFActionRemoteGoTo) {
        let owner = view.window?.windowController?.document as? PDFFileDocument
        let base = owner?.fileURL?.deletingLastPathComponent() ?? sender.document?.documentURL?.deletingLastPathComponent()
        // PDFKit gives no address for a link that names its file by a relative path (and reading `url` then stops
        // the app), so the name is read from the link in the file itself.
        let address = (action as NSObject).value(forKey: "URL") as? URL
        let name = address.map { $0.isFileURL ? $0.path : ($0.relativePath.removingPercentEncoding ?? $0.relativePath) }
            ?? sender.document.flatMap { Self.linkedFileName(of: action, in: $0, file: try? owner?.pdfFile()) }
        guard let name, let target = Self.remotePDF(named: name, base: base) else {
            AppModel.shared.gateway.alert(L("This link wasn’t opened"),
                                          String(format: L("It points to “%@”, which isn’t a PDF file that can be found."), name ?? L("a file that isn’t named")),
                                          buttons: [L("OK")], style: .warning, suppressionID: nil, window: view.window)
            return
        }
        let page = action.pageIndex
        NSDocumentController.shared.openDocument(withContentsOf: target, display: true) { doc, _, _ in
            guard page > 0, let wc = doc?.windowControllers.first as? DocumentWindowController else { return }
            DispatchQueue.main.async { wc.viewer.go(toPage: page) }
        }
    }

    func pdfViewWillClick(onLink sender: PDFView, with url: URL) {
        let s = settings
        switch LinkPolicy.decide(url, confirmWebLinks: s.confirmWebLinks, trustedHosts: s.trustedLinkHosts) {
        case .open: AppModel.shared.gateway.open(url)
        case .ask(let host):
            let r = AppModel.shared.gateway.alert(L("Open this web address?"),
                                                  String(format: L("The document wants to open %@\n\n%@"), host, url.absoluteString),
                                                  buttons: [L("Open"), L("Cancel"), L("Always Allow This Site")],
                                                  style: .warning, suppressionID: nil, window: view.window)
            if r == 0 { AppModel.shared.gateway.open(url) }
            if r == 2 {
                AppModel.shared.settings.update { if !$0.trustedLinkHosts.contains(host) { $0.trustedLinkHosts.append(host) } }
                AppModel.shared.gateway.open(url)
            }
        case .refuse(let reason):
            AppModel.shared.gateway.alert(L("This link wasn’t opened"), reason, buttons: [L("OK")], style: .warning, suppressionID: nil, window: view.window)
        }
    }
}
