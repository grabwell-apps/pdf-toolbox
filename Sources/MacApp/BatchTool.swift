import AppKit
import SwiftUI
import PDFKit
import UniformTypeIdentifiers
import PDFToolboxCore

/// Tools › Batch Actions (M13): files, steps, output, and the automations library (T-A14.1, T-A14.2, T-A14.6–T-A14.9,
/// T-A14.35–T-A14.38, T-A14.45, T-A14.46).
final class BatchModel: ObservableObject {
    @Published var files: [URL] = []
    @Published var selectedFiles = Set<URL>()
    @Published var includeSubfolders = false
    @Published var steps: [Automation.Step] = []
    @Published var selectedStep: Int?
    @Published var output = BatchOutput()
    @Published var changeSigned = false
    @Published var lenientRetry = true
    @Published var parallel = 1
    @Published var running = false
    @Published var progress = 0.0
    @Published var current = ""
    @Published var report: BatchReport?
    @Published var message = ""
    @Published var library: AutomationLibrary
    /// Passwords of documents unlocked in the app, for this session only (never saved).
    var knownPasswords: [URL: String] = [:]
    @Published var selectedAutomation: UUID?
    /// The automation being edited (its steps and output are in the window).
    @Published var editing: UUID?
    private var stopRequested = false
    private let stopLock = NSLock()
    var gateway: SystemGateway { AppModel.shared.gateway }

    init() { library = AutomationLibrary(url: AppModel.shared.dataFolder.appendingPathComponent("Automations.json")) }

    // MARK: files (T-A14.35)

    func add(_ urls: [URL]) {
        var o = BatchInputs.Options(); o.includeSubfolders = includeSubfolders; o.extensions = []
        let found = BatchInputs.gather(urls, options: o).filter { !files.contains($0) }
        files += found
        let refused = found.filter { PDFCreate.kind(forExtension: $0.pathExtension) == .unsupported && $0.pathExtension.lowercased() != "pdf" }
        message = refused.isEmpty ? "" : String(format: L("%d files of kinds that can’t be made into PDFs will be skipped."), refused.count)
    }
    func addFilesAsk() { if let u = gateway.chooseItems(folders: false, types: [.item], multiple: true) { add(u) } }
    func addFolderAsk() { if let u = gateway.chooseItems(folders: true, types: [], multiple: true) { add(u) } }
    func addOpenDocuments() {
        let docs = NSDocumentController.shared.documents
        let urls = docs.compactMap(\.fileURL)
        // Documents unlocked in the app bring their password, so the run doesn't ask again.
        for d in docs { if let u = d.fileURL, let pw = (d as? PDFFileDocument)?.password { knownPasswords[u.standardizedFileURL] = pw } }
        if urls.isEmpty { message = L("No saved documents are open.") } else { add(urls) }
    }
    func removeSelected() { files.removeAll { selectedFiles.contains($0) }; selectedFiles = [] }
    func clearFiles() { files = []; selectedFiles = [] }
    func moveFiles(_ from: IndexSet, _ to: Int) { files.move(fromOffsets: from, toOffset: to) }

    // MARK: steps

    static let stepChoices: [(String, () -> BatchStep)] = [
        (L("Reduce File Size"), { .compress(PDFOptimizer.Options(preset: .medium)) }),
        (L("Make Searchable (OCR)"), { .makeSearchable(OCRProcessor.Options()) }),
        (L("Rotate Pages"), { .rotate(degrees: 90, pages: "") }),
        (L("Delete Pages"), { .deletePages("1") }),
        (L("Keep Only Pages"), { .keepPages("1") }),
        (L("Reverse Page Order"), { .reversePages }),
        (L("Add Watermark"), { var w = Watermark(); w.source = .text(L("CONFIDENTIAL")); return .pageMark(.watermark(w)) }),
        (L("Add Page Numbers"), { .pageMark(.headerFooter(HeaderFooter.pageNumbers(L("Page {page} of {pages}")))) }),
        (L("Remove Watermarks, Headers and Footers"), { .removePageMarks }),
        (L("Set Document Properties"), { var m = BatchStep.MetadataEdit(); m.title = "{name}"; return .metadata(m) }),
        (L("Remove Hidden Information"), { .removeHidden([.metadata, .scripts, .hiddenText, .hiddenLayers, .privateData]) }),
        (L("Flatten Comments"), { .flattenComments }),
        (L("Remove All Comments"), { .removeComments }),
        (L("Convert to PDF/A"), { .standard(StandardsConvert.Options()) }),
        (L("Protect with a Password"), { .protect(Protection.Settings()) }),
        (L("Remove Protection"), { .removeProtection }),
        (L("Split"), { .split(everyPages: 1) }),
        (L("Export"), { .export(BatchExport(.docx)) }),
        (L("Repair"), { .repair }),
        (L("Pause with a Message"), { .pause(L("Check the next file, then continue.")) }),
    ]
    func addStep(_ s: BatchStep) {
        // Export and Split stay last.
        let last = steps.lastIndex { if case .export = $0.step { return true }; if case .split = $0.step { return true }; return false }
        if let l = last, !(s.kind == "export" || s.kind == "split") { steps.insert(Automation.Step(s), at: l); selectedStep = l }
        else { steps.append(Automation.Step(s)); selectedStep = steps.count - 1 }
    }
    func removeStep() { if let i = selectedStep, steps.indices.contains(i) { steps.remove(at: i); selectedStep = steps.isEmpty ? nil : min(i, steps.count - 1) } }
    func moveStep(_ d: Int) {
        guard let i = selectedStep, steps.indices.contains(i + d) else { return }
        steps.swapAt(i, i + d); selectedStep = i + d
    }

