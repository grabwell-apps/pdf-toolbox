import AppKit
import PDFKit
import UniformTypeIdentifiers
import PDFToolboxCore

/// PDFView with the extras the map asks for: hand, zoom and snapshot tools (T-A1.15, T-A1.33, T-A1.74), pointer
/// position for the status bar (T-A16.2), loupe (T-A1.20), automatic scrolling (T-A1.34), copy-text options
/// (T-A1.72), web search on the selection (T-A1.75) and link clicks through our link safety rules (T-A1.66).
final class ToolboxPDFView: PDFView {
    enum Tool: Int { case select, hand, zoom, snapshot, readText }
    var tool: Tool = .select { didSet { window?.invalidateCursorRects(for: self); clearRubberBand() } }
    var onPointer: ((PDFPage?, CGPoint?) -> Void)?
    /// A single-letter tool key (T-A15.109); returns true when it picked a tool.
    var onToolKey: ((String) -> Bool)?
    /// A snapshot was taken: the page and the area on it (page space).
    var onSnapshot: ((PDFPage, CGRect) -> Void)?
    /// Read Text in Area: the dragged area, to recognise its text (T-A4.14).
    var onReadText: ((PDFPage, CGRect) -> Void)?
    /// A one-time request to drag a box on a page (a new signature box and similar): the next drag answers it.
    /// Esc cancels it (the handler gets nil).
    var areaRequest: ((PDFPage, CGRect)?) -> Void = { _ in } {
        didSet { window?.invalidateCursorRects(for: self) }
    }
    var hasAreaRequest = false
    func requestArea(_ done: @escaping ((PDFPage, CGRect)?) -> Void) {
        areaRequest = done; hasAreaRequest = true
        window?.invalidateCursorRects(for: self)
    }
    func cancelAreaRequest() {
        guard hasAreaRequest else { return }
        hasAreaRequest = false
        let h = areaRequest; areaRequest = { _ in }
        clearRubberBand(); h(nil)
    }
    /// Answers the request with a box in page space (the self-test calls this directly).
    func answerAreaRequest(_ page: PDFPage, _ rect: CGRect) {
        guard hasAreaRequest else { return }
        hasAreaRequest = false
        let h = areaRequest; areaRequest = { _ in }
        h((page, rect))
    }
    /// Short messages over the page (keys for automatic scrolling and similar).
    var onTip: ((String) -> Void)?
    private var dragStart: (NSPoint, NSPoint)?
    private var bandStart: NSPoint?
    private let band = NSView()
    private var tracking: NSTrackingArea?
    let loupe = LoupeView()
    /// View › Crosshair: two lines across the page area follow the pointer (T-A1.93).
    let crosshair = CrosshairView()
    var showCrosshair = false { didSet { crosshair.isHidden = !showCrosshair; crosshair.point = nil } }
    /// View › Reading Ruler (T-A1.115).
    let readingRuler = ReadingRulerView()
    var showReadingRuler = false {
        didSet {
            readingRuler.isHidden = !showReadingRuler
            if showReadingRuler && oldValue == false { readingRuler.resetPosition() }
            window?.invalidateCursorRects(for: readingRuler)
        }
    }
    var settings: AppSettings { AppModel.shared.settings.settings }
    /// The commenting layer of this window: it sees mouse and key events first (M4).
    weak var comments: CommentController?
    /// The forms layer: before the comments while designing, and for clicks on fields while filling (M5).
    weak var forms: FormController?
    /// Editing page content (M12): sees mouse and key events first while it is on.
    weak var content: ContentEditController?
    private var contentDrag = false
    private var formDrag = false

