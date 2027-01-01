import AppKit
import SwiftUI
import UniformTypeIdentifiers
import PDFToolboxCore

/// One file in a multi-file list (T-A2.8).
final class FileListItem: ObservableObject, Identifiable {
    let id = UUID()
    let url: URL
    let file: PDFFile
    @Published var range = ""
    @Published var pace = 1
    @Published var reverse = false
    init(url: URL, file: PDFFile) { self.url = url; self.file = file }
    var name: String { url.lastPathComponent }
    var pageCount: Int { file.pageCount }
    var size: Int64 { Int64(file.bytes.count) }
    var title: String { file.info?["Title"]?.textValue ?? "" }
    var modified: Date { (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast }
    var created: Date { (try? url.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? .distantPast }
    var isProtected: Bool { file.security != nil }
    func pages() throws -> [Int] {
        let t = range.trimmingCharacters(in: .whitespaces)
        return t.isEmpty ? Array(0..<pageCount) : try PageSelection.evaluate(t, pageCount: pageCount)
    }
}

/// The Merge tool (T-A2.8–T-A2.23, T-A8.194, T-A8.195).
final class MergeModel: ObservableObject {
    enum Mode: String, CaseIterable { case merge, alternate, insertRepeatedly }
    enum SortKey: String, CaseIterable { case name, modified, created, title }
    @Published var items: [FileListItem] = []
    @Published var mode = Mode.merge
    @Published var options = MergeOptions()
    @Published var every = 1
    @Published var insertAtEnd = true
    @Published var status = ""
    @Published var selection = Set<UUID>()
    var gateway: SystemGateway { AppModel.shared.gateway }

    /// Adds files (PDFs; protected ones ask for their password). Returns how many were added.
    @discardableResult
    func add(_ urls: [URL]) -> Int {
        var n = 0
        for u in urls where !items.contains(where: { $0.url == u }) {
            if let f = InputOpener.open(u) { items.append(FileListItem(url: u, file: f)); n += 1 }
        }
        status = String(format: L("%d files, %d pages"), items.count, items.reduce(0) { $0 + $1.pageCount })
        return n
    }

    func addFolder(_ dir: URL, subfolders: Bool) {
        add(FolderSearchModel.pdfs(in: dir, subfolders: subfolders).sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending })
    }

    /// Every open document that has a file, in opening order (T-A2.10).
    func addOpenDocuments() {
        add(NSDocumentController.shared.documents.compactMap { ($0 as? PDFFileDocument)?.fileURL })
    }

    func sort(by key: SortKey, ascending: Bool) {
        items.sort { a, b in
            let r: Bool
            switch key {
            case .name: r = a.name.localizedStandardCompare(b.name) == .orderedAscending
            case .modified: r = a.modified < b.modified
            case .created: r = a.created < b.created
            case .title: r = a.title.localizedStandardCompare(b.title) == .orderedAscending
            }
            return ascending ? r : !r
        }
    }

    func move(_ id: UUID, by delta: Int) {
        guard let i = items.firstIndex(where: { $0.id == id }) else { return }
        let j = max(0, min(items.count - 1, i + delta))
        items.swapAt(i, j)
    }
    func remove(_ ids: Set<UUID>) { items.removeAll { ids.contains($0.id) } }

    /// The list as a text file: one path a line, a tab and the page range when there is one (T-A2.12).
    func listText() -> String { items.map { $0.range.isEmpty ? $0.url.path : "\($0.url.path)\t\($0.range)" }.joined(separator: "\n") + "\n" }

    /// Loads a list; returns the lines that couldn't be used.
    func loadList(_ text: String) -> [String] {
        var problems: [String] = []
        for line in text.split(whereSeparator: \.isNewline).map(String.init) where !line.trimmingCharacters(in: .whitespaces).isEmpty {
            let parts = line.split(separator: "\t", maxSplits: 1).map(String.init)
            let url = URL(fileURLWithPath: parts[0])
            guard url.pathExtension.lowercased() == "pdf" else { problems.append(String(format: L("%@: not a PDF file name"), parts[0])); continue }
            guard FileManager.default.fileExists(atPath: url.path) else { problems.append(String(format: L("%@: file not found"), parts[0])); continue }
            if add([url]) == 1, parts.count > 1 { items.last?.range = parts[1] }
        }
        return problems
    }

    func inputs() throws -> [PageInput] {
        try items.map { PageInput(file: $0.file, name: $0.name, pages: try $0.pages()) }
    }

    /// Builds the merged file.
    func build() throws -> Data {
        let ins = try inputs()
        switch mode {
        case .merge: return try PageTools.merge(ins, options: options, producer: AppInfo.producer)
        case .alternate: return try PageTools.alternate(ins, paces: items.map(\.pace), reverse: items.map(\.reverse), producer: AppInfo.producer)
        case .insertRepeatedly:
            guard ins.count == 2 else { throw PageToolError.invalid(L("Add two files: the document, then the pages to insert into it.")) }
            return try PageTools.insertRepeatedly(base: ins[0], insert: ins[1], every: every, atEnd: insertAtEnd, producer: AppInfo.producer)
        }
    }

    /// Asks where to save, writes the file, shows it. Returns the file written.
    @discardableResult
    func run() -> URL? {
        guard items.count >= (mode == .merge ? 1 : 2) else { status = L("Add at least two files."); return nil }
        let first = items[0].url
        let suggested = first.deletingPathExtension().lastPathComponent + "-" + (mode == .merge ? L("merged") : L("combined")) + ".pdf"
        do {
            status = L("Combining files into a single PDF…")
            let data = try build()
            guard let url = gateway.saveLocation(suggestedName: suggested, types: [.pdf]) else { status = ""; return nil }
            try data.write(to: url, options: .atomic)
            status = String(format: L("Saved “%@” (%d pages)."), url.lastPathComponent, PDFFile.pageCountQuick(data))
            gateway.afterSaving([url], open: true)
            return url
        } catch {
            status = errorText(error)
            gateway.alert(L("The files couldn’t be combined"), errorText(error), buttons: [L("OK")], style: .warning)
            return nil
        }
    }
}

extension PDFFile {
    static func pageCountQuick(_ data: Data) -> Int { (try? PDFFile(data: data))?.pageCount ?? 0 }
}

struct MergeView: View {
    @ObservedObject var model: MergeModel
    @State private var dropping = false
    @State private var subfolders = true

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Picker("", selection: $model.mode) {
                Text(L("Merge")).tag(MergeModel.Mode.merge)
                Text(L("Alternate pages")).tag(MergeModel.Mode.alternate)
                Text(L("Insert repeatedly")).tag(MergeModel.Mode.insertRepeatedly)
            }.pickerStyle(.segmented).labelsHidden()
            Text(modeHelp).font(.caption).foregroundColor(.secondary)
            fileTable
            HStack {
                Button(L("Add Files…")) { if let u = model.gateway.chooseItems(folders: false, types: [.pdf], multiple: true) { model.add(u) } }
                Button(L("Add Folder…")) { if let d = model.gateway.chooseItems(folders: true, types: [], multiple: false)?.first { model.addFolder(d, subfolders: subfolders) } }
                Toggle(L("With subfolders"), isOn: $subfolders).toggleStyle(.checkbox)
                Button(L("Add Open Documents")) { model.addOpenDocuments() }
                Spacer()
                Menu(L("Sort")) {
                    ForEach(MergeModel.SortKey.allCases, id: \.self) { k in
                        Button(sortTitle(k) + " ↑") { model.sort(by: k, ascending: true) }
                        Button(sortTitle(k) + " ↓") { model.sort(by: k, ascending: false) }
                    }
                }.frame(width: 80)
                Menu(L("List")) {
                    Button(L("Save List…")) { saveList() }
                    Button(L("Load List…")) { loadList() }
                    Button(L("Clear")) { model.items = [] }
                }.frame(width: 70)
            }
            if model.mode == .merge {
                HStack { Spacer(); PresetMenu(tool: "merge", value: $model.options) }
                optionsForm
            }
            if model.mode == .insertRepeatedly {
                HStack { Stepper(String(format: L("Insert after every %d pages"), model.every), value: $model.every, in: 1...1000); Toggle(L("Also after a shorter last group"), isOn: $model.insertAtEnd) }
            }
            HStack {
                Text(model.status).font(.callout).foregroundColor(.secondary).lineLimit(2)
                Spacer()
                Button(model.mode == .merge ? L("Merge…") : L("Combine…")) { model.run() }.keyboardShortcut(.defaultAction).disabled(model.items.isEmpty)
            }
        }
        .padding(16)
        .frame(minWidth: 640, minHeight: 480)
    }

    var modeHelp: String {
        switch model.mode {
        case .merge: return L("Joins the files in list order. Type page ranges to use only some pages of a file.")
        case .alternate: return L("Takes pages from each file in turn, for example fronts and backs scanned separately. Set how many pages to take each turn.")
        case .insertRepeatedly: return L("Inserts the pages of the second file after every few pages of the first.")
        }
    }

    func sortTitle(_ k: MergeModel.SortKey) -> String {
        switch k { case .name: return L("Name"); case .modified: return L("Date Modified"); case .created: return L("Date Created"); case .title: return L("Title") }
    }

    var fileTable: some View {
        Table(model.items, selection: $model.selection) {
            TableColumn(L("Name")) { i in
                HStack { if i.isProtected { Image(systemName: "lock.fill").foregroundColor(.secondary) }; Text(i.name).lineLimit(1).truncationMode(.middle) }
            }
            TableColumn(L("Pages")) { i in Text("\(i.pageCount)") }.width(50)
            TableColumn(L("Size")) { i in Text(ByteCountFormatter.string(fromByteCount: i.size, countStyle: .file)) }.width(70)
            TableColumn(L("Page range")) { i in RangeField(item: i) }.width(min: 90, ideal: 120)
            TableColumn(L("Pace")) { i in PaceField(item: i) }.width(model.mode == .alternate ? 110 : 0)
        }
        .contextMenu(forSelectionType: UUID.self) { ids in
            Button(L("Move Up")) { ids.forEach { model.move($0, by: -1) } }
            Button(L("Move Down")) { ids.forEach { model.move($0, by: 1) } }
            Button(L("Remove")) { model.remove(ids) }
        }
        .onDeleteCommand { model.remove(model.selection) }
        .overlay(model.items.isEmpty ? Text(L("Drop PDF files here, or click Add Files.")).foregroundColor(.secondary) : nil)
        .onDrop(of: [.fileURL], isTargeted: $dropping) { providers in
            let group = DispatchGroup()
            var urls: [URL] = []
            for p in providers { group.enter(); _ = p.loadObject(ofClass: URL.self) { u, _ in if let u { urls.append(u) }; group.leave() } }
            group.notify(queue: .main) {
                var files: [URL] = []
                for u in urls { if (try? u.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true { files += FolderSearchModel.pdfs(in: u, subfolders: subfolders) } else { files.append(u) } }
                model.add(files)
            }
            return true
        }
        .frame(minHeight: 180)
    }

    var optionsForm: some View {
        Form {
            Picker(L("Bookmarks"), selection: $model.options.bookmarks) {
                Text(L("Keep each file’s bookmarks")).tag(MergeOptions.Bookmarks.keep)
                Text(L("One per file, with its bookmarks inside")).tag(MergeOptions.Bookmarks.perFileWithInner)
                Text(L("One per file")).tag(MergeOptions.Bookmarks.perFile)
                Text(L("None")).tag(MergeOptions.Bookmarks.none)
            }
            Picker(L("Page numbers"), selection: $model.options.labels) {
                Text(L("Keep each file’s page labels")).tag(MergeOptions.Labels.keep)
                Text(L("Number straight through")).tag(MergeOptions.Labels.continuous)
                Text(L("Label pages with their file names")).tag(MergeOptions.Labels.fileNames)
            }
            HStack {
                Toggle(L("Contents page at the start"), isOn: $model.options.contentsPage)
                if model.options.contentsPage { TextField(L("Title"), text: $model.options.contentsTitle).frame(width: 140) }
            }
            Toggle(L("Blank page after files with an odd number of pages"), isOn: $model.options.blankAfterOddFiles)
            HStack {
                Toggle(L("Print each file’s name on its pages"), isOn: Binding(get: { model.options.fileNameStamp != nil },
                                                                             set: { model.options.fileNameStamp = $0 ? FileNameStamp() : nil }))
                if let st = model.options.fileNameStamp {
                    Picker("", selection: Binding(get: { st.box }, set: { model.options.fileNameStamp?.box = $0 })) {
                        Text(L("Top left")).tag(0); Text(L("Top centre")).tag(1); Text(L("Top right")).tag(2)
                        Text(L("Bottom left")).tag(3); Text(L("Bottom centre")).tag(4); Text(L("Bottom right")).tag(5)
                    }.frame(width: 130)
                    Stepper(String(format: L("%.0f pt"), st.size), value: Binding(get: { st.size }, set: { model.options.fileNameStamp?.size = $0 }), in: 4...72)
                }
            }
            Toggle(L("Scale all pages to the width of the first page"), isOn: $model.options.sameWidth)
            Toggle(L("Leave out comments"), isOn: $model.options.dropComments)
            Picker(L("Form fields"), selection: Binding(get: { model.options.fieldPolicy },
                                                        set: { model.options.formFields = $0; model.options.dropFormFields = $0 == .drop })) {
                Text(L("Keep; rename fields whose names are taken")).tag(FormFieldPolicy.rename)
                Text(L("Keep; join fields with the same name and value")).tag(FormFieldPolicy.mergeSameNamed)
                Text(L("Flatten (burn values into the pages)")).tag(FormFieldPolicy.flatten)
                Text(L("Leave out")).tag(FormFieldPolicy.drop)
            }
            Toggle(L("Remove signatures (they can’t stay valid in a merged file)"), isOn: $model.options.removeSignatures)
        }.formStyle(.grouped).frame(maxHeight: 300)
    }

    func saveList() {
        guard let u = model.gateway.saveLocation(suggestedName: L("Merge list.txt"), types: [.plainText]) else { return }
        try? model.listText().write(to: u, atomically: true, encoding: .utf8)
    }
    func loadList() {
        guard let u = model.gateway.chooseItems(folders: false, types: [.plainText], multiple: false)?.first,
              let t = try? String(contentsOf: u, encoding: .utf8) else { return }
        let problems = model.loadList(t)
        if t.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { model.gateway.alert(L("The list is empty"), u.lastPathComponent) }
        else if !problems.isEmpty { model.gateway.alert(L("Some files in the list couldn’t be added"), problems.prefix(12).joined(separator: "\n")) }
    }
}

