import AppKit
import SwiftUI
import PDFToolboxCore

/// Watch folders (T-A14.13, T-A4.26, T-A14.52, T-A14.57, T-A14.58): while the app runs, each enabled folder is
/// looked at every 2 seconds; files that have stopped changing for the folder's wait are run through its automation
/// one at a time, results go to its output folder and originals to "Originals" (failed ones to "Failed").
final class WatchFolderManager: ObservableObject {
    enum State: Equatable { case watching, processing(String), stopped, problem(String) }
    struct Status: Equatable { var state = State.stopped; var processed = 0; var failed = 0; var last = "" }

    @Published var folders: [WatchFolder] = []
    @Published var status: [UUID: Status] = [:]
    @Published var selected: UUID?
    private var scanners: [UUID: WatchScanner] = [:]
    private var timer: Timer?
    private var busy = false
    private let queue = DispatchQueue(label: "watch-folders", qos: .utility)
    let url: URL
    var gateway: SystemGateway { AppModel.shared.gateway }
    var library: () -> AutomationLibrary

    init(url: URL, library: @escaping () -> AutomationLibrary) {
        self.url = url
        self.library = library
        if let d = try? Data(contentsOf: url), let list = try? JSONDecoder().decode([WatchFolder].self, from: d) { folders = list }
    }
    func save() {
        let e = JSONEncoder(); e.outputFormatting = [.prettyPrinted, .sortedKeys]
        try? e.encode(folders).write(to: url, options: .atomic)
    }

