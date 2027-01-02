import AppKit
import PDFKit
import UniformTypeIdentifiers
import PDFToolboxCore

/// Editing the page's own content (M12): pick text, pictures and drawings on the page, move, resize, turn, flip,
/// recolour, reorder, delete, change text, add text and pictures (T-A7.33, T-A8.57, T-A8.104–T-A8.106,
/// T-A8.115, T-A8.118, T-A8.122–T-A8.132). Every change is written into the file at once as one undo step.
final class ContentEditController: NSObject {
    weak var wc: DocumentWindowController?
    var doc: PDFFileDocument? { wc?.pdfDoc }
    var pdfView: ToolboxPDFView? { wc?.viewer.pdfView }
    var gateway: SystemGateway { AppModel.shared.gateway }

    enum Filter: String, CaseIterable { case all, text, images, shapes
        var label: String {
            switch self { case .all: return L("All"); case .text: return L("Text"); case .images: return L("Images"); case .shapes: return L("Shapes") }
        }
        var kinds: Set<PageObject.Kind>? {
            switch self { case .all: return nil; case .text: return [.text]; case .images: return [.image]; case .shapes: return [.path, .shading, .form] }
        }
    }
    enum Tool: Equatable { case select, addText, addImage, erase }

    private(set) var active = false
    var filter = Filter.all { didSet { if let s = selection { selection = (s.page, s.ids.filter { id in model(s.page)?.objects.first { $0.id == id }.map(allowed) ?? false }) }; changed() } }
    var tool = Tool.select { didSet { changed() } }
    /// Selected objects: one page at a time.
    var selection: (page: Int, ids: Set<Int>)? { didSet { changed() } }
    /// Locked objects (T-A8.118), by page and look, for this session.
    var locked: [Int: [CGRect]] = [:]
    var hover: (page: Int, id: Int)?
    /// The settings for new text (T-A8.109 Make Default).
    var textStyle = AppModel.shared.settings.settings.contentText.defaultStyle
    /// Copy Style / Apply Style (T-A8.109).
    var copiedStyle: PageTextStyle?
    /// The text box open on the page, if any (M20).
    var inline: InlineEdit?
    /// Fonts already reported as replaced in this document (the notice comes once per document).
    var reportedSubstitutions = Set<String>()
    var onChange: (() -> Void)?
    let properties = ContentPropertiesModel()

    enum Drag {
        case none
        case moving(page: Int, from: CGPoint, to: CGPoint)
        case resizing(page: Int, anchor: CGPoint, from: CGPoint, to: CGPoint)
        case marquee(page: Int, from: CGPoint, to: CGPoint)
    }
    var drag = Drag.none

    private var cache: [Int: PageModel] = [:]
    private var cacheVersion = -1

    init(window: DocumentWindowController) {
        wc = window
        super.init()
        properties.controller = self
    }

    // MARK: model

    func model(_ page: Int) -> PageModel? {
        guard let d = doc else { return nil }
        if cacheVersion != d.dataVersion { cache = [:]; cacheVersion = d.dataVersion }
        if let m = cache[page] { return m }
        guard let f = try? d.pdfFile(), page >= 0, page < f.pageCount, let m = try? PageObjects.read(f, page: page) else { return nil }
        cache[page] = m
        return m
    }
    func allowed(_ o: PageObject) -> Bool { filter.kinds?.contains(o.kind) ?? true }
    func isLocked(_ page: Int, _ o: PageObject) -> Bool { (locked[page] ?? []).contains { $0.insetBy(dx: -0.5, dy: -0.5).contains(o.bounds) && o.bounds.insetBy(dx: -0.5, dy: -0.5).contains($0) } }
    var selectedObjects: [PageObject] {
        guard let s = selection, let m = model(s.page) else { return [] }
        return m.objects.filter { s.ids.contains($0.id) }
    }
    var selectionBounds: CGRect? {
        let objs = selectedObjects
        guard !objs.isEmpty else { return nil }
        return objs.reduce(CGRect.null) { $0.union($1.bounds) }
    }