    // MARK: running (T-A14.7, T-A14.37, T-A14.38)

    var problems: [String] {
        var a = currentAutomation(name: "")
        a.inputs = .choose
        return a.problems.filter { $0 != L("It runs on saved files, but none are saved with it.") }
    }

    func currentAutomation(name: String) -> Automation {
        var a = Automation(name: name)
        a.steps = steps; a.output = output; a.includeSubfolders = includeSubfolders
        return a
    }

    /// Settings asked for when it runs (Prompt User, T-A14.45): the step's main value. Nil = cancelled.
    func askRunSettings(_ list: [Automation.Step]) -> [BatchStep]? {
        var out: [BatchStep] = []
        for s in list {
            guard s.askWhenRun else { out.append(s.step); continue }
            let (label, initial) = Self.mainValue(s.step)
            guard let label else { out.append(s.step); continue }
            guard let v = gateway.ask(s.step.title, label, placeholder: "", secure: false, initial: initial, okTitle: L("Continue")) else { return nil }
            out.append(Self.settingMainValue(s.step, v))
        }
        return out
    }
    static func mainValue(_ s: BatchStep) -> (String?, String) {
        switch s {
        case .rotate(_, let p): return (L("Pages to turn (empty = all):"), p)
        case .deletePages(let p): return (L("Pages to delete:"), p)
        case .keepPages(let p): return (L("Pages to keep:"), p)
        case .split(let n): return (L("Pages in each part:"), String(n))
        case .metadata(let m): return (L("Title ({name} = the file name):"), m.title ?? "")
        case .pageMark(.watermark(let w)): if case .text(let t) = w.source { return (L("Watermark text:"), t) }; return (nil, "")
        case .pageMark(.headerFooter(let h)) where h.kind == .pageNumbers: return (L("Page number text ({page}, {pages}):"), h.texts.first { !$0.isEmpty } ?? "{page}")
        default: return (nil, "")
        }
    }
    static func settingMainValue(_ s: BatchStep, _ v: String) -> BatchStep {
        switch s {
        case .rotate(let d, _): return .rotate(degrees: d, pages: v)
        case .deletePages: return .deletePages(v)
        case .keepPages: return .keepPages(v)
        case .split(let n): return .split(everyPages: Int(v).map { max(1, $0) } ?? n)
        case .metadata(var m): m.title = v; return .metadata(m)
        case .pageMark(.watermark(var w)): w.source = .text(v); return .pageMark(.watermark(w))
        case .pageMark(.headerFooter(var h)):
            if let i = h.texts.firstIndex(where: { !$0.isEmpty }) { h.texts[i] = v } else { h.texts[4] = v }
            return .pageMark(.headerFooter(h))
        default: return s
        }
    }

    func requestStop() { stopLock.lock(); stopRequested = true; stopLock.unlock(); current = L("Stopping after the current file…") }
    private var shouldStop: Bool { stopLock.lock(); defer { stopLock.unlock() }; return stopRequested }

    /// Runs the window's steps on its files.
    func run() { run(files: files, steps: steps, output: output, title: L("Batch run"), automationID: nil) }