    /// Starts the 2-second look (never in the self-test, which calls `tick` itself).
    func start() {
        refreshStates()
        // Folders that went away while the app was closed are announced once.
        let missing = folders.filter { w in var d: ObjCBool = false; return w.enabled && !(FileManager.default.fileExists(atPath: w.folderPath, isDirectory: &d) && d.boolValue) }
        if !missing.isEmpty {
            gateway.notify(L("Some watched folders couldn’t be found."), missing.map { ($0.folderPath as NSString).abbreviatingWithTildeInPath }.joined(separator: ", "))
        }
        guard timer == nil, !AppModel.shared.isSelfTest, folders.contains(where: \.enabled) else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in self?.tick() }
    }
    func stopTimerIfIdle() { if !folders.contains(where: \.enabled) { timer?.invalidate(); timer = nil } }

    func automation(for w: WatchFolder) -> Automation? {
        guard let id = w.automationID else { return nil }
        return library().automations.first { $0.id == id } ?? Automation.suggested.first { $0.id == id }
    }
    func refreshStates() {
        for w in folders {
            var s = status[w.id] ?? Status()
            if !w.enabled { s.state = .stopped }
            else if let p = w.problem(automationExists: automation(for: w) != nil) { s.state = .problem(p) }
            else if case .processing = s.state {} else { s.state = .watching }
            status[w.id] = s
        }
    }

    /// One look at every enabled folder; ready files are processed (synchronously in the self-test).
    func tick(now: Date = Date()) {
        guard !busy else { return }
        refreshStates()
        var jobs: [(WatchFolder, Automation, [URL])] = []
        for w in folders where w.enabled {
            guard case .watching = status[w.id]?.state, let a = automation(for: w) else { continue }
            var sc = scanners[w.id] ?? WatchScanner()
            let ready = sc.scan(w, now: now)
            scanners[w.id] = sc
            if !ready.isEmpty { jobs.append((w, a, ready)) }
        }
        guard !jobs.isEmpty else { return }
        busy = true
        let work = { [weak self] in
            for (w, a, files) in jobs { self?.process(w, a, files) }
            let done = { self?.busy = false; self?.refreshStates() }
            if Thread.isMainThread { done() } else { DispatchQueue.main.async(execute: done) }
        }
        if AppModel.shared.isSelfTest { work() } else { queue.async(execute: work) }
    }

    private func process(_ w: WatchFolder, _ a: Automation, _ files: [URL]) {
        let set = { (s: State) in
            let up = { self.status[w.id, default: Status()].state = s }
            if Thread.isMainThread { up() } else { DispatchQueue.main.sync(execute: up) }
        }
        set(.processing(files.map(\.lastPathComponent).joined(separator: ", ")))
        var ctx = BatchContext(producer: AppInfo.producer)
        ctx.lenientRetry = true
        ctx.trash = { [gateway] u in try gateway.trash(u) }
        // Unattended: no questions. Protected files are skipped; OCR uses the app's languages.
        if a.steps.contains(where: { if case .makeSearchable = $0.step { return true }; return false }) {
            let ids = [AppModel.shared.settings.settings.ocr.options.languages.first ?? "en-US"]
            ctx.ocrEngine = AppModel.shared.ocrLanguages.engine(ids, ppi: 300)?.0 ?? (AppModel.shared.isSelfTest ? NoTextEngine() : nil)
        }
        let steps = a.steps.filter(\.enabled).map(\.step).filter { if case .protect = $0 { return false }; return true }
        let r = BatchRunner.run(files, steps: steps, output: WatchScanner.output(w, automation: a), context: ctx, title: a.name)
        // Files that didn't go through are moved to "Failed", so they aren't tried again and again.
        for e in r.entries where e.status != .done && FileManager.default.fileExists(atPath: e.input.path) {
            try? FileManager.default.createDirectory(at: w.failedFolder, withIntermediateDirectories: true)
            let to = OutputNaming.freeURL(directory: w.failedFolder, base: e.input.deletingPathExtension().lastPathComponent, suffix: nil, ext: e.input.pathExtension)
            try? FileManager.default.moveItem(at: e.input, to: to)
        }
        let finish = {
            var s = self.status[w.id, default: Status()]
            s.processed += r.count(.done); s.failed += r.count(.failed) + r.count(.skipped)
            s.last = r.summary; s.state = .watching
            self.status[w.id] = s
            if w.notify { self.gateway.notify(String(format: L("Watch folder “%@”"), w.folder.lastPathComponent), r.summary) }
            self.appendLog(w, r)
        }
        if Thread.isMainThread { finish() } else { DispatchQueue.main.sync(execute: finish) }
    }

    /// A running log beside the outputs (T-A14.38).
    func appendLog(_ w: WatchFolder, _ r: BatchReport) {
        let u = w.outputFolder.appendingPathComponent(L("Watch folder log") + ".txt")
        try? FileManager.default.createDirectory(at: w.outputFolder, withIntermediateDirectories: true)
        let text = r.text + "\n"
        if let h = try? FileHandle(forWritingTo: u) { h.seekToEndOfFile(); h.write(Data(text.utf8)); try? h.close() }
        else { try? text.write(to: u, atomically: true, encoding: .utf8) }
    }

    // MARK: editing

    func addAsk() {
        guard let u = gateway.chooseItems(folders: true, types: [], multiple: false)?.first else { return }
        add(u)
    }
    func add(_ folder: URL) {
        guard !folders.contains(where: { $0.folder.standardizedFileURL == folder.standardizedFileURL }) else { return }
        var w = WatchFolder(folderPath: folder.path)
        w.automationID = library().automations.first?.id
        folders.append(w); selected = w.id
        save(); start()
    }
    func update(_ id: UUID, _ f: (inout WatchFolder) -> Void) {
        guard let i = folders.firstIndex(where: { $0.id == id }) else { return }
        f(&folders[i]); scanners[id] = nil
        save(); refreshStates(); start(); stopTimerIfIdle()
    }
    func remove(_ id: UUID) {
        folders.removeAll { $0.id == id }; status[id] = nil; scanners[id] = nil
        save(); stopTimerIfIdle()
    }
}

