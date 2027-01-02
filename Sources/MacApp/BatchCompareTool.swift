import AppKit
import PDFKit
import SwiftUI
import UniformTypeIdentifiers
import PDFToolboxCore

/// Batch compare (M17; T-A13.37, T-A13.44–T-A13.50): Tools › Compare › Batch Compare…
final class BatchCompareModel: ObservableObject {
    @Published var setup: BatchCompare.Setup
    @Published var selectedOld = Set<String>()
    @Published var selectedNew = Set<String>()
    /// The pairs shown on the pairing screen (matched, or fixed by hand).
    @Published var pairs: [BatchCompare.Pair] = []
    @Published var matched = BatchCompare.Matched()
    @Published var showingPairs = false
    @Published var pickingRegion = false
    @Published var running = false
    @Published var progress = 0.0
    @Published var current = ""
    @Published var report: BatchCompare.Report?
    @Published var message = ""
    /// Passwords of documents unlocked in the app, for this session only (never saved).
    var knownPasswords: [String: String] = [:]
    private var stopRequested = false
    private let stopLock = NSLock()
    var gateway: SystemGateway { AppModel.shared.gateway }

    init() {
        var s = AppModel.shared.settings.settings.batchCompare
        if s.outputFolder.isEmpty {
            s.outputFolder = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first?.appendingPathComponent(L("Compared")).path ?? ""
        }
        setup = s
    }

    func remember() { let s = setup; AppModel.shared.settings.update { $0.batchCompare = s } }

    // MARK: lists

    func add(_ urls: [URL], new: Bool) {
        let paths = urls.map(\.path)
        if new { setup.newItems += paths.filter { !setup.newItems.contains($0) } } else { setup.oldItems += paths.filter { !setup.oldItems.contains($0) } }
        setup.pairs = nil
        message = ""
    }
    func addFilesAsk(new: Bool) { if let u = gateway.chooseItems(folders: false, types: [.pdf], multiple: true) { add(u, new: new) } }
    func addFolderAsk(new: Bool) { if let u = gateway.chooseItems(folders: true, types: [], multiple: true) { add(u, new: new) } }
    func addOpenDocuments(new: Bool) {
        let docs = NSDocumentController.shared.documents.compactMap { $0 as? PDFFileDocument }
        for d in docs { if let u = d.fileURL, let pw = d.password { knownPasswords[u.path] = pw } }
        let urls = docs.compactMap(\.fileURL)
        if urls.isEmpty { message = L("No saved documents are open.") } else { add(urls, new: new) }
    }
    func removeSelected(new: Bool) {
        if new { setup.newItems.removeAll { selectedNew.contains($0) }; selectedNew = [] }
        else { setup.oldItems.removeAll { selectedOld.contains($0) }; selectedOld = [] }
        setup.pairs = nil
    }

    var oldFiles: [String] { BatchCompare.files(setup.oldItems, subfolders: setup.includeSubfolders) }
    var newFiles: [String] { BatchCompare.files(setup.newItems, subfolders: setup.includeSubfolders) }

    // MARK: matching and pairs (T-A13.46, T-A13.47)

    /// Matches the lists as the setup says (or takes the pairs fixed by hand).
    @discardableResult
    func match() -> BatchCompare.Matched {
        let o = oldFiles, n = newFiles
        let s = setup
        var m = BatchCompare.match(old: o, new: n, setup: s) { [weak self] path in
            guard let doc = PDFDocument(url: URL(fileURLWithPath: path)) else { return nil }
            if doc.isLocked { guard let pw = self?.password(for: path), doc.unlock(withPassword: pw) else { return nil } }
            return (0..<doc.pageCount).map { i in doc.page(at: i).flatMap { BatchCompare.pageKey($0, matching: s.matching, region: s.region) } }
        }
        if let fixed = s.pairs {
            m.pairs = fixed.filter { FileManager.default.fileExists(atPath: $0.oldFile) && FileManager.default.fileExists(atPath: $0.newFile) }
        }
        matched = m
        pairs = m.pairs
        return m
    }

    func showPairs() {
        if let p = problem(needPairs: false) { message = p; return }
        match()
        showingPairs = true
    }