struct RangeField: View {
    @ObservedObject var item: FileListItem
    var body: some View { TextField(L("all"), text: $item.range).textFieldStyle(.plain) }
}
struct PaceField: View {
    @ObservedObject var item: FileListItem
    var body: some View {
        HStack(spacing: 4) {
            Stepper("\(item.pace)", value: $item.pace, in: 1...50)
            Toggle("⇅", isOn: $item.reverse).toggleStyle(.checkbox).help(L("Take this file’s pages from the last one"))
        }
    }
}

/// A tool window that stays open while the user works.
final class ToolWindow: NSWindowController, NSWindowDelegate {
    static var open: [String: ToolWindow] = [:]
    let toolID: String

    init<V: View>(id: String, title: String, size: NSSize, view: V) {
        toolID = id
        let w = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: true)
        w.title = title
        w.contentViewController = NSHostingController(rootView: view)
        w.setContentSize(size)
        w.contentMinSize = NSSize(width: 560, height: 420)
        w.setFrameAutosaveName("Tool-" + id)
        super.init(window: w)
        w.delegate = self
    }
    required init?(coder: NSCoder) { fatalError() }

    static func show<V: View>(id: String, title: String, size: NSSize, view: () -> V) {
        if let t = open[id] { t.showWindow(nil); return }
        let t = ToolWindow(id: id, title: title, size: size, view: view())
        open[id] = t
        if !AppModel.shared.isSelfTest { t.window?.center(); t.showWindow(nil) }
    }
    func windowWillClose(_ n: Notification) { Self.open[toolID] = nil }
}
