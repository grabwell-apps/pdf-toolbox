import AppKit
import SwiftUI
import PDFKit
import PDFToolboxCore

/// Document Properties (T-A1.76, T-A11.1–T-A11.24, T-A12.12): what the document is, what it says about itself,
/// how it opens, its protection, fonts and scripts. Edits are applied together with one undo step, as an
/// incremental update so pages and signatures stay byte for byte.
final class PropertiesModel: ObservableObject {
    enum Tab: String, CaseIterable { case description, custom, initialView, security, fonts, scripts, xmp, advanced }

    weak var doc: PDFFileDocument?
    @Published var tab = Tab.description
    @Published var metadata = DocumentMetadata()
    @Published var viewer = ViewerSettings()
    @Published var scripts = DocumentScripts()
    @Published var xmpText = ""
    @Published var xmpEdited = false
    @Published var deleteAll = false
    @Published private(set) var analysis: DocumentAnalysis?
    @Published private(set) var space: SpaceUsage?
    @Published private(set) var stats: TextStatistics?
    @Published var error = ""
    @Published private(set) var otherOpenAction = false
    /// The current page: number, boxes that are set, rotation (T-A11.4).
    @Published private(set) var pageInfo: (index: Int, boxes: [(String, [Double])], rotation: Int)?
    private var original: (DocumentMetadata, ViewerSettings, DocumentScripts)?
    var pageCount: Int { analysis?.pageCount ?? 0 }

    init(doc: PDFFileDocument) { self.doc = doc; reload() }

    func reload() {
        guard let d = doc, let f = try? d.pdfFile() else { return }
        metadata = DocumentMetadata.read(f)
        viewer = ViewerSettings.read(f)
        scripts = DocumentScripts.read(f)
        xmpText = metadata.xmp ?? ""
        xmpEdited = false
        deleteAll = false
        otherOpenAction = ViewerSettings.hasOtherOpenAction(f)
        analysis = DocumentAnalysis.analyse(f)
        let cur = min(max(0, d.viewer?.currentPageIndex ?? 0), max(0, f.pageCount - 1))
        if f.pageCount > 0 {
            let boxes = ["MediaBox", "CropBox", "BleedBox", "TrimBox", "ArtBox"].compactMap { n in f.box(n, page: cur).map { (n, $0) } }
            pageInfo = (cur, boxes, f.rotation(cur))
        }
        original = (metadata, viewer, scripts)
        space = nil; stats = nil; error = ""
    }

    var hasChanges: Bool {
        guard let o = original else { return false }
        return metadata != o.0 || viewer != o.1 || scripts != o.2 || xmpEdited || deleteAll
    }

    func computeSpace() { guard let f = try? doc?.pdfFile() else { return }; space = DocumentAnalysis.spaceUsage(f) }

    /// Word counts come from the text macOS reads; done off the main thread for long documents.
    func computeStats() {
        guard let data = doc?.currentData else { return }
        let pw = doc?.password
        DispatchQueue.global(qos: .userInitiated).async {
            let s = TextStatistics.count(PDFTextReader.pages(data, password: pw))
            DispatchQueue.main.async { self.stats = s }
        }
    }

    @discardableResult
    func apply() -> Bool {
        guard let d = doc, let o = original else { return false }
        var ch = DocumentChanges()
        if deleteAll { ch.deleteAllMetadata = true }
        else if metadata != o.0 { ch.metadata = metadata }
        if viewer != o.1 { ch.viewer = viewer }
        if scripts != o.2 { ch.scripts = scripts }
        if xmpEdited, !deleteAll { ch.rawXMP = xmpText }
        guard !ch.isEmpty else { return true }
        let ok = d.changeDocument(L("Change Document Properties")) { f in
            try DocumentEditor.apply(ch, to: f, name: d.displayName, producer: AppInfo.producer)
        }
        if ok { reload() }
        return ok
    }
}

final class PropertiesWindowController: NSWindowController, NSWindowDelegate {
    static var open: [ObjectIdentifier: PropertiesWindowController] = [:]
    let model: PropertiesModel
    let key: ObjectIdentifier