    /// The pairing screen's drag: the old side of one row moves to another row (the two swap) (T-A13.47).
    func movePairOld(from: Int, to: Int) {
        guard pairs.indices.contains(from), pairs.indices.contains(to), from != to else { return }
        let a = pairs[from], b = pairs[to]
        pairs[from].oldFile = b.oldFile; pairs[from].oldPages = b.oldPages
        pairs[to].oldFile = a.oldFile; pairs[to].oldPages = a.oldPages
    }
    func removePair(_ i: Int) { if pairs.indices.contains(i) { pairs.remove(at: i) } }
    /// Keeps the pairs as shown; they are saved with the setup and used until the lists change.
    func usePairs() { setup.pairs = pairs; showingPairs = false; remember() }
    func matchAgain() { setup.pairs = nil; match() }

    // MARK: setup files (T-A13.48)

    func saveSetup() {
        guard let url = gateway.saveLocation(suggestedName: L("Batch compare") + "." + BatchCompare.Setup.fileExtension,
                                             types: [UTType(filenameExtension: BatchCompare.Setup.fileExtension) ?? .json]) else { return }
        do { try setup.fileData().write(to: url); message = String(format: L("Saved “%@”."), url.lastPathComponent) } catch { message = errorText(error) }
    }
    func openSetup() {
        guard let url = gateway.chooseItems(folders: false, types: [UTType(filenameExtension: BatchCompare.Setup.fileExtension) ?? .json, .json], multiple: false)?.first else { return }
        openSetup(url)
    }
    func openSetup(_ url: URL) {
        do {
            setup = try BatchCompare.Setup.read(try Data(contentsOf: url))
            let missing = (setup.oldItems + setup.newItems).filter { !FileManager.default.fileExists(atPath: $0) }
            message = missing.isEmpty ? String(format: L("Opened “%@”."), url.lastPathComponent)
                : String(format: L("%d files or folders of the setup aren’t there any more."), missing.count)
            remember()
        } catch { message = errorText(error) }
    }

    func chooseOutputFolder() {
        if let u = gateway.chooseItems(folders: true, types: [], multiple: false)?.first { setup.outputFolder = u.path }
    }

    // MARK: running

    func password(for path: String) -> String? {
        if let p = knownPasswords[path] { return p }
        var p: String?
        let ask = { [gateway] in
            p = gateway.ask(String(format: L("“%@” is protected"), (path as NSString).lastPathComponent), L("Its password (leave empty to leave the file out):"),
                            placeholder: "", secure: true, initial: "", okTitle: L("Open"))
        }
        if Thread.isMainThread { ask() } else { DispatchQueue.main.sync(execute: ask) }
        if let x = p, !x.isEmpty { knownPasswords[path] = x; return x }
        return nil
    }

    func problem(needPairs: Bool = true) -> String? {
        if running { return L("A batch is already running.") }
        if setup.oldItems.isEmpty { return L("Add the old versions.") }
        if setup.newItems.isEmpty { return L("Add the new versions.") }
        if setup.matching == .regionText, setup.region == nil { return L("Choose the area that holds the text to match pages by.") }
        if needPairs {
            if !setup.outputs.any && setup.summary == .none { return L("Choose at least one thing to make.") }
            if setup.outputFolder.isEmpty { return L("Choose a folder for the results.") }
        }
        return nil
    }

    func requestStop() { stopLock.lock(); stopRequested = true; stopLock.unlock(); current = L("Stopping after the current pair…") }
    private var shouldStop: Bool { stopLock.lock(); defer { stopLock.unlock() }; return stopRequested }