    override init(frame: NSRect) {
        super.init(frame: frame)
        band.wantsLayer = true
        band.layer?.borderColor = NSColor.controlAccentColor.cgColor
        band.layer?.borderWidth = 1.5
        band.layer?.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(0.12).cgColor
        band.isHidden = true
        addSubview(band)
        loupe.isHidden = true
        loupe.pdfView = self
        addSubview(loupe)
        crosshair.isHidden = true
        crosshair.frame = bounds
        crosshair.autoresizingMask = [.width, .height]
        addSubview(crosshair)
        readingRuler.isHidden = true
        readingRuler.frame = bounds
        readingRuler.autoresizingMask = [.width, .height]
        readingRuler.onClose = { [weak self] in self?.showReadingRuler = false }
        addSubview(readingRuler)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let t = tracking { removeTrackingArea(t) }
        tracking = NSTrackingArea(rect: bounds, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self)
        addTrackingArea(tracking!)
    }
    override func mouseMoved(with event: NSEvent) {
        super.mouseMoved(with: event)
        let p = convert(event.locationInWindow, from: nil)
        if let page = page(for: p, nearest: false) { onPointer?(page, convert(p, to: page)) } else { onPointer?(nil, nil) }
        if !loupe.isHidden { loupe.follow(p) }
        if showCrosshair { crosshair.point = p }
        content?.mouseMoved(event)
        forms?.mouseMoved(event)
        comments?.mouseMoved(event)
    }
    override func mouseExited(with event: NSEvent) { super.mouseExited(with: event); onPointer?(nil, nil); crosshair.point = nil }

    // MARK: tools

    /// Space held in another tool gives a temporary hand (T-A1.33).
    private var spaceHand = false
    private var effectiveTool: Tool { spaceHand ? .hand : tool }