    func run(files inputs: [URL], steps list: [Automation.Step], output o: BatchOutput, title: String, automationID: UUID?) {
        guard !running else { return }
        var a = Automation(name: title); a.steps = list; a.output = o
        let blocking = a.problems.filter { $0 != L("It runs on saved files, but none are saved with it.") }
        if let p = blocking.first { message = p; return }
        guard !inputs.isEmpty else { message = L("Add the files to process."); return }
        // Missing files or folders, or settings that would land results on their originals, stop it before it starts.
        let pre = BatchRunner.preflight(inputs, steps: list.filter(\.enabled).map(\.step), output: o)
        if !pre.isEmpty {
            message = pre[0]
            gateway.alert(L("The run can’t start"), pre.joined(separator: "\n"), buttons: [L("OK")], style: .warning, suppressionID: nil, window: nil)
            return
        }
        if o.folder == .replaceOriginal {
            guard gateway.alert(L("Replace the original files?"), L("The results are written over the files in the list. This can’t be undone."),
                                buttons: [L("Replace Originals"), L("Cancel")], style: .warning, suppressionID: nil, window: nil) == 0 else { return }
        }
        if o.sourceAfter == .trash {
            guard gateway.alert(L("Move the originals to the Trash?"), L("Each original goes to the Trash once its result is saved."),
                                buttons: [L("Move to Trash"), L("Cancel")], style: .warning, suppressionID: "batch-trash-originals", window: nil) == 0 else { return }
        }
        guard let resolved = askRunSettings(list.filter(\.enabled)) else { return }
        lastSetup = (list, o, title, automationID)
        var ctx = BatchContext(producer: AppInfo.producer)
        ctx.changeSignedFiles = changeSigned
        ctx.lenientRetry = lenientRetry
        ctx.parallel = resolved.contains { if case .makeSearchable = $0 { return true }; return false } ? 1 : parallel
        ctx.trash = { [gateway] u in try gateway.trash(u) }
        if resolved.contains(where: { if case .protect = $0 { return true }; return false }) {
            guard let user = gateway.ask(L("Protect with a Password"), L("Password to open the files (leave empty to only restrict changes):"), placeholder: "", secure: true, initial: "", okTitle: L("Next")),
                  let owner = gateway.ask(L("Protect with a Password"), L("Permissions password (needed to change the protection later):"), placeholder: "", secure: true, initial: "", okTitle: L("Protect")),
                  !(user.isEmpty && owner.isEmpty) else { message = L("Protect needs a password."); return }
            ctx.newPasswords = (user, owner.isEmpty ? nil : owner)
        }
        if let ocr = resolved.compactMap({ if case .makeSearchable(let o) = $0 { return o }; return nil }).first {
            let ids = ocr.languages.isEmpty ? [AppModel.shared.settings.settings.ocr.options.languages.first ?? "en-US"] : ocr.languages
            ctx.ocrEngine = AppModel.shared.ocrLanguages.engine(ids, ppi: Int(ocr.dpi))?.0 ?? (AppModel.shared.isSelfTest ? NoTextEngine() : nil)
        }
        // Passwords of protected inputs, asked once per file (answers kept for this run only).
        var asked: [URL: String] = [:]
        let gw = gateway
        let known = knownPasswords
        let askPassword: (URL) -> String? = { u in
            if let p = asked[u] ?? known[u.standardizedFileURL] { return p }
            var p: String?
            let ask = { p = gw.ask(String(format: L("“%@” is protected"), u.lastPathComponent), L("Its password (leave empty to skip the file):"), placeholder: "", secure: true, initial: "", okTitle: L("Open")) }
            if Thread.isMainThread { ask() } else { DispatchQueue.main.sync(execute: ask) }
            if let x = p, !x.isEmpty { asked[u] = x; return x }
            return nil
        }
        ctx.password = askPassword
        // A taken name, when the output says to ask: Replace / Keep Both / Skip / Stop, optionally for the rest.
        ctx.askConflict = { existing in
            var answer: (ConflictAnswer, forAll: Bool) = (.keepBoth, false)
            let ask = {
                let v = try? existing.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
                let size = ByteCountFormatter.string(fromByteCount: Int64(v?.fileSize ?? 0), countStyle: .file)
                let date = v?.contentModificationDate.map { DateFormatter.localizedString(from: $0, dateStyle: .medium, timeStyle: .short) } ?? ""
                let (i, all) = gw.alert(String(format: L("“%@” already exists"), existing.lastPathComponent),
                                        String(format: L("In “%@”. The existing file is %@, last changed %@."), existing.deletingLastPathComponent().lastPathComponent, size, date),
                                        buttons: [L("Replace"), L("Keep Both"), L("Skip"), L("Stop")], checkbox: L("Do the same for the rest of this run"), style: .warning)
                answer = ([ConflictAnswer.replace, .keepBoth, .skip, .stop][max(0, min(3, i))], all)
            }
            if Thread.isMainThread { ask() } else { DispatchQueue.main.sync(execute: ask) }
            return answer
        }
        // Pause steps: stop before each file until the user continues (or stops the run).
        var pausesOff = Set<Int>()
        let pauseLock = NSLock()
        ctx.pause = { text, name, index in
            pauseLock.lock(); let off = pausesOff.contains(index); pauseLock.unlock()
            if off { return true }
            var go = true
            let ask = {
                let (i, again) = gw.alert(text.isEmpty ? L("Paused") : text, String(format: L("Next file: “%@”."), name),
                                          buttons: [L("Continue"), L("Stop")], checkbox: L("Don’t pause here again in this run"))
                go = i == 0
                if go && again { pauseLock.lock(); pausesOff.insert(index); pauseLock.unlock() }
            }
            if Thread.isMainThread { ask() } else { DispatchQueue.main.sync(execute: ask) }
            return go
        }
        ctx.convert = { u in
            let made = try PDFCreate.convert(name: u.lastPathComponent, data: try Data(contentsOf: u), options: { var c = PDFCreate.ConvertOptions(); c.officeHost = gw; return c }())
            guard let first = made.first else { throw BatchError.skipped(L("Not a PDF.")) }
            return first.data
        }
        stopLock.lock(); stopRequested = false; stopLock.unlock()
        running = true; progress = 0; report = nil; message = ""
        let finish: (BatchReport) -> Void = { [weak self] r in
            guard let self else { return }
            self.running = false; self.report = r; self.current = ""
            self.message = r.summary + (r.logProblem.isEmpty ? "" : "\n" + r.logProblem)
            if let id = automationID, let i = self.library.automations.firstIndex(where: { $0.id == id }) {
                self.library.automations[i].runCount += 1; self.library.automations[i].lastRun = Date(); try? self.library.save()
            }
            if !AppModel.shared.isSelfTest, NSApp.isActive == false { gw.notify(title, r.summary) }
        }
        let work = { [weak self] () -> BatchReport in
            BatchRunner.run(inputs, steps: resolved, output: o, context: ctx, title: title, progress: { done, total, name in
                let up = { self?.progress = total == 0 ? 1 : Double(done) / Double(total); self?.current = name }
                if Thread.isMainThread { up() } else { DispatchQueue.main.async(execute: up) }
            }, cancelled: { self?.shouldStop ?? true })
        }
        if AppModel.shared.isSelfTest { finish(work()); return }
        DispatchQueue.global(qos: .userInitiated).async { let r = work(); DispatchQueue.main.async { finish(r) } }
    }

