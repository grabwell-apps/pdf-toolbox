import AppKit
import PDFKit
import PDFToolboxCore

/// The field tools of form editing (T-A5.15): the standard kinds plus date, image and barcode fields, which are
/// text and button fields with preset behaviour.
enum FieldTool: String, CaseIterable {
    case text, checkBox, radio, comboBox, listBox, button, signature, date, image, barcode

    var title: String {
        switch self {
        case .text: return L("Text Field"); case .checkBox: return L("Check Box"); case .radio: return L("Radio Button")
        case .comboBox: return L("Dropdown"); case .listBox: return L("List Box"); case .button: return L("Button")
        case .signature: return L("Signature Field"); case .date: return L("Date Field"); case .image: return L("Image Field")
        case .barcode: return L("Barcode Field")
        }
    }
    var symbol: String {
        switch self {
        case .text: return "character.cursor.ibeam"; case .checkBox: return "checkmark.square"; case .radio: return "largecircle.fill.circle"
        case .comboBox: return "chevron.down.square"; case .listBox: return "list.bullet.rectangle"; case .button: return "rectangle.and.hand.point.up.left"
        case .signature: return "signature"; case .date: return "calendar"; case .image: return "photo"; case .barcode: return "qrcode"
        }
    }
    var kind: FieldKind {
        switch self {
        case .text, .date, .barcode: return .text; case .checkBox: return .checkBox; case .radio: return .radio
        case .comboBox: return .comboBox; case .listBox: return .listBox; case .button, .image: return .pushButton; case .signature: return .signature
        }
    }
    /// The name prefix of new fields ("Text1", "Check Box2"…); radio buttons start a group.
    var namePrefix: String {
        switch self {
        case .text: return "Text"; case .checkBox: return "Check Box"; case .radio: return "Group"; case .comboBox: return "Dropdown"
        case .listBox: return "List Box"; case .button: return "Button"; case .signature: return "Signature"; case .date: return "Date"
        case .image: return "Image"; case .barcode: return "Barcode"
        }
    }
    /// The size a click places (points).
    var defaultSize: CGSize {
        switch self {
        case .text, .comboBox: return CGSize(width: 150, height: 22); case .checkBox, .radio: return CGSize(width: 14, height: 14)
        case .listBox: return CGSize(width: 150, height: 66); case .button: return CGSize(width: 80, height: 24)
        case .signature: return CGSize(width: 180, height: 48); case .date: return CGSize(width: 100, height: 22)
        case .image: return CGSize(width: 120, height: 90); case .barcode: return CGSize(width: 100, height: 100)
        }
    }
}

/// What a drag does while designing.
enum DesignDrag {
    case none
    case creating(tool: FieldTool, page: Int, start: CGPoint, current: CGPoint)
    case moving(page: Int, start: CGPoint, current: CGPoint, duplicate: Bool)
    case resizing(stop: FormNavigation.Stop, corner: Int, start: CGPoint, current: CGPoint)
    case marquee(page: Int, start: CGPoint, current: CGPoint)
}

extension FormController {
    static var clipboard: [FormField] = []

    func setTool(_ t: FieldTool?) {
        if mode != .design { setMode(.design) }
        tool = t
        pdfView?.window?.invalidateCursorRects(for: pdfView!)
        viewer?.showTip(t.map { String(format: L("%@: click to place one at the standard size, or drag a box. Esc stops."), $0.title) } ?? "")
        onChange?()
    }

    var selectedFields: [FormField] {
        var seen = Set<String>()
        return selection.compactMap { s in seen.insert(s.field).inserted ? form.field(named: s.field) : nil }
    }

    func select(_ stops: [FormNavigation.Stop], scrollTo: Bool = false) {
        selection = stops
        if scrollTo, let s = stops.first, let page = pdfView?.document?.page(at: s.page) { pdfView?.go(to: s.rect.insetBy(dx: -30, dy: -30), on: page) }
        refreshOverlays()
        inspector?.reload()
        onChange?()
    }

    var pagePerPoint: Double { 1 / max(0.05, pdfView?.scaleFactor ?? 1) }

    /// The corner handle under the pointer (0 = bottom-left, counter-clockwise) of a single selected widget.
    func cornerHit(_ p: CGPoint, page i: Int) -> (FormNavigation.Stop, Int)? {
        guard selection.count == 1, let s = selection.first, s.page == i, let cur = stop(s.field, widget: s.widget) else { return nil }
        let r = cur.rect, tol = 5 * pagePerPoint
        let corners = [CGPoint(x: r.minX, y: r.minY), CGPoint(x: r.maxX, y: r.minY), CGPoint(x: r.maxX, y: r.maxY), CGPoint(x: r.minX, y: r.maxY)]
        for (k, c) in corners.enumerated() where hypot(c.x - p.x, c.y - p.y) <= tol { return (cur, k) }
        return nil
    }

