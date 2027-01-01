import AppKit
import PDFKit
import UniformTypeIdentifiers
import PDFToolboxCore

/// Commenting in one document window (M4): the armed tool, the selected comments, drawing new ones and changing
/// them. Every change is saved into the document's bytes with our own writer (one undo step each); PDFKit only shows
/// the result.
final class CommentController: NSObject {
    weak var wc: DocumentWindowController?
    var doc: PDFFileDocument? { wc?.pdfDoc }
    var viewer: ViewerController? { wc?.viewer }
    var pdfView: ToolboxPDFView? { viewer?.pdfView }
    var settings: CommentSettings { AppModel.shared.settings.settings.comments }
    func updateSettings(_ change: (inout CommentSettings) -> Void) { AppModel.shared.settings.update { change(&$0.comments) } }

    /// The comment list model (sidebar) and the properties inspector model.
    let list = CommentListModel()
    lazy var inspector = InspectorModel(controller: self)

    /// The armed tool; nil = the window's normal tool (select, hand…), where clicking a comment selects it.
    private(set) var tool: CommentTool?
    /// Which stamp the stamp tool places.
    var stamp: StampChoice = .standard("Approved")
    /// Calibrating a scale: the next line drawn sets it.
    var calibrating = false
    private(set) var selection: [String] = []
    /// Guides (T-A8.63), in page space: x of vertical guides, y of horizontal ones (the same on every page).
    var guides: (xs: [Double], ys: [Double]) = ([], [])
    var drag: Drag = .none
    /// Comments drawn by the overlay while they are moved or edited (their own look is hidden meanwhile).
    var previews: [Annotation] = []
    var pasteboard: NSPasteboard = .general
    /// The last freehand drawing: strokes made soon after on the same page join it (as the products mapped do).
    var lastInk: (id: String, page: Int, time: Date)?
    /// Comments hidden with View > Hide All Comments (T-A8.88).
    private(set) var commentsShown = true
    var overlays: [ObjectIdentifier: WeakOverlay] = [:]
    final class WeakOverlay { weak var view: PageBoxesOverlay?; init(_ v: PageBoxesOverlay) { view = v } }
    var onToolChange: ((CommentTool?) -> Void)?
    /// Scaled page areas read from the file (M15), per page; dropped when the bytes change.
    var viewportCache: (version: Int, pages: [Int: [Viewport]]) = (-1, [:])
    /// The open Measurements panel's model, refreshed after each change.
    weak var measurements: MeasurementsModel?
    /// The saved measuring tool in use (Measurements panel), by id.
    var activePreset: String?
    /// The last on-screen-only measurement (for the self-test).
    var temporaryMeasure: Annotation?

    enum StampChoice: Equatable {
        case standard(String)
        case custom(String)   // library entry id
        case hand(String)     // hand signature id (T-A6.5)
    }

    enum Handle: Equatable { case corner(Int), edge(Int), rotate, vertex(Int), calloutKnee, calloutTip }

    enum Drag {
        case none
        case creating(tool: CommentTool, page: Int, start: CGPoint, current: CGPoint)
        case stroke(tool: CommentTool, page: Int, points: [CGPoint], pressure: [Double])
        case clicks(tool: CommentTool, page: Int, points: [CGPoint], hover: CGPoint?)
        case moving(page: Int, start: CGPoint, originals: [Annotation], duplicate: Bool, moved: Bool)
        case resizing(page: Int, handle: Handle, start: CGPoint, original: Annotation)
        case marquee(page: Int, start: CGPoint, current: CGPoint)
        case erasing(page: Int, points: [CGPoint])
        case calibrate(page: Int, start: CGPoint, current: CGPoint)
    }

    init(window: DocumentWindowController) {
        self.wc = window
        super.init()
        list.controller = self
    }

    var author: String {
        let s = AppModel.shared.settings.settings
        if s.comments.alwaysUseLoginName { return NSUserName() }
        return s.authorName.isEmpty ? NSFullUserName() : s.authorName
    }

    // MARK: reading

    private var cacheVersion = -1
    private var cache: [Annotation] = []
    /// Every annotation of the document as it is now (read again after each change).
    var all: [Annotation] {
        guard let d = doc else { return [] }
        if cacheVersion != d.dataVersion {
            cache = (try? d.pdfFile()).map { AnnotationReader.read($0) } ?? []
            cacheVersion = d.dataVersion
        }
        return cache
    }
    func onPage(_ i: Int) -> [Annotation] { all.filter { $0.page == i } }
    func annotation(_ id: String) -> Annotation? { all.first { $0.id == id } }
    var selected: [Annotation] { selection.compactMap(annotation) }
    var commentList: CommentList { CommentList(all) }

