import AppKit
import SwiftUI
import PDFKit
import UniformTypeIdentifiers
import PDFToolboxCore

/// The Measurements panel (M15): every measurement in the document with its figures, the selected one's takeoff
/// properties, totals per subject, the current page's scaled areas (viewports), saved measuring tools, the user's
/// own columns and the takeoff actions (multiply, offset, cut out, sketch to scale, legend, CSV).
final class MeasurementsModel: DocumentToolModel {
    struct Row: Identifiable, Equatable {
        var id: String
        var page: Int
        var space: String
        var subject: String
        var label: String
        var kind: String
        var value: String
        var extra: String
        var map: String
    }
    @Published var rows: [Row] = []
    @Published var totals: [Takeoff.Total] = []
    @Published var selectedID: String? { didSet { if selectedID != oldValue { loadSelected() } } }
    /// The selected measurement's properties being edited.
    @Published var props = TakeoffProps(kind: .length)
    @Published var subject = ""
    @Published var pageViewports: [Viewport] = []
    @Published var filterSubject = ""
    /// Figures for the measurements selected on the page, when there are several.
    @Published var selectionStats: [Takeoff.Stats] = []

    var comments: CommentController? { wc?.comments }
    var settings: CommentSettings { AppModel.shared.settings.settings.comments }
    func updateSettings(_ change: (inout CommentSettings) -> Void) { AppModel.shared.settings.update { change(&$0.comments) } }

    /// All measurement comments.
    var measured: [Annotation] {
        (comments?.all ?? []).filter { $0.takeoff != nil || Takeoff.defaultProps($0) != nil }
    }

    override func reload() {
        guard let c = comments else { return }
        let list = measured
        let spaces = Takeoff.spaces(in: list)
        rows = list.compactMap { a in
            guard let p = a.takeoff ?? Takeoff.defaultProps(a), let v = Takeoff.values(a, viewports: c.viewports(a.page)) else { return nil }
            let digits = a.measure?.precision ?? 2
            func f(_ x: Double?, _ u: String) -> String? { x.map { Measurement.number($0, digits: digits) + (u.isEmpty ? "" : u == "°" ? u : " " + u) } }
            var extra: [String] = []
            if p.kind != .length, p.kind != .angle, p.kind != .count, let l = f(v.length, p.lengthUnit ?? (a.measure?.unit ?? "")) { extra.append(String(format: L("length %@"), l)) }
            if p.kind == .count, let sr = p.series, !sr.isEmpty { extra.append(String(format: L("series %@"), sr)) }
            if let d = p.depth { extra.append(String(format: L("depth %@"), Measurement.number(d, digits: digits))) }
            if let vol = v.volume, p.kind != .volume { extra.append(String(format: L("volume %@"), Measurement.number(vol, digits: digits))) }
            if let w = v.wallArea { extra.append(String(format: L("wall %@"), Measurement.number(w, digits: digits))) }
            var map = ""
            if let m = Takeoff.mapValues(a, viewports: c.viewports(a.page)) {
                map = Measurement.number(m.metres, digits: 1) + " m" + (m.squareMetres.map { " · " + Measurement.number($0, digits: 0) + " sq m" } ?? "")
            }
            return Row(id: a.id, page: a.page, space: Takeoff.spacePath(of: a, in: spaces), subject: a.subject, label: p.label, kind: L(p.kind.title),
                       value: p.kind == .count ? "1" : (f(v.value, v.unit) ?? ""), extra: extra.joined(separator: ", "), map: map)
        }
        if !filterSubject.isEmpty { rows = rows.filter { $0.subject == filterSubject } }
        totals = Takeoff.totals(list.filter { filterSubject.isEmpty || $0.subject == filterSubject }, viewports: { c.viewports($0) })
        pageViewports = c.viewports(currentPage)
        if let s = selectedID, !list.contains(where: { $0.id == s }) { selectedID = nil }
        updateSelection()
    }

    func updateSelection() {
        guard let c = comments else { return }
        let sel = c.selected.filter { $0.takeoff != nil || Takeoff.defaultProps($0) != nil }
        let stats = sel.count > 1 ? Takeoff.stats(sel, viewports: { c.viewports($0) }) : []
        if stats != selectionStats { selectionStats = stats }
        // One measurement picked (or just drawn) on the page: its row and properties follow.
        if sel.count == 1, selectedID != sel[0].id, rows.contains(where: { $0.id == sel[0].id }) {
            followingPage = true; selectedID = sel[0].id; followingPage = false
        }
    }
    private var followingPage = false