    /// The steps, output and title of the last run, so Retry and Resume run the same thing again.
    private(set) var lastSetup: (steps: [Automation.Step], output: BatchOutput, title: String, automationID: UUID?)?
    /// Runs the files that failed again (the others are done or were skipped on purpose).
    func retryFailed() { rerun(.failed, title: L("retry")) }
    /// Carries on with the files a stopped run didn't reach.
    func resume() { rerun(.stopped, title: L("resumed")) }
    private func rerun(_ status: BatchReport.Status, title suffix: String) {
        guard let r = report else { return }
        let again = r.entries.filter { $0.status == status }.map(\.input)
        guard !again.isEmpty else { return }
        let s = lastSetup ?? (steps, output, L("Batch run"), editing)
        let base = s.title.replacingOccurrences(of: #" \((retry|resumed)\)$"#, with: "", options: .regularExpression)
        run(files: again, steps: s.steps, output: s.output, title: base + " (" + suffix + ")", automationID: s.automationID)
    }
    func saveLog() {
        guard let r = report, let u = gateway.saveLocation(suggestedName: L("Batch log") + ".txt", types: [.plainText, .commaSeparatedText]) else { return }
        try? (u.pathExtension.lowercased() == "csv" ? r.csv : r.text).write(to: u, atomically: true, encoding: .utf8)
    }
    func showResults() { if let r = report, !r.outputs.isEmpty { gateway.reveal(r.outputs) } }

    // MARK: automations (T-A14.6, T-A14.9)

    var allAutomations: [Automation] { library.automations }
    func saveAsAutomation(_ name: String) {
        let n = name.trimmingCharacters(in: .whitespaces)
        guard !n.isEmpty else { return }
        if let id = editing, let i = library.automations.firstIndex(where: { $0.id == id }), library.automations[i].name == n {
            library.automations[i].steps = steps; library.automations[i].output = output; library.automations[i].includeSubfolders = includeSubfolders
        } else {
            var a = currentAutomation(name: library.freeName(n))
            a.summary = steps.map(\.step.title).joined(separator: " → ")
            library.automations.append(a)
            editing = a.id
        }
        selectedAutomation = editing
        saveLibrary()
    }
    func saveLibrary() { do { try library.save() } catch { message = errorText(error) } }
    func load(_ a: Automation) {
        steps = a.steps; output = a.output; includeSubfolders = a.includeSubfolders
        editing = library.automations.contains { $0.id == a.id } ? a.id : nil
        selectedStep = steps.isEmpty ? nil : 0
        message = String(format: L("“%@” is in the window: change it, then Save as Automation."), a.name)
    }
    func addSuggested(_ a: Automation) {
        var c = a; c.id = UUID(); c.name = library.freeName(a.name)
        library.automations.append(c); selectedAutomation = c.id; saveLibrary()
    }
    func delete(_ id: UUID) {
        library.automations.removeAll { $0.id == id }
        if editing == id { editing = nil }
        selectedAutomation = nil
        saveLibrary()
    }
    func duplicate(_ id: UUID) {
        guard let a = library.automations.first(where: { $0.id == id }) else { return }
        var c = a; c.id = UUID(); c.name = library.freeName(a.name); c.runCount = 0; c.lastRun = nil
        library.automations.append(c); saveLibrary()
    }
    func rename(_ id: UUID, to name: String) {
        guard let i = library.automations.firstIndex(where: { $0.id == id }), !name.isEmpty else { return }
        library.automations[i].name = library.freeName(name); saveLibrary()
    }
    /// Runs a saved automation on its files: chosen now, the open documents, or the ones saved with it (T-A14.46).
    func runAutomation(_ a: Automation) {
        if !a.instructions.isEmpty {
            guard gateway.alert(a.name, a.instructions, buttons: [L("Start"), L("Cancel")], style: .informational, suppressionID: nil, window: nil) == 0 else { return }
        }
        var inputs: [URL]
        switch a.inputs {
        case .choose: guard let u = gateway.chooseItems(folders: false, types: [.item], multiple: true) else { return }; inputs = u
        case .openDocuments: inputs = NSDocumentController.shared.documents.compactMap(\.fileURL)
        case .saved: inputs = a.savedPaths.map { URL(fileURLWithPath: $0) }
        }
        var o = BatchInputs.Options(); o.includeSubfolders = a.includeSubfolders; o.extensions = []
        inputs = BatchInputs.gather(inputs, options: o)
        guard !inputs.isEmpty else { message = L("There are no files to process."); return }
        run(files: inputs, steps: a.steps, output: a.output, title: a.name, automationID: library.automations.contains { $0.id == a.id } ? a.id : nil)
    }
    func exportAsk(_ ids: [UUID]) {
        let list = library.automations.filter { ids.contains($0.id) }
        guard !list.isEmpty, let u = gateway.saveLocation(suggestedName: (list.count == 1 ? list[0].name : L("Automations")) + ".json", types: [.json]) else { return }
        do { try Automation.export(list).write(to: u, options: .atomic) } catch { message = errorText(error) }
    }
    func importAsk() {
        guard let u = gateway.chooseItems(folders: false, types: [.json], multiple: false)?.first else { return }
        importFile(u)
    }
    func importFile(_ u: URL) {
        do {
            let r = try Automation.import(Data(contentsOf: u))
            for var a in r.automations { a.name = library.freeName(a.name); library.automations.append(a) }
            saveLibrary()
            message = r.unmapped == 0 ? String(format: L("Imported %d automations."), r.automations.count)
                : String(format: L("Imported %d automations with %d unmapped steps (left out)."), r.automations.count, r.unmapped)
        } catch { message = L("This file isn’t an automation file.") }
    }
}

// MARK: views

struct BatchView: View {
    @ObservedObject var model: BatchModel
    @State private var newName = ""
    var body: some View {
        HSplitView {
            AutomationListView(model: model).frame(minWidth: 200, idealWidth: 230, maxWidth: 320)
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    filesSection
                    stepsSection
                    outputSection
                    runSection
                }
                .padding(14)
            }
            .frame(minWidth: 460)
        }
        .frame(minWidth: 700, minHeight: 520)
    }

    var filesSection: some View {
        GroupBox(label: Text(L("Files")).font(.headline)) {
            VStack(alignment: .leading, spacing: 6) {
                List(selection: $model.selectedFiles) {
                    ForEach(model.files, id: \.self) { u in
                        HStack { Image(systemName: u.pathExtension.lowercased() == "pdf" ? "doc.richtext" : "doc"); Text(u.lastPathComponent); Spacer(); Text(u.deletingLastPathComponent().lastPathComponent).foregroundColor(.secondary) }
                    }
                    .onMove(perform: model.moveFiles)
                }
                .frame(minHeight: 110, maxHeight: 180)
                .onDrop(of: [.fileURL], isTargeted: nil) { providers in
                    for p in providers { _ = p.loadObject(ofClass: URL.self) { u, _ in if let u { DispatchQueue.main.async { model.add([u]) } } } }
                    return true
                }
                HStack {
                    Button(L("Add Files…"), action: model.addFilesAsk)
                    Button(L("Add Folder…"), action: model.addFolderAsk)
                    Button(L("Add Open Documents"), action: model.addOpenDocuments)
                    Toggle(L("Include subfolders"), isOn: $model.includeSubfolders)
                    Spacer()
                    Button(L("Remove"), action: model.removeSelected).disabled(model.selectedFiles.isEmpty)
                    Button(L("Clear"), action: model.clearFiles).disabled(model.files.isEmpty)
                }
                Text(String(format: L("%d files"), model.files.count)).font(.caption).foregroundColor(.secondary)
            }
        }
    }

    var stepsSection: some View {
        GroupBox(label: Text(L("Steps")).font(.headline)) {
            VStack(alignment: .leading, spacing: 6) {
                List(selection: $model.selectedStep) {
                    ForEach(Array(model.steps.enumerated()), id: \.offset) { i, s in
                        HStack {
                            Button { if model.steps.indices.contains(i) { model.steps[i].enabled.toggle() } } label: {
                                Image(systemName: s.enabled ? "checkmark.square" : "square")
                            }.buttonStyle(.plain).help(s.enabled ? L("Turn this step off (it stays in the list)") : L("Turn this step on"))
                            Text("\(i + 1).").foregroundColor(.secondary).monospacedDigit()
                            Text(s.step.title).strikethrough(!s.enabled).foregroundColor(s.enabled ? .primary : .secondary)
                            if s.askWhenRun { Image(systemName: "questionmark.bubble").help(L("Asked when it runs")) }
                        }.tag(i)
                    }
                }
                .frame(minHeight: 90, maxHeight: 160)
                HStack {
                    Menu(L("Add Step")) {
                        ForEach(BatchModel.stepChoices.indices, id: \.self) { i in Button(BatchModel.stepChoices[i].0) { model.addStep(BatchModel.stepChoices[i].1()) } }
                    }.frame(width: 120)
                    Button(L("Remove"), action: model.removeStep).disabled(model.selectedStep == nil)
                    Button { model.moveStep(-1) } label: { Image(systemName: "arrow.up") }.disabled((model.selectedStep ?? 0) == 0)
                    Button { model.moveStep(1) } label: { Image(systemName: "arrow.down") }.disabled(model.selectedStep.map { $0 >= model.steps.count - 1 } ?? true)
                }
                if let i = model.selectedStep, model.steps.indices.contains(i) {
                    StepEditor(step: $model.steps[i]).padding(.top, 4)
                }
                ForEach(model.problems, id: \.self) { Text($0).font(.caption).foregroundColor(.red) }
            }
        }
    }

    var outputSection: some View {
        GroupBox(label: Text(L("Output")).font(.headline)) {
            Form {
                Picker(L("Save to"), selection: $model.output.folder) {
                    Text(L("Next to each original")).tag(BatchOutput.Folder.beside)
                    Text(L("A subfolder next to each original")).tag(BatchOutput.Folder.subfolder)
                    Text(L("A folder I choose")).tag(BatchOutput.Folder.chosen)
                    Text(L("Over the originals")).tag(BatchOutput.Folder.replaceOriginal)
                }
                if model.output.folder == .subfolder { TextField(L("Subfolder name"), text: $model.output.subfolderName) }
                if model.output.folder == .chosen {
                    HStack {
                        Text(model.output.chosenPath.isEmpty ? L("No folder chosen") : (model.output.chosenPath as NSString).abbreviatingWithTildeInPath).lineLimit(1).truncationMode(.middle)
                        Button(L("Choose…")) { if let u = model.gateway.chooseItems(folders: true, types: [], multiple: false)?.first { model.output.chosenPath = u.path } }
                    }
                }
                if model.output.folder != .replaceOriginal {
                    TextField(L("File names"), text: $model.output.name.pattern)
                    Text(L("{name} original name, {tool} what was done, {n} or {n:3} a counter, {date}, {time}, {title}, {pages}, {folder}")).font(.caption).foregroundColor(.secondary)
                    Picker(L("If a file exists"), selection: $model.output.conflict) {
                        Text(L("Keep both (add a number)")).tag(BatchOutput.Conflict.keepBoth)
                        Text(L("Replace it")).tag(BatchOutput.Conflict.overwrite)
                        Text(L("Skip the file")).tag(BatchOutput.Conflict.skip)
                        Text(L("Ask each time")).tag(BatchOutput.Conflict.ask)
                    }
                    Toggle(L("A new dated folder for each run"), isOn: $model.output.folderPerRun)
                    Picker(L("Originals afterwards"), selection: $model.output.sourceAfter) {
                        Text(L("Keep them")).tag(BatchOutput.SourceAfter.keep)
                        Text(L("Move to a folder")).tag(BatchOutput.SourceAfter.move)
                        Text(L("Move to the Trash")).tag(BatchOutput.SourceAfter.trash)
                    }
                    if model.output.sourceAfter == .move {
                        HStack {
                            Text(model.output.movePath.isEmpty ? L("No folder chosen") : (model.output.movePath as NSString).abbreviatingWithTildeInPath).lineLimit(1).truncationMode(.middle)
                            Button(L("Choose…")) { if let u = model.gateway.chooseItems(folders: true, types: [], multiple: false)?.first { model.output.movePath = u.path } }
                        }
                    }
                }
                Toggle(L("Change signed files (their signatures will no longer be valid)"), isOn: $model.changeSigned)
                Toggle(L("Try damaged files again after repairing them"), isOn: $model.lenientRetry)
                Toggle(L("Stop at the first file that fails"), isOn: $model.output.stopOnFailure)
                Toggle(L("Save a log of each run with the results"), isOn: $model.output.saveLog)
                Stepper(String(format: L("Files at the same time: %d"), model.parallel), value: $model.parallel, in: 1...8)
            }
        }
    }

    var runSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                if model.running {
                    ProgressView(value: model.progress).frame(width: 200)
                    Text(model.current).lineLimit(1).truncationMode(.middle)
                    Button(L("Stop"), action: model.requestStop)
                } else {
                    Button(L("Run")) { model.run() }.keyboardShortcut(.defaultAction).disabled(model.files.isEmpty || model.steps.isEmpty)
                    TextField(L("Automation name"), text: $newName).frame(width: 180)
                    Button(L("Save as Automation")) { model.saveAsAutomation(newName.isEmpty ? L("My Automation") : newName) }.disabled(model.steps.isEmpty)
                }
            }
            if !model.message.isEmpty { Text(model.message).font(.callout) }
            if let r = model.report {
                GroupBox(label: Text(L("Report")).font(.headline)) {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(Array(r.entries.enumerated()), id: \.offset) { _, e in
                            HStack(alignment: .top) {
                                Image(systemName: e.status == .done ? "checkmark.circle.fill" : e.status == .skipped ? "arrow.uturn.right.circle" : e.status == .stopped ? "pause.circle" : "xmark.octagon.fill")
                                    .foregroundColor(e.status == .done ? .green : e.status == .skipped ? .orange : e.status == .stopped ? .secondary : .red)
                                VStack(alignment: .leading) {
                                    Text(e.input.lastPathComponent)
                                    if !e.message.isEmpty { Text(e.message).font(.caption).foregroundColor(.secondary) }
                                    if !e.outputs.isEmpty { Text("→ " + e.outputs.map(\.lastPathComponent).joined(separator: ", ")).font(.caption).foregroundColor(.secondary) }
                                }
                            }
                        }
                        HStack {
                            Button(L("Show Results"), action: model.showResults).disabled(r.outputs.isEmpty)
                            Button(L("Save Log…"), action: model.saveLog)
                            Button(L("Retry Failed"), action: model.retryFailed).disabled(r.count(.failed) == 0)
                            if r.count(.stopped) > 0 { Button(L("Resume"), action: model.resume).help(L("Process the files the stopped run didn’t reach")) }
                        }
                    }
                }
            }
        }
    }
}