    /// Editable kinds the app draws (other kinds are listed, can be deleted, but keep their look).
    func editable(_ a: Annotation) -> Bool { a.kind != nil && a.isComment }

    // MARK: tool and selection

    func setTool(_ t: CommentTool?) {
        cancelDrag()
        tool = t
        // Choosing a tool lets go of the selection, so the properties panel shows the tool's defaults.
        if t != nil { pdfView?.tool = .select; selection = []; list.selection = [] }
        pdfView?.window?.invalidateCursorRects(for: pdfView!)
        inspector.reload()
        onToolChange?(t)
        refreshOverlays()
    }

    func select(_ ids: [String], scrollTo: Bool = false) {
        // A grouped comment brings its whole group (T-A8.255).
        var expanded: [String] = []
        for id in ids {
            for m in groupMembers(of: id) where !expanded.contains(m) { expanded.append(m) }
        }
        selection = expanded.filter { annotation($0) != nil }
        if scrollTo, let a = selected.first, let page = pdfView?.document?.page(at: a.page) {
            pdfView?.go(to: CGRect(x: a.rect.minX, y: a.rect.minY, width: max(a.rect.width, 1), height: max(a.rect.height, 1)), on: page)
        }
        list.selection = Set(selection)
        inspector.reload()
        measurements?.updateSelection()
        refreshOverlays()
    }

    func clearSelection() { if !selection.isEmpty { select([]) } }

    // MARK: saving changes

    /// Saves changes as one undo step; keeps the view where it is. New comments become the selection when asked.
    @discardableResult
    func commit(_ name: String, upserts: [Annotation] = [], deletions: [Annotation] = [], select newSelection: [String]? = nil) -> Bool {
        guard let d = doc else { return false }
        previews = []
        let ok = d.changeComments(name, AnnotationWriter.Changes(upserts: upserts, deletions: deletions))
        if ok {
            if let s = newSelection { selection = s } else { selection = selection.filter { id in !deletions.contains { $0.id == id } } }
            // Ids of comments read without a name change when first saved: follow them by object number.
            let ids = Set(all.map(\.id))
            selection = selection.compactMap { id in
                if ids.contains(id) { return id }
                if let r = upserts.first(where: { $0.id == id })?.ref { return all.first { $0.ref?.num == r.num }?.id }
                return nil
            }
        }
        afterChange()
        return ok
    }

    /// Refreshes everything that shows comments.
    func afterChange() {
        list.reload()
        measurements?.reload()
        inspector.reload()
        applyVisibility()
        refreshOverlays()
    }

    /// A new comment of `kind` with the look of `tool` and the author and dates filled in.
    func make(_ kind: AnnotKind, page: Int, rect: CGRect, tool t: CommentTool) -> Annotation {
        var a = Annotation(kind: kind, page: page, rect: rect)
        let s = settings.style(t)
        a.color = s.color; a.interior = s.interior; a.borderWidth = s.width; a.opacity = s.opacity; a.dash = s.dash
        a.cloudy = s.cloudy; a.fontName = s.fontName; a.fontSize = s.fontSize; a.textColor = s.textColor; a.borderColor = s.borderColor
        a.startEnding = s.startEnding; a.endEnding = s.endEnding; a.icon = s.icon ?? a.icon; a.blendMode = s.blendMode
        if s.cornerRadius > 0 { a.raw["GPDFRadius"] = .real(s.cornerRadius) }
        a.author = author
        a.created = Date(); a.modified = a.created
        a.subject = s.subject ?? t.title
        return a
    }

    func pageSize(_ i: Int) -> CGRect { pdfView?.document?.page(at: i)?.bounds(for: .mediaBox) ?? CGRect(x: 0, y: 0, width: 612, height: 792) }

    // MARK: editing selected comments

    func deleteSelected() {
        let items = selected.filter { !$0.isLocked }
        guard !items.isEmpty else { NSSound.beep(); return }
        commit(items.count == 1 ? L("Delete Comment") : L("Delete Comments"), deletions: items, select: [])
    }