    var subjects: [String] { Array(Set(measured.map(\.subject))).sorted() }
    var selected: Annotation? { selectedID.flatMap { id in comments?.annotation(id) } }

    func loadSelected() {
        guard let a = selected else { return }
        props = a.takeoff ?? Takeoff.defaultProps(a) ?? TakeoffProps(kind: .length)
        subject = a.subject
        if !followingPage { comments?.select([a.id], scrollTo: true) }
    }

    // MARK: changing measurements

    /// Writes the edited properties to the selected measurement (one undo step).
    @discardableResult
    func applyProps() -> Bool {
        guard var a = selected, let c = comments else { return false }
        a.takeoff = props
        a.subject = subject
        a.contents = c.measureText(a)
        a.needsAppearance = true
        return c.commit(L("Change Measurement"), upserts: [a], select: [a.id])
    }

    func setColumn(_ name: String, _ value: String) {
        if value.isEmpty { props.columns[name] = nil } else { props.columns[name] = value }
    }

    /// Copies of the selected measurement at a real distance apart (Multiply, T-A8.237).
    @discardableResult
    func multiply(dx: Double, dy: Double, count: Int) -> Int {
        guard let a = selected, let c = comments, let s = a.measure else { return 0 }
        let page = c.pageSize(a.page)
        let base = a.points.isEmpty ? [CGPoint(x: a.rect.minX, y: a.rect.minY), CGPoint(x: a.rect.maxX, y: a.rect.maxY)] : a.points
        let copies = Takeoff.multiply(base, dx: dx, dy: dy, count: count, scale: s, within: page)
        guard !copies.isEmpty else { return 0 }
        var made: [Annotation] = []
        for (n, pts) in copies.enumerated() {
            var b = a; b.id = Annotation.newID(); b.ref = nil; b.raw["Popup"] = nil; b.created = Date()
            let dxp = pts[0].x - base[0].x, dyp = pts[0].y - base[0].y
            b.move(dx: dxp, dy: dyp)
            if var p = b.takeoff, p.kind == .count, let series = p.series { p.label = series + String(c.nextCount(series) + n); b.takeoff = p }
            b.contents = c.measureText(b)
            made.append(b)
        }
        c.commit(L("Multiply"), upserts: made, select: made.map(\.id))
        return made.count
    }

    /// A parallel shape a real distance outside (positive) or inside (negative) the selected one (Offset, T-A8.238).
    @discardableResult
    func offset(by distance: Double) -> Bool {
        guard let a = selected, let c = comments, let s = a.measure, a.points.count >= 3 else { return false }
        var b = a; b.id = Annotation.newID(); b.ref = nil; b.raw["Popup"] = nil; b.created = Date()
        b.points = Takeoff.offset(a.points, by: distance, scale: s)
        b.updateRect(); b.contents = c.measureText(b); b.needsAppearance = true
        return c.commit(L("Offset"), upserts: [b], select: [b.id])
    }

    /// Takes the other selected closed shapes out of the selected area as holes (Cutout, T-A8.233).
    @discardableResult
    func cutOut(holes ids: [String]) -> Bool {
        guard var a = selected, let c = comments else { return false }
        let holes = ids.compactMap { c.annotation($0) }.filter { $0.id != a.id && $0.points.count >= 3 && $0.page == a.page }
        guard !holes.isEmpty else { return false }
        var p = a.takeoff ?? Takeoff.defaultProps(a) ?? TakeoffProps(kind: .area)
        p.cutouts += holes.map(\.points)
        a.takeoff = p; a.contents = c.measureText(a); a.needsAppearance = true
        props = p
        return c.commit(L("Cut Out"), upserts: [a], deletions: holes, select: [a.id])
    }