    /// With a comment or measuring tool picked (often in a panel, which then has the keyboard), the click that brings
    /// the document window forward already draws, so the first stroke isn't lost.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        comments?.tool != nil || super.acceptsFirstMouse(for: event)
    }

    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        if hasAreaRequest { bandStart = p; return }
        if !spaceHand, content?.mouseDown(event) == true { contentDrag = true; return }
        contentDrag = false
        if !spaceHand, forms?.mouseDown(event) == true { formDrag = true; return }
        formDrag = false
        if !spaceHand, comments?.mouseDown(event) == true { commentDrag = true; return }
        commentDrag = false
        switch effectiveTool {
        case .hand:
            guard let clip = documentView?.enclosingScrollView?.contentView else { return super.mouseDown(with: event) }
            dragStart = (event.locationInWindow, clip.bounds.origin)
            NSCursor.closedHand.push()
        case .zoom, .snapshot, .readText:
            bandStart = p
        case .select:
            super.mouseDown(with: event)
        }
    }
    private var commentDrag = false
    override func mouseDragged(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        if hasAreaRequest, let s = bandStart {
            band.frame = NSRect(x: min(s.x, p.x), y: min(s.y, p.y), width: abs(p.x - s.x), height: abs(p.y - s.y))
            band.isHidden = false
            return
        }
        if contentDrag { _ = content?.mouseDragged(event); return }
        if formDrag { _ = forms?.mouseDragged(event); return }
        if commentDrag { _ = comments?.mouseDragged(event); return }
        switch effectiveTool {
        case .hand:
            guard let (start, origin) = dragStart, let clip = documentView?.enclosingScrollView?.contentView else { return super.mouseDragged(with: event) }
            let dx = event.locationInWindow.x - start.x, dy = event.locationInWindow.y - start.y
            clip.scroll(to: NSPoint(x: origin.x - dx, y: origin.y + (clip.isFlipped ? dy : -dy)))
            documentView?.enclosingScrollView?.reflectScrolledClipView(clip)
        case .zoom, .snapshot, .readText:
            guard let s = bandStart else { return }
            band.frame = NSRect(x: min(s.x, p.x), y: min(s.y, p.y), width: abs(p.x - s.x), height: abs(p.y - s.y))
            band.isHidden = false
        case .select:
            super.mouseDragged(with: event)
        }
    }
    override func mouseUp(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        if hasAreaRequest {
            let rect = band.isHidden ? nil : band.frame
            clearRubberBand()
            guard let r = rect, r.width > 4, r.height > 4, let page = page(for: NSPoint(x: r.midX, y: r.midY), nearest: true) else { return }
            let a = convert(r.origin, to: page), b = convert(NSPoint(x: r.maxX, y: r.maxY), to: page)
            let pageRect = CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(b.x - a.x), height: abs(b.y - a.y))
                .intersection(page.bounds(for: displayBox))
            if !pageRect.isEmpty { answerAreaRequest(page, pageRect) }
            return
        }
        if contentDrag { contentDrag = false; _ = content?.mouseUp(event); return }
        if formDrag { formDrag = false; _ = forms?.mouseUp(event); return }
        if commentDrag { commentDrag = false; _ = comments?.mouseUp(event); return }
        switch effectiveTool {
        case .hand:
            if dragStart != nil { dragStart = nil; NSCursor.pop() }
        case .zoom:
            let rect = band.isHidden ? nil : band.frame
            clearRubberBand()
            if let r = rect, r.width > 4, r.height > 4 { zoom(toViewRect: r) }
            else { zoom(at: p, zoomIn: !event.modifierFlags.contains(.option)) }
        case .snapshot, .readText:
            let rect = band.isHidden ? nil : band.frame
            clearRubberBand()
            guard let r = rect, r.width > 4, r.height > 4, let page = page(for: NSPoint(x: r.midX, y: r.midY), nearest: true) else { return }
            let a = convert(r.origin, to: page), b = convert(NSPoint(x: r.maxX, y: r.maxY), to: page)
            let pageRect = CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(b.x - a.x), height: abs(b.y - a.y))
                .intersection(page.bounds(for: displayBox))
            if !pageRect.isEmpty { (effectiveTool == .readText ? onReadText : onSnapshot)?(page, pageRect) }
        case .select:
            super.mouseUp(with: event)
            comments?.didSelectText()
        }
    }
    private func clearRubberBand() { band.isHidden = true; bandStart = nil }

    /// Click with the zoom tool: zoom in (or out with Option) keeping the clicked point under the pointer.
    func zoom(at p: NSPoint, zoomIn: Bool) {
        guard let page = page(for: p, nearest: true) else { return }
        let onPage = convert(p, to: page)
        scaleFactor = max(0.1, min(64, ZoomMode.next(after: scaleFactor, zoomIn: zoomIn)))
        let size = bounds.size
        let w = size.width / scaleFactor, h = size.height / scaleFactor
        go(to: CGRect(x: onPage.x - w / 2, y: onPage.y - h / 2, width: w, height: h), on: page)
    }
    /// Drag with the zoom tool: the dragged area fills the view.
    func zoom(toViewRect r: NSRect) {
        guard let page = page(for: NSPoint(x: r.midX, y: r.midY), nearest: true) else { return }
        let a = convert(r.origin, to: page), b = convert(NSPoint(x: r.maxX, y: r.maxY), to: page)
        let pageRect = CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(b.x - a.x), height: abs(b.y - a.y))
        let s = min(bounds.width / max(1, pageRect.width), bounds.height / max(1, pageRect.height))
        scaleFactor = max(0.1, min(64, s * 0.98))
        go(to: pageRect, on: page)
    }

    override func resetCursorRects() {
        if hasAreaRequest { addCursorRect(bounds, cursor: .crosshair); return }
        if !spaceHand, let c = comments?.cursor { addCursorRect(bounds, cursor: c); return }
        if !spaceHand, let c = forms?.cursor { addCursorRect(bounds, cursor: c); return }
        switch effectiveTool {
        case .hand: addCursorRect(bounds, cursor: .openHand)
        case .zoom, .snapshot, .readText: addCursorRect(bounds, cursor: .crosshair)
        case .select: super.resetCursorRects()
        }
    }

    // MARK: keys: temporary hand, loupe, automatic scrolling

    override func keyDown(with event: NSEvent) {
        if hasAreaRequest, event.keyCode == 53 { cancelAreaRequest(); return }
        if autoscrollTimer != nil {
            switch event.keyCode {
            case 126: autoscrollSpeed -= 20; return                       // up: slower (or reverse)
            case 125: autoscrollSpeed += 20; return                       // down: faster
            case 27: autoscrollSpeed = -autoscrollSpeed; return           // minus: reverse
            case 53: stopAutoscroll(); return                             // Esc
            default: break
            }
        }
        if event.keyCode == 53, !loupe.isHidden { loupe.isHidden = true; return }
        if content?.keyDown(event) == true { return }
        if forms?.keyDown(event) == true { return }
        if comments?.keyDown(event) == true { return }
        if event.charactersIgnoringModifiers == "`", event.modifierFlags.intersection(.deviceIndependentFlagsMask).isEmpty {
            toggleLoupe(); return
        }
        if settings.singleKeyTools, event.modifierFlags.intersection([.command, .control, .option]).isEmpty,
           let k = event.charactersIgnoringModifiers?.lowercased(), onToolKey?(k) == true { return }
        if event.keyCode == 49, tool != .hand, tool != .select || currentSelection == nil {
            if !spaceHand { spaceHand = true; window?.invalidateCursorRects(for: self) }
            return
        }
        super.keyDown(with: event)
    }
    override func keyUp(with event: NSEvent) {
        if event.keyCode == 49, spaceHand { spaceHand = false; window?.invalidateCursorRects(for: self); return }
        super.keyUp(with: event)
    }

    func toggleLoupe() {
        loupe.isHidden.toggle()
        if !loupe.isHidden, let w = window {
            loupe.follow(convert(w.mouseLocationOutsideOfEventStream, from: nil))
            onTip?(L("Loupe: move the pointer over the page. Press ` or Esc to hide it."))
        }
    }

    private(set) var autoscrollTimer: Timer?
    var autoscrollSpeed: Double = 60
    var isAutoscrolling: Bool { autoscrollTimer != nil }
    func startAutoscroll() {
        autoscrollSpeed = settings.autoscrollSpeed
        autoscrollTimer?.invalidate()
        autoscrollTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 30, repeats: true) { [weak self] _ in self?.autoscrollStep(1.0 / 30) }
        window?.makeFirstResponder(self)
        onTip?(L("Scrolling by itself. ↓ faster, ↑ slower, − reverses, Esc stops."))
    }
    func stopAutoscroll() { autoscrollTimer?.invalidate(); autoscrollTimer = nil }
    /// One step of automatic scrolling; at the end of the document it stops.
    func autoscrollStep(_ dt: Double) {
        guard let scroll = documentView?.enclosingScrollView else { return }
        let clip = scroll.contentView
        let dy = CGFloat(autoscrollSpeed * dt) * (clip.isFlipped ? 1 : -1)
        var o = clip.bounds.origin
        let maxY = max(0, (documentView?.frame.height ?? 0) - clip.bounds.height)
        o.y = max(0, min(maxY, o.y + dy))
        if o.y == clip.bounds.origin.y, abs(dy) > 0 { stopAutoscroll(); return }
        clip.scroll(to: o)
        scroll.reflectScrolledClipView(clip)
    }

    // MARK: copying text with the user's options (T-A1.72)

    @objc override func copy(_ sender: Any?) {
        if let c = comments, !c.selected.isEmpty, currentSelection == nil { c.copySelected(); return }
        let s = settings
        guard let text = currentSelection?.string, s.copyJoinLines || s.copySplitLigatures || s.copySingleSpaces else {
            return super.copy(sender)
        }
        AppModel.shared.gateway.copy(string: TextCopy.clean(text, joinLines: s.copyJoinLines, splitLigatures: s.copySplitLigatures,
                                                            singleSpaces: s.copySingleSpaces))
    }

    // MARK: context menu: web search on the selection (T-A1.75)

    override func menu(for event: NSEvent) -> NSMenu? {
        if let m = comments?.menu(for: event) { return m }
        let m = super.menu(for: event) ?? NSMenu()
        // AI on the selection (item 40), when this Mac can run it.
        if AppModel.shared.aiAvailability.isAvailable, let t = currentSelection?.string?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty {
            let ai = [(L("Explain with AI"), #selector(DocumentWindowController.aiExplainSelection(_:))),
                      (L("Summarise with AI"), #selector(DocumentWindowController.aiSummariseSelection(_:))),
                      (L("Translate…"), #selector(DocumentWindowController.showTranslate(_:)))]
            m.insertItem(.separator(), at: 0)
            for (title, sel) in ai.reversed() { m.insertItem(NSMenuItem(title: title, action: sel, keyEquivalent: ""), at: 0) }
        }
        let items = webSearchItems()
        if !items.isEmpty {
            m.insertItem(.separator(), at: 0)
            for i in items.reversed() { m.insertItem(i, at: 0) }
        }
        return m
    }
    func webSearchItems() -> [NSMenuItem] {
        guard let text = currentSelection?.string?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return [] }
        let short = text.count > 30 ? String(text.prefix(30)) + "…" : text
        return settings.webSearchProviders.enumerated().compactMap { n, p in
            guard p.url(for: text) != nil else { return nil }
            let i = NSMenuItem(title: String(format: L("Search %@ for “%@”"), p.name, short), action: #selector(searchWeb(_:)), keyEquivalent: "")
            i.target = self; i.tag = n
            return i
        }
    }
    @objc func searchWeb(_ i: NSMenuItem) {
        let ps = settings.webSearchProviders
        guard let text = currentSelection?.string, ps.indices.contains(i.tag), let u = ps[i.tag].url(for: text) else { return }
        AppModel.shared.gateway.open(u)
    }
}

/// The loupe (T-A1.20): a round lens that follows the pointer and shows the page under it magnified.
final class LoupeView: NSView {
    weak var pdfView: ToolboxPDFView?
    private var centre = NSPoint.zero
    static let diameter: CGFloat = 220
    override var isFlipped: Bool { false }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func follow(_ p: NSPoint) {
        centre = p
        frame = NSRect(x: p.x - Self.diameter / 2, y: p.y - Self.diameter / 2, width: Self.diameter, height: Self.diameter)
        needsDisplay = true
    }

    override func draw(_ dirty: NSRect) {
        guard let v = pdfView, let ctx = NSGraphicsContext.current?.cgContext else { return }
        let circle = NSBezierPath(ovalIn: bounds.insetBy(dx: 2, dy: 2))
        NSColor.windowBackgroundColor.setFill(); circle.fill()
        guard let page = v.page(for: centre, nearest: false) else { strokeRing(circle); return }
        let onPage = v.convert(centre, to: page)
        let mag = CGFloat(AppModel.shared.settings.settings.loupeMagnification) * v.scaleFactor
        ctx.saveGState()
        circle.addClip()
        NSColor.white.setFill(); bounds.fill()
        ctx.translateBy(x: bounds.midX, y: bounds.midY)
        ctx.scaleBy(x: mag, y: mag)
        let t = page.transform(for: v.displayBox)
        let p = onPage.applying(t)
        ctx.translateBy(x: -p.x, y: -p.y)
        ctx.concatenate(t)
        page.draw(with: v.displayBox, to: ctx)
        ctx.restoreGState()
        strokeRing(circle)
    }
    private func strokeRing(_ c: NSBezierPath) {
        NSColor.separatorColor.setStroke(); c.lineWidth = 3; c.stroke()
    }
}

/// Outlines of the page boxes (T-A1.22), drawn over each page when View > Page Boxes is on.
/// Full-view crosshair lines through the pointer (T-A1.93); never takes clicks.
final class CrosshairView: NSView {
    var point: NSPoint? { didSet { needsDisplay = true } }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func draw(_ dirty: NSRect) {
        guard let p = point, let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.setStrokeColor(NSColor.systemPink.withAlphaComponent(0.85).cgColor)
        ctx.setLineWidth(1)
        ctx.strokeLineSegments(between: [CGPoint(x: bounds.minX, y: p.y.rounded() + 0.5), CGPoint(x: bounds.maxX, y: p.y.rounded() + 0.5),
                                         CGPoint(x: p.x.rounded() + 0.5, y: bounds.minY), CGPoint(x: p.x.rounded() + 0.5, y: bounds.maxY)])
    }
}

final class PageBoxesOverlay: NSView {
    weak var page: PDFPage?
    var box: PDFDisplayBox = .cropBox
    /// Draw the page boxes (View > Page Boxes); the overlay also carries the commenting layer.
    var showBoxes = true
    /// View › Dimmer: page content faded by this much, markups drawn again on top (T-A1.114).
    var dimmer: CGFloat = 0
    weak var comments: CommentController?
    weak var forms: FormController?
    weak var content: ContentEditController?
    /// Clicks go to the page, except on a view placed inside the overlay (the on-page text box).
    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        return hit === self ? nil : hit
    }
    /// Page space → this view's space.
    var pageTransform: CGAffineTransform {
        guard let page else { return .identity }
        let shown = page.bounds(for: box)
        let t = page.transform(for: box)
        var size = shown.size
        if page.rotation % 180 != 0 { size = CGSize(width: size.height, height: size.width) }
        let sx = bounds.width / max(1, size.width), sy = bounds.height / max(1, size.height)
        return t.concatenating(CGAffineTransform(scaleX: sx, y: sy))
    }
    override func draw(_ dirty: NSRect) {
        guard let page, let ctx = NSGraphicsContext.current?.cgContext else { return }
        let t = pageTransform
        if dimmer > 0 { drawDimmer(page, ctx, t) }
        if showBoxes { drawBoxes(page, ctx, t) }
        forms?.drawOverlay(for: page, in: ctx, transform: t)
        comments?.drawOverlay(for: page, in: ctx, transform: t, viewBounds: bounds)
        content?.drawOverlay(for: page, in: ctx, transform: t)
    }
    private func drawDimmer(_ page: PDFPage, _ ctx: CGContext, _ t: CGAffineTransform) {
        ctx.saveGState(); defer { ctx.restoreGState() }
        ctx.setFillColor(NSColor.white.withAlphaComponent(dimmer).cgColor)
        ctx.fill(bounds)
        ctx.concatenate(t)
        for a in page.annotations where a.shouldDisplay && !["Widget", "Link", "Popup"].contains(a.type ?? "") {
            a.draw(with: box, in: ctx)
        }
    }
    private func drawBoxes(_ page: PDFPage, _ ctx: CGContext, _ t: CGAffineTransform) {
        let shown = page.bounds(for: box)
        ctx.saveGState(); defer { ctx.restoreGState() }
        let boxes: [(PDFDisplayBox, NSColor, String)] = [(.mediaBox, .systemGray, "Media"), (.cropBox, .systemBlue, "Crop"),
                                                         (.bleedBox, .systemRed, "Bleed"), (.trimBox, .systemGreen, "Trim"),
                                                         (.artBox, .systemOrange, "Art")]
        ctx.setLineWidth(1)
        ctx.setLineDash(phase: 0, lengths: [4, 3])
        for (b, colour, name) in boxes where b != box {
            let r = page.bounds(for: b)
            if r == shown || r.isEmpty { continue }
            ctx.setStrokeColor(colour.cgColor)
            let path = CGPath(rect: r, transform: [t])
            ctx.addPath(path); ctx.strokePath()
            let label = NSAttributedString(string: name, attributes: [.font: NSFont.systemFont(ofSize: 9), .foregroundColor: colour])
            let corner = CGPoint(x: r.minX, y: r.maxY).applying(t)
            label.draw(at: NSPoint(x: corner.x + 2, y: corner.y - 12))
        }
    }
}

/// The Pan and Zoom navigator (T-A1.21): the current page small, with the visible part as a rectangle. Drag the
/// rectangle to pan; scroll over it to zoom.
final class NavigatorView: NSView {
    weak var pdfView: PDFView?
    override var isFlipped: Bool { false }
    private var pageRect: NSRect = .zero

    func pageFrame(_ page: PDFPage, box: PDFDisplayBox) -> (NSRect, CGFloat) {
        var size = page.bounds(for: box).size
        if page.rotation % 180 != 0 { size = CGSize(width: size.height, height: size.width) }
        let s = min((bounds.width - 16) / max(1, size.width), (bounds.height - 16) / max(1, size.height))
        let w = size.width * s, h = size.height * s
        return (NSRect(x: (bounds.width - w) / 2, y: (bounds.height - h) / 2, width: w, height: h), s)
    }

    override func draw(_ dirty: NSRect) {
        NSColor.underPageBackgroundColor.setFill(); bounds.fill()
        guard let v = pdfView, let page = v.currentPage, let ctx = NSGraphicsContext.current?.cgContext else { return }
        let (f, s) = pageFrame(page, box: v.displayBox)
        pageRect = f
        NSColor.white.setFill(); f.fill()
        ctx.saveGState()
        ctx.translateBy(x: f.minX, y: f.minY); ctx.scaleBy(x: s, y: s)
        ctx.concatenate(page.transform(for: v.displayBox))
        page.draw(with: v.displayBox, to: ctx)
        ctx.restoreGState()
        // The visible area, in the same space.
        let vis = v.convert(v.bounds, to: page).applying(page.transform(for: v.displayBox))
        let r = NSRect(x: f.minX + vis.minX * s, y: f.minY + vis.minY * s, width: vis.width * s, height: vis.height * s).intersection(f)
        NSColor.controlAccentColor.withAlphaComponent(0.15).setFill(); r.fill()
        NSColor.controlAccentColor.setStroke()
        let p = NSBezierPath(rect: r); p.lineWidth = 2; p.stroke()
    }

    override func mouseDown(with e: NSEvent) { centreView(at: convert(e.locationInWindow, from: nil)) }
    override func mouseDragged(with e: NSEvent) { centreView(at: convert(e.locationInWindow, from: nil)) }
    override func scrollWheel(with e: NSEvent) {
        guard let v = pdfView else { return }
        v.scaleFactor = max(0.1, min(64, v.scaleFactor * (e.scrollingDeltaY > 0 ? 1.1 : 1 / 1.1)))
        needsDisplay = true
    }
    func centreView(at p: NSPoint) {
        guard let v = pdfView, let page = v.currentPage else { return }
        let (f, s) = pageFrame(page, box: v.displayBox)
        let inv = page.transform(for: v.displayBox).inverted()
        let onPage = CGPoint(x: (p.x - f.minX) / s, y: (p.y - f.minY) / s).applying(inv)
        let w = v.bounds.width / v.scaleFactor, h = v.bounds.height / v.scaleFactor
        v.go(to: CGRect(x: onPage.x - w / 2, y: onPage.y - h / 2, width: w, height: h), on: page)
        needsDisplay = true
    }
}

/// Snapshots and page pictures (T-A1.74).
enum Snapshot {
    /// The area of a page as a picture at `dpi` pixels per inch, on white.
    static func image(of page: PDFPage, rect: CGRect, box: PDFDisplayBox, dpi: Double) -> NSImage? {
        let scale = CGFloat(dpi / 72)
        let t = page.transform(for: box)
        let shown = rect.applying(t)
        let w = Int((shown.width * scale).rounded()), h = Int((shown.height * scale).rounded())
        guard w > 0, h > 0, w * h < 400_000_000,
              let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.setFillColor(.white); ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        ctx.scaleBy(x: scale, y: scale)
        ctx.translateBy(x: -shown.minX, y: -shown.minY)
        ctx.concatenate(t)
        page.draw(with: box, to: ctx)
        guard let cg = ctx.makeImage() else { return nil }
        let img = NSImage(cgImage: cg, size: NSSize(width: shown.width, height: shown.height))
        return img
    }

    static func png(_ img: NSImage) -> Data? {
        guard let cg = img.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        return NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:])
    }
}