struct WatchFoldersView: View {
    @ObservedObject var manager: WatchFolderManager
    @ObservedObject var batch: BatchModel
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(L("Files put in a watched folder are processed on their own while the app is open: once a file stops changing, it runs through the chosen automation. Results go to the output folder; originals are moved to “Originals”, files that couldn’t be processed to “Failed”."))
                .font(.callout).fixedSize(horizontal: false, vertical: true)
            List(selection: $manager.selected) {
                ForEach(manager.folders) { w in
                    HStack {
                        Image(systemName: "folder.badge.gearshape")
                        VStack(alignment: .leading) {
                            Text(w.folder.lastPathComponent)
                            Text(stateText(w)).font(.caption).foregroundColor(stateColour(w))
                        }
                        Spacer()
                        Toggle("", isOn: Binding(get: { w.enabled }, set: { v in manager.update(w.id) { $0.enabled = v } })).labelsHidden()
                    }.tag(w.id)
                }
            }
            .frame(minHeight: 120)
            HStack {
                Button(L("Add Folder…"), action: manager.addAsk)
                Button(L("Remove")) { if let id = manager.selected { manager.remove(id) } }.disabled(manager.selected == nil)
                Spacer()
                Button(L("Show in Finder")) { if let w = selected { manager.gateway.reveal([w.folder]) } }.disabled(selected == nil)
            }
            if let w = selected {
                Form {
                    Picker(L("Automation"), selection: Binding(get: { w.automationID }, set: { v in manager.update(w.id) { $0.automationID = v } })) {
                        Text(L("Choose…")).tag(UUID?.none)
                        ForEach(batch.library.automations) { Text($0.name).tag(UUID?.some($0.id)) }
                    }
                    if batch.library.automations.isEmpty { Text(L("Make an automation in Batch Actions first (or add a suggested one).")).font(.caption).foregroundColor(.secondary) }
                    Stepper(String(format: L("Wait until a file is unchanged for %d seconds"), Int(w.settleSeconds)),
                            value: Binding(get: { w.settleSeconds }, set: { v in manager.update(w.id) { $0.settleSeconds = v } }), in: 1...120)
                    HStack {
                        Text(L("Output:")); Text((w.outputFolder.path as NSString).abbreviatingWithTildeInPath).lineLimit(1).truncationMode(.middle)
                        Button(L("Choose…")) { if let u = manager.gateway.chooseItems(folders: true, types: [], multiple: false)?.first { manager.update(w.id) { $0.outputPath = u.path } } }
                    }
                    TextField(L("File kinds (extensions, empty = all)"), text: Binding(get: { w.extensions.joined(separator: ", ") }, set: { v in
                        manager.update(w.id) { $0.extensions = v.lowercased().split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty } }
                    }))
                    Toggle(L("Notify when files are processed"), isOn: Binding(get: { w.notify }, set: { v in manager.update(w.id) { $0.notify = v } }))
                    if let s = manager.status[w.id], !s.last.isEmpty {
                        Text(String(format: L("Processed %d, not processed %d. Last: %@"), s.processed, s.failed, s.last)).font(.caption)
                    }
                }
            }
        }
        .padding(14)
        .frame(minWidth: 520, minHeight: 420)
    }
    var selected: WatchFolder? { manager.folders.first { $0.id == manager.selected } }
    func stateText(_ w: WatchFolder) -> String {
        switch manager.status[w.id]?.state ?? .stopped {
        case .watching: return L("Watching")
        case .processing(let f): return String(format: L("Processing %@"), f)
        case .stopped: return L("Off")
        case .problem(let p): return p
        }
    }
    func stateColour(_ w: WatchFolder) -> Color {
        if case .problem = manager.status[w.id]?.state { return .red }
        return .secondary
    }
}

extension AppDelegate {
    static let watchFolders = WatchFolderManager(url: AppModel.shared.dataFolder.appendingPathComponent("Watch Folders.json")) { AppDelegate.batchModel.library }
    @objc func showWatchFolders(_ s: Any?) {
        ToolWindow.show(id: "watch", title: L("Watch Folders"), size: NSSize(width: 580, height: 560)) {
            WatchFoldersView(manager: AppDelegate.watchFolders, batch: AppDelegate.batchModel)
        }
    }
}