    /// A rectangle of a real width and height on the current page, measured as an area (Sketch to Scale, T-A8.239).
    @discardableResult
    func sketchRectangle(width: Double, height: Double, degrees: Double = 0, page: Int? = nil) -> Bool {
        guard let c = comments, width > 0, height > 0 else { return false }
        let pg = page ?? currentPage
        let box = c.pageSize(pg)
        let centre = CGPoint(x: box.midX, y: box.midY)
        let s = c.scale(page: pg, at: centre).scale
        var pts = Takeoff.rectangle(origin: .zero, width: width, height: height, degrees: degrees, scale: s)
        let mid = Takeoff.centroid(pts)
        pts = pts.map { CGPoint(x: $0.x - mid.x + centre.x, y: $0.y - mid.y + centre.y) }
        var a = c.make(.polygon, page: pg, rect: .zero, tool: .area)
        a.points = pts
        c.makeMeasure(&a, tool: .area)
        a.updateRect()
        let ok = c.commit(L("Sketch to Scale"), upserts: [a], select: [a.id])
        if ok { selectedID = c.all.last(where: { $0.points == a.points })?.id }
        return ok
    }

    /// A text box listing the totals per subject in the page's top-left corner (Legend, T-A8.245).
    @discardableResult
    func insertLegend(page: Int? = nil) -> Bool {
        guard let c = comments, !totals.isEmpty else { return false }
        let pg = page ?? currentPage
        let lines = [L("Legend")] + totals.map { t in
            let v = t.kind == .count ? String(t.count) : Measurement.number(t.value, digits: 2) + (t.unit.isEmpty ? "" : t.unit == "°" ? "°" : " " + t.unit)
            return "\(t.subject) (\(t.count)): \(v)"
        }
        let box = c.pageSize(pg)
        let h = Double(lines.count) * 14 + 10
        var a = c.make(.freeText, page: pg, rect: CGRect(x: box.minX + 36, y: box.maxY - 36 - h, width: 220, height: h), tool: .textBox)
        a.contents = lines.joined(separator: "\n")
        a.subject = L("Legend")
        a.updateRect()
        return c.commit(L("Insert Legend"), upserts: [a], select: [a.id])
    }

    /// The list as a spreadsheet file.
    func csv() -> String {
        guard let c = comments else { return "" }
        let list = measured.filter { filterSubject.isEmpty || $0.subject == filterSubject }
        return Takeoff.csv(list, columns: settings.takeoffColumns, spaces: Takeoff.spaces(in: measured), viewports: { c.viewports($0) })
    }

    func exportCSV() {
        let name = ((doc?.displayName ?? "Measurements") as NSString).deletingPathExtension + " " + L("measurements") + ".csv"
        guard let url = gateway.saveLocation(suggestedName: name, types: [.commaSeparatedText]) else { return }
        do { try Data(csv().utf8).write(to: url); gateway.afterSaving([url], open: false) }
        catch { gateway.alert(L("The file couldn’t be saved"), "\(error)", style: .warning) }
    }

    // MARK: saved tools (tool sets)

    func savePreset(name: String, set: String) {
        guard let a = selected, let t = CommentController.tool(for: a) else { return }
        var p = props; p.label = t == .count ? "" : p.label
        var style = CommentController.style(of: a); style.subject = subject
        updateSettings { $0.takeoffPresets.append(TakeoffPreset(name: name, set: set, tool: t, style: style, props: p)) }
        objectWillChange.send()
    }

    /// Arms a saved tool: its tool with its look and measurement settings.
    func usePreset(_ id: String) {
        guard let c = comments, let p = settings.takeoffPresets.first(where: { $0.id == id }) else { return }
        updateSettings { $0.styles[p.tool.rawValue] = p.style }
        c.activePreset = id
        c.setTool(p.tool)
        focusDocument()
    }

    /// Arms a measuring tool from the panel's tools row.
    func arm(_ t: CommentTool) {
        comments?.activePreset = nil
        comments?.setTool(t)
        focusDocument()
    }

    /// A tool picked here draws on the page: the document window takes the keyboard back (Escape, Delete, arrows)
    /// so the first stroke there isn't spent on bringing it forward.
    func focusDocument() {
        guard !AppModel.shared.isSelfTest, let wc, let w = wc.window else { return }
        w.makeKeyAndOrderFront(nil)
        w.makeFirstResponder(wc.viewer.pdfView)
    }

    func deletePreset(_ id: String) {
        updateSettings { $0.takeoffPresets.removeAll { $0.id == id } }
        if comments?.activePreset == id { comments?.activePreset = nil }
        objectWillChange.send()
    }

    // MARK: viewports