    // MARK: mouse

    func designMouseDown(_ e: NSEvent) -> Bool {
        guard let (_, i, p) = locate(e) else { return false }
        if var tc = tabClicks {
            if tc.page != i { tc = (i, []) }
            if let h = hit(p, page: i, includeHidden: true), let r = h.widget.ref, !tc.refs.contains(r) {
                tc.refs.append(r)
                tabClicks = tc
                doc?.changeForm(L("Set Tab Order"), { var c = FormWriter.Changes(); c.tabOrder[i] = .manual(tc.refs); return c }())
                afterChange()
                viewer?.showTip(String(format: L("Tab order: %d fields numbered on this page. Click the next one, or press Esc when done."), tc.refs.count))
            }
            tabClicks = tc
            return true
        }
        if inheriting {
            inheriting = false
            if let h = hit(p, page: i, includeHidden: true) { inheritProperties(from: h.stop.field) }
            return true
        }
        if let t = tool {
            designDrag = .creating(tool: t, page: i, start: p, current: p)
            refreshOverlays(); return true
        }
        if let (s, corner) = cornerHit(p, page: i) {
            designDrag = .resizing(stop: s, corner: corner, start: p, current: p); return true
        }
        if let h = hit(p, page: i, includeHidden: settings.showHiddenFieldsWhileDesigning) {
            if e.clickCount >= 2 { select([h.stop]); showInspector(); return true }
            if e.modifierFlags.contains(.shift) || e.modifierFlags.contains(.command) {
                if let k = selection.firstIndex(of: h.stop) { selection.remove(at: k) } else { selection.append(h.stop) }
                select(selection)
            } else if !selection.contains(h.stop) {
                select([h.stop])
            }
            designDrag = .moving(page: i, start: p, current: p, duplicate: e.modifierFlags.contains(.option))
            return true
        }
        if !e.modifierFlags.contains(.shift) { select([]) }
        designDrag = .marquee(page: i, start: p, current: p)
        return true
    }

    func designMouseDragged(_ e: NSEvent) -> Bool {
        guard let (_, i, p) = locate(e) else { return true }
        switch designDrag {
        case .creating(let t, let pg, let a, _) where pg == i: designDrag = .creating(tool: t, page: pg, start: a, current: p)
        case .moving(let pg, let a, _, let dup):
            let snapped = e.modifierFlags.contains(.command) ? p : snapMove(page: pg, start: a, to: p)
            if e.modifierFlags.contains(.command) { snapGuides = nil }
            designDrag = .moving(page: pg, start: a, current: snapped, duplicate: dup)
        case .resizing(let s, let c, let a, _): designDrag = .resizing(stop: s, corner: c, start: a, current: p)
        case .marquee(let pg, let a, _) where pg == i: designDrag = .marquee(page: pg, start: a, current: p)
        default: break
        }
        refreshOverlays()
        return true
    }

    /// Snapping (T-A5.17): edges and centres of the moved fields line up with other fields' within 6 screen pixels;
    /// guides show where. Holding Command moves freely.
    func snapMove(page: Int, start a: CGPoint, to p: CGPoint) -> CGPoint {
        let moving = Set(selection.map { "\($0.field)#\($0.widget)" })
        let mine = selection.filter { $0.page == page }.map(\.rect)
        guard let first = mine.first else { snapGuides = nil; return p }
        let box = mine.dropFirst().reduce(first) { $0.union($1) }
        let others = form.fields.flatMap { fl in fl.widgets.enumerated().filter { !moving.contains("\(fl.name)#\($0.offset)") && $0.element.page == page }.map(\.element.rect) }
        let tol = 6 / max(0.1, pdfView?.scaleFactor ?? 1)
        var dx = p.x - a.x, dy = p.y - a.y
        let moved = box.offsetBy(dx: dx, dy: dy)
        var gx: [CGFloat] = [], gy: [CGFloat] = []
        func best(_ mine: [CGFloat], _ theirs: [CGFloat]) -> (CGFloat, CGFloat)? {
            var b: (CGFloat, CGFloat)?
            for m in mine { for t in theirs where abs(t - m) <= tol && (b == nil || abs(t - m) < abs(b!.0)) { b = (t - m, t) } }
            return b
        }
        if let (d, line) = best([moved.minX, moved.midX, moved.maxX], others.flatMap { [$0.minX, $0.midX, $0.maxX] }) { dx += d; gx = [line] }
        if let (d, line) = best([moved.minY, moved.midY, moved.maxY], others.flatMap { [$0.minY, $0.midY, $0.maxY] }) { dy += d; gy = [line] }
        snapGuides = gx.isEmpty && gy.isEmpty ? nil : (page, gx, gy)
        return CGPoint(x: a.x + dx, y: a.y + dy)
    }