/// View › Reading Ruler (T-A1.115): a see-through coloured strip to keep the eye on a line. Drag it to move it;
/// its menu turns it upright, changes its colour or thickness, or closes it. Clicks outside the strip go to the page.
final class ReadingRulerView: NSView {
    var vertical = false { didSet { layoutStrip() } }
    var thickness: CGFloat = 30 { didSet { layoutStrip() } }
    var colour = NSColor.systemYellow { didSet { needsDisplay = true } }
    var opacity: CGFloat = 0.3 { didSet { needsDisplay = true } }
    /// Where the strip sits: distance from the bottom (lying) or the left (upright), in this view's space.
    var position: CGFloat = 200 { didSet { needsDisplay = true } }
    var onClose: (() -> Void)?
    private var dragOffset: CGFloat?
    var strip: NSRect {
        vertical ? NSRect(x: position, y: bounds.minY, width: thickness, height: bounds.height)
                 : NSRect(x: bounds.minX, y: position, width: bounds.width, height: thickness)
    }
    private func layoutStrip() {
        let limit = (vertical ? bounds.width : bounds.height) - thickness
        position = max(0, min(position, max(0, limit)))
        needsDisplay = true
    }
    func resetPosition() { position = ((vertical ? bounds.width : bounds.height) - thickness) / 2 }
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard !isHidden, let sv = superview else { return nil }
        return strip.contains(convert(point, from: sv)) ? self : nil
    }
    override func draw(_ dirty: NSRect) {
        colour.withAlphaComponent(opacity).setFill(); strip.fill()
        colour.withAlphaComponent(min(1, opacity * 2.5)).setStroke()
        let edge = NSBezierPath(rect: strip.insetBy(dx: vertical ? 0.5 : -1, dy: vertical ? -1 : 0.5)); edge.lineWidth = 1; edge.stroke()
    }
    override func resetCursorRects() { addCursorRect(strip, cursor: vertical ? .resizeLeftRight : .resizeUpDown) }
    override func mouseDown(with e: NSEvent) {
        let p = convert(e.locationInWindow, from: nil)
        dragOffset = (vertical ? p.x : p.y) - position
    }
    override func mouseDragged(with e: NSEvent) {
        guard let off = dragOffset else { return }
        let p = convert(e.locationInWindow, from: nil)
        position = (vertical ? p.x : p.y) - off
        layoutStrip(); window?.invalidateCursorRects(for: self)
    }
    override func mouseUp(with e: NSEvent) { dragOffset = nil }
    /// Arrow keys aren't taken: the page keeps them. The menu holds the settings.
    override func menu(for event: NSEvent) -> NSMenu? {
        let m = NSMenu()
        m.addItem(withTitle: vertical ? L("Lie Flat") : L("Stand Upright"), action: #selector(turn), keyEquivalent: "").target = self
        let c = NSMenu()
        for (name, col) in Self.colours {
            let i = c.addItem(withTitle: name, action: #selector(pickColour(_:)), keyEquivalent: ""); i.target = self; i.representedObject = col
            i.state = col == colour ? .on : .off
        }
        m.addItem(withTitle: L("Colour"), action: nil, keyEquivalent: "").submenu = c
        m.addItem(withTitle: L("Thicker"), action: #selector(thicker), keyEquivalent: "").target = self
        m.addItem(withTitle: L("Thinner"), action: #selector(thinner), keyEquivalent: "").target = self
        m.addItem(withTitle: L("More See-Through"), action: #selector(lighter), keyEquivalent: "").target = self
        m.addItem(withTitle: L("Less See-Through"), action: #selector(darker), keyEquivalent: "").target = self
        m.addItem(withTitle: L("Reset Position"), action: #selector(reset), keyEquivalent: "").target = self
        m.addItem(.separator())
        m.addItem(withTitle: L("Close Reading Ruler"), action: #selector(close), keyEquivalent: "").target = self
        return m
    }
    static let colours: [(String, NSColor)] = [(L("Yellow"), .systemYellow), (L("Blue"), .systemBlue), (L("Green"), .systemGreen),
                                                (L("Pink"), .systemPink), (L("Grey"), .systemGray)]
    @objc func turn() { vertical.toggle(); resetPosition() }
    @objc func pickColour(_ s: NSMenuItem) { if let c = s.representedObject as? NSColor { colour = c } }
    @objc func thicker() { thickness = min(200, thickness + 8) }
    @objc func thinner() { thickness = max(8, thickness - 8) }
    @objc func lighter() { opacity = max(0.1, opacity - 0.1) }
    @objc func darker() { opacity = min(0.8, opacity + 0.1) }
    @objc func reset() { resetPosition() }
    @objc func close() { onClose?() }
}