    /// Adds a scaled area: the selected rectangle's box, else the whole page.
    @discardableResult
    func addViewport(name: String, scale: MeasureScale, yFactor: Double? = nil, rect: CGRect? = nil, page: Int? = nil) -> Bool {
        guard let c = comments else { return false }
        let pg = page ?? currentPage
        let box = rect ?? c.selected.first(where: { $0.page == pg && ($0.kind == .square || $0.kind == .polygon) })?.rect ?? c.pageSize(pg)
        var list = c.viewports(pg)
        list.append(Viewport(name: name.isEmpty ? String(format: L("Viewport %d"), list.count + 1) : name, rect: box, scale: scale, yFactor: yFactor))
        let ok = change(L("Add Viewport")) { try Viewports.write($0, page: pg, viewports: list, producer: AppInfo.name) }
        reload()
        return ok
    }

    @discardableResult
    func removeViewport(_ v: Viewport, page: Int? = nil) -> Bool {
        guard let c = comments else { return false }
        let pg = page ?? currentPage
        let list = c.viewports(pg).filter { $0.id != v.id }
        let ok = change(L("Delete Viewport")) { try Viewports.write($0, page: pg, viewports: list, producer: AppInfo.name) }
        reload()
        return ok
    }

    // MARK: own columns

    func addColumn(_ col: TakeoffColumn) { updateSettings { $0.takeoffColumns.append(col) }; objectWillChange.send() }
    func removeColumn(_ id: UUID) { updateSettings { $0.takeoffColumns.removeAll { $0.id == id } }; objectWillChange.send() }

    /// The value a formula column gives for the selected measurement, or why it can't.
    func formulaValue(_ col: TakeoffColumn) -> String {
        guard let a = selected else { return "" }
        var b = a; b.takeoff = props
        let nums = Takeoff.numbers(b, columns: settings.takeoffColumns, viewports: comments?.viewports(a.page) ?? [])
        return nums[col.name].map { Measurement.number($0, digits: 2) } ?? L("can’t be worked out")
    }
}