    func run() {
        if let p = problem() { message = p; return }
        let m = match()
        guard !m.pairs.isEmpty else {
            message = L("No old and new versions could be paired. Check the lists and how they are matched.")
            return
        }
        remember()
        var ctx = BatchCompare.Context(producer: AppInfo.producer,
                                       author: AppModel.shared.settings.settings.authorName.isEmpty ? NSFullUserName() : AppModel.shared.settings.settings.authorName)
        ctx.password = { [weak self] p in self?.password(for: p) }
        if setup.compare.scanText != .fileOnly {
            let langs = AppModel.shared.settings.settings.ocr.options.languages
            ctx.engine = AppModel.shared.readTextEngineOverride ?? AppModel.shared.ocrLanguages.engine(langs.isEmpty ? ["eng"] : langs, ppi: 300)?.0
            ctx.ocrOptions = AppModel.shared.settings.settings.ocr.options
        }
        let s = setup, list = m.pairs
        stopRequested = false; running = true; progress = 0; report = nil; message = ""
        current = String(format: L("Comparing %d pairs…"), list.count)
        let work = { [weak self] () -> BatchCompare.Report in
            BatchCompare.run(list, matched: m, setup: s, context: ctx) { done, total, name in
                DispatchQueue.main.async { self?.progress = Double(done) / Double(max(1, total)); if !(self?.shouldStop ?? true) { self?.current = name } }
                return !(self?.shouldStop ?? true)
            }
        }
        if AppModel.shared.isSelfTest { finish(work()); return }
        DispatchQueue.global(qos: .userInitiated).async { let r = work(); DispatchQueue.main.async { [weak self] in self?.finish(r) } }
    }

    private func finish(_ r: BatchCompare.Report) {
        running = false; progress = 1; report = r
        let total = r.results.reduce(0) { $0 + $1.differences }
        current = r.stopped ? L("Stopped.") : String(format: L("%d pairs compared, %d differences found."), r.results.count - r.failed, total)
        if r.failed > 0 { current += " " + String(format: L("%d couldn’t be compared."), r.failed) }
        if setup.openSummary, let s = r.summaryFile { gateway.afterSaving([URL(fileURLWithPath: s)], open: true) }
        else if !r.written.isEmpty { gateway.afterSaving(r.written.map { URL(fileURLWithPath: $0) }, open: false) }
    }

    func showResults() { if let r = report, !r.written.isEmpty { gateway.reveal(r.written.map { URL(fileURLWithPath: $0) }) } }

    /// The first page of the first old file, for choosing the area (in page coordinates).
    var regionPage: PDFPage? {
        guard let f = oldFiles.first, let d = PDFDocument(url: URL(fileURLWithPath: f)) else { return nil }
        if d.isLocked, let pw = knownPasswords[f] { d.unlock(withPassword: pw) }
        return d.isLocked ? nil : d.page(at: 0)
    }
}

// MARK: - The window