    init(owner: DocumentWindowController, doc: PDFFileDocument) {
        model = PropertiesModel(doc: doc)
        key = ObjectIdentifier(owner)
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 640, height: 560), styleMask: [.titled, .closable, .resizable, .miniaturizable],
                         backing: .buffered, defer: true)
        w.title = String(format: L("%@ — Properties"), doc.displayName)
        w.contentMinSize = NSSize(width: 560, height: 460)
        w.contentViewController = NSHostingController(rootView: PropertiesView(model: model))
        w.setContentSize(NSSize(width: 640, height: 560))
        w.setFrameAutosaveName("DocumentProperties")
        super.init(window: w)
        w.delegate = self
    }
    required init?(coder: NSCoder) { fatalError() }
    func reload() { model.reload() }
    func windowWillClose(_ n: Notification) { Self.open[key] = nil }
}

extension DocumentWindowController {
    var propertiesWindow: PropertiesWindowController? { PropertiesWindowController.open[ObjectIdentifier(self)] }

    @objc func showProperties(_ s: Any?) { showProperties(s, tab: nil) }

    func showProperties(_ s: Any?, tab: PropertiesModel.Tab?) {
        guard let d = pdfDoc, d.pdf != nil else { return }
        let pw = propertiesWindow ?? {
            let c = PropertiesWindowController(owner: self, doc: d)
            PropertiesWindowController.open[ObjectIdentifier(self)] = c
            return c
        }()
        if let t = tab { pw.model.tab = t }
        if !AppModel.shared.isSelfTest {
            if pw.window?.isVisible != true, let me = window { pw.window?.setFrameTopLeftPoint(NSPoint(x: me.frame.maxX - 660, y: me.frame.maxY - 60)) }
            pw.showWindow(nil)
        }
    }
}

struct PropertiesView: View {
    @ObservedObject var model: PropertiesModel

    var body: some View {
        VStack(spacing: 0) {
            TabView(selection: $model.tab) {
                DescriptionTab(model: model).tabItem { Text(L("Description")) }.tag(PropertiesModel.Tab.description)
                CustomTab(model: model).tabItem { Text(L("Custom")) }.tag(PropertiesModel.Tab.custom)
                InitialViewTab(model: model).tabItem { Text(L("Initial View")) }.tag(PropertiesModel.Tab.initialView)
                SecurityTab(model: model).tabItem { Text(L("Security")) }.tag(PropertiesModel.Tab.security)
                FontsTab(model: model).tabItem { Text(L("Fonts")) }.tag(PropertiesModel.Tab.fonts)
                ScriptsTab(model: model).tabItem { Text(L("Scripts")) }.tag(PropertiesModel.Tab.scripts)
                XMPTab(model: model).tabItem { Text(L("XMP")) }.tag(PropertiesModel.Tab.xmp)
                AdvancedTab(model: model).tabItem { Text(L("Advanced")) }.tag(PropertiesModel.Tab.advanced)
            }
            .padding([.horizontal, .top], 12)
            HStack {
                if !model.error.isEmpty { Text(model.error).foregroundColor(.red).font(.callout) }
                Spacer()
                Button(L("Revert")) { model.reload() }.disabled(!model.hasChanges)
                Button(L("Apply")) { model.apply() }.keyboardShortcut(.defaultAction).disabled(!model.hasChanges)
            }.padding(12)
        }
    }
}

// MARK: tabs

struct DescriptionTab: View {
    @ObservedObject var model: PropertiesModel
    @State private var newKeyword = ""
    @State private var selectedKeyword: Int?

