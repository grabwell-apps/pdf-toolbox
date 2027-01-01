import AppKit
import SwiftUI
import PDFKit
import PDFToolboxCore

/// Smaller comment commands: points of polygons and lines, converting kinds, measurement labels, saved styles and
/// favourites, colour presets, marking every search result, the text inside shapes and hover tips.
extension CommentController {
    // MARK: control points (T-A8.59)

    /// Adds a point to the nearest segment of a polygon, polyline or measure.
    func addPoint(_ a: Annotation, at p: CGPoint) {
        guard a.points.count >= 2 else { return }
        let closed = a.kind == .polygon
        let pts = a.points
        var best = 0, bestD = Double.infinity
        for i in 0..<(closed ? pts.count : pts.count - 1) {
            let d = Annotation.distance(p, pts[i], pts[(i + 1) % pts.count])
            if d < bestD { bestD = d; best = i }
        }
        changeOne(a, L("Add Point")) { $0.points.insert(p, at: best + 1) }
    }

    func deletePoint(_ a: Annotation, index: Int) {
        let min = a.kind == .polygon ? 3 : 2
        guard a.points.count > min, a.points.indices.contains(index) else { return }
        changeOne(a, L("Delete Point")) { $0.points.remove(at: index) }
    }

    /// Changes one comment (recomputing the measurement label and the box).
    func changeOne(_ a: Annotation, _ name: String, _ change: (inout Annotation) -> Void) {
        guard var b = annotation(a.id), editable(b), !b.isLocked else { return }
        change(&b)
        if b.measure != nil, !a.contents.isEmpty, b.contents == a.contents, a.contents == Measurement.label(a) { b.contents = Measurement.label(b) }   // an automatic label follows the shape
        b.needsAppearance = true
        b.updateRect()
        commit(name, upserts: [b], select: [b.id])
    }

    // MARK: converting kinds (T-A8.60)

    enum Conversion: String, CaseIterable {
        case toDistance, toPerimeter, toArea, toPlain, toPolyline, toPolygon, toLines
        var title: String {
            switch self {
            case .toDistance: return L("Convert to Distance Measure")
            case .toPerimeter: return L("Convert to Perimeter Measure")
            case .toArea: return L("Convert to Area Measure")
            case .toPlain: return L("Convert to Plain Shape")
            case .toPolyline: return L("Open into a Polyline")
            case .toPolygon: return L("Close into a Polygon")
            case .toLines: return L("Split into Separate Lines")
            }
        }
    }

    func conversions(for a: Annotation) -> [Conversion] {
        guard editable(a), !a.isLocked else { return [] }
        switch a.kind {
        case .line?: return a.measure == nil ? [.toDistance, .toPolyline] : [.toPlain]
        case .polyLine?: return (a.measure == nil ? [.toPerimeter] : [.toPlain]) + [.toPolygon, .toLines]
        case .polygon?: return (a.measure == nil ? [.toArea] : [.toPlain]) + [.toPolyline, .toLines]
        default: return []
        }
    }

    func convert(_ a: Annotation, _ c: Conversion) {
        guard var b = annotation(a.id) else { return }
        func measure(_ intent: String) { b.intent = intent; b.measure = settings.scale; b.contents = Measurement.label(b); b.showCaption = b.kind == .line }
        func plain() { b.intent = nil; b.measure = nil; b.showCaption = false; b.contents = "" }
        switch c {
        case .toDistance: measure("LineDimension")
        case .toPerimeter: measure("PolyLineDimension")
        case .toArea: measure("PolygonDimension")
        case .toPlain: plain()
        case .toPolyline:
            b.subtype = AnnotKind.polyLine.rawValue
            if b.kind == .polyLine, a.kind == .polygon, let f = b.points.first { b.points.append(f) }
            if b.measure != nil { measure("PolyLineDimension") }
        case .toPolygon:
            b.subtype = AnnotKind.polygon.rawValue
            if b.measure != nil { measure("PolygonDimension") }
        case .toLines:
            let pts = b.points + (a.kind == .polygon ? b.points.prefix(1) : [])
            let lines = zip(pts, pts.dropFirst()).map { s, e -> Annotation in
                var l = b; l.id = Annotation.newID(); l.ref = nil; l.raw["Popup"] = nil
                l.subtype = AnnotKind.line.rawValue; l.points = [s, e]; l.intent = nil; l.measure = nil; l.contents = ""
                l.needsAppearance = true; l.updateRect()
                return l
            }
            commit(c.title, upserts: lines, deletions: [a], select: lines.map(\.id))
            return
        }
        b.needsAppearance = true
        b.updateRect()
        commit(c.title, upserts: [b], select: [b.id])
    }