struct MeasurementsView: View {
    @ObservedObject var model: MeasurementsModel
    @State private var multiplyX = "0"
    @State private var multiplyY = "0"
    @State private var multiplyCount = "2"
    @State private var offsetBy = "1"
    @State private var sketchW = "4"
    @State private var sketchH = "3"
    @State private var vpName = ""
    @State private var vpPaper = "1"
    @State private var vpPaperUnit = "in"
    @State private var vpReal = "10"
    @State private var vpRealUnit = "ft"
    @State private var vpY = ""
    @State private var presetName = ""
    @State private var presetSet = ""
    @State private var newColumn = ""
    @State private var newColumnKind = TakeoffColumn.Kind.text
    @State private var newFormula = ""
    @State private var countText = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            toolsRow
            HStack {
                Picker(L("Subject"), selection: $model.filterSubject) {
                    Text(L("All subjects")).tag("")
                    ForEach(model.subjects, id: \.self) { Text($0).tag($0) }
                }.frame(maxWidth: 260).onChange(of: model.filterSubject) { _, _ in model.reload() }
                Spacer()
                Button(L("Export CSV…")) { model.exportCSV() }.disabled(model.rows.isEmpty)
                Button(L("Insert Legend")) { model.insertLegend() }.disabled(model.totals.isEmpty)
            }
            Table(model.rows, selection: $model.selectedID) {
                TableColumn(L("Page")) { Text(String($0.page + 1)) }.width(36)
                TableColumn(L("Space"), value: \.space).width(min: 50, ideal: 80)
                TableColumn(L("Subject"), value: \.subject).width(min: 60, ideal: 90)
                TableColumn(L("Label"), value: \.label).width(min: 40, ideal: 60)
                TableColumn(L("Measurement"), value: \.value).width(min: 70, ideal: 100)
                TableColumn(L("Also"), value: \.extra).width(min: 60, ideal: 130)
                TableColumn(L("On the map"), value: \.map).width(min: 60, ideal: 100)
            }
            .frame(minHeight: 120, idealHeight: 180, maxHeight: 260)
            totalsView
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        Color.clear.frame(height: 0).id("top")
                        if model.selected != nil { propertiesView; actionsView }
                        countView
                        viewportsView
                        presetsView
                        columnsView
                    }.padding(.trailing, 6)
                }
                // A newly picked measurement's properties come in at the top: show them.
                .onChange(of: model.selectedID) { _, id in if id != nil { proxy.scrollTo("top", anchor: .top) } }
            }
        }
        .padding(12)
        .frame(minWidth: 560, minHeight: 520)
        .onAppear { model.reload() }
    }

    var toolsRow: some View {
        HStack(spacing: 4) {
            ForEach(CommentTool.groups.first(where: { $0.title == "Measure" })?.tools ?? [], id: \.self) { t in
                Button { model.arm(t) } label: { Image(systemName: t.symbol) }
                    .help(L(t.title))
            }
            Divider().frame(height: 16)
            Text(String(format: L("Scale %@"), model.settings.scale.ratio)).font(.caption).foregroundStyle(.secondary)
            Button(L("Calibrate…")) { model.comments?.startCalibration() }.controlSize(.small)
            Spacer()
            Text(L("Count series")).font(.caption)
            TextField("", text: Binding(get: { model.settings.countSeries }, set: { v in model.updateSettings { $0.countSeries = v } })).frame(width: 44)
            Text(L("Depth")).font(.caption)
            TextField(L("none"), text: Binding(get: { model.settings.defaultDepth.map { Measurement.number($0, digits: 2) } ?? "" },
                                                set: { v in model.updateSettings { $0.defaultDepth = Double(v.replacingOccurrences(of: ",", with: ".")) } })).frame(width: 52)
        }
    }

    var totalsView: some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(Array(model.selectionStats.enumerated()), id: \.offset) { _, s in
                let f = { (x: Double) in Measurement.number(x, digits: 2) + (s.unit == "°" ? "°" : " " + s.unit) }
                Text(String(format: L("Selected %@ (%d): total %@ · average %@ · smallest %@ · largest %@"), L(s.kind.title), s.count, f(s.total), f(s.average), f(s.minimum), f(s.maximum)))
                    .font(.callout).foregroundStyle(.blue).textSelection(.enabled)
            }
            if !model.totals.isEmpty { Text(L("Totals")).font(.headline) }
            ForEach(Array(model.totals.enumerated()), id: \.offset) { _, t in
                Text("\(t.subject) · \(L(t.kind.title)) · \(t.count) × — " + (t.kind == .count ? String(t.count) : Measurement.number(t.value, digits: 2) + (t.unit.isEmpty ? "" : t.unit == "°" ? "°" : " " + t.unit)))
                    .font(.callout).textSelection(.enabled)
            }
        }
    }

    func number(_ get: @escaping () -> Double?, _ set: @escaping (Double?) -> Void) -> Binding<String> {
        Binding(get: { get().map { Measurement.number($0, digits: 3) } ?? "" }, set: { set(Double($0.replacingOccurrences(of: ",", with: "."))) })
    }

    var propertiesView: some View {
        GroupBox(L("Selected measurement")) {
            Form {
                TextField(L("Subject"), text: $model.subject)
                TextField(L("Label"), text: $model.props.label)
                // Depth, slope and units mean nothing for a count mark or an angle.
                if ![.count, .angle].contains(model.props.kind) {
                    TextField(L("Depth or height"), text: number({ model.props.depth }, { model.props.depth = $0 }))
                    HStack {
                        TextField(L("Slope"), text: number({ model.props.slope }, { model.props.slope = $0 }))
                        Picker("", selection: $model.props.slopeUnit) { ForEach(TakeoffProps.SlopeUnit.allCases, id: \.self) { Text(L($0.rawValue.capitalized)).tag($0) } }.frame(width: 110)
                    }
                    TextField(L("Rise or drop"), text: number({ model.props.riseDrop }, { model.props.riseDrop = $0 }))
                    Picker(L("Length unit"), selection: Binding(get: { model.props.lengthUnit ?? "" }, set: { model.props.lengthUnit = $0.isEmpty ? nil : $0 })) {
                        Text(L("Scale’s unit")).tag("")
                        ForEach(TakeoffUnits.length.map(\.name), id: \.self) { Text($0).tag($0) }
                    }
                    Picker(L("Area unit"), selection: Binding(get: { model.props.areaUnit ?? "" }, set: { model.props.areaUnit = $0.isEmpty ? nil : $0 })) {
                        Text(L("Scale’s unit")).tag("")
                        ForEach(TakeoffUnits.area.map(\.name), id: \.self) { Text($0).tag($0) }
                    }
                    Picker(L("Volume unit"), selection: Binding(get: { model.props.volumeUnit ?? "" }, set: { model.props.volumeUnit = $0.isEmpty ? nil : $0 })) {
                        Text(L("Scale’s unit")).tag("")
                        ForEach(TakeoffUnits.volume.map(\.name), id: \.self) { Text($0).tag($0) }
                    }
                }
                Toggle(L("Show the value on the page"), isOn: $model.props.showCaption)
                if ![.count, .angle].contains(model.props.kind) { Toggle(L("Show segment lengths"), isOn: $model.props.showSegments) }
                if [.area, .volume, .perimeter].contains(model.props.kind) { Toggle(L("This shape is a space (room, floor, zone)"), isOn: $model.props.isSpace) }
                ForEach(model.settings.takeoffColumns) { col in
                    if col.kind == .formula {
                        LabeledContent(col.name, value: model.formulaValue(col))
                    } else if col.kind == .checkmark {
                        Toggle(col.name, isOn: Binding(get: { model.props.columns[col.name] == "1" }, set: { model.setColumn(col.name, $0 ? "1" : "") }))
                    } else if col.kind == .choice {
                        Picker(col.name, selection: Binding(get: { model.props.columns[col.name] ?? "" }, set: { model.setColumn(col.name, $0) })) {
                            Text("—").tag("")
                            ForEach(col.choices.map(\.name), id: \.self) { Text($0).tag($0) }
                        }
                    } else {
                        TextField(col.name, text: Binding(get: { model.props.columns[col.name] ?? "" }, set: { model.setColumn(col.name, $0) }))
                    }
                }
                HStack { Spacer(); Button(L("Apply")) { model.applyProps() }.keyboardShortcut(.defaultAction) }
            }
        }
    }

    var actionsView: some View {
        GroupBox(L("Takeoff")) {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text(L("Multiply"))
                    TextField("X", text: $multiplyX).frame(width: 50); TextField("Y", text: $multiplyY).frame(width: 50)
                    Text("×"); TextField("", text: $multiplyCount).frame(width: 36)
                    Button(L("Make Copies")) { model.multiply(dx: Double(multiplyX) ?? 0, dy: Double(multiplyY) ?? 0, count: Int(multiplyCount) ?? 0) }
                }
                HStack {
                    Text(L("Offset by")); TextField("", text: $offsetBy).frame(width: 50)
                    Button(L("Make Offset Shape")) { model.offset(by: Double(offsetBy) ?? 0) }
                    Button(L("Cut Out Other Selected Shapes")) { model.cutOut(holes: model.comments?.selected.map(\.id) ?? []) }
                }
            }
        }
    }

    var countView: some View {
        GroupBox(L("Count")) {
            HStack {
                TextField(L("Word or phrase on the pages"), text: $countText).frame(width: 200)
                Button(L("Count Every Match")) { if model.comments?.countMatches(countText) ?? 0 == 0 { NSSound.beep() } }.disabled(countText.isEmpty)
                Spacer()
                Button(String(format: L("Renumber Series %@"), model.settings.countSeries)) { model.comments?.renumber(series: model.settings.countSeries) }
            }
        }
    }

    var viewportsView: some View {
        GroupBox(String(format: L("Viewports on page %d"), model.currentPage + 1)) {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(model.pageViewports) { v in
                    HStack {
                        Text(v.name.isEmpty ? L("Viewport") : v.name).bold()
                        Text(v.geo != nil ? L("map") + (v.geo!.system.isEmpty ? "" : " (\(v.geo!.system))") : v.scale.ratio + (v.yFactor != nil ? " · " + L("separate Y scale") : ""))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button(L("Delete")) { model.removeViewport(v) }.controlSize(.small)
                    }
                }
                if model.pageViewports.isEmpty { Text(L("No scaled areas on this page. Measurements use the scale above.")).font(.caption).foregroundStyle(.secondary) }
                HStack {
                    TextField(L("Name"), text: $vpName).frame(width: 110)
                    TextField("", text: $vpPaper).frame(width: 40)
                    Picker("", selection: $vpPaperUnit) { ForEach(Measurement.units.map(\.name), id: \.self) { Text($0).tag($0) } }.frame(width: 70)
                    Text("=")
                    TextField("", text: $vpReal).frame(width: 50)
                    Picker("", selection: $vpRealUnit) { ForEach(Measurement.units.map(\.name), id: \.self) { Text($0).tag($0) } }.frame(width: 70)
                    TextField(L("Y factor"), text: $vpY).frame(width: 60).help(L("A different real distance per paper point up and down, for drawings stretched in one direction."))
                    Button(L("Add")) {
                        let s = Measurement.scale(paper: Double(vpPaper) ?? 1, paperUnit: vpPaperUnit, real: Double(vpReal) ?? 1, realUnit: vpRealUnit, precision: model.settings.scale.precision)
                        model.addViewport(name: vpName, scale: s, yFactor: Double(vpY))
                    }
                }
                Text(L("The new area is the selected rectangle, or the whole page.")).font(.caption).foregroundStyle(.secondary)
                HStack {
                    Text(L("Sketch to scale")); TextField(L("Width"), text: $sketchW).frame(width: 50); Text("×"); TextField(L("Height"), text: $sketchH).frame(width: 50)
                    Button(L("Draw Rectangle")) { model.sketchRectangle(width: Double(sketchW) ?? 0, height: Double(sketchH) ?? 0) }
                }
            }
        }
    }

    var presetsView: some View {
        GroupBox(L("Saved measuring tools")) {
            VStack(alignment: .leading, spacing: 6) {
                let groups = Dictionary(grouping: model.settings.takeoffPresets, by: \.set)
                ForEach(groups.keys.sorted(), id: \.self) { set in
                    if !set.isEmpty { Text(set).font(.subheadline).bold() }
                    ForEach(groups[set] ?? []) { p in
                        HStack {
                            Image(systemName: p.tool.symbol)
                            Text(p.name)
                            Spacer()
                            Button(L("Use")) { model.usePreset(p.id) }.controlSize(.small)
                            Button(L("Delete")) { model.deletePreset(p.id) }.controlSize(.small)
                        }
                    }
                }
                if model.selected != nil {
                    HStack {
                        TextField(L("Name"), text: $presetName).frame(width: 140)
                        TextField(L("Set"), text: $presetSet).frame(width: 110)
                        Button(L("Save Selected as Tool")) { model.savePreset(name: presetName.isEmpty ? model.subject : presetName, set: presetSet); presetName = "" }
                    }
                }
            }
        }
    }

    var columnsView: some View {
        GroupBox(L("Own columns")) {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(model.settings.takeoffColumns) { c in
                    HStack {
                        Text(c.name).bold(); Text(L(c.kind.rawValue.capitalized)).foregroundStyle(.secondary)
                        if c.kind == .formula { Text(c.formula).font(.caption.monospaced()) }
                        Spacer()
                        Button(L("Delete")) { model.removeColumn(c.id) }.controlSize(.small)
                    }
                }
                HStack {
                    TextField(L("Column name"), text: $newColumn).frame(width: 130)
                    Picker("", selection: $newColumnKind) { ForEach(TakeoffColumn.Kind.allCases, id: \.self) { Text(L($0.rawValue.capitalized)).tag($0) } }.frame(width: 110)
                    if newColumnKind == .formula { TextField(L("e.g. [Area] * [Price]"), text: $newFormula) }
                    Button(L("Add")) {
                        guard !newColumn.isEmpty else { return }
                        model.addColumn(TakeoffColumn(name: newColumn, kind: newColumnKind, formula: newFormula)); newColumn = ""; newFormula = ""
                    }
                }
                Text(L("Formulas use + − × ÷ ^, brackets, round, min, max, abs and other columns in [brackets]: [Length], [Area], [Volume], [Depth], [Count]."))
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

extension DocumentWindowController {
    var measurementsModel: MeasurementsModel {
        let k = ObjectIdentifier(self)
        if let m = MeasurementsModel.models[k] { return m }
        let m = MeasurementsModel(self)
        MeasurementsModel.models[k] = m
        comments.measurements = m
        return m
    }

    @objc func showMeasurements(_ s: Any?) {
        let m = measurementsModel
        m.reload()
        if let a = comments.selected.first(where: { $0.takeoff != nil || Takeoff.defaultProps($0) != nil }) { m.selectedID = a.id }
        DocumentPanel.show("measurements", for: self, title: L("Measurements"), size: NSSize(width: 720, height: 680)) { MeasurementsView(model: m) }
    }
}

extension MeasurementsModel {
    static var models: [ObjectIdentifier: MeasurementsModel] = [:]
}