struct AutomationListView: View {
    @ObservedObject var model: BatchModel
    @State private var renaming: UUID?
    @State private var newName = ""
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            List(selection: $model.selectedAutomation) {
                Section(L("My Automations")) {
                    if model.library.automations.isEmpty { Text(L("None yet: build steps, then Save as Automation, or add a suggested one.")).font(.caption).foregroundColor(.secondary) }
                    ForEach(model.library.automations) { a in
                        VStack(alignment: .leading) {
                            Label(a.name, systemImage: a.symbol)
                            if a.runCount > 0 { Text(String(format: L("Run %d times"), a.runCount)).font(.caption2).foregroundColor(.secondary) }
                        }
                        .tag(a.id)
                        .contextMenu {
                            Button(L("Run…")) { model.runAutomation(a) }
                            Button(L("Edit in Window")) { model.load(a) }
                            Button(L("Duplicate")) { model.duplicate(a.id) }
                            Button(L("Export…")) { model.exportAsk([a.id]) }
                            Divider()
                            Button(L("Delete")) { model.delete(a.id) }
                        }
                    }
                }
                Section(L("Suggested")) {
                    ForEach(Automation.suggested, id: \.name) { a in
                        Label(a.name, systemImage: a.symbol).help(a.summary)
                            .contextMenu {
                                Button(L("Add to My Automations")) { model.addSuggested(a) }
                                Button(L("Edit in Window")) { model.load(a) }
                            }
                            .onTapGesture(count: 2) { model.addSuggested(a) }
                    }
                }
            }
            HStack {
                Button(L("Run…")) { if let a = selected { model.runAutomation(a) } }.disabled(selected == nil || model.running)
                Button(L("Edit")) { if let a = selected { model.load(a) } }.disabled(selected == nil)
                Menu(L("More")) {
                    Button(L("Import…"), action: model.importAsk)
                    Button(L("Export All…")) { model.exportAsk(model.library.automations.map(\.id)) }.disabled(model.library.automations.isEmpty)
                    Button(L("Delete")) { if let a = selected { model.delete(a.id) } }.disabled(selected == nil)
                }.frame(width: 70)
            }
            .padding(.horizontal, 8).padding(.bottom, 8)
            if let a = selected, !a.summary.isEmpty { Text(a.summary).font(.caption).foregroundColor(.secondary).padding(.horizontal, 8) }
        }
    }
    var selected: Automation? { model.library.automations.first { $0.id == model.selectedAutomation } }
}