    func nudge(dx: Double, dy: Double) {
        let items = selected.filter { editable($0) && !$0.isLocked && !$0.kind!.isTextMarkup }
        guard !items.isEmpty else { return }
        commit(L("Move Comment"), upserts: items.map { var a = $0; a.move(dx: dx, dy: dy); return a })
    }

    /// Changes the selected comments with `change` (properties inspector, menus). Locked ones stay as they are,
    /// except for unlocking itself.
    func changeSelected(_ name: String, allowLocked: Bool = false, _ change: (inout Annotation) -> Void) {
        let items = selected.filter { editable($0) && (allowLocked || !$0.isLocked) }
        guard !items.isEmpty else { return }
        commit(name, upserts: items.map { var a = $0; change(&a); a.needsAppearance = true; a.updateRect(); return a })
    }

    func setLocked(_ on: Bool) { changeSelected(on ? L("Lock") : L("Unlock"), allowLocked: true) { $0.isLocked = on } }

    // Stacking order (T-A8.56): the order in the page's /Annots.
    typealias Order = CommentOrder.Move
    func arrange(_ o: Order) {
        guard let a = selected.first, let d = doc else { return }
        _ = d.changeCommentData(L("Arrange"), needs: { $0.canAnnotate }, why: L("doesn’t allow adding or changing comments")) { f in
            try CommentOrder.move(a, o, in: f, producer: AppInfo.producer)
        }
        afterChange()
    }

    func align(_ how: Arrange.Align, to ref: Arrange.Reference) {
        let items = selected.filter { editable($0) && !$0.isLocked }
        guard items.count >= (ref == .page ? 1 : 2) else { return }
        let rects = items.map(\.rect)
        let target: CGRect
        switch ref {
        case .selection: target = Arrange.union(rects)
        case .keyObject: target = rects[0]
        case .page: target = pageSize(items[0].page)
        }
        let moves = Arrange.align(rects, how, to: target)
        commit(L("Align"), upserts: zip(items, moves).map { var a = $0; a.move(dx: $1.dx, dy: $1.dy); return a })
    }

    func distribute(horizontally: Bool) {
        let items = selected.filter { editable($0) && !$0.isLocked }
        guard items.count > 2 else { return }
        let moves = Arrange.distribute(items.map(\.rect), horizontally: horizontally)
        commit(L("Distribute"), upserts: zip(items, moves).map { var a = $0; a.move(dx: $1.dx, dy: $1.dy); return a })
    }

    /// Same width, height or both as the first selected comment (T-A8.54).
    func sameSize(width: Bool, height: Bool) {
        let items = selected.filter { editable($0) && !$0.isLocked && $0.kind?.isBoxed == true }
        guard let ref = items.first, items.count > 1 else { return }
        commit(L("Make Same Size"), upserts: items.dropFirst().map { a in
            var b = a
            let f = a.frame
            let nw = width ? ref.frame.width : f.width, nh = height ? ref.frame.height : f.height
            b.frame = CGRect(x: f.minX, y: f.maxY - nh, width: nw, height: nh)
            b.updateRect(); b.needsAppearance = true
            return b
        })
    }

    /// Rotate by 90° steps, or flip (T-A8.55).
    func rotate(by deg: Double) {
        changeSelected(L("Rotate")) { a in
            if a.kind?.isBoxed == true { a.rotation = (a.rotation + deg).truncatingRemainder(dividingBy: 360) }
            else {
                let c = CGPoint(x: a.rect.midX, y: a.rect.midY)
                a.transform(CGAffineTransform(translationX: c.x, y: c.y).rotated(by: deg * .pi / 180).translatedBy(x: -c.x, y: -c.y))
            }
        }
    }
    func flip(horizontally: Bool) {
        changeSelected(L("Flip")) { a in
            let c = CGPoint(x: a.rect.midX, y: a.rect.midY)
            a.transform(CGAffineTransform(translationX: c.x, y: c.y).scaledBy(x: horizontally ? -1 : 1, y: horizontally ? 1 : -1).translatedBy(x: -c.x, y: -c.y))
            if a.kind?.isBoxed == true { a.rotation = -a.rotation }
        }
    }

    // MARK: copy, paste, duplicate (T-A8.53)

    static let pasteType = NSPasteboard.PasteboardType(AppInfo.bundleID + ".comments")