    var body: some View {
        Form {
            if let a = model.analysis {
                Section(L("File")) {
                    if let u = model.doc?.fileURL {
                        LabeledContent(L("Location")) {
                            HStack {
                                Text(u.deletingLastPathComponent().path).lineLimit(1).truncationMode(.middle)
                                Button(L("Show in Finder")) { AppModel.shared.gateway.reveal([u]) }.controlSize(.small)
                            }
                        }
                    }
                    LabeledContent(L("Size"), value: ByteCountFormatter.string(fromByteCount: Int64(a.fileSize), countStyle: .file))
                    LabeledContent(L("Pages"), value: "\(a.pageCount)")
                    if let s = a.firstPageSize {
                        LabeledContent(L("Page size"), value: PageSizeText.describe(s.0, s.1) + (a.mixedPageSizes ? " " + L("(sizes vary)") : ""))
                    }
                    LabeledContent(L("PDF version"), value: a.version + (a.pdfa.map { " · " + $0 } ?? "") + (a.pdfx.map { " · " + $0 } ?? ""))
                    LabeledContent(L("Fast web view"), value: a.linearized ? L("Yes") : L("No"))
                }
            }
            if let p = model.pageInfo {
                Section(String(format: L("Page %d"), p.index + 1)) {
                    ForEach(p.boxes, id: \.0) { b in
                        LabeledContent(boxName(b.0), value: String(format: "%.1f × %.1f mm  (%@)", (b.1[2] - b.1[0]) * mmPerPoint, (b.1[3] - b.1[1]) * mmPerPoint,
                                                                  b.1.map { PDFSerializer.number($0) }.joined(separator: " ")))
                    }
                    LabeledContent(L("Rotation"), value: "\(p.rotation)°")
                }
            }
            Section(L("Description")) {
                TextField(L("Title"), text: $model.metadata.title)
                TextField(L("Author"), text: $model.metadata.author).help(L("Separate several authors with semicolons."))
                TextField(L("Subject"), text: $model.metadata.subject)
                VStack(alignment: .leading, spacing: 4) {
                    Text(L("Keywords"))
                    ForEach(model.metadata.keywords.indices, id: \.self) { i in
                        HStack {
                            TextField("", text: Binding(get: { i < model.metadata.keywords.count ? model.metadata.keywords[i] : "" },
                                                        set: { if i < model.metadata.keywords.count { model.metadata.keywords[i] = $0 } }))
                            Button { model.metadata.keywords.remove(at: i) } label: { Image(systemName: "minus.circle") }.buttonStyle(.borderless)
                        }
                    }
                    HStack {
                        TextField(L("New keyword"), text: $newKeyword).onSubmit(addKeyword)
                        Button(L("Add"), action: addKeyword).disabled(newKeyword.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                    if !model.metadata.duplicateKeywords.isEmpty {
                        Text(String(format: L("Listed more than once: %@"), model.metadata.duplicateKeywords.joined(separator: ", "))).font(.caption).foregroundColor(.orange)
                    }
                }
                TextField(L("Creator (app that made the original)"), text: $model.metadata.creator)
                TextField(L("Producer (app that made the PDF)"), text: $model.metadata.producer)
                OptionalDate(label: L("Created"), date: $model.metadata.created)
                OptionalDate(label: L("Modified"), date: $model.metadata.modified)
                Toggle(L("Claims PDF/UA (accessible PDF): only a claim in the metadata, not a check"), isOn: $model.metadata.claimsPDFUA)
                Picker(L("Trapped"), selection: $model.metadata.trapped) {
                    Text(L("Not set")).tag(DocumentMetadata.Trapped.notSet)
                    Text(L("Yes")).tag(DocumentMetadata.Trapped.yes)
                    Text(L("No")).tag(DocumentMetadata.Trapped.no)
                    Text(L("Unknown")).tag(DocumentMetadata.Trapped.unknown)
                }
                TextField(L("Base address for relative web links"), text: $model.viewer.baseURL)
            }
            Section {
                Toggle(L("Delete all metadata when applying (document information and XMP)"), isOn: $model.deleteAll)
            }
        }.formStyle(.grouped)
    }

    func boxName(_ n: String) -> String {
        switch n { case "MediaBox": return L("Media box"); case "CropBox": return L("Crop box"); case "BleedBox": return L("Bleed box")
        case "TrimBox": return L("Trim box"); default: return L("Art box") }
    }

    func addKeyword() {
        let k = newKeyword.trimmingCharacters(in: .whitespaces)
        guard !k.isEmpty else { return }
        model.metadata.keywords += DocumentMetadata.splitKeywords(k)
        newKeyword = ""
    }
}

enum PageSizeText {
    static func describe(_ w: Double, _ h: Double) -> String {
        let name = PaperSize.all.first { abs($0.width - min(w, h)) < 2 && abs($0.height - max(w, h)) < 2 }?.name
        let mm = String(format: "%.0f × %.0f mm", w * mmPerPoint, h * mmPerPoint)
        return name.map { "\($0) (\(mm))" } ?? mm
    }
}

struct OptionalDate: View {
    let label: String
    @Binding var date: Date?
    var body: some View {
        HStack {
            Toggle(label, isOn: Binding(get: { date != nil }, set: { date = $0 ? (date ?? Date()) : nil }))
            if date != nil {
                DatePicker("", selection: Binding(get: { date ?? Date() }, set: { date = $0 })).labelsHidden()
            }
        }
    }
}

struct CustomTab: View {
    @ObservedObject var model: PropertiesModel
    @State private var name = ""
    @State private var value = ""
    var body: some View {
        VStack(alignment: .leading) {
            Text(L("Your own properties, stored in the document information.")).font(.callout).foregroundColor(.secondary)
            List {
                ForEach($model.metadata.custom) { $p in
                    HStack {
                        TextField(L("Name"), text: $p.name).frame(width: 160)
                        TextField(L("Value"), text: $p.value)
                        Button { model.metadata.custom.removeAll { $0.id == p.id } } label: { Image(systemName: "minus.circle") }.buttonStyle(.borderless)
                    }
                }
            }.frame(minHeight: 180)
            HStack {
                TextField(L("Name"), text: $name).frame(width: 160)
                TextField(L("Value"), text: $value)
                Button(L("Add")) {
                    let n = name.replacingOccurrences(of: " ", with: "")
                    let standard: Set<String> = ["title", "author", "subject", "keywords", "creator", "producer", "creationdate", "moddate", "trapped"]
                    guard !standard.contains(n.lowercased()) else { model.error = String(format: L("“%@” is a standard property: use the Description tab."), n); return }
                    guard !n.isEmpty, !model.metadata.custom.contains(where: { $0.name == n }) else { model.error = L("Choose a new name without spaces."); return }
                    model.metadata.custom.append(.init(name: n, value: value)); name = ""; value = ""; model.error = ""
                }
                Button(L("Remove All")) { model.metadata.custom = [] }.disabled(model.metadata.custom.isEmpty)
            }
        }
    }
}

struct InitialViewTab: View {
    @ObservedObject var model: PropertiesModel
    var body: some View {
        Form {
            Section(L("Layout and magnification")) {
                Picker(L("Navigation"), selection: $model.viewer.pane) { ForEach(ViewerSettings.Pane.allCases, id: \.self) { Text($0.title).tag($0) } }
                if model.viewer.pane == .fullScreen {
                    Picker(L("After full screen"), selection: $model.viewer.paneAfterFullScreen) {
                        ForEach(ViewerSettings.Pane.allCases.filter { $0 != .fullScreen }, id: \.self) { Text($0.title).tag($0) }
                    }
                }
                Picker(L("Page layout"), selection: $model.viewer.layout) { ForEach(ViewerSettings.Layout.allCases, id: \.self) { Text($0.title).tag($0) } }
                Picker(L("Magnification"), selection: zoomChoice) {
                    ForEach(ViewerSettings.Zoom.choices, id: \.title) { Text($0.title).tag($0.title) }
                    Text(L("Percentage")).tag("%")
                }
                if case .percent = model.viewer.zoom {
                    TextField(L("Percent"), value: Binding(get: { if case .percent(let p) = model.viewer.zoom { return p }; return 100 },
                                                          set: { model.viewer.zoom = .percent(max(1, min(6400, $0))) }), format: .number)
                }
                HStack {
                    Toggle(L("Open to page"), isOn: Binding(get: { model.viewer.openPage != nil }, set: { model.viewer.openPage = $0 ? 0 : nil }))
                    if model.viewer.openPage != nil {
                        Stepper(value: Binding(get: { (model.viewer.openPage ?? 0) + 1 }, set: { model.viewer.openPage = max(0, min(model.pageCount - 1, $0 - 1)) }),
                                in: 1...max(1, model.pageCount)) { Text("\((model.viewer.openPage ?? 0) + 1)") }
                    }
                }
                if model.otherOpenAction && model.viewer.openPage != nil {
                    Text(L("The document runs another action when it opens; choosing a page replaces it.")).font(.caption).foregroundColor(.orange)
                }
            }
            Section(L("Window")) {
                Toggle(L("Resize the window to the first page"), isOn: $model.viewer.fitWindow)
                Toggle(L("Centre the window on the screen"), isOn: $model.viewer.centerWindow)
                Toggle(L("Show the document title instead of the file name"), isOn: $model.viewer.showTitle)
                Toggle(L("Hide the menu bar"), isOn: $model.viewer.hideMenuBar)
                Toggle(L("Hide the toolbar"), isOn: $model.viewer.hideToolbar)
                Toggle(L("Hide window controls"), isOn: $model.viewer.hideWindowControls)
            }
            Section(L("Reading")) {
                Picker(L("Binding"), selection: $model.viewer.rightToLeft) { Text(L("Left to right")).tag(false); Text(L("Right to left")).tag(true) }.pickerStyle(.segmented)
                TextField(L("Language (for example en-GB, ur-PK)"), text: $model.viewer.language)
            }
            Section(L("Printing")) {
                Toggle(L("Print at actual size (no scaling)"), isOn: $model.viewer.printScalingNone)
                Picker(L("Two-sided"), selection: $model.viewer.duplex) {
                    Text(L("Printer default")).tag(ViewerSettings.Duplex.viewerDefault)
                    Text(L("One-sided")).tag(ViewerSettings.Duplex.simplex)
                    Text(L("Flip on long edge")).tag(ViewerSettings.Duplex.longEdge)
                    Text(L("Flip on short edge")).tag(ViewerSettings.Duplex.shortEdge)
                }
                Toggle(L("Choose paper by PDF page size"), isOn: $model.viewer.paperByPageSize)
                TextField(L("Pages to print (for example 1-3, 5)"), text: Binding(get: { rangesText }, set: { setRanges($0) }))
                Stepper(String(format: L("Copies: %d"), model.viewer.copies ?? 1), value: Binding(get: { model.viewer.copies ?? 1 }, set: { model.viewer.copies = $0 <= 1 ? nil : $0 }), in: 1...5)
                Picker(L("Print area"), selection: $model.viewer.printArea) { ForEach(ViewerSettings.Box.allCases, id: \.self) { Text(boxTitle($0)).tag($0) } }
                Picker(L("View area"), selection: $model.viewer.viewArea) { ForEach(ViewerSettings.Box.allCases, id: \.self) { Text(boxTitle($0)).tag($0) } }
            }
        }.formStyle(.grouped)
    }

    func boxTitle(_ b: ViewerSettings.Box) -> String {
        switch b {
        case .viewerDefault: return L("Default"); case .media: return L("Media box"); case .crop: return L("Crop box")
        case .bleed: return L("Bleed box"); case .trim: return L("Trim box"); case .art: return L("Art box")
        }
    }

    var zoomChoice: Binding<String> {
        Binding(get: { if case .percent = model.viewer.zoom { return "%" }; return model.viewer.zoom.title },
                set: { t in model.viewer.zoom = t == "%" ? .percent(100) : (ViewerSettings.Zoom.choices.first { $0.title == t } ?? .viewerDefault) })
    }
    var rangesText: String {
        model.viewer.printRanges.map { $0.lowerBound == $0.upperBound ? "\($0.lowerBound + 1)" : "\($0.lowerBound + 1)-\($0.upperBound + 1)" }.joined(separator: ", ")
    }
    func setRanges(_ t: String) {
        guard let pages = try? PageRange.parse(t, pageCount: max(1, model.pageCount)) else { return }
        var ranges: [ClosedRange<Int>] = []
        for p in Set(pages.pages).sorted() {
            if let last = ranges.last, last.upperBound + 1 == p { ranges[ranges.count - 1] = last.lowerBound...p } else { ranges.append(p...p) }
        }
        model.viewer.printRanges = ranges
    }
}

struct SecurityTab: View {
    @ObservedObject var model: PropertiesModel
    var body: some View {
        Form {
            if let a = model.analysis {
                Section(L("Protection")) {
                    LabeledContent(L("Encrypted"), value: a.protection.access == .notProtected ? L("No") : L("Yes"))
                    if a.protection.access != .notProtected {
                        LabeledContent(L("Method"), value: (a.protection.level?.title ?? "") + " · " + (a.protection.method ?? ""))
                        LabeledContent(L("Password to open"), value: a.protection.hasOpenPassword ? L("Yes") : L("No"))
                        LabeledContent(L("Permissions password"), value: a.protection.hasPermissionsPassword ? L("Yes") : L("No"))
                        LabeledContent(L("Status"), value: a.protection.access == .owner ? L("Unlocked with the permissions password") : L("Unlocked with the password to open"))
                    }
                }
                Section(L("Allowed")) {
                    let p = a.protection.access == .owner ? PDFPermissions.all : a.protection.permissions
                    LabeledContent(L("Printing"), value: p.printing.title)
                    LabeledContent(L("Changes"), value: p.changes.title)
                    LabeledContent(L("Copying content"), value: p.copying ? L("Allowed") : L("Not allowed"))
                    LabeledContent(L("Content for accessibility"), value: p.accessibility ? L("Allowed") : L("Not allowed"))
                    if a.protection.access == .notProtected || a.restrictions.isEmpty {
                        Text(L("All permissions allowed")).foregroundColor(.secondary)
                    }
                }
                Section {
                    HStack {
                        Button(a.protection.access == .notProtected ? L("Protect with Password…") : L("Change Protection…")) { run(#selector(DocumentWindowController.changeProtection(_:))) }
                        if a.protection.access != .notProtected { Button(L("Remove Protection…")) { run(#selector(DocumentWindowController.removeProtection(_:))) } }
                    }
                }
            }
        }.formStyle(.grouped)
    }
    func run(_ sel: Selector) {
        guard let wc = model.doc?.windowControllers.first as? DocumentWindowController else { return }
        wc.window?.makeKeyAndOrderFront(nil)
        wc.perform(sel, with: nil)
    }
}

struct FontsTab: View {
    @ObservedObject var model: PropertiesModel
    var body: some View {
        let fonts = model.analysis?.fonts ?? []
        VStack(alignment: .leading) {
            Table(fonts) {
                TableColumn(L("Font")) { f in Text(f.name) }
                TableColumn(L("Type")) { f in Text(f.type) }.width(110)
                TableColumn(L("Embedded")) { f in Text(f.embedded ? (f.subset ? L("Subset") : L("Yes")) : L("No")).foregroundColor(f.embedded ? .primary : .orange) }.width(80)
                TableColumn(L("Encoding")) { f in Text(f.encoding) }.width(110)
                TableColumn(L("Pages")) { f in Text(f.pages.prefix(8).map { "\($0 + 1)" }.joined(separator: ", ") + (f.pages.count > 8 ? "…" : "")) }
            }
            Text(fonts.isEmpty ? L("No fonts are used (the pages may be pictures).")
                               : String(format: L("%d fonts, %d not embedded. Fonts that aren’t embedded may look different on other computers."), fonts.count, fonts.filter { !$0.embedded }.count))
                .font(.caption).foregroundColor(.secondary)
        }
    }
}

struct ScriptsTab: View {
    @ObservedObject var model: PropertiesModel
    @State private var selected: UUID?
    var body: some View {
        VStack(alignment: .leading) {
            Text(L("Scripts never run in this app; they are kept for apps that run them. Edit them only if you know what they do."))
                .font(.caption).foregroundColor(.secondary)
            HSplitView {
                VStack {
                    List(selection: $selected) {
                        ForEach(model.scripts.scripts) { s in Text(s.name.isEmpty ? L("(no name)") : s.name).tag(s.id) }
                    }
                    HStack {
                        Button { model.scripts.scripts.append(.init(name: "Script\(model.scripts.scripts.count + 1)", code: "")); selected = model.scripts.scripts.last?.id } label: { Image(systemName: "plus") }
                        Button { model.scripts.scripts.removeAll { $0.id == selected }; selected = nil } label: { Image(systemName: "minus") }.disabled(selected == nil)
                    }.buttonStyle(.borderless)
                }.frame(minWidth: 140, maxWidth: 200)
                VStack(alignment: .leading) {
                    if let i = model.scripts.scripts.firstIndex(where: { $0.id == selected }) {
                        TextField(L("Name"), text: $model.scripts.scripts[i].name)
                        TextEditor(text: $model.scripts.scripts[i].code).font(.system(.body, design: .monospaced))
                    } else {
                        Text(L("Document scripts run when the document opens, in apps that run scripts.")).foregroundColor(.secondary)
                        Spacer()
                    }
                }.padding(.leading, 6)
            }.frame(minHeight: 160)
            DisclosureGroup(L("Document actions")) {
                ForEach(DocumentScripts.Event.allCases, id: \.self) { e in
                    VStack(alignment: .leading) {
                        Text(e.title).font(.caption)
                        TextField(L("No script"), text: Binding(get: { model.scripts.actions[e] ?? "" },
                                                               set: { model.scripts.actions[e] = $0.isEmpty ? nil : $0 }), axis: .vertical)
                            .font(.system(.body, design: .monospaced)).lineLimit(1...4)
                    }
                }
            }
        }
    }
}

struct XMPTab: View {
    @ObservedObject var model: PropertiesModel
    var body: some View {
        VStack(alignment: .leading) {
            let props = XMP.read(model.xmpText).properties
            if !props.isEmpty {
                Table(props.map { XMPRow(name: $0.name, value: $0.value) }) {
                    TableColumn(L("Property")) { r in Text(r.name).font(.system(.body, design: .monospaced)) }.width(180)
                    TableColumn(L("Value")) { r in Text(r.value).lineLimit(2) }
                }.frame(minHeight: 120, maxHeight: 200)
            }
            Text(L("XMP metadata (as stored)")).font(.caption).foregroundColor(.secondary)
            TextEditor(text: Binding(get: { model.xmpText }, set: { model.xmpText = $0; model.xmpEdited = true }))
                .font(.system(.caption, design: .monospaced))
            HStack {
                Text(model.xmpEdited ? L("Edited: Apply replaces the XMP with this text.") : L("Description fields are kept in step with XMP when you apply them."))
                    .font(.caption).foregroundColor(model.xmpEdited ? .orange : .secondary)
                Spacer()
                Button(L("Delete XMP…")) {
                    if AppModel.shared.gateway.alert(L("Delete the XMP metadata?"), L("Apps that read XMP won’t see the title, author or other details. The document information stays."),
                                                     buttons: [L("Delete"), L("Cancel")], style: .warning) == 0 {
                        model.xmpText = ""; model.xmpEdited = true
                    }
                }.disabled(model.xmpText.isEmpty)
            }
        }
    }
}
struct XMPRow: Identifiable { let id = UUID(); let name: String; let value: String }

struct AdvancedTab: View {
    @ObservedObject var model: PropertiesModel
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let a = model.analysis {
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(a.sections(fileName: model.doc?.fileURL?.lastPathComponent).filter { $0.title != "Fonts" }, id: \.title) { s in
                            VStack(alignment: .leading, spacing: 2) {
                                Text(s.title).font(.headline)
                                ForEach(Array(s.rows.enumerated()), id: \.offset) { _, r in
                                    HStack(alignment: .top) {
                                        if !r.0.isEmpty { Text(r.0).foregroundColor(.secondary).frame(width: 150, alignment: .leading) } else { Text("•") }
                                        Text(r.1).textSelection(.enabled)
                                    }.font(.callout)
                                }
                            }
                        }
                        if let st = model.stats {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(L("Text")).font(.headline)
                                Text(String(format: L("%d words, %d characters (%d without spaces), %d lines; %d of %d pages have text."),
                                            st.words, st.characters, st.charactersWithoutSpaces, st.lines, st.pagesWithText, a.pageCount)).font(.callout)
                            }
                        }
                        if let sp = model.space {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(L("Space usage")).font(.headline)
                                ForEach(sp.rows, id: \.category) { r in
                                    HStack {
                                        Text(r.category).frame(width: 150, alignment: .leading).foregroundColor(.secondary)
                                        Text(ByteCountFormatter.string(fromByteCount: Int64(r.bytes), countStyle: .file)).frame(width: 80, alignment: .trailing)
                                        Text(String(format: "%.1f%%", Double(r.bytes) / Double(max(1, sp.total)) * 100)).frame(width: 60, alignment: .trailing)
                                        Text(String(format: L("%d objects"), r.count)).foregroundColor(.secondary)
                                    }.font(.callout)
                                }
                            }
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }
                HStack {
                    Button(L("Count Words")) { model.computeStats() }.disabled(model.stats != nil)
                    Button(L("Audit Space Usage")) { model.computeSpace() }.disabled(model.space != nil)
                    Spacer()
                    Button(L("Copy Report")) { AppModel.shared.gateway.copy(string: a.reportText(fileName: model.doc?.fileURL?.lastPathComponent)) }
                    Button(L("Save Report…")) {
                        let name = (model.doc?.fileURL?.deletingPathExtension().lastPathComponent ?? "Document") + " " + L("report") + ".txt"
                        if let u = AppModel.shared.gateway.saveLocation(suggestedName: name, types: [.plainText]) {
                            try? a.reportText(fileName: model.doc?.fileURL?.lastPathComponent).write(to: u, atomically: true, encoding: .utf8)
                        }
                    }
                }
            }
        }
    }
}