    // MARK: measurement labels (T-A8.81)

    func editLabel(_ a: Annotation) {
        guard let t = AppModel.shared.gateway.ask(L("Edit Label"), L("The label shows over the measurement. The scale and value stay."),
                                                  placeholder: Measurement.label(a), secure: false, initial: a.contents, okTitle: L("OK")) else { return }
        changeOne(a, L("Edit Label")) { $0.contents = t.isEmpty ? Measurement.label($0) : t }
    }
    func deleteLabel(_ a: Annotation) { changeOne(a, L("Delete Label")) { $0.contents = ""; $0.showCaption = false } }

    // MARK: saved styles and favourites (T-A8.48, T-A8.49)

    /// Saves the look of a comment as a named style (favourite = shown at the top of the tool menus).
    func saveStyle(of a: Annotation, favourite: Bool) {
        guard let t = Self.tool(for: a) else { return }
        guard let name = AppModel.shared.gateway.ask(favourite ? L("Add to Favourites") : L("Save Comment Style"),
                                                     L("Name this look, for example “Red 1.5 pt pen”."), placeholder: L("Name"), secure: false,
                                                     initial: L(t.title), okTitle: L("Save")), !name.isEmpty else { return }
        let cs = CommentStyle(name: name, tool: t, style: Self.style(of: a))
        updateSettings { favourite ? $0.favourites.append(cs) : $0.commentStyles.append(cs) }
    }

    /// Uses a saved style: on the selected comments of that kind, or as the tool's look (and arms the tool).
    func use(_ cs: CommentStyle) {
        let targets = selected.filter { Self.tool(for: $0) == cs.tool }
        if !targets.isEmpty {
            commit(L("Apply Style"), upserts: targets.map { var a = $0; Self.apply(cs.style, to: &a); a.needsAppearance = true; return a })
            return
        }
        updateSettings { $0.styles[cs.tool.rawValue] = cs.style }
        setTool(cs.tool)
    }

    var savedStyles: [CommentStyle] { settings.favourites + settings.commentStyles }

    // MARK: colour presets (T-A8.47)

    func applyPreset(_ n: Int) {
        if let a = selected.first, let t = Self.tool(for: a) {
            let ps = settings.presets(t)
            guard ps.indices.contains(n) else { return }
            changeSelected(L("Change Colour")) { $0.color = ps[n] }
        } else if let t = tool {
            let ps = settings.presets(t)
            guard ps.indices.contains(n) else { return }
            var s = settings.style(t); s.color = ps[n]
            updateSettings { $0.styles[t.rawValue] = s }
            inspector.reload()
        }
    }

    // MARK: mark all search results (T-A1.57)

    func markAll(_ results: [PDFSelection], with t: CommentTool) -> Int {
        guard let d = pdfView?.document, !results.isEmpty else { return 0 }
        var made: [Annotation] = []
        for sel in results {
            for page in sel.pages {
                let i = d.index(for: page)
                let quads = sel.selectionsByLine().filter { $0.pages.contains(page) }.map { Annotation.quad($0.bounds(for: page)) }
                    .filter { Annotation.quadBounds($0).width > 0.5 }
                guard !quads.isEmpty else { continue }
                let kind: AnnotKind = t == .underline ? .underline : t == .strikeOut ? .strikeOut : t == .squiggly ? .squiggly : .highlight
                var a = make(kind, page: i, rect: Annotation.quadBounds(quads[0]), tool: t)
                a.quads = quads
                if settings.copyMarkedText { a.contents = sel.string ?? "" }
                a.updateRect()
                made.append(a)
            }
        }
        guard !made.isEmpty else { return 0 }
        commit(String(format: L("Mark %d Results"), made.count), upserts: made)
        return made.count
    }

    // MARK: text inside a shape (T-A8.98)