    func copySelected() {
        let items = selected.filter(editable)
        guard !items.isEmpty, let d = doc else { return }
        var withData = items
        // Custom stamps and attachments carry their bytes in the copy.
        for i in withData.indices where withData[i].kind == .stamp { withData[i].needsAppearance = false }
        let xml = CommentExport.xfdf(withData, fileName: d.displayName)
        pasteboard.clearContents()
        pasteboard.setString(xml, forType: Self.pasteType)
        pasteboard.setString(items.map(\.contents).filter { !$0.isEmpty }.joined(separator: "\n"), forType: .string)
    }

    func cutSelected() { copySelected(); deleteSelected() }

    var canPaste: Bool {
        pasteboard.string(forType: Self.pasteType) != nil || pasteboard.canReadObject(forClasses: [NSImage.self], options: nil)
    }

    /// Pastes copied comments (offset, or at the pointer when it's over the page), or a picture as a stamp.
    func paste(at pointer: (page: Int, point: CGPoint)? = nil) {
        let target = pointer ?? (viewer?.currentPageIndex).map { ($0, CGPoint(x: pageSize($0).midX, y: pageSize($0).midY)) }
        guard let (page, point) = target, let pages = pdfView?.document?.pageCount else { return }
        if let xml = pasteboard.string(forType: Self.pasteType), let (items, _) = try? CommentExport.importXFDF(Data(xml.utf8), pageCount: max(pages, 1)) {
            guard !items.isEmpty else { return }
            let box = Arrange.union(items.map(\.rect))
            let usePointer = pointer != nil && settings.pasteAtPointer
            let dx = usePointer ? point.x - box.midX : 12, dy = usePointer ? point.y - box.midY : -12
            let made = items.map { a -> Annotation in
                var b = a; b.id = Annotation.newID(); b.page = page; b.ref = nil; b.inReplyTo = nil
                b.move(dx: dx, dy: dy); b.created = Date(); b.author = author
                return b
            }
            commit(L("Paste"), upserts: made, select: made.map(\.id))
        } else if let img = NSImage(pasteboard: pasteboard), let tiff = img.tiffRepresentation,
                  let rep = NSBitmapImageRep(data: tiff), let png = rep.representation(using: .png, properties: [:]) {
            var w = img.size.width, h = img.size.height
            let s = min(1, 300 / max(w, h)); w *= s; h *= s
            var a = make(.stamp, page: page, rect: CGRect(x: point.x - w / 2, y: point.y - h / 2, width: w, height: h), tool: .stamp)
            a.stampPDF = try? StampLibrary.asPDF(png); a.icon = "Image"
            commit(L("Paste Picture"), upserts: [a], select: [a.id])
        }
    }

    func duplicateSelected() {
        let items = selected.filter(editable)
        guard !items.isEmpty else { return }
        let made = items.map { a -> Annotation in
            var b = a; b.id = Annotation.newID(); b.ref = nil; b.raw["Popup"] = nil; b.move(dx: 12, dy: -12); b.created = Date(); return b
        }
        commit(L("Duplicate"), upserts: made, select: made.map(\.id))
    }

    // MARK: styles (T-A8.49, T-A8.50)

    private(set) var copiedStyle: ToolStyle?

    static func style(of a: Annotation) -> ToolStyle {
        var s = ToolStyle(color: a.color, interior: a.interior, width: a.borderWidth, opacity: a.opacity)
        s.dash = a.dash; s.cloudy = a.cloudy; s.fontName = a.fontName; s.fontSize = a.fontSize; s.textColor = a.textColor
        s.borderColor = a.borderColor; s.startEnding = a.startEnding; s.endEnding = a.endEnding; s.icon = a.icon; s.blendMode = a.blendMode
        s.cornerRadius = a.raw["GPDFRadius"]?.numberValue ?? 0
        return s
    }

    static func apply(_ s: ToolStyle, to a: inout Annotation, textOnly: Bool = false, appearanceOnly: Bool = false) {
        if !appearanceOnly || textOnly {
            a.fontName = s.fontName; a.fontSize = s.fontSize; a.textColor = s.textColor
        }
        if textOnly { return }
        a.color = s.color; a.interior = s.interior; a.borderWidth = s.width; a.opacity = s.opacity; a.dash = s.dash; a.cloudy = s.cloudy
        a.borderColor = s.borderColor; a.blendMode = s.blendMode
        if a.kind == .line || a.kind == .polyLine { a.startEnding = s.startEnding; a.endEnding = s.endEnding }
        if !appearanceOnly, let i = s.icon, a.kind == .note || a.kind == .fileAttachment || a.kind == .sound { a.icon = i }
        if s.cornerRadius > 0 { a.raw["GPDFRadius"] = .real(s.cornerRadius) } else { a.raw["GPDFRadius"] = nil }
    }