struct BatchCompareView: View {
    @ObservedObject var model: BatchCompareModel
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .top, spacing: 12) {
                    fileList(L("Old versions"), items: $model.setup.oldItems, selection: $model.selectedOld, new: false)
                    fileList(L("New versions"), items: $model.setup.newItems, selection: $model.selectedNew, new: true)
                }
                Toggle(L("Folders take the PDFs in their subfolders too"), isOn: $model.setup.includeSubfolders)
                matchingSection
                compareSection
                outputSection
                runSection
            }
            .padding(14)
        }
        .frame(minWidth: 640, minHeight: 520)
        .sheet(isPresented: $model.showingPairs) { PairingView(model: model) }
        .sheet(isPresented: $model.pickingRegion) { RegionPicker(model: model) }
    }

    func fileList(_ title: String, items: Binding<[String]>, selection: Binding<Set<String>>, new: Bool) -> some View {
        GroupBox(label: Text(title).font(.headline)) {
            VStack(alignment: .leading, spacing: 6) {
                List(selection: selection) {
                    ForEach(items.wrappedValue, id: \.self) { p in
                        HStack {
                            Image(systemName: FileManager.default.isDirectory(p) ? "folder" : "doc.richtext")
                            Text((p as NSString).lastPathComponent).lineLimit(1)
                            Spacer()
                            Text(((p as NSString).deletingLastPathComponent as NSString).lastPathComponent).foregroundColor(.secondary).lineLimit(1)
                        }
                    }
                    .onMove { items.wrappedValue.move(fromOffsets: $0, toOffset: $1); model.setup.pairs = nil }
                }
                .frame(minHeight: 110, maxHeight: 170)
                .onDrop(of: [.fileURL], isTargeted: nil) { providers in
                    for p in providers { _ = p.loadObject(ofClass: URL.self) { u, _ in if let u { DispatchQueue.main.async { model.add([u], new: new) } } } }
                    return true
                }
                HStack {
                    Button(L("Add Files…")) { model.addFilesAsk(new: new) }
                    Button(L("Add Folder…")) { model.addFolderAsk(new: new) }
                    Menu(L("More")) {
                        Button(L("Add Open Documents")) { model.addOpenDocuments(new: new) }
                        Button(L("Remove All")) { if new { model.setup.newItems = [] } else { model.setup.oldItems = [] }; model.setup.pairs = nil }
                    }.fixedSize()
                    Spacer()
                    Button(L("Remove")) { model.removeSelected(new: new) }.disabled((new ? model.selectedNew : model.selectedOld).isEmpty)
                }
            }
        }
    }

    var matchingSection: some View {
        GroupBox(label: Text(L("Matching")).font(.headline)) {
            VStack(alignment: .leading, spacing: 6) {
                Picker(L("Pair"), selection: $model.setup.matching) {
                    ForEach(BatchCompare.Matching.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .onChange(of: model.setup.matching) { _ in model.setup.pairs = nil }
                if model.setup.matching == .fileName {
                    TextField(L("Ignore in names"), text: $model.setup.ignoreInNames, prompt: Text(L("e.g. _v#; -rev?")))
                    Text(L("Parts of names to leave out when matching, separated by “;”: # stands for a number, ? for letters, * for anything but digits. “_v#” pairs plan_v1.pdf with plan_v2.pdf."))
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                if model.setup.matching == .regionText {
                    HStack {
                        Button(L("Choose the Area…")) { model.pickingRegion = true }.disabled(model.setup.oldItems.isEmpty)
                        if let r = model.setup.region {
                            Text(String(format: L("%.0f × %.0f pt at %.0f, %.0f"), r.width, r.height, r.minX, r.minY)).foregroundStyle(.secondary)
                        } else { Text(L("No area chosen")).foregroundStyle(.secondary) }
                    }
                    Text(L("Pages whose text in this area is the same are compared, in whichever files they are (a sheet number in a title block, for example)."))
                        .font(.caption).foregroundStyle(.secondary)
                }
                HStack {
                    Button(L("Show Pairs…"), action: model.showPairs)
                    if model.setup.pairs != nil {
                        Text(String(format: L("%d pairs fixed by hand"), model.setup.pairs?.count ?? 0)).foregroundStyle(.secondary)
                        Button(L("Match Again")) { model.setup.pairs = nil }
                    }
                }
            }
        }
    }

    var compareSection: some View {
        GroupBox(label: Text(L("Compare")).font(.headline)) {
            VStack(alignment: .leading, spacing: 6) {
                Picker(L("Compare"), selection: $model.setup.compare.mode) {
                    ForEach(CompareSettings.Mode.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                Picker(L("Scans"), selection: $model.setup.compare.scanText) {
                    ForEach(CompareSettings.ScanText.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                if model.setup.compare.mode != .visual {
                    HStack {
                        Toggle(L("Ignore headers and footers"), isOn: $model.setup.compare.options.ignoreHeadersFooters)
                        Toggle(L("Punctuation"), isOn: $model.setup.compare.options.punctuation)
                        Toggle(L("Formatting"), isOn: $model.setup.compare.options.styles)
                        Toggle(L("Comments"), isOn: $model.setup.compare.options.comments)
                    }
                }
                if model.setup.compare.mode != .text {
                    Picker(L("Pages are"), selection: $model.setup.compare.preset) {
                        ForEach(CompareSettings.Preset.allCases.filter { $0 != .custom }, id: \.self) { Text($0.title).tag($0) }
                    }
                }
            }
        }
    }

    var outputSection: some View {
        GroupBox(label: Text(L("Results")).font(.headline)) {
            VStack(alignment: .leading, spacing: 6) {
                Toggle(L("New versions with the differences marked as comments"), isOn: $model.setup.outputs.markedNew)
                Toggle(L("Old versions with what went marked"), isOn: $model.setup.outputs.markedOld)
                Toggle(L("Consolidated reports: the new version marked, with a summary note on its first page"), isOn: $model.setup.outputs.consolidated)
                Toggle(L("Side-by-side reports"), isOn: $model.setup.outputs.sideBySide)
                Toggle(L("Overlays: old pages in red, new in blue"), isOn: $model.setup.outputs.overlay)
                HStack {
                    Picker(L("Summary"), selection: $model.setup.summary) {
                        ForEach(BatchCompare.SummaryFormat.allCases, id: \.self) { Text($0.title).tag($0) }
                    }.fixedSize()
                    if model.setup.summary == .pdf {
                        Picker(L("Paper"), selection: $model.setup.paper) {
                            ForEach(BatchCompare.Paper.allCases, id: \.self) { Text($0.title).tag($0) }
                        }.fixedSize()
                    }
                    if model.setup.summary != .none { Toggle(L("Open it afterwards"), isOn: $model.setup.openSummary) }
                }
                HStack {
                    Text(L("Folder:"))
                    Text(model.setup.outputFolder.isEmpty ? L("None chosen") : (model.setup.outputFolder as NSString).abbreviatingWithTildeInPath)
                        .lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary)
                    Spacer()
                    Button(L("Choose…"), action: model.chooseOutputFolder)
                }
                Toggle(L("Replace files of the same name (otherwise new names are numbered)"), isOn: $model.setup.overwrite)
            }
        }
    }

    var runSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Button(L("Open Setup…"), action: model.openSetup)
                Button(L("Save Setup…"), action: model.saveSetup)
                Spacer()
                if model.running { Button(L("Stop"), action: model.requestStop) }
                Button(L("Compare")) { model.run() }.keyboardShortcut(.defaultAction).disabled(model.running)
            }
            if model.running || model.report != nil { ProgressView(value: model.progress) }
            if !model.current.isEmpty { Text(model.current).font(.callout) }
            if let r = model.report {
                ForEach(Array(r.results.enumerated()), id: \.offset) { _, x in
                    HStack(alignment: .top) {
                        Image(systemName: x.error == nil ? "checkmark.circle" : "exclamationmark.triangle").foregroundColor(x.error == nil ? .green : .orange)
                        Text(x.pair.label).lineLimit(2)
                        Spacer()
                        Text(x.error ?? (x.differences == 0 ? L("no differences") : String(format: L("%d differences"), x.differences))).foregroundStyle(.secondary)
                    }.font(.callout)
                }
                if !r.written.isEmpty { Button(L("Show Results in Finder"), action: model.showResults) }
            }
            if !model.message.isEmpty { Text(model.message).foregroundColor(.orange).fixedSize(horizontal: false, vertical: true) }
        }
    }
}

/// The pairing screen: a row per pair; drag an old version onto another row to swap them, Remove takes a row out.
struct PairingView: View {
    @ObservedObject var model: BatchCompareModel
    @Environment(\.dismiss) var dismiss
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(L("Pairs")).font(.headline)
            Text(L("Each row is compared. Drag an old version onto another row to swap the two; pages and files left out aren’t compared."))
                .font(.caption).foregroundStyle(.secondary)
            List {
                ForEach(Array(model.pairs.enumerated()), id: \.offset) { i, p in
                    HStack {
                        Text(side(p.oldFile, p.oldPages)).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                            .padding(4).background(RoundedRectangle(cornerRadius: 4).fill(Color.secondary.opacity(0.12)))
                            .onDrag { NSItemProvider(object: String(i) as NSString) }
                            .onDrop(of: [.plainText], isTargeted: nil) { items in
                                _ = items.first?.loadObject(ofClass: NSString.self) { s, _ in
                                    if let s = s as? String, let from = Int(s) { DispatchQueue.main.async { model.movePairOld(from: from, to: i) } }
                                }
                                return true
                            }
                        Image(systemName: "arrow.right").foregroundStyle(.secondary)
                        Text(side(p.newFile, p.newPages)).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                        Button(L("Remove")) { model.removePair(i) }
                    }
                }
            }
            .frame(minHeight: 240)
            if !model.matched.unmatchedOld.isEmpty || !model.matched.unmatchedNew.isEmpty || !model.matched.problems.isEmpty {
                ScrollView {
                    VStack(alignment: .leading, spacing: 2) {
                        if !model.matched.unmatchedOld.isEmpty { Text(L("Old versions without a new one: ") + model.matched.unmatchedOld.map { ($0 as NSString).lastPathComponent }.joined(separator: ", ")) }
                        if !model.matched.unmatchedNew.isEmpty { Text(L("New versions without an old one: ") + model.matched.unmatchedNew.map { ($0 as NSString).lastPathComponent }.joined(separator: ", ")) }
                        ForEach(model.matched.problems, id: \.self) { Text($0).foregroundColor(.orange) }
                    }.font(.caption).frame(maxWidth: .infinity, alignment: .leading)
                }.frame(maxHeight: 90)
            }
            HStack {
                Button(L("Match Again"), action: model.matchAgain)
                Spacer()
                Button(L("Cancel")) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(L("Use These Pairs")) { model.usePairs(); dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(16)
        .frame(minWidth: 620, minHeight: 420)
    }
    func side(_ f: String, _ p: [Int]?) -> String {
        (f as NSString).lastPathComponent + (p.map { " · " + String(format: L("page %@"), $0.map { String($0 + 1) }.joined(separator: ", ")) } ?? "")
    }
}

/// Choosing the area whose text pairs pages: drag over the first page of the first old version.
struct RegionPicker: View {
    @ObservedObject var model: BatchCompareModel
    @Environment(\.dismiss) var dismiss
    @State private var start: CGPoint?
    @State private var rect: CGRect?
    let page: PDFPage?
    init(model: BatchCompareModel) { self.model = model; page = model.regionPage }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(L("Drag over the text that names each page (a sheet number, for example).")).font(.callout)
            if let page {
                let box = page.bounds(for: .cropBox)
                GeometryReader { g in
                    let scale = min(g.size.width / box.width, g.size.height / box.height)
                    let size = CGSize(width: box.width * scale, height: box.height * scale)
                    ZStack(alignment: .topLeading) {
                        Image(nsImage: page.thumbnail(of: NSSize(width: size.width * 2, height: size.height * 2), for: .cropBox))
                            .resizable().frame(width: size.width, height: size.height).border(Color.secondary.opacity(0.4))
                        if let r = shown(scale: scale, box: box) {
                            Rectangle().stroke(Color.accentColor, lineWidth: 2).background(Color.accentColor.opacity(0.15))
                                .frame(width: r.width, height: r.height).offset(x: r.minX, y: r.minY)
                        }
                    }
                    .frame(width: size.width, height: size.height)
                    .contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance: 2).onChanged { v in
                        let a = v.startLocation, b = v.location
                        let x0 = max(0, min(a.x, b.x)), y0 = max(0, min(a.y, b.y))
                        let x1 = min(size.width, max(a.x, b.x)), y1 = min(size.height, max(a.y, b.y))
                        // View points (top left) to page points (bottom left).
                        rect = CGRect(x: box.minX + x0 / scale, y: box.maxY - y1 / scale, width: (x1 - x0) / scale, height: (y1 - y0) / scale)
                    })
                }
                .frame(minWidth: 420, minHeight: 480)
                if let r = rect ?? model.setup.region, let t = page.selection(for: r)?.string?.trimmingCharacters(in: .whitespacesAndNewlines) {
                    Text(t.isEmpty ? L("No text in this area on this page.") : String(format: L("Text here: %@"), t)).font(.caption).foregroundStyle(.secondary)
                }
            } else {
                Text(L("The first old version couldn’t be opened.")).foregroundColor(.orange)
            }
            HStack {
                Spacer()
                Button(L("Cancel")) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(L("Use This Area")) { if let rect { model.setup.region = rect; model.setup.pairs = nil }; dismiss() }
                    .keyboardShortcut(.defaultAction).disabled(rect == nil)
            }
        }
        .padding(16)
        .frame(minWidth: 480, minHeight: 600)
    }

    func shown(scale: CGFloat, box: CGRect) -> CGRect? {
        guard let r = rect ?? model.setup.region else { return nil }
        return CGRect(x: (r.minX - box.minX) * scale, y: (box.maxY - r.maxY) * scale, width: r.width * scale, height: r.height * scale)
    }
}

extension FileManager {
    func isDirectory(_ path: String) -> Bool { var d: ObjCBool = false; return fileExists(atPath: path, isDirectory: &d) && d.boolValue }
}

extension AppDelegate {
    @objc func showBatchCompare(_ s: Any?) {
        ToolWindow.show(id: "batch-compare", title: L("Batch Compare"), size: NSSize(width: 760, height: 820)) { BatchCompareView(model: AppDelegate.batchCompareModel) }
    }
    static let batchCompareModel = BatchCompareModel()
}