    func changed() {
        wc?.comments.refreshOverlays()
        properties.reload()
        onChange?()
    }

    // MARK: on and off

    /// Turns the mode on; refuses (with the reason) when the file can't be edited (T-A8.104 refusals).
    @discardableResult
    func start() -> Bool {
        guard let d = doc, d.editingAllowed() else { return false }
        guard let f = try? d.pdfFile() else { return false }
        if f.dict(f.catalog["AcroForm"])?["XFA"] != nil {
            gateway.alert(L("This document can’t be edited"), L("It is a dynamic (XFA) form; its pages are made by the form when it opens, so changes to page content wouldn’t last."),
                          buttons: [L("OK")], style: .warning, suppressionID: nil, window: wc?.window)
            return false
        }
        guard d.signedChangeAllowed(f) else { return false }
        // A form: what does the user want to change (T-A8.297)?
        if wc?.forms.hasFields == true {
            let r = gateway.alert(L("Edit form fields or page content?"), L("This document has form fields. Form fields are changed with Forms > Edit Form Fields."),
                                  buttons: [L("Edit Page Content"), L("Edit Form Fields"), L("Cancel")], style: .informational,
                                  suppressionID: "edit-intent-form", window: wc?.window)
            if r == 1 { wc?.forms.setMode(.design); return false }
            if r == 2 { return false }
        }
        active = true
        tool = .select
        wc?.comments.setTool(nil)
        pdfView?.tool = .select
        wc?.window?.invalidateCursorRects(for: pdfView!)
        if (try? doc?.pdfFile()).map({ f in (0..<min(f.pageCount, 3)).allSatisfy { (try? PageObjects.read(f, page: $0))?.objects.isEmpty ?? true } }) == true {
            tip(L("These pages have no content that can be edited (scanned pages are pictures: Make Searchable first, or edit the picture)."))
        }
        changed()
        return true
    }
    /// A short message over the page.
    func tip(_ s: String) { lastTip = s; pdfView?.onTip?(s) }
    var lastTip = ""
    func stop() {
        commitInline()
        active = false
        selection = nil
        drag = .none
        hover = nil
        tool = .select
        changed()
    }

    // MARK: mouse

    func pagePoint(_ e: NSEvent) -> (Int, CGPoint)? {
        guard let pv = pdfView, let d = pv.document else { return nil }
        let p = pv.convert(e.locationInWindow, from: nil)
        guard let page = pv.page(for: p, nearest: true) else { return nil }
        return (d.index(for: page), pv.convert(p, to: page))
    }
    /// The handle (corner) of the selection under a point, if any: its opposite corner is the anchor.
    func handle(at p: CGPoint, page: Int) -> CGPoint? {
        guard let s = selection, s.page == page, let b = selectionBounds, let pv = pdfView else { return nil }
        let r = 5 / max(0.1, pv.scaleFactor)
        let corners = [(CGPoint(x: b.minX, y: b.minY), CGPoint(x: b.maxX, y: b.maxY)), (CGPoint(x: b.maxX, y: b.minY), CGPoint(x: b.minX, y: b.maxY)),
                       (CGPoint(x: b.maxX, y: b.maxY), CGPoint(x: b.minX, y: b.minY)), (CGPoint(x: b.minX, y: b.maxY), CGPoint(x: b.maxX, y: b.minY))]
        return corners.first { hypot($0.0.x - p.x, $0.0.y - p.y) <= r }?.1
    }