    func copyStyle() { if let a = selected.first { copiedStyle = Self.style(of: a) } }
    func applyCopiedStyle(textOnly: Bool = false, appearanceOnly: Bool = false) {
        guard let s = copiedStyle else { return }
        changeSelected(L("Apply Style")) { Self.apply(s, to: &$0, textOnly: textOnly, appearanceOnly: appearanceOnly) }
    }

    /// The tool that makes comments like `a` (to save its look as that tool's default).
    static func tool(for a: Annotation) -> CommentTool? {
        if let k = a.takeoff?.kind {
            switch k {
            case .length: return .distance
            case .polylength, .perimeter: return .perimeter
            case .area: return .area
            case .volume: return .volume
            case .count: return .count
            case .angle: return .angle
            case .radius: return .radius
            case .diameter: return .diameter
            }
        }
        switch a.kind {
        case .highlight?: return .highlight
        case .underline?: return .underline
        case .squiggly?: return .squiggly
        case .strikeOut?: return .strikeOut
        case .caret?: return .insertText
        case .note?: return .note
        case .freeText?: return a.intent == "FreeTextCallout" ? .callout : a.intent == "FreeTextTypeWriter" ? .typewriter : .textBox
        case .square?: return a.blendMode == "Multiply" && a.color == nil ? .areaHighlight : .rectangle
        case .circle?: return .oval
        case .line?: return a.measure != nil ? .distance : a.startEnding != .none && a.endEnding != .none ? .doubleArrow : a.endEnding != .none ? .arrow : .line
        case .polygon?: return a.measure != nil ? .area : a.cloudy > 0 ? .cloud : .polygon
        case .polyLine?: return a.measure != nil ? .perimeter : .polyline
        case .ink?: return a.blendMode == "Multiply" ? .freehandHighlight : .pen
        case .stamp?: return .stamp
        case .fileAttachment?: return .attachment
        case .sound?: return .sound
        case .redact?: return a.quads.isEmpty ? .redactArea : .redactText
        default: return nil
        }
    }

    /// Make Current Properties Default (T-A8.50).
    func makeDefault() {
        guard let a = selected.first, let t = Self.tool(for: a) else { return }
        updateSettings { $0.styles[t.rawValue] = Self.style(of: a) }
    }

    // MARK: notes, replies, status

    func reply(to a: Annotation, text: String) {
        guard !text.isEmpty else { return }
        commit(L("Reply"), upserts: [CommentList.reply(to: a, text: text, author: author)])
    }

    func setStatus(_ state: String, for items: [Annotation]? = nil, model: String = "Review") {
        let targets = items ?? selected.filter(\.isComment)
        guard !targets.isEmpty else { return }
        commit(L("Set Status"), upserts: targets.map { CommentList.statusRecord(for: $0, state: state, model: model, author: author) })
    }

    func toggleChecked(_ a: Annotation) {
        let on = !commentList.isChecked(a)
        setStatus(on ? "Marked" : "Unmarked", for: [a], model: "Marked")
    }

    func setContents(_ a: Annotation, _ text: String) {
        guard var b = annotation(a.id), b.contents != text else { return }
        b.contents = text
        if b.kind == .freeText || b.measure != nil || b.showCaption { b.needsAppearance = true }
        commit(L("Edit Comment"), upserts: [b])
    }

    // MARK: show and hide (T-A8.88, T-A8.89)

    func setCommentsShown(_ on: Bool) { commentsShown = on; applyVisibility() }

    /// PDFKit shows comments unless they are hidden by View > Hide All Comments, the list filter, or are being
    /// dragged (the overlay draws them then).
    func applyVisibility() {
        guard let d = pdfView?.document else { return }
        let hiddenIDs = Set(previews.map(\.id) + (inlineEditor.map { [$0.id] } ?? []))
        let filterOut: Set<String> = list.filterHidesOnPage ? Set(all.filter { !commentList.matches($0, list.filter) && $0.isComment }.map(\.id)) : []
        let thin = settings.thinLines
        for i in 0..<d.pageCount {
            guard let p = d.page(at: i) else { continue }
            for k in p.annotations {
                let t = k.type ?? ""
                if t == "Link" || t == "Widget" { continue }
                let nm = k.value(forAnnotationKey: .name) as? String ?? ""
                let parentNM = ((k.value(forAnnotationKey: .parent) as? PDFAnnotation)?.value(forAnnotationKey: .name) as? String) ?? ""
                let thinHidden = thin && ["Square", "Circle", "Line", "Polygon", "PolyLine", "Ink"].contains(t)
                let show = commentsShown && !hiddenIDs.contains(nm) && !filterOut.contains(nm) && !(t == "Popup" && filterOut.contains(parentNM)) && !thinHidden
                if k.shouldDisplay != show { k.shouldDisplay = show }
            }
        }
    }