    func designMouseUp(_ e: NSEvent) -> Bool {
        let drag = designDrag
        designDrag = .none
        snapGuides = nil
        switch drag {
        case .creating(let t, let page, let a, let b):
            let r = CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(b.x - a.x), height: abs(b.y - a.y))
            if r.width < 4 && r.height < 4, settings.designerAssistant,
               let spot = FieldDetection.place(at: a, page: page, in: places(page: page)) {
                // The designer assistant: a click on a place that looks like a field makes one that fits it.
                place(t, page: page, rect: spot.rect)
            } else if r.width < 4 && r.height < 4 {
                // A click places the standard size, its top-left at the click.
                let s = t.defaultSize
                place(t, page: page, rect: CGRect(x: a.x, y: a.y - s.height, width: s.width, height: s.height))
            } else if r.width >= 6 && r.height >= 6 {
                place(t, page: page, rect: r)
            }
        case .moving(_, let a, let b, let dup):
            let dx = b.x - a.x, dy = b.y - a.y
            if abs(dx) + abs(dy) > 0.5 { if dup { duplicate(dx: dx, dy: dy) } else { moveSelected(dx: dx, dy: dy) } }
        case .resizing(let s, let corner, let a, let b):
            resize(s, corner: corner, dx: b.x - a.x, dy: b.y - a.y)
        case .marquee(let page, let a, let b):
            let r = CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(b.x - a.x), height: abs(b.y - a.y))
            if r.width > 2 || r.height > 2 {
                let inside = FormNavigation.order(form, automatic: true, includeAll: true).filter { $0.page == page && r.intersects($0.rect) }
                select(Array(Set(selection + inside)).sorted { $0.field < $1.field })
            }
        case .none: break
        }
        refreshOverlays()
        return true
    }

    func designMouseMoved(_ e: NSEvent) {
        if case .none = designDrag {} else { return }
    }

    // MARK: keys

    func designKeyDown(_ e: NSEvent) -> Bool {
        let shift = e.modifierFlags.contains(.shift)
        switch e.keyCode {
        case 53:
            if tabClicks != nil { tabClicks = nil; viewer?.showTip(""); refreshOverlays(); return true }
            if inheriting { inheriting = false; viewer?.showTip(""); return true }
            if tool != nil { setTool(nil); return true }
            if !selection.isEmpty { select([]); return true }
            return false
        case 51, 117: deleteSelected(); return true
        case 123: moveSelected(dx: shift ? -10 : -1, dy: 0); return true
        case 124: moveSelected(dx: shift ? 10 : 1, dy: 0); return true
        case 125: moveSelected(dx: 0, dy: shift ? -10 : -1); return true
        case 126: moveSelected(dx: 0, dy: shift ? 10 : 1); return true
        case 48:
            let all = FormNavigation.order(form, automatic: settings.automaticTabOrder, includeAll: true)
            select([FormNavigation.next(after: selection.first, in: all, back: shift)].compactMap { $0 }, scrollTo: true); return true
        case 36, 76:
            if !selection.isEmpty { showInspector(); return true }
            return false
        default: return false
        }
    }

    // MARK: placing

    /// A free name: the prefix with the first unused number (Text1, Text2…).
    func newName(_ prefix: String) -> String {
        let used = Set(form.fields.map(\.name))
        var n = 1
        while used.contains("\(prefix)\(n)") { n += 1 }
        return "\(prefix)\(n)"
    }
    func uniqueName(_ base: String) -> String {
        let used = Set(form.fields.map(\.name))
        if !used.contains(base) { return base }
        var n = 1
        while used.contains("\(base)_\(n)") { n += 1 }
        return "\(base)_\(n)"
    }

    /// A new field of a tool's kind with the standard look (or the saved defaults for that tool, T-A5.24).
    func makeField(_ t: FieldTool, page: Int, rect: CGRect) -> FormField {
        var f = FormField(name: newName(t.namePrefix), kind: t.kind)
        var w = FormWidget(page: page, rect: rect)
        w.look.borderColor = [0]; w.look.borderWidth = 1
        switch t {
        case .checkBox: w.onState = "Yes"; w.look.checkStyle = .check
        case .radio: w.onState = "Choice1"; w.look.checkStyle = .circle; f.flags.insert(.noToggleToOff)
        case .button: w.look.caption = L("Button"); w.look.backgroundColor = [0.85]; w.look.borderStyle = .beveled
        case .image:
            w.look.backgroundColor = [0.95]
            f.actions[.mouseUp] = .javaScript("event.target.buttonImportIcon();")
            f.tooltip = L("Click to choose a picture")
        case .date:
            f.actions[.format] = .javaScript("AFDate_FormatEx(\"m/d/yy\");")
            f.actions[.keystroke] = .javaScript("AFDate_KeystrokeEx(\"m/d/yy\");")
        case .barcode:
            f.barcode = BarcodeSettings(symbology: .qr)
            f.flags.insert(.readOnly)
            f.actions[.calculate] = .javaScript(BarcodeEncoder.script(fields: [], xml: false, names: false))
        case .comboBox: f.options = [(L("Item 1"), L("Item 1")), (L("Item 2"), L("Item 2"))]
        case .listBox: f.options = [(L("Item 1"), L("Item 1")), (L("Item 2"), L("Item 2"))]
        default: break
        }
        f.textStyle = FieldTextStyle(font: "Helv", size: t == .text || t == .date ? 0 : (t.kind.isChoice || t == .button ? 10 : 0), color: [0])
        if let saved = FieldDefaults.shared[t] { f = saved.applied(to: f) }
        f.widgets = [w]
        if let saved = FieldDefaults.shared[t] { f.widgets[0].look = saved.look(keepingOnState: w) }
        return f
    }

    /// The selected fields take the properties of `source` (T-A5.70): looks and text style always; flags, options,
    /// formats, scripts, limits and tooltip too when the kinds match. Names, values, places and states stay.
    func inheritProperties(from source: String) {
        guard let src = form.field(named: source), let look = src.widgets.first?.look else { return }
        let ups = selectedFields.filter { $0.name != source }.map { f -> FormField in
            var g = f
            g.textStyle = src.textStyle; g.alignment = src.alignment
            for k in g.widgets.indices {
                let caption = g.widgets[k].look.caption, style = g.widgets[k].look.checkStyle
                g.widgets[k].look = look
                if f.kind != src.kind || f.kind == .pushButton { g.widgets[k].look.caption = caption }
                if f.kind != src.kind { g.widgets[k].look.checkStyle = style }
            }
            if f.kind == src.kind && f.barcode == nil && src.barcode == nil {
                g.flags = src.flags; g.actions = src.actions; g.maxLength = src.maxLength; g.tooltip = src.tooltip
                if f.kind.isChoice { g.options = src.options }
            }
            return g
        }
        guard !ups.isEmpty else { return }
        let keep = selection
        if doc?.changeForm(L("Inherit Properties"), FormWriter.Changes(upserts: ups)) == true {
            afterChange()
            select(keep.compactMap { stop($0.field, widget: $0.widget) })
            viewer?.showTip(String(format: L("%d fields took the properties of “%@”."), ups.count, source))
        }
    }

    func place(_ t: FieldTool, page: Int, rect: CGRect) {
        // A radio button placed while a radio button is selected joins that group.
        if t == .radio, let s = selection.first, var group = form.field(named: s.field), group.kind == .radio {
            var w = group.widgets[0]
            w.ref = nil; w.rect = rect; w.state = "Off"
            var n = group.widgets.count + 1
            while group.onStates.contains("Choice\(n)") { n += 1 }
            w.onState = "Choice\(n)"
            group.widgets.append(w)
            if doc?.changeForm(String(format: L("Add Button to “%@”"), group.name), FormWriter.Changes(upserts: [group])) == true {
                afterChange()
                select([stop(group.name, widget: group.widgets.count - 1)].compactMap { $0 })
            }
        } else {
            let f = makeField(t, page: page, rect: rect)
            guard doc?.changeForm(String(format: L("Add %@"), t.title), FormWriter.Changes(upserts: [f])) == true else { return }
            afterChange()
            select([stop(f.name)].compactMap { $0 })
            if settings.openPropertiesAfterPlacing { showInspector() } else { showNameBox(for: f.name) }
        }
        if !settings.keepToolSelected { setTool(nil) }
    }

    // MARK: changing the selection

    /// Rewrites fields with a change to the selected widgets.
    func changeWidgets(_ name: String, _ change: (inout FormWidget) -> Void) {
        var byField: [String: FormField] = [:]
        for s in selection {
            guard var fl = byField[s.field] ?? form.field(named: s.field), s.widget < fl.widgets.count else { continue }
            change(&fl.widgets[s.widget])
            byField[s.field] = fl
        }
        guard !byField.isEmpty else { return }
        let keep = selection
        if doc?.changeForm(name, FormWriter.Changes(upserts: Array(byField.values))) == true {
            afterChange()
            select(keep.compactMap { stop($0.field, widget: $0.widget) })
        }
    }

    func changeFields(_ name: String, _ change: (inout FormField) -> Void) {
        let ups = selectedFields.map { f -> FormField in var g = f; change(&g); return g }
        guard !ups.isEmpty else { return }
        let keep = selection
        if doc?.changeForm(name, FormWriter.Changes(upserts: ups)) == true {
            afterChange()
            select(keep.compactMap { stop($0.field, widget: $0.widget) })
        }
    }

    func moveSelected(dx: Double, dy: Double) { changeWidgets(L("Move Field")) { $0.rect = $0.rect.offsetBy(dx: dx, dy: dy) } }

    func resize(_ s: FormNavigation.Stop, corner: Int, dx: Double, dy: Double) {
        var r = s.rect
        switch corner {
        case 0: r = CGRect(x: r.minX + dx, y: r.minY + dy, width: r.width - dx, height: r.height - dy)
        case 1: r = CGRect(x: r.minX, y: r.minY + dy, width: r.width + dx, height: r.height - dy)
        case 2: r = CGRect(x: r.minX, y: r.minY, width: r.width + dx, height: r.height + dy)
        default: r = CGRect(x: r.minX + dx, y: r.minY, width: r.width - dx, height: r.height + dy)
        }
        r = r.standardized
        guard r.width >= 4, r.height >= 4 else { return }
        let keep = selection
        selection = [s]
        changeWidgets(L("Resize Field")) { $0.rect = r }
        if selection.isEmpty { selection = keep }
    }

    func deleteSelected() {
        guard !selection.isEmpty else { return }
        var deletions: [String] = [], ups: [FormField] = []
        for fl in selectedFields {
            let chosen = Set(selection.filter { $0.field == fl.name }.map(\.widget))
            if chosen.count >= fl.widgets.count { deletions.append(fl.name) }
            else { var g = fl; g.widgets = fl.widgets.enumerated().filter { !chosen.contains($0.offset) }.map(\.element); ups.append(g) }
        }
        if doc?.changeForm(selection.count == 1 ? L("Delete Field") : L("Delete Fields"), FormWriter.Changes(upserts: ups, deletions: deletions)) == true {
            selection = []; afterChange()
        }
    }

    /// Copies of the selected fields, moved by (dx, dy), with new names (Option-drag, Duplicate).
    func duplicate(dx: Double = 12, dy: Double = -12) {
        let copies = selectedFields.map { f -> FormField in
            var g = f; g.ref = nil; g.name = uniqueName(f.name)
            g.widgets = f.widgets.map { var w = $0; w.ref = nil; w.rect = w.rect.offsetBy(dx: dx, dy: dy); return w }
            return g
        }
        guard !copies.isEmpty, doc?.changeForm(L("Duplicate Fields"), FormWriter.Changes(upserts: copies)) == true else { return }
        afterChange()
        select(copies.compactMap { stop($0.name) })
    }

    /// Create Multiple Copies (T-A5.23): rows down and columns across, spaced by the field size plus a gap. Copies
    /// are named "<name>_<row><column>"; fields with several boxes can't be copied this way.
    func makeCopies(down: Int, across: Int, gapX: Double, gapY: Double) -> Bool {
        let fields = selectedFields
        guard !fields.isEmpty, down * across > 1 else { return false }
        if fields.contains(where: { $0.widgets.count > 1 }) {
            gateway.alert(L("These fields can’t be copied this way"), L("A field with several boxes (linked copies or radio buttons) can’t be copied in rows and columns."),
                          buttons: [L("OK")], style: .warning, suppressionID: nil, window: wc?.window)
            return false
        }
        var copies: [FormField] = []
        for f in fields {
            let r = f.widgets[0].rect
            for row in 0..<down { for col in 0..<across where row > 0 || col > 0 {
                var g = f; g.ref = nil; g.name = uniqueName("\(f.name)_\(row + 1)\(col + 1)")
                var w = f.widgets[0]; w.ref = nil
                w.rect = r.offsetBy(dx: Double(col) * (r.width + gapX), dy: -Double(row) * (r.height + gapY))
                g.widgets = [w]
                copies.append(g)
            } }
        }
        guard doc?.changeForm(L("Create Multiple Copies"), FormWriter.Changes(upserts: copies)) == true else { return false }
        afterChange()
        return true
    }

    /// Duplicate onto other pages (T-A5.68): linked copies share the name and value.
    func duplicateOnPages(_ pages: [Int]) {
        let ups = selectedFields.filter { $0.kind != .radio && $0.kind != .signature }.map { f -> FormField in
            var g = f
            let base = f.widgets[0]
            for p in pages where !f.widgets.contains(where: { $0.page == p }) {
                var w = base; w.ref = nil; w.page = p
                g.widgets.append(w)
            }
            return g
        }
        guard !ups.isEmpty, doc?.changeForm(L("Duplicate on Pages"), FormWriter.Changes(upserts: ups)) == true else { return }
        afterChange()
    }

    func copySelected() { Self.clipboard = selectedFields }
    func cutSelected() { copySelected(); deleteSelected() }
    /// Paste: independent copies with new names; `linked` keeps the names, so the copies share values (T-A5.67).
    func paste(linked: Bool) {
        guard !Self.clipboard.isEmpty else { return }
        let page = viewer?.currentPageIndex ?? 0
        var ups: [FormField] = []
        for f in Self.clipboard {
            let offset: Double = f.widgets.first?.page == page ? 12 : 0
            let ws = f.widgets.prefix(1).map { w -> FormWidget in var w = w; w.ref = nil; w.page = page; w.rect = w.rect.offsetBy(dx: offset, dy: -offset); return w }
            if linked, f.kind != .radio, f.kind != .signature, var existing = form.field(named: f.name) {
                existing.widgets += ws; ups.append(existing)
            } else {
                var g = f; g.ref = nil; g.name = uniqueName(f.name); g.widgets = ws; ups.append(g)
            }
        }
        guard doc?.changeForm(L("Paste Fields"), FormWriter.Changes(upserts: ups)) == true else { return }
        afterChange()
        select(ups.compactMap { u in stop(u.name, widget: (form.field(named: u.name)?.widgets.count ?? 1) - 1) })
    }

    func align(_ how: Arrange.Align) {
        guard selection.count > 1 else { return }
        let rects = selection.map(\.rect)
        let target = selection[0].rect
        let moves = Arrange.align(rects, how, to: target)
        applyMoves(moves, name: L("Align Fields"))
    }
    func distribute(horizontally: Bool) {
        guard selection.count > 2 else { return }
        applyMoves(Arrange.distribute(selection.map(\.rect), horizontally: horizontally), name: L("Distribute Fields"))
    }
    func applyMoves(_ moves: [CGVector], name: String) {
        let pairs = Dictionary(zip(selection.map { "\($0.field)#\($0.widget)" }, moves), uniquingKeysWith: { a, _ in a })
        var byField: [String: FormField] = [:]
        for s in selection {
            guard var fl = byField[s.field] ?? form.field(named: s.field), let m = pairs["\(s.field)#\(s.widget)"] else { continue }
            fl.widgets[s.widget].rect = fl.widgets[s.widget].rect.offsetBy(dx: m.dx, dy: m.dy)
            byField[s.field] = fl
        }
        let keep = selection
        if doc?.changeForm(name, FormWriter.Changes(upserts: Array(byField.values))) == true { afterChange(); select(keep.compactMap { stop($0.field, widget: $0.widget) }) }
    }
    func sameSize(width: Bool, height: Bool) {
        guard let ref = selection.first?.rect, selection.count > 1 else { return }
        changeWidgets(L("Same Size")) { w in
            w.rect = CGRect(x: w.rect.minX, y: height ? w.rect.maxY - ref.height : w.rect.minY,
                            width: width ? ref.width : w.rect.width, height: height ? ref.height : w.rect.height)
        }
    }
    func centreOnPage(horizontally: Bool, vertically: Bool) {
        guard let s = selection.first, let page = pdfView?.document?.page(at: s.page) else { return }
        let b = page.bounds(for: .cropBox)
        changeWidgets(L("Centre on Page")) { w in
            w.rect.origin.x = horizontally ? b.midX - w.rect.width / 2 : w.rect.minX
            w.rect.origin.y = vertically ? b.midY - w.rect.height / 2 : w.rect.minY
        }
    }

    /// Tab order for every page (T-A5.47).
    func setTabOrder(_ o: TabOrder) {
        guard let n = pdfView?.document?.pageCount else { return }
        var ch = FormWriter.Changes()
        for p in 0..<n where form.fields.contains(where: { $0.widgets.contains { $0.page == p } }) { ch.tabOrder[p] = o }
        doc?.changeForm(L("Set Tab Order"), ch)
        afterChange()
    }
    func startTabClicks() {
        setMode(.design)
        showTabNumbers = true
        tabClicks = (viewer?.currentPageIndex ?? 0, [])
        viewer?.showTip(L("Click the fields in the order Tab should follow. The count starts again on another page. Esc when done."))
        refreshOverlays()
    }

    // MARK: drawing (design mode)

    func drawDesign(page i: Int, _ ctx: CGContext, _ t: CGAffineTransform) {
        ctx.saveGState(); defer { ctx.restoreGState() }
        let s = settings
        let numbers: [String: Int] = showTabNumbers ? {
            var d: [String: Int] = [:]
            for (k, st) in FormNavigation.order(form, automatic: s.automaticTabOrder, includeAll: true).filter({ $0.page == i }).enumerated() {
                d["\(st.field)#\(st.widget)"] = k + 1
            }
            return d
        }() : [:]
        for fl in form.fields {
            for (wi, w) in fl.widgets.enumerated() where w.page == i {
                if w.isHidden && !s.showHiddenFieldsWhileDesigning { continue }
                let r = w.rect.applying(t)
                let alpha: CGFloat = w.isHidden ? 0.35 : 1
                ctx.setFillColor(NSColor.systemBlue.withAlphaComponent(0.10 * alpha).cgColor); ctx.fill(r)
                ctx.setStrokeColor(NSColor.systemBlue.withAlphaComponent(0.7 * alpha).cgColor); ctx.setLineWidth(1)
                ctx.setLineDash(phase: 0, lengths: w.isHidden ? [3, 3] : []); ctx.stroke(r)
                let label = NSAttributedString(string: fl.kind == .radio ? "\(fl.partialName) (\(w.onState ?? ""))" : fl.partialName,
                                               attributes: [.font: NSFont.systemFont(ofSize: 9), .foregroundColor: NSColor.systemBlue.withAlphaComponent(alpha)])
                if r.height >= 10 { label.draw(in: CGRect(x: r.minX + 2, y: r.maxY - 12, width: max(10, r.width - 4), height: 12)) }
                if let n = numbers["\(fl.name)#\(wi)"] {
                    let badge = CGRect(x: r.minX - 8, y: r.maxY - 8, width: 16, height: 16)
                    ctx.setFillColor(NSColor.systemOrange.cgColor); ctx.fillEllipse(in: badge)
                    let num = NSAttributedString(string: "\(n)", attributes: [.font: NSFont.boldSystemFont(ofSize: 9), .foregroundColor: NSColor.white])
                    let sz = num.size()
                    num.draw(at: NSPoint(x: badge.midX - sz.width / 2, y: badge.midY - sz.height / 2))
                }
            }
        }
        // Selection with corner handles (one widget) or outlines (several).
        for s in selection where s.page == i {
            guard let cur = stop(s.field, widget: s.widget) else { continue }
            var r = cur.rect
            if case .moving(_, let a, let b, _) = designDrag { r = r.offsetBy(dx: b.x - a.x, dy: b.y - a.y) }
            if case .resizing(let rs, let c, let a, let b) = designDrag, rs == s {
                let dx = b.x - a.x, dy = b.y - a.y
                switch c {
                case 0: r = CGRect(x: r.minX + dx, y: r.minY + dy, width: r.width - dx, height: r.height - dy)
                case 1: r = CGRect(x: r.minX, y: r.minY + dy, width: r.width + dx, height: r.height - dy)
                case 2: r = CGRect(x: r.minX, y: r.minY, width: r.width + dx, height: r.height + dy)
                default: r = CGRect(x: r.minX + dx, y: r.minY, width: r.width - dx, height: r.height + dy)
                }
                r = r.standardized
            }
            let v = r.applying(t)
            ctx.setStrokeColor(NSColor.controlAccentColor.cgColor); ctx.setLineWidth(1.5); ctx.setLineDash(phase: 0, lengths: []); ctx.stroke(v)
            if selection.count == 1 {
                for c in [CGPoint(x: v.minX, y: v.minY), CGPoint(x: v.maxX, y: v.minY), CGPoint(x: v.maxX, y: v.maxY), CGPoint(x: v.minX, y: v.maxY)] {
                    let h = CGRect(x: c.x - 4, y: c.y - 4, width: 8, height: 8)
                    ctx.setFillColor(NSColor.white.cgColor); ctx.fill(h); ctx.stroke(h)
                }
            }
        }
        ctx.setStrokeColor(NSColor.controlAccentColor.cgColor); ctx.setLineDash(phase: 0, lengths: [4, 3]); ctx.setLineWidth(1)
        switch designDrag {
        case .creating(_, let pg, let a, let b) where pg == i:
            ctx.stroke(CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(b.x - a.x), height: abs(b.y - a.y)).applying(t))
        case .marquee(let pg, let a, let b) where pg == i:
            let r = CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(b.x - a.x), height: abs(b.y - a.y)).applying(t)
            ctx.setFillColor(NSColor.controlAccentColor.withAlphaComponent(0.1).cgColor); ctx.fill(r); ctx.stroke(r)
        default: break
        }
    }

    // MARK: the small box after placing (T-A5.66)

    func showNameBox(for name: String) {
        guard !AppModel.shared.isSelfTest, let pv = pdfView, let s = stop(name), let page = pv.document?.page(at: s.page) else { return }
        let vc = NameBoxController(controller: self, field: name)
        let pop = NSPopover()
        pop.contentViewController = vc
        pop.behavior = .transient
        pop.show(relativeTo: pv.convert(s.rect, from: page), of: pv, preferredEdge: .minY)
    }
}