    func mouseDown(_ e: NSEvent) -> Bool {
        guard active, let (page, p) = pagePoint(e) else { return false }
        // A click outside the text box keeps what was typed.
        if inline != nil { commitInline() }
        switch tool {
        case .addText:
            addTextAsk(page: page, at: p)
            tool = .select
            return true
        case .addImage:
            addImageAsk(page: page, rect: CGRect(x: p.x, y: p.y - 150, width: 200, height: 150))
            tool = .select
            return true
        case .erase:
            if let o = model(page)?.object(at: p, kinds: filter.kinds), !isLocked(page, o) { apply(L("Erase"), page: page, [.delete([o.id])]) }
            return true
        case .select: break
        }
        if let anchor = handle(at: p, page: page) { drag = .resizing(page: page, anchor: anchor, from: p, to: p); return true }
        let hit = model(page)?.object(at: p, kinds: filter.kinds)
        if e.clickCount == 2, let o = hit, o.kind == .text {
            selection = (page, [o.id])
            editTextOnDoubleClick(page: page, object: o, at: p, option: e.modifierFlags.contains(.option))
            return true
        }
        if let o = hit {
            if isLocked(page, o) { tip(L("Locked. Choose Unlock to change it.")); selection = (page, [o.id]); return true }
            if e.modifierFlags.contains(.shift), let s = selection, s.page == page {
                selection = (page, s.ids.symmetricDifference([o.id]))
            } else if !(selection?.page == page && selection?.ids.contains(o.id) == true) {
                selection = (page, [o.id])
            }
            drag = .moving(page: page, from: p, to: p)
        } else {
            if !e.modifierFlags.contains(.shift) { selection = nil }
            drag = .marquee(page: page, from: p, to: p)
        }
        return true
    }
    func mouseDragged(_ e: NSEvent) -> Bool {
        guard active, let (_, p) = pagePoint(e) else { return false }
        switch drag {
        case .none: return false
        case .moving(let pg, let a, _): drag = .moving(page: pg, from: a, to: p)
        case .resizing(let pg, let anchor, let a, _): drag = .resizing(page: pg, anchor: anchor, from: a, to: p)
        case .marquee(let pg, let a, _): drag = .marquee(page: pg, from: a, to: p)
        }
        wc?.comments.refreshOverlays()
        return true
    }
    func mouseUp(_ e: NSEvent) -> Bool {
        guard active else { return false }
        let d = drag
        drag = .none
        switch d {
        case .none: return false
        case .moving(_, let a, let b):
            let dx = b.x - a.x, dy = b.y - a.y
            if hypot(dx, dy) >= 1 { transform(CGAffineTransform(translationX: dx, y: dy), name: L("Move")) } else { changed() }
        case .resizing(_, let anchor, let a, let b):
            if let t = resizeTransform(anchor: anchor, from: a, to: b, keepRatio: e.modifierFlags.contains(.shift) || selectedObjects.contains { $0.kind == .image }) {
                transform(t, name: L("Resize"))
            } else { changed() }
        case .marquee(let pg, let a, let b):
            let r = CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(b.x - a.x), height: abs(b.y - a.y))
            if r.width > 2, r.height > 2, let m = model(pg) {
                let ids = m.objects.filter { allowed($0) && r.contains($0.bounds) && !isLocked(pg, $0) }.map(\.id)
                let old = selection?.page == pg ? selection!.ids : []
                selection = ids.isEmpty && old.isEmpty ? nil : (pg, e.modifierFlags.contains(.shift) ? old.union(ids) : Set(ids))
            } else { changed() }
        }
        return true
    }
    func mouseMoved(_ e: NSEvent) {
        guard active, case .none = drag, let (page, p) = pagePoint(e) else { return }
        let h = model(page)?.object(at: p, kinds: filter.kinds).map { (page, $0.id) }
        if h?.0 != hover?.page || h?.1 != hover?.id { hover = h; wc?.comments.refreshOverlays() }
    }

    func resizeTransform(anchor: CGPoint, from a: CGPoint, to b: CGPoint, keepRatio: Bool) -> CGAffineTransform? {
        let w0 = a.x - anchor.x, h0 = a.y - anchor.y
        guard abs(w0) > 0.5, abs(h0) > 0.5 else { return nil }
        var sx = (b.x - anchor.x) / w0, sy = (b.y - anchor.y) / h0
        if keepRatio { let s = max(abs(sx), abs(sy)); sx = s; sy = s }
        guard abs(sx) > 0.02, abs(sy) > 0.02, abs(sx - 1) > 0.002 || abs(sy - 1) > 0.002 else { return nil }
        return CGAffineTransform(translationX: anchor.x, y: anchor.y).scaledBy(x: sx, y: sy).translatedBy(x: -anchor.x, y: -anchor.y)
    }

    // MARK: keys

    func keyDown(_ e: NSEvent) -> Bool {
        guard active else { return false }
        let shift = e.modifierFlags.contains(.shift)
        let step: CGFloat = shift ? 10 : 1
        switch e.keyCode {
        case 53: if selection != nil { selection = nil } else { wc?.toggleContentEditing(nil) }; return true   // Esc
        case 51, 117: if selection != nil { deleteSelection() }; return true                                  // Delete
        case 123: return nudge(-step, 0)
        case 124: return nudge(step, 0)
        case 125: return nudge(0, -step)
        case 126: return nudge(0, step)
        default: break
        }
        if e.modifierFlags.contains(.command), e.charactersIgnoringModifiers == "a" { selectAll(); return true }
        return false
    }
    func nudge(_ dx: CGFloat, _ dy: CGFloat) -> Bool {
        guard selection != nil else { return false }
        transform(CGAffineTransform(translationX: dx, y: dy), name: L("Move"))
        return true
    }
    func selectAll() {
        let page = wc?.viewer.currentPageIndex ?? 0
        guard let m = model(page) else { return }
        let ids = m.objects.filter { allowed($0) && !isLocked(page, $0) }.map(\.id)
        selection = ids.isEmpty ? nil : (page, Set(ids))
    }

    // MARK: writing

    /// Writes edits to one page as one undo step and selects what they produced (found again by look).
    @discardableResult
    func apply(_ name: String, page: Int, _ edits: [PageEdit], reselect: [(PageObject.Kind, CGRect)] = []) -> Bool {
        guard let d = doc else { return false }
        var subs: [String] = []
        let ok = d.changeDocument(name) { f in
            let o = try PageEditor.apply(f, page: page, edits: edits, producer: AppInfo.producer)
            subs = o.substitutions
            return o.data
        }
        guard ok else { return false }
        let fresh = subs.filter { !reportedSubstitutions.contains($0) }
        if !fresh.isEmpty {
            fresh.forEach { reportedSubstitutions.insert($0) }
            gateway.alert(L("Some fonts were replaced"),
                          String(format: L("The document’s font isn’t on this Mac or doesn’t have every character, so this text uses another font: %@."), fresh.joined(separator: ", ")),
                          buttons: [L("OK")], style: .informational, suppressionID: "edit-font-substitution", window: wc?.window)
        }
        if reselect.isEmpty { selection = nil } else if let m = model(page) {
            var ids = Set<Int>()
            for (k, r) in reselect {
                // Edited text can grow or shrink by lines, but its top-left corner stays put.
                let near: (CGRect, CGRect) -> CGFloat = k == .text ? { abs($0.minX - $1.minX) + abs($0.maxY - $1.maxY) } : dist
                let best = m.objects.filter { $0.kind == k && !ids.contains($0.id) }.min { near($0.bounds, r) < near($1.bounds, r) }
                if let b = best, near(b.bounds, r) < 3 { ids.insert(b.id) }
            }
            selection = ids.isEmpty ? nil : (page, ids)
        }
        changed()
        return true
    }
    private func dist(_ a: CGRect, _ b: CGRect) -> CGFloat { abs(a.minX - b.minX) + abs(a.minY - b.minY) + abs(a.maxX - b.maxX) + abs(a.maxY - b.maxY) }

    func editable(_ name: String) -> (page: Int, objects: [PageObject])? {
        guard let s = selection else { return nil }
        let objs = selectedObjects.filter { !isLocked(s.page, $0) }
        guard !objs.isEmpty else { return nil }
        return (s.page, objs)
    }

    func transform(_ t: CGAffineTransform, name: String) {
        guard let (page, objs) = editable(name) else { return }
        let expected = objs.map { ($0.kind, $0.bounds.applying(t)) }
        apply(name, page: page, [.transform(Set(objs.map(\.id)), t)], reselect: expected)
    }
    func deleteSelection() {
        guard let (page, objs) = editable(L("Delete")) else { return }
        apply(L("Delete"), page: page, [.delete(Set(objs.map(\.id)))])
    }
    /// Turns or flips the selection about its centre (T-A8.127).
    func rotate(_ degrees: Double) {
        guard let b = selectionBounds else { return }
        let c = CGPoint(x: b.midX, y: b.midY)
        transform(CGAffineTransform(translationX: c.x, y: c.y).rotated(by: degrees * .pi / 180).translatedBy(x: -c.x, y: -c.y), name: L("Rotate"))
    }
    func flip(horizontal: Bool) {
        guard let b = selectionBounds else { return }
        let c = CGPoint(x: b.midX, y: b.midY)
        transform(CGAffineTransform(translationX: c.x, y: c.y).scaledBy(x: horizontal ? -1 : 1, y: horizontal ? 1 : -1).translatedBy(x: -c.x, y: -c.y), name: L("Flip"))
    }
    func arrange(front: Bool) {
        guard let (page, objs) = editable("") else { return }
        let ids = Set(objs.map(\.id))
        apply(front ? L("Bring to Front") : L("Send to Back"), page: page, [front ? .front(ids) : .back(ids)], reselect: objs.map { ($0.kind, $0.bounds) })
    }
    func setFill(_ hex: String) {
        guard let (page, objs) = editable("") else { return }
        apply(L("Change Colour"), page: page, [.fill(Set(objs.map(\.id)), hex)], reselect: objs.map { ($0.kind, $0.bounds) })
    }
    func setStroke(_ hex: String) {
        guard let (page, objs) = editable("") else { return }
        apply(L("Change Line Colour"), page: page, [.stroke(Set(objs.map(\.id)), hex)], reselect: objs.map { ($0.kind, $0.bounds) })
    }
    func setOpacity(_ a: Double) {
        guard let (page, objs) = editable("") else { return }
        apply(L("Change Opacity"), page: page, [.opacity(Set(objs.map(\.id)), a)], reselect: objs.map { ($0.kind, $0.bounds) })
    }
    func setLineWidth(_ w: Double) {
        guard let (page, objs) = editable("") else { return }
        apply(L("Change Line Width"), page: page, [.lineWidth(Set(objs.map(\.id)), w)], reselect: objs.map { ($0.kind, $0.bounds) })
    }

    enum Edge { case left, centre, right, top, middle, bottom }
    /// Lines several items up on the first one's edge (T-A8.127).
    func align(_ edge: Edge) {
        guard let (page, objs) = editable(""), objs.count >= 2 else { return }
        let ref = objs[0].bounds
        var edits: [PageEdit] = []
        var expected: [(PageObject.Kind, CGRect)] = [(objs[0].kind, ref)]
        for o in objs.dropFirst() {
            let b = o.bounds
            let dx: CGFloat, dy: CGFloat
            switch edge {
            case .left: (dx, dy) = (ref.minX - b.minX, 0)
            case .centre: (dx, dy) = (ref.midX - b.midX, 0)
            case .right: (dx, dy) = (ref.maxX - b.maxX, 0)
            case .top: (dx, dy) = (0, ref.maxY - b.maxY)
            case .middle: (dx, dy) = (0, ref.midY - b.midY)
            case .bottom: (dx, dy) = (0, ref.minY - b.minY)
            }
            edits.append(.transform([o.id], CGAffineTransform(translationX: dx, y: dy)))
            expected.append((o.kind, b.offsetBy(dx: dx, dy: dy)))
        }
        apply(L("Align"), page: page, edits, reselect: expected)
    }
    /// Spreads three or more items evenly between the outermost ones.
    func distribute(horizontal: Bool) {
        guard let (page, objs) = editable(""), objs.count >= 3 else { return }
        let sorted = objs.sorted { horizontal ? $0.bounds.midX < $1.bounds.midX : $0.bounds.midY < $1.bounds.midY }
        let first = sorted.first!.bounds, last = sorted.last!.bounds
        let span = horizontal ? last.midX - first.midX : last.midY - first.midY
        var edits: [PageEdit] = []
        var expected: [(PageObject.Kind, CGRect)] = []
        for (k, o) in sorted.enumerated() {
            let target = (horizontal ? first.midX : first.midY) + span * CGFloat(k) / CGFloat(sorted.count - 1)
            let d = target - (horizontal ? o.bounds.midX : o.bounds.midY)
            let t = CGAffineTransform(translationX: horizontal ? d : 0, y: horizontal ? 0 : d)
            if abs(d) > 0.01 { edits.append(.transform([o.id], t)) }
            expected.append((o.kind, o.bounds.applying(t)))
        }
        apply(L("Distribute"), page: page, edits, reselect: expected)
    }

    func lockSelection(_ lock: Bool) {
        guard let s = selection else { return }
        if lock { locked[s.page, default: []] += selectedObjects.map(\.bounds) }
        else { let bs = selectedObjects.map(\.bounds); locked[s.page]?.removeAll { r in bs.contains { $0.insetBy(dx: -0.5, dy: -0.5).contains(r) } } }
        changed()
    }
    func unlockAll() { locked = [:]; changed() }

    // MARK: text

    /// The text of a paragraph in a dialog; an empty text deletes it (T-A8.104).
    func editTextAsk(page: Int, object o: PageObject) {
        guard !isLocked(page, o) else { tip(L("Locked. Choose Unlock to change it.")); return }
        TextEditDialog.present(on: wc?.window, title: L("Edit Text"), text: o.text, style: style(of: o),
                               fonts: availableFonts(including: o.fontName)) { [weak self] text, style, styleChanged, _ in
            self?.replaceText(page: page, object: o, text: text, style: styleChanged ? style : nil)
        }
    }
    func editLineAsk(page: Int, object o: PageObject, line: Int) {
        guard let t = gateway.ask(L("Edit Line"), L("The new text for this line (it keeps its place and look):"), placeholder: "", secure: false,
                                  initial: o.lineText(o.lines[line]), okTitle: L("Change")) else { return }
        replaceLine(page: page, object: o, line: line, text: t)
    }
    func replaceText(page: Int, object o: PageObject, text: String, style: PageTextStyle?) {
        if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { apply(L("Delete Text"), page: page, [.delete([o.id])]); return }
        apply(L("Edit Text"), page: page, [.text(object: o.id, text, style)], reselect: [(.text, o.bounds)])
    }
    func replaceLine(page: Int, object o: PageObject, line: Int, text: String) {
        apply(L("Edit Text"), page: page, [.lines(object: o.id, [line: text])], reselect: [(.text, o.bounds)])
    }
    func addTextAsk(page: Int, at p: CGPoint) {
        TextEditDialog.present(on: wc?.window, title: L("Add Text"), text: "", style: textStyle, fonts: availableFonts(including: textStyle.font), allowWidth: true) { [weak self] text, style, _, width in
            self?.addText(page: page, at: p, text: text, style: style, width: CGFloat(width))
        }
    }
    func addText(page: Int, at p: CGPoint, text: String, style: PageTextStyle, width: CGFloat = 0) {
        guard !text.isEmpty else { return }
        textStyle = style
        apply(L("Add Text"), page: page, [.addText(CGRect(x: p.x, y: p.y, width: width, height: 0), text, style)])
    }
    func availableFonts(including name: String) -> [String] {
        var names = EditFont.available().map(\.name)
        if !name.isEmpty, !names.contains(name) { names.insert(name, at: 0) }
        return names
    }

    // MARK: pictures

    func addImageAsk(page: Int, rect: CGRect) {
        guard let url = gateway.chooseItems(folders: false, types: [.image], multiple: false)?.first, let data = try? Data(contentsOf: url) else { return }
        addImage(page: page, rect: rect, data: data)
    }
    /// A picture fitted into a rectangle, kept 10 points inside the page (T-A8.130).
    func addImage(page: Int, rect: CGRect, data: Data) {
        var r = rect
        if let m = model(page) {
            let inside = m.box.insetBy(dx: 10, dy: 10)
            if r.width > inside.width || r.height > inside.height { let s = min(inside.width / r.width, inside.height / r.height); r.size = CGSize(width: r.width * s, height: r.height * s) }
            r.origin.x = min(max(r.minX, inside.minX), inside.maxX - r.width)
            r.origin.y = min(max(r.minY, inside.minY), inside.maxY - r.height)
        }
        apply(L("Add Image"), page: page, [.addImage(r, data)])
    }
    func replaceImageAsk() {
        guard let s = selection, let o = selectedObjects.first(where: { $0.kind == .image }) else { return }
        guard let url = gateway.chooseItems(folders: false, types: [.image], multiple: false)?.first, let data = try? Data(contentsOf: url) else { return }
        apply(L("Replace Image"), page: s.page, [.replaceImage(o.id, data)], reselect: [(.image, o.bounds)])
    }
    /// Saves the selected picture as the file holds it (JPEG stays JPEG, others PNG) (T-A8.134).
    func saveImageAsk() {
        guard let s = selection, let o = selectedObjects.first(where: { $0.kind == .image }), let f = try? doc?.pdfFile() else { return }
        let imgs = ImageExport.embeddedImages(f, pages: [s.page], keepDuplicates: true, minimumSide: 1)
        let w = Int(o.pixels?.width ?? 0), h = Int(o.pixels?.height ?? 0)
        guard let img = imgs.first(where: { $0.pixelWidth == w && $0.pixelHeight == h }) ?? (imgs.count == 1 ? imgs.first : nil) else {
            gateway.alert(L("The picture can’t be saved"), L("It isn’t stored in a way that can be written out."), buttons: [L("OK")], style: .warning, suppressionID: nil, window: wc?.window)
            return
        }
        let base = (doc?.displayName as NSString?)?.deletingPathExtension ?? "Image"
        let type = UTType(filenameExtension: img.fileExtension) ?? .png
        guard let url = gateway.saveLocation(suggestedName: "\(base) image.\(img.fileExtension)", types: [type]) else { return }
        try? img.data.write(to: url)
    }

    // MARK: copies

    /// The selection copied onto other pages, same place (T-A8.58).
    func duplicate(to pages: [Int]) {
        guard let (page, objs) = editable(""), let d = doc else { return }
        d.changeDocument(L("Duplicate to Pages")) { f in try PageEditor.duplicate(f, page: page, objects: Set(objs.map(\.id)), to: pages, producer: AppInfo.producer) }
        changed()
    }
    /// The selection as a new document of its own, cut to its bounds: "<name>_Selection.pdf" (T-A8.138).
    func newDocumentFromSelection() {
        guard let (page, objs) = editable(""), let d = doc, let m = model(page), let b = selectionBounds else { return }
        do {
            let f = try d.pdfFile()
            let keep = Set(objs.map(\.id))
            let others = Set(m.objects.map(\.id)).subtracting(keep)
            let one = try PDFFile(data: PageTools.extract(PageInput(file: f, name: d.displayName, pages: [page]), producer: AppInfo.producer, keepProtection: false))
            var data = try PageEditor.apply(one, page: 0, edits: [.delete(others)], producer: AppInfo.producer).data
            // Cut to the selection with a small margin, no comments.
            let g = try PDFFile(data: data)
            let c = PDFComposer.wholeDocument(g, producer: AppInfo.producer)
            let r = b.insetBy(dx: -4, dy: -4)
            c.pages[0].boxes = ["MediaBox": [r.minX, r.minY, r.maxX, r.maxY], "CropBox": []]
            c.pages[0].dropAnnotations = true
            data = try c.write()
            let base = (d.displayName as NSString).deletingPathExtension
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(base)_Selection.pdf")
            try data.write(to: url)
            if AppModel.shared.isSelfTest { lastSelectionDocument = data; return }
            NSDocumentController.shared.openDocument(withContentsOf: url, display: true) { _, _, _ in }
        } catch {
            gateway.alert(L("The selection couldn’t be made into a document"), errorText(error), buttons: [L("OK")], style: .warning, suppressionID: nil, window: wc?.window)
        }
    }
    var lastSelectionDocument: Data?

    /// Puts the selection on a layer (an existing one, or a new one by name) (T-A8.137).
    func moveToLayer(_ layer: Int?, newName: String? = nil) {
        guard let (page, objs) = editable(""), let d = doc else { return }
        d.changeDocument(L("Move to Layer")) { f in
            try LayerTools.move(f, page: page, objects: Set(objs.map(\.id)), to: layer, newLayer: newName.map { LayerTools.Settings(name: $0) }, producer: AppInfo.producer)
        }
        selection = nil
    }

    // MARK: drawing

    func drawOverlay(for page: PDFPage, in ctx: CGContext, transform t: CGAffineTransform) {
        guard active, let d = page.document else { return }
        let i = d.index(for: page)
        guard let m = model(i) else { return }
        ctx.saveGState(); defer { ctx.restoreGState() }
        ctx.setLineWidth(1)
        // Every editable object, faintly, so the user sees what can be picked.
        ctx.setStrokeColor(NSColor.systemGray.withAlphaComponent(0.35).cgColor)
        for o in m.objects where allowed(o) { ctx.stroke(o.bounds.applying(t).insetBy(dx: -0.5, dy: -0.5)) }
        if let h = hover, h.page == i, let o = m.objects.first(where: { $0.id == h.id }) {
            ctx.setStrokeColor(NSColor.controlAccentColor.withAlphaComponent(0.7).cgColor)
            ctx.stroke(o.bounds.applying(t).insetBy(dx: -1, dy: -1))
        }
        for o in m.objects where isLocked(i, o) {
            let v = CGPoint(x: o.bounds.maxX, y: o.bounds.maxY).applying(t)
            NSAttributedString(string: "🔒", attributes: [.font: NSFont.systemFont(ofSize: 10)]).draw(at: NSPoint(x: v.x + 2, y: v.y - 2))
        }
        // Selection with corner handles (yellow, as editors show them).
        if let s = selection, s.page == i, let b = selectionBounds {
            var box = b
            switch drag {
            case .moving(let pg, let a, let c) where pg == i: box = b.offsetBy(dx: c.x - a.x, dy: c.y - a.y)
            case .resizing(let pg, let anchor, let a, let c) where pg == i:
                if let tr = resizeTransform(anchor: anchor, from: a, to: c, keepRatio: selectedObjects.contains { $0.kind == .image }) { box = b.applying(tr) }
            default: break
            }
            ctx.setStrokeColor(NSColor.controlAccentColor.cgColor)
            ctx.setLineDash(phase: 0, lengths: [3, 2])
            for o in selectedObjects where selectedObjects.count > 1 { ctx.stroke(o.bounds.applying(t)) }
            ctx.stroke(box.applying(t).insetBy(dx: -1, dy: -1))
            ctx.setLineDash(phase: 0, lengths: [])
            for c in [CGPoint(x: box.minX, y: box.minY), CGPoint(x: box.maxX, y: box.minY), CGPoint(x: box.maxX, y: box.maxY), CGPoint(x: box.minX, y: box.maxY)] {
                let v = c.applying(t)
                let r = CGRect(x: v.x - 4, y: v.y - 4, width: 8, height: 8)
                ctx.setFillColor(NSColor.systemYellow.cgColor); ctx.fill(r)
                ctx.setStrokeColor(NSColor.darkGray.cgColor); ctx.stroke(r)
            }
        }
        if case .marquee(let pg, let a, let b) = drag, pg == i {
            let r = CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(b.x - a.x), height: abs(b.y - a.y)).applying(t)
            ctx.setFillColor(NSColor.controlAccentColor.withAlphaComponent(0.1).cgColor); ctx.fill(r)
            ctx.setStrokeColor(NSColor.controlAccentColor.cgColor); ctx.stroke(r)
        }
    }
}