    /// Open, close or reset the pop-ups of notes (T-A8.89).
    func setPopups(open: Bool, onlyNonEmpty: Bool = false) {
        let items = all.filter { $0.isComment && !$0.isReply && AnnotationWriterPopup.has($0) && (!onlyNonEmpty || !$0.contents.isEmpty) && $0.popupOpen != open }
        guard !items.isEmpty else { return }
        commit(open ? L("Open Pop-ups") : L("Close Pop-ups"), upserts: items.map { var a = $0; a.popupOpen = open; a.needsAppearance = false; return a })
    }
    func resetPopupLocation() {
        changeSelected(L("Reset Pop-up Location")) { $0.popupRect = nil; $0.raw["Popup"] = $0.raw["Popup"] }
    }

    // MARK: inline text editing (typewriter, text box, callout)

    var inlineEditor: InlineTextEditor?

    func beginTextEdit(_ a: Annotation) {
        guard let pv = pdfView, let page = pv.document?.page(at: a.page), editable(a), !a.isLocked, !a.isLockedContents else { return }
        endTextEdit()
        let ed = InlineTextEditor(annotation: a, pdfView: pv, page: page)
        ed.onEnd = { [weak self] text in self?.finishTextEdit(a, text) }
        inlineEditor = ed
        applyVisibility()
        ed.begin()
    }

    func endTextEdit() { inlineEditor?.end() }

    private func finishTextEdit(_ a: Annotation, _ text: String) {
        inlineEditor = nil
        guard var b = annotation(a.id) ?? Optional(a) else { return }
        if b.contents != text || b.ref == nil {
            b.contents = text
            if b.intent == "FreeTextTypeWriter" || b.raw["GPDFFit"] != nil {
                let size = AppearanceBuilder.fittingSize(text, b, maxWidth: max(b.frame.width, pageSize(b.page).maxX - b.frame.minX - 10))
                b.frame = CGRect(x: b.frame.minX, y: b.frame.maxY - size.height, width: max(size.width, 20), height: size.height)
                b.updateRect()
            }
            b.needsAppearance = true
            if text.isEmpty && b.ref == nil { applyVisibility(); return }
            commit(b.ref == nil ? L("Add Text") : L("Edit Text"), upserts: [b], select: [b.id])
        } else { applyVisibility() }
    }

    /// Fit Box by Text Content (T-A8.21).
    func fitToText(fullWidth: Bool = false) {
        changeSelected(L("Fit Box to Text")) { a in
            guard a.kind == .freeText else { return }
            let maxW = fullWidth ? pageSize(a.page).maxX - a.frame.minX - 18 : max(a.frame.width, 40)
            let s = AppearanceBuilder.fittingSize(a.contents, a, maxWidth: maxW)
            a.frame = CGRect(x: a.frame.minX, y: a.frame.maxY - s.height, width: fullWidth ? s.width : min(a.frame.width, s.width), height: s.height)
        }
    }

    // MARK: overlays

    func register(_ o: PageBoxesOverlay, for page: PDFPage) { overlays[ObjectIdentifier(page)] = WeakOverlay(o) }
    func unregister(_ page: PDFPage) { overlays[ObjectIdentifier(page)] = nil }
    func refreshOverlays() {
        overlays = overlays.filter { $0.value.view != nil }
        for o in overlays.values { o.view?.needsDisplay = true }
    }

    func cancelDrag() {
        if case .none = drag {} else { drag = .none; previews = []; applyVisibility(); refreshOverlays() }
    }
}

/// Which comments get a pop-up window.
enum AnnotationWriterPopup {
    static func has(_ a: Annotation) -> Bool {
        guard let k = a.kind else { return false }
        return [.note, .highlight, .underline, .squiggly, .strikeOut, .caret, .square, .circle, .line, .polygon, .polyLine, .ink, .stamp,
                .fileAttachment, .sound].contains(k)
    }
}