/// Name, Required and "All Properties" under a field just placed.
final class NameBoxController: NSViewController, NSTextFieldDelegate {
    unowned let controller: FormController
    var field: String
    let nameField = NSTextField()
    let required = NSButton(checkboxWithTitle: L("Required field"), target: nil, action: nil)
    init(controller: FormController, field: String) { self.controller = controller; self.field = field; super.init(nibName: nil, bundle: nil) }
    required init?(coder: NSCoder) { fatalError() }
    override func loadView() {
        nameField.stringValue = field
        nameField.delegate = self
        let all = NSButton(title: L("All Properties…"), target: self, action: #selector(allProperties))
        required.target = self; required.action = #selector(apply)
        let row = NSStackView(views: [NSTextField(labelWithString: L("Field name:")), nameField])
        let stack = NSStackView(views: [row, required, all])
        stack.orientation = .vertical; stack.alignment = .leading; stack.spacing = 8
        stack.edgeInsets = NSEdgeInsets(top: 12, left: 12, bottom: 12, right: 12)
        nameField.widthAnchor.constraint(equalToConstant: 180).isActive = true
        view = stack
    }
    func controlTextDidEndEditing(_ obj: Notification) { apply() }
    @objc func apply() {
        guard var f = controller.form.field(named: field) else { return }
        let newName = nameField.stringValue.trimmingCharacters(in: .whitespaces)
        var changed = false
        if !newName.isEmpty, newName != f.name {
            if let other = controller.form.field(named: newName), other.kind != f.kind {
                controller.gateway.alert(L("That name is taken"), String(format: L("A field of another type is already called “%@”."), newName),
                                         buttons: [L("OK")], style: .warning, suppressionID: nil, window: view.window)
                nameField.stringValue = f.name; return
            }
            f.name = newName; changed = true
        }
        if (required.state == .on) != f.isRequired { if required.state == .on { f.flags.insert(.required) } else { f.flags.remove(.required) }; changed = true }
        guard changed else { return }
        let old = field
        if controller.renameOrUpdate(old: old, field: f) { field = f.name }
    }
    @objc func allProperties() { apply(); view.window?.close(); controller.select([controller.stop(field)].compactMap { $0 }); controller.showInspector() }
}

extension FormController {
    /// Saves a changed field; a new name is a rename (the old field goes, the field is rewritten under the new name).
    @discardableResult
    func renameOrUpdate(old: String, field f: FormField) -> Bool {
        let ch: FormWriter.Changes
        if old != f.name {
            if let other = form.field(named: f.name), other.kind == f.kind, f.kind != .radio {
                // Same name and type: the boxes join that field (linked copies).
                var joined = other
                joined.widgets += f.widgets.map { var w = $0; w.ref = nil; return w }
                ch = FormWriter.Changes(upserts: [joined], deletions: [old])
            } else {
                var g = f; g.ref = nil; g.widgets = f.widgets.map { var w = $0; w.ref = nil; return w }
                ch = FormWriter.Changes(upserts: [g], deletions: [old])
            }
        } else { ch = FormWriter.Changes(upserts: [f]) }
        let ok = doc?.changeForm(old != f.name ? L("Rename Field") : L("Change Field"), ch) ?? false
        if ok { afterChange(); select([stop(f.name)].compactMap { $0 }) }
        return ok
    }
}

/// Saved default properties per field tool (Make Current Properties Default, T-A5.24); kept for the session and in
/// settings-free memory, so a test never writes preferences.
final class FieldDefaults {
    static let shared = FieldDefaults()
    struct Saved {
        var flags: FieldFlags
        var textStyle: FieldTextStyle
        var alignment: FieldAlignment
        var look: WidgetLook
        func applied(to f: FormField) -> FormField { var g = f; g.flags = flags.union(f.flags); g.textStyle = textStyle; g.alignment = alignment; return g }
        func look(keepingOnState w: FormWidget) -> WidgetLook { var l = look; l.caption = l.caption ?? w.look.caption; return l }
    }
    private var saved: [FieldTool: Saved] = [:]
    subscript(t: FieldTool) -> Saved? { get { saved[t] } set { saved[t] = newValue } }
    static func tool(for f: FormField) -> FieldTool {
        if f.barcode != nil { return .barcode }
        if f.kind == .pushButton, f.script(.mouseUp)?.contains("buttonImportIcon") == true { return .image }
        if f.kind == .text, let js = f.script(.format), case .date? = FieldScript.parse(js) { return .date }
        switch f.kind {
        case .text: return .text; case .checkBox: return .checkBox; case .radio: return .radio; case .comboBox: return .comboBox
        case .listBox: return .listBox; case .pushButton: return .button; case .signature: return .signature
        }
    }
}