/// Settings of one step.
struct StepEditor: View {
    @Binding var step: Automation.Step
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            editor
            if BatchModel.mainValue(step.step).0 != nil {
                Toggle(L("Ask for this when it runs"), isOn: $step.askWhenRun)
            }
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 6).fill(Color.secondary.opacity(0.08)))
    }

    @ViewBuilder var editor: some View {
        switch step.step {
        case .compress(let o):
            Picker(L("Quality"), selection: Binding(get: { PDFOptimizer.Preset.allCases.first { PDFOptimizer.Options(preset: $0) == o } ?? .medium },
                                                    set: { step.step = .compress(PDFOptimizer.Options(preset: $0)) })) {
                ForEach(PDFOptimizer.Preset.allCases, id: \.self) { Text($0.rawValue.capitalized).tag($0) }
            }
        case .makeSearchable(let o):
            TextField(L("Languages (e.g. en-US, de-DE; empty = the app’s setting)"), text: Binding(get: { o.languages.joined(separator: ", ") }, set: {
                var n = o; n.languages = $0.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }; step.step = .makeSearchable(n)
            }))
            Picker(L("Pages that already have text"), selection: Binding(get: { o.mode }, set: { var n = o; n.mode = $0; step.step = .makeSearchable(n) })) {
                Text(L("Leave them")).tag(OCRProcessor.PageMode.skipText)
                Text(L("Read them again")).tag(OCRProcessor.PageMode.redoAll)
                Text(L("Skip the file")).tag(OCRProcessor.PageMode.stopIfText)
            }
        case .rotate(let d, let p):
            Picker(L("Turn"), selection: Binding(get: { d }, set: { step.step = .rotate(degrees: $0, pages: p) })) {
                Text(L("90° right")).tag(90); Text("180°").tag(180); Text(L("90° left")).tag(270)
            }
            TextField(L("Pages (empty = all; 1, 3-5, ^1 for the last)"), text: Binding(get: { p }, set: { step.step = .rotate(degrees: d, pages: $0) }))
        case .deletePages(let p):
            TextField(L("Pages to delete (1, 3-5, ^1 for the last)"), text: Binding(get: { p }, set: { step.step = .deletePages($0) }))
        case .keepPages(let p):
            TextField(L("Pages to keep (1, 3-5, ^1 for the last)"), text: Binding(get: { p }, set: { step.step = .keepPages($0) }))
        case .pageMark(.watermark(let w)):
            TextField(L("Watermark text"), text: Binding(get: { if case .text(let t) = w.source { return t }; return "" }, set: {
                var n = w; n.source = .text($0); step.step = .pageMark(.watermark(n))
            }))
            Slider(value: Binding(get: { w.placement.opacity }, set: { var n = w; n.placement.opacity = $0; step.step = .pageMark(.watermark(n)) }), in: 0.05...1) { Text(L("Opacity")) }
        case .pageMark(.headerFooter(let h)):
            let i = h.texts.firstIndex { !$0.isEmpty } ?? 4
            TextField(L("Text ({page}, {pages}, {date}, {file})"), text: Binding(get: { h.texts[i] }, set: { var n = h; n.texts[i] = $0; step.step = .pageMark(.headerFooter(n)) }))
            Picker(L("Place"), selection: Binding(get: { i }, set: { j in var n = h; let t = n.texts[i]; n.texts[i] = ""; n.texts[j] = t; step.step = .pageMark(.headerFooter(n)) })) {
                Text(L("Top left")).tag(0); Text(L("Top centre")).tag(1); Text(L("Top right")).tag(2)
                Text(L("Bottom left")).tag(3); Text(L("Bottom centre")).tag(4); Text(L("Bottom right")).tag(5)
            }
        case .metadata(let m):
            Toggle(L("Remove all document properties"), isOn: Binding(get: { m.clearAll }, set: { var n = m; n.clearAll = $0; step.step = .metadata(n) }))
            if !m.clearAll {
                optionalField(L("Title"), m.title) { var n = m; n.title = $0; step.step = .metadata(n) }
                optionalField(L("Author"), m.author) { var n = m; n.author = $0; step.step = .metadata(n) }
                optionalField(L("Subject"), m.subject) { var n = m; n.subject = $0; step.step = .metadata(n) }
                optionalField(L("Keywords"), m.keywords) { var n = m; n.keywords = $0; step.step = .metadata(n) }
                Text(L("Empty fields are left as they are; {name}, {date} and {title} are filled in.")).font(.caption).foregroundColor(.secondary)
            }
        case .removeHidden(let kinds):
            ForEach(DocumentSanitizer.Kind.allCases) { k in
                Toggle(k.title, isOn: Binding(get: { kinds.contains(k) }, set: { var n = kinds; if $0 { n.insert(k) } else { n.remove(k) }; step.step = .removeHidden(n) }))
            }
        case .standard(let o):
            Picker(L("Standard"), selection: Binding(get: { o.standard }, set: { var n = o; n.standard = $0; step.step = .standard(n) })) {
                Text(L("Automatic (the PDF/A level that fits)")).tag(PDFStandard?.none)
                ForEach(PDFStandard.allCases, id: \.self) { Text($0.title).tag(PDFStandard?.some($0)) }
            }
        case .protect:
            Text(L("The passwords are asked when the run starts; they are never saved with the steps.")).font(.caption)
        case .removeProtection:
            Text(L("Each file’s permissions password is asked; files opened without it are skipped.")).font(.caption)
        case .split(let n):
            Stepper(String(format: L("Pages in each part: %d"), n), value: Binding(get: { n }, set: { step.step = .split(everyPages: $0) }), in: 1...10_000)
        case .export(let e):
            Picker(L("Format"), selection: Binding(get: { e.format }, set: { var x = e; x.format = $0; step.step = .export(x) })) {
                ForEach(BatchExport.Format.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            if e.format.isPicture {
                Stepper(String(format: L("Resolution: %d ppi"), Int(e.dpi)), value: Binding(get: { e.dpi }, set: { var x = e; x.dpi = $0; step.step = .export(x) }), in: 36...600, step: 12)
            }
        case .pause(let t):
            TextField(L("Message"), text: Binding(get: { t }, set: { step.step = .pause($0) }))
            Text(L("The run stops before each file and shows this message until you continue. Watch folders and the command line don’t stop here.")).font(.caption).foregroundColor(.secondary)
        default:
            Text(L("This step has no settings.")).font(.caption).foregroundColor(.secondary)
        }
    }

    func optionalField(_ label: String, _ value: String?, _ set: @escaping (String?) -> Void) -> some View {
        TextField(label, text: Binding(get: { value ?? "" }, set: { set($0.isEmpty ? nil : $0) }))
    }
}

extension AppDelegate {
    @objc func showBatchTool(_ s: Any?) {
        ToolWindow.show(id: "batch", title: L("Batch Actions"), size: NSSize(width: 900, height: 760)) { BatchView(model: AppDelegate.batchModel) }
    }
    static let batchModel = BatchModel()
}