    func encircledText(page i: Int, in r: CGRect) -> String {
        guard let p = pdfView?.document?.page(at: i), let s = p.selection(for: r)?.string else { return "" }
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: hover tips (T-A8.97)

    func updateTooltip(_ e: NSEvent) {
        guard let pv = pdfView else { return }
        guard settings.showTooltips, tool == nil, case .none = drag, let (_, i, p) = locate(e), let a = hit(p, page: i) else {
            if pv.toolTip != nil { pv.toolTip = nil }
            return
        }
        let head = [a.author, L(a.subject.isEmpty ? a.kindName : a.subject)].filter { !$0.isEmpty }.joined(separator: " · ")
        let tip = a.contents.isEmpty ? head : head + "\n" + String(a.contents.prefix(300))
        if pv.toolTip != tip { pv.toolTip = tip }
    }

    // MARK: menu actions added to the comment's context menu

    @objc func menuAddPoint(_ i: NSMenuItem) {
        guard let v = i.representedObject as? [Any], let id = v.first as? String, let p = (v.last as? NSValue)?.pointValue, let a = annotation(id) else { return }
        addPoint(a, at: p)
    }
    @objc func menuDeletePoint(_ i: NSMenuItem) {
        guard let v = i.representedObject as? [Any], let id = v.first as? String, let n = v.last as? Int, let a = annotation(id) else { return }
        deletePoint(a, index: n)
    }
    @objc func menuConvert(_ i: NSMenuItem) {
        guard let v = i.representedObject as? [String], v.count == 2, let a = annotation(v[0]), let c = Conversion(rawValue: v[1]) else { return }
        convert(a, c)
    }
    @objc func menuEditLabel(_ i: NSMenuItem) { if let id = i.representedObject as? String, let a = annotation(id) { editLabel(a) } }
    @objc func menuDeleteLabel(_ i: NSMenuItem) { if let id = i.representedObject as? String, let a = annotation(id) { deleteLabel(a) } }
    @objc func menuSaveFavourite(_ i: NSMenuItem) { if let id = i.representedObject as? String, let a = annotation(id) { saveStyle(of: a, favourite: true) } }
    @objc func menuSaveStyle(_ i: NSMenuItem) { if let id = i.representedObject as? String, let a = annotation(id) { saveStyle(of: a, favourite: false) } }
    @objc func menuSameSize(_ i: NSMenuItem) { sameSize(width: i.tag != 2, height: i.tag != 1) }
    @objc func menuAlignPage(_ i: NSMenuItem) {
        if let r = i.representedObject as? String, let a = Arrange.Align(rawValue: r) { align(a, to: .page) }
    }

    /// Items for the context menu of one comment at page point `p`.
    func extraMenuItems(_ a: Annotation, at p: CGPoint, page i: Int, into m: NSMenu) {
        func add(_ title: String, _ action: Selector, _ obj: Any?) {
            let it = m.addItem(withTitle: title, action: action, keyEquivalent: ""); it.target = self; it.representedObject = obj
        }
        if a.kind?.hasPoints == true, editable(a), !a.isLocked {
            if let (_, h) = handleHit(p, page: i), case .vertex(let n) = h, a.points.count > (a.kind == .polygon ? 3 : 2) {
                add(L("Delete Point"), #selector(menuDeletePoint(_:)), [a.id, n] as [Any])
            } else if a.kind != .line {
                add(L("Add Point Here"), #selector(menuAddPoint(_:)), [a.id, NSValue(point: p)] as [Any])
            }
        }
        let conv = conversions(for: a)
        if !conv.isEmpty {
            let it = NSMenuItem(title: L("Convert"), action: nil, keyEquivalent: ""); let sm = NSMenu()
            for c in conv { let x = sm.addItem(withTitle: c.title, action: #selector(menuConvert(_:)), keyEquivalent: ""); x.target = self; x.representedObject = [a.id, c.rawValue] }
            it.submenu = sm; m.addItem(it)
        }
        if a.measure != nil {
            add(L("Edit Label…"), #selector(menuEditLabel(_:)), a.id)
            add(L("Delete Label"), #selector(menuDeleteLabel(_:)), a.id)
        }
        if selection.count > 1, selected.allSatisfy({ $0.kind?.isBoxed == true }) {
            let it = NSMenuItem(title: L("Make Same Size"), action: nil, keyEquivalent: ""); let sm = NSMenu()
            for (t, tag) in [(L("Same Width"), 1), (L("Same Height"), 2), (L("Same Width and Height"), 3)] {
                let x = sm.addItem(withTitle: t, action: #selector(menuSameSize(_:)), keyEquivalent: ""); x.target = self; x.tag = tag
            }
            it.submenu = sm; m.addItem(it)
        }
        let al = NSMenuItem(title: L("Align to Page"), action: nil, keyEquivalent: ""); let am = NSMenu()
        for x in Arrange.Align.allCases {
            let it = am.addItem(withTitle: L(x.rawValue.capitalized), action: #selector(menuAlignPage(_:)), keyEquivalent: ""); it.target = self; it.representedObject = x.rawValue
        }
        al.submenu = am; m.addItem(al)
        if Self.tool(for: a) != nil, a.kind != .redact {
            add(L("Add Style to Favourites…"), #selector(menuSaveFavourite(_:)), a.id)
            add(L("Save as Comment Style…"), #selector(menuSaveStyle(_:)), a.id)
        }
        wc?.redactionMenuItems(a, into: m)
    }
}

/// The Favourites and Comment Styles menu (rebuilt each time it opens).
final class StyleMenuDelegate: NSObject, NSMenuDelegate {
    static let shared = StyleMenuDelegate()
    func menuNeedsUpdate(_ m: NSMenu) {
        m.removeAllItems()
        let s = AppModel.shared.settings.settings.comments
        func list(_ title: String, _ items: [CommentStyle]) {
            guard !items.isEmpty else { return }
            m.addItem(NSMenuItem.sectionHeader(title: title))
            for cs in items {
                let i = m.addItem(withTitle: cs.name, action: #selector(DocumentWindowController.useCommentStyle(_:)), keyEquivalent: "")
                i.representedObject = cs.id
                i.image = NSImage(systemSymbolName: cs.tool.symbol, accessibilityDescription: nil)
            }
            m.addItem(.separator())
        }
        list(L("Favourites"), s.favourites)
        list(L("Comment Styles"), s.commentStyles)
        if s.favourites.isEmpty && s.commentStyles.isEmpty {
            let i = m.addItem(withTitle: L("Right-click a comment to save its style"), action: nil, keyEquivalent: ""); i.isEnabled = false
            m.addItem(.separator())
        }
        m.addItem(withTitle: L("Manage Styles…"), action: #selector(DocumentWindowController.manageCommentStyles(_:)), keyEquivalent: "")
    }
}

/// Rename, reorder and delete favourites and comment styles; restore the default colours (T-A8.47–T-A8.49).
struct StyleManagerView: View {
    let close: () -> Void
    @State var favourites = AppModel.shared.settings.settings.comments.favourites
    @State var styles = AppModel.shared.settings.settings.comments.commentStyles
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(L("Favourites and Comment Styles")).font(.headline)
            List {
                Section(L("Favourites")) { rows($favourites) }
                Section(L("Comment Styles")) { rows($styles) }
            }.frame(minHeight: 240)
            HStack {
                Button(L("Restore Default Colours")) { AppModel.shared.settings.update { $0.comments.colourPresets = [:] } }
                Button(L("Reset All Tool Styles")) { AppModel.shared.settings.update { $0.comments.styles = [:] } }
                Spacer()
                Button(L("Done")) {
                    let f = favourites, s = styles
                    AppModel.shared.settings.update { $0.comments.favourites = f; $0.comments.commentStyles = s }
                    close()
                }.keyboardShortcut(.defaultAction)
            }
        }.padding(16).frame(minWidth: 460)
    }
    @ViewBuilder func rows(_ items: Binding<[CommentStyle]>) -> some View {
        ForEach(items) { $cs in
            HStack {
                Image(systemName: cs.tool.symbol)
                TextField(L("Name"), text: $cs.name)
                Text(L(cs.tool.title)).foregroundColor(.secondary).font(.caption)
                Button(role: .destructive) { items.wrappedValue.removeAll { $0.id == cs.id } } label: { Image(systemName: "trash") }.buttonStyle(.borderless)
            }
        }
        .onMove { items.wrappedValue.move(fromOffsets: $0, toOffset: $1) }
    }
}

// MARK: replace colours (T-A8.247)

extension CommentController {
    /// The colours used by comments (stroke or markup colour), most used first.
    func colourUse(onlySelected: Bool) -> [(colour: AnnotColor, count: Int)] {
        var counts: [String: (AnnotColor, Int)] = [:]
        for a in (onlySelected ? selected : all) where a.isComment {
            if let c = a.color { counts[c.hex, default: (c, 0)].1 += 1 }
        }
        return counts.values.sorted { $0.1 != $1.1 ? $0.1 > $1.1 : $0.0.hex < $1.0.hex }.map { ($0.0, $0.1) }
    }

    /// Gives every comment drawn in `from` the colour `to` (also fills that were the same colour). One undo step.
    @discardableResult
    func replaceColour(_ from: AnnotColor, with to: AnnotColor, onlySelected: Bool) -> Int {
        let changed = (onlySelected ? selected : all).filter { $0.isComment && $0.color?.hex == from.hex && !$0.isLocked }.map { a -> Annotation in
            var b = a
            b.color = to
            if b.interior?.hex == from.hex { b.interior = to }
            b.needsAppearance = true
            return b
        }
        guard !changed.isEmpty, commit(L("Replace Colour"), upserts: changed) else { return 0 }
        return changed.count
    }
}

/// Comment › Replace Colour…: pick a colour in use and the one to use instead.
struct ReplaceColourDialog: View {
    let controller: CommentController
    let close: () -> Void
    @State private var onlySelected = false
    @State private var from = ""
    @State private var to = Color.red
    @State private var error = ""
    var body: some View {
        let use = controller.colourUse(onlySelected: onlySelected)
        DialogFrame(title: L("Replace Colour"), action: L("Replace"), error: $error, close: close, run: run) {
            Toggle(L("Only the selected comments"), isOn: $onlySelected).disabled(controller.selected.isEmpty)
            Picker(L("Replace"), selection: $from) {
                ForEach(use, id: \.colour.hex) { u in
                    HStack { Circle().fill(Color(cgColor: u.colour.cg)).frame(width: 12, height: 12); Text(String(format: L("%@ (%d comments)"), u.colour.hex, u.count)) }.tag(u.colour.hex)
                }
            }
            ColorPicker(L("With"), selection: $to, supportsOpacity: false)
        }
        .onAppear { from = use.first?.colour.hex ?? "" }
    }
    func run() -> Bool {
        guard let c = controller.colourUse(onlySelected: onlySelected).first(where: { $0.colour.hex == from })?.colour else { error = L("No comments have a colour to replace."); return false }
        let ns = NSColor(to).usingColorSpace(.sRGB) ?? .red
        controller.replaceColour(c, with: AnnotColor(Double(ns.redComponent), Double(ns.greenComponent), Double(ns.blueComponent)), onlySelected: onlySelected)
        return true
    }
}

// MARK: groups (T-A8.255)

extension CommentController {
    /// The ids of the group `id` belongs to (its primary first), or just `id`.
    func groupMembers(of id: String) -> [String] {
        guard let a = annotation(id) else { return [id] }
        let primary = a.replyType == "Group" ? (a.inReplyTo ?? id) : id
        let members = all.filter { $0.replyType == "Group" && $0.inReplyTo == primary }.map(\.id)
        return members.isEmpty ? [id] : [primary] + members
    }

    /// Comment › Group: the selected comments move, resize and copy as one; the first is the primary comment,
    /// whose note, status and replies stand for the group.
    @discardableResult
    func groupSelection() -> Bool {
        let sel = selected.filter { !$0.isReply }
        guard sel.count > 1 else { return false }
        let primary = sel[0]
        let others = sel.dropFirst().filter { $0.id != primary.id }.map { a -> Annotation in var b = a; b.inReplyTo = primary.id; b.replyType = "Group"; return b }
        return commit(L("Group"), upserts: Array(others), select: [primary.id])
    }

    func ungroupSelection() {
        let members = selected.filter { $0.replyType == "Group" }.map { a -> Annotation in var b = a; b.inReplyTo = nil; b.replyType = nil; return b }
        guard !members.isEmpty else { return }
        commit(L("Ungroup"), upserts: members, select: members.map(\.id))
    }

    var canGroup: Bool { Set(selected.filter { !$0.isReply }.map { groupMembers(of: $0.id).first ?? $0.id }).count > 1 }
    var canUngroup: Bool { selected.contains { $0.replyType == "Group" } }

    /// Comment › Copy to Pages… (T-A14.40): the selected comments copied to the same place on other pages.
    func copySelection(toPages pages: [Int]) -> Int {
        let src = selected
        guard !src.isEmpty else { return 0 }
        var made: [Annotation] = []
        for p in pages {
            for a in src where a.page != p {
                var b = a
                b.id = Annotation.newID(); b.ref = nil; b.page = p; b.inReplyTo = nil; b.replyType = nil
                b.raw = PDFDict(); b.needsAppearance = true
                made.append(b)
            }
        }
        guard !made.isEmpty, commit(L("Copy to Pages"), upserts: made) else { return 0 }
        return made.count
    }
}
