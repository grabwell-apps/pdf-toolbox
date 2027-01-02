import AppKit
import PDFKit
import SwiftUI
import UniformTypeIdentifiers
import PDFToolboxCore

/// Print to our app (M19; T-A9.75–T-A9.80, T-A14.30, T-A10.25): the print dialog's PDF menu gets a "Send to…"
/// entry; printed documents arrive in the Print Assistant, open as new documents, or are saved on their own.
final class PrintAssistantModel: ObservableObject {
    static let shared = PrintAssistantModel()

    @Published var jobs: [PrintJob] = []
    @Published var selection = Set<UUID>()
    @Published var settings: PrintSettings
    @Published var message = ""
    @Published private(set) var serviceInstalled = false
    /// Where the print menu entry goes (~/Library/PDF Services); the self-test points it at a scratch folder.
    var servicesFolder: URL
    var inbox: URL { PrintJobs.inbox(dataFolder: AppModel.shared.dataFolder) }
    /// The folder of this user's own in /tmp where the print menu entry leaves jobs (the print sandbox can't write
    /// to the inbox); the self-test points it at a scratch folder.
    var staging = PrintJobs.staging(bundleID: AppInfo.bundleID)
    /// Opens a job as a new document (the self-test records it instead).
    var openDocument: (PrintJob, Data) -> Void = { j, d in
        guard let f = try? PDFFile(data: d), let doc = ScanImport.openAsNewDocument(f) else { return }
        doc.displayName = j.name
    }
    /// Brings the assistant forward (not in the self-test).
    var showWindow: () -> Void = { (NSApp.delegate as? AppDelegate)?.showPrintAssistant(nil) }
    private var watchers: [DispatchSourceFileSystemObject] = []
    var gateway: SystemGateway { AppModel.shared.gateway }

    init() {
        settings = AppModel.shared.settings.settings.printing
        servicesFolder = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/PDF Services", isDirectory: true)
        serviceInstalled = PrintJobs.serviceInstalled(folder: servicesFolder, appName: AppInfo.name)
    }

    func remember() { let s = settings; AppModel.shared.settings.update { $0.printing = s } }

    // MARK: the print menu entry

    func installService() {
        do {
            try PrintJobs.installService(folder: servicesFolder, staging: staging, bundleID: AppInfo.bundleID, appName: AppInfo.name)
            PrintJobs.prepareStaging(staging)
            serviceInstalled = true
            message = String(format: L("“%@” is now in the PDF menu of every app’s print dialog."), PrintJobs.serviceName(appName: AppInfo.name))
        } catch {
            message = String(format: L("The entry couldn’t be added: %@"), error.localizedDescription)
        }
    }

    func removeService() {
        do {
            try PrintJobs.removeService(folder: servicesFolder, appName: AppInfo.name)
            serviceInstalled = false
            message = L("The entry was taken out of the print dialog.")
        } catch { message = error.localizedDescription }
    }

    // MARK: the inbox

    /// Watches the inbox and the hand-over folder while the app runs, and looks once now. An entry written by an
    /// earlier version is brought up to date first (it's our own file, in the user's PDF Services folder).
    func startWatching() {
        if serviceInstalled { try? PrintJobs.installService(folder: servicesFolder, staging: staging, bundleID: AppInfo.bundleID, appName: AppInfo.name) }
        try? FileManager.default.createDirectory(at: inbox, withIntermediateDirectories: true)
        let privateStaging = PrintJobs.prepareStaging(staging)
        checkInbox()
        for folder in [inbox] + (privateStaging ? [staging] : []) {
            let fd = open(folder.path, O_EVTONLY)
            guard fd >= 0 else { continue }
            let src = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: .write, queue: .main)
            src.setEventHandler { [weak self] in
                // The copy is renamed into place when it's complete; a moment later everything is there.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { self?.checkInbox() }
            }
            src.setCancelHandler { close(fd) }
            src.resume()
            watchers.append(src)
        }
    }

    /// Takes new jobs from the hand-over folder and the inbox and does what the settings (or the job's codes) say.
    func checkInbox() {
        PrintJobs.collect(from: staging, into: inbox)
        let known = Set(jobs.map(\.file.path))
        let new = PrintJobs.waiting(in: inbox, settings: settings).filter { !known.contains($0.file.path) }
        guard !new.isEmpty else { return }
        var show = false
        for j in new {
            let action = j.codes["action"].flatMap { code -> PrintSettings.After? in
                switch code.lowercased() { case "save": return .saveAutomatically; case "open": return .openInApp; case "assistant": return .assistant; default: return nil }
            } ?? settings.after
            switch action {
            case .assistant: jobs.append(j); show = true
            case .openInApp:
                do { openDocument(j, try prepared(j)); PrintJobs.discard(j) }
                catch { jobs.append(j); show = true; message = String(format: L("“%@” couldn’t be opened: %@"), j.name, "\(error)") }
            case .saveAutomatically:
                if save(j, askWhere: false) == nil { jobs.append(j); show = true }
            }
        }
        if show { showWindow() }
    }

    // MARK: saving

    var automation: Automation? {
        guard !settings.automation.isEmpty else { return nil }
        return AutomationLibrary(url: AppModel.shared.dataFolder.appendingPathComponent("Automations.json")).automations.first { $0.name == settings.automation }
    }

    func automation(for j: PrintJob) -> Automation? {
        if let name = j.codes["automation"] {
            return AutomationLibrary(url: AppModel.shared.dataFolder.appendingPathComponent("Automations.json")).automations.first { $0.name == name }
        }
        return automation
    }

    func context() -> BatchContext {
        var c = BatchContext(producer: AppInfo.producer)
        c.ocrEngine = AppModel.shared.readTextEngineOverride ?? AppModel.shared.ocrLanguages.engine(AppModel.shared.settings.settings.ocr.options.languages, ppi: 300)?.0
        return c
    }

    func prepared(_ j: PrintJob) throws -> Data {
        try PrintJobs.prepare(j, settings: settings, automation: automation(for: j), context: context())
    }

    func clash(for j: PrintJob) -> PrintSettings.Clash {
        j.codes["clash"].flatMap { PrintSettings.Clash(rawValue: $0.lowercased()) } ?? settings.clash
    }

    /// Saves one job (automatically into the folder, or asking where); returns the file, or nil when it wasn't saved.
    @discardableResult
    func save(_ j: PrintJob, askWhere: Bool) -> URL? {
        do {
            let data = try prepared(j)
            var target = PrintJobs.folder(for: j, settings: settings).appendingPathComponent(j.name).appendingPathExtension("pdf")
            if askWhere {
                guard let u = gateway.saveLocation(suggestedName: j.name + ".pdf", types: [.pdf]) else { return nil }
                target = u
                try data.write(to: u, options: .atomic)
            } else {
                do {
                    target = try PrintJobs.save(data, to: target, clash: clash(for: j), producer: AppInfo.producer)
                } catch PrintJobs.SaveProblem.exists {
                    // "Ask for another name".
                    guard let u = gateway.saveLocation(suggestedName: j.name + ".pdf", types: [.pdf]) else { return nil }
                    target = u
                    try data.write(to: u, options: .atomic)
                }
            }
            finished([j], saved: target)
            return target
        } catch {
            message = String(format: L("“%@” wasn’t saved: %@"), j.name, "\(error)")
            return nil
        }
    }

    /// After saving: the jobs leave the inbox and the list; open, reveal and the command follow (T-A14.30).
    func finished(_ done: [PrintJob], saved url: URL) {
        for j in done { PrintJobs.discard(j) }
        let ids = Set(done.map(\.id))
        jobs.removeAll { ids.contains($0.id) }
        selection.subtract(ids)
        message = String(format: L("Saved: %@"), url.lastPathComponent)
        if settings.openAfterSaving { gateway.afterSaving([url], open: true) }
        else if settings.revealAfterSaving { gateway.afterSaving([url], open: false) }
        let cmd = settings.commandAfterSaving.trimmingCharacters(in: .whitespaces)
        if !cmd.isEmpty {
            // The saved file is $1 of the command the user typed.
            let r = gateway.runProcess(URL(fileURLWithPath: "/bin/zsh"), ["-c", cmd, "zsh", url.path], timeout: 120)
            if r.status != 0 { message += " " + String(format: L("The command after saving ended with an error (%d): %@"), Int(r.status), r.output.trimmingCharacters(in: .whitespacesAndNewlines)) }
        }
        if jobs.isEmpty, settings.closeAssistantAfterSaving { ToolWindow.open["print-assistant"]?.close() }
    }

    var selected: [PrintJob] { jobs.filter { selection.contains($0.id) } }

    func saveSelected(askWhere: Bool) {
        let list = selected.isEmpty ? jobs : selected
        for j in list { if save(j, askWhere: askWhere) == nil, askWhere { break } }
    }

    /// The chosen jobs (or all) joined in list order into one PDF (T-A9.80).
    func saveCombined() {
        let list = selected.count > 1 ? selected : jobs
        guard list.count > 1 else { message = L("Choose two or more printed documents to join."); return }
        do {
            let joined = try PrintJobs.combine(list, producer: AppInfo.producer)
            let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("gpdf-print-\(UUID().uuidString).pdf")
            try joined.write(to: tmp)
            defer { try? FileManager.default.removeItem(at: tmp) }
            var whole = list[0]
            whole.file = tmp; whole.pages = list.reduce(0) { $0 + $1.pages }
            whole.codes = list.reduce(into: [:]) { r, j in r.merge(j.codes) { a, _ in a } }
            if !settings.joinedTakesFirstName { whole.name = list[0].name + " " + L("combined") }
            let data = try prepared(whole)
            var target = PrintJobs.folder(for: whole, settings: settings).appendingPathComponent(whole.name).appendingPathExtension("pdf")
            do { target = try PrintJobs.save(data, to: target, clash: clash(for: whole), producer: AppInfo.producer) }
            catch PrintJobs.SaveProblem.exists {
                guard let u = gateway.saveLocation(suggestedName: whole.name + ".pdf", types: [.pdf]) else { return }
                target = u; try data.write(to: u, options: .atomic)
            }
            finished(list, saved: target)
        } catch {
            message = String(format: L("The documents couldn’t be joined: %@"), "\(error)")
        }
    }

    func openSelected() {
        for j in selected.isEmpty ? jobs : selected {
            do { openDocument(j, try prepared(j)); finishedOpening(j) } catch { message = "\(error)" }
        }
    }

    func finishedOpening(_ j: PrintJob) {
        PrintJobs.discard(j)
        jobs.removeAll { $0.id == j.id }; selection.remove(j.id)
    }

    // MARK: the list (T-A9.79)

    func removeSelected() {
        guard !selected.isEmpty else { return }
        let n = selected.count
        guard gateway.alert(n == 1 ? L("Remove this printed document?") : String(format: L("Remove %d printed documents?"), n),
                            L("It is deleted without being saved."), buttons: [L("Remove"), L("Cancel")], style: .warning, suppressionID: nil, window: nil) == 0 else { return }
        for j in selected { PrintJobs.discard(j) }
        jobs.removeAll { selection.contains($0.id) }
        selection = []
    }

    func move(_ offset: Int) {
        guard selection.count == 1, let k = jobs.firstIndex(where: { selection.contains($0.id) }) else { return }
        let to = k + offset
        guard jobs.indices.contains(to) else { return }
        jobs.swapAt(k, to)
    }

    func sortByName() { jobs.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending } }
    func sortByTime() { jobs.sort { $0.date < $1.date } }

    func rename(_ id: UUID, to name: String) {
        guard let k = jobs.firstIndex(where: { $0.id == id }) else { return }
        let safe = NameTemplate.safe(name)
        jobs[k].name = safe.isEmpty ? jobs[k].name : safe
    }

    /// Names from the template again (after changing it).
    func renameFromTemplate() {
        for k in jobs.indices { jobs[k].name = PrintNaming.expand(settings.nameTemplate, job: jobs[k], counter: k + 1) }
    }

    /// PDFs added by hand join the list (copied into the inbox, so the originals stay as they are).
    func addFiles(_ urls: [URL]) {
        try? FileManager.default.createDirectory(at: inbox, withIntermediateDirectories: true)
        let before = settings.after
        settings.after = .assistant
        defer { settings.after = before }
        for u in urls {
            let id = "added-\(UUID().uuidString.prefix(8))"
            let dst = inbox.appendingPathComponent(id).appendingPathExtension("pdf")
            guard (try? FileManager.default.copyItem(at: u, to: dst)) != nil else { continue }
            try? "\(u.deletingPathExtension().lastPathComponent)\n".write(to: dst.deletingPathExtension().appendingPathExtension("info"), atomically: true, encoding: .utf8)
        }
        checkInbox()
    }

    func addFilesAsk() { if let u = gateway.chooseItems(folders: false, types: [.pdf], multiple: true) { addFiles(u) } }

    func chooseFolder() {
        if let u = gateway.chooseItems(folders: true, types: [], multiple: false)?.first { settings.folder = u.path; remember() }
    }

    func example() -> String {
        let j = jobs.first ?? PrintJob(file: URL(fileURLWithPath: "/x.pdf"), title: L("Quarterly report"), app: "Pages", date: Date(), pages: 3, name: "")
        return PrintNaming.expand(settings.nameTemplate, job: j, counter: 1) + ".pdf"
    }

    func preview(_ j: PrintJob) -> NSImage? {
        PDFDocument(url: j.file)?.page(at: 0)?.thumbnail(of: NSSize(width: 360, height: 460), for: .cropBox)
    }
}

extension AppDelegate {
    @objc func showPrintAssistant(_ s: Any?) {
        ToolWindow.show(id: "print-assistant", title: L("Print Assistant"), size: NSSize(width: 900, height: 640)) { PrintAssistantView(model: PrintAssistantModel.shared) }
        if !AppModel.shared.isSelfTest { NSApp.activate(ignoringOtherApps: true) }
    }
}

// MARK: views

struct PrintAssistantView: View {
    @ObservedObject var model: PrintAssistantModel
    @State private var showingSettings = false

    var body: some View {
        VStack(spacing: 0) {
            if !model.serviceInstalled {
                HStack {
                    Image(systemName: "printer")
                    Text(String(format: L("Add “%@” to the PDF menu of the print dialog to print from any app into this window."), PrintJobs.serviceName(appName: AppInfo.name)))
                        .font(.callout).fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    // The button keeps its full width; the sentence wraps instead.
                    Button(L("Add to Print Dialog")) { model.installService() }.fixedSize().layoutPriority(1)
                }.padding(10).background(Color.accentColor.opacity(0.08))
                Divider()
            }
            HSplitView {
                list.frame(minWidth: 420)
                preview.frame(minWidth: 240, idealWidth: 300)
            }
            Divider()
            HStack {
                Text(model.message).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                Spacer()
                Button(L("Settings…")) { showingSettings = true }
                Button(L("Open")) { model.openSelected() }.disabled(model.jobs.isEmpty)
                Button(L("Join and Save")) { model.saveCombined() }.disabled(model.jobs.count < 2)
                Button(L("Save As…")) { model.saveSelected(askWhere: true) }.disabled(model.jobs.isEmpty)
                Button(L("Save")) { model.saveSelected(askWhere: false) }.keyboardShortcut(.defaultAction).disabled(model.jobs.isEmpty)
            }.padding(10)
        }
        .frame(minWidth: 760, minHeight: 440)
        .sheet(isPresented: $showingSettings) { PrintSettingsView(model: model) }
    }

    var list: some View {
        VStack(spacing: 0) {
            Table(model.jobs, selection: $model.selection) {
                TableColumn(L("Save as")) { j in
                    TextField("", text: Binding(get: { j.name }, set: { model.rename(j.id, to: $0) })).textFieldStyle(.plain)
                }
                TableColumn(L("Printed from")) { j in Text(j.app.isEmpty ? "—" : j.app) }.width(110)
                TableColumn(L("Pages")) { j in Text("\(j.pages)") }.width(50)
                TableColumn(L("Time")) { j in Text(j.date, style: .time) }.width(70)
            }
            .overlay {
                if model.jobs.isEmpty {
                    Text(L("Nothing printed yet. Choose “Send to…” in the PDF menu of any print dialog, or add PDFs here."))
                        .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center).padding(30)
                }
            }
            HStack(spacing: 6) {
                Button { model.addFilesAsk() } label: { Image(systemName: "plus") }.help(L("Add PDFs"))
                Button { model.removeSelected() } label: { Image(systemName: "minus") }.help(L("Remove")).disabled(model.selection.isEmpty)
                Button { model.move(-1) } label: { Image(systemName: "arrow.up") }.help(L("Move Up")).disabled(model.selection.count != 1)
                Button { model.move(1) } label: { Image(systemName: "arrow.down") }.help(L("Move Down")).disabled(model.selection.count != 1)
                Menu(L("Sort")) {
                    Button(L("By Name")) { model.sortByName() }
                    Button(L("By Time Printed")) { model.sortByTime() }
                }.fixedSize()
                Spacer()
                Button(L("Name from Template")) { model.renameFromTemplate() }.disabled(model.jobs.isEmpty)
            }.padding(6).buttonStyle(.borderless)
        }
    }

    var preview: some View {
        VStack {
            if let j = model.selected.first ?? model.jobs.first, let img = model.preview(j) {
                Image(nsImage: img).resizable().scaledToFit().border(Color.secondary.opacity(0.3)).padding(10)
                Text(j.title).font(.caption).lineLimit(2)
                if !j.codes.isEmpty {
                    Text(j.codes.sorted { $0.key < $1.key }.map { "\($0.key): \($0.value)" }.joined(separator: "\n")).font(.caption2).foregroundStyle(.secondary)
                }
            } else {
                Text(L("No preview")).foregroundStyle(.secondary)
            }
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct PrintSettingsView: View {
    @ObservedObject var model: PrintAssistantModel
    @Environment(\.dismiss) var dismiss
    var automations: [String] { AutomationLibrary(url: AppModel.shared.dataFolder.appendingPathComponent("Automations.json")).automations.map(\.name) }

    var body: some View {
        let s = $model.settings
        ScrollView {
            Form {
                Section(L("When something is printed")) {
                    Picker(L("Then"), selection: s.after) { ForEach(PrintSettings.After.allCases, id: \.self) { Text($0.title).tag($0) } }
                    HStack {
                        Text(L("Folder")); Spacer()
                        Text(model.settings.folder.isEmpty ? L("Documents") : (model.settings.folder as NSString).abbreviatingWithTildeInPath).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                        Button(L("Choose…")) { model.chooseFolder() }
                    }
                    TextField(L("File name"), text: s.nameTemplate)
                    Text(String(format: L("Example: %@"), model.example())).font(.caption).foregroundStyle(.secondary)
                    Text(L("Fields: {title} {app} {date} {time} {computer} {user} {pages} {n} {env:NAME}. Dates take a format: {date:d MMM yyyy}.")).font(.caption2).foregroundStyle(.secondary)
                    let bad = PrintNaming.badCharacters(model.settings.nameTemplate)
                    if !bad.isEmpty { Text(String(format: L("These characters can’t be in a file name and become dashes: %@"), bad)).font(.caption).foregroundColor(.orange) }
                    Picker(L("If the file exists"), selection: s.clash) { ForEach(PrintSettings.Clash.allCases, id: \.self) { Text($0.title).tag($0) } }
                }
                Section(L("Before saving")) {
                    Picker(L("Run automation"), selection: s.automation) {
                        Text(L("None")).tag("")
                        ForEach(automations, id: \.self) { Text($0).tag($0) }
                    }
                    Text(L("An automation from Tools › Batch can add a watermark, page numbers or a background, compress, make searchable or protect every printed document.")).font(.caption2).foregroundStyle(.secondary)
                    Toggle(L("Read control codes like @@filename:Invoice 42@@ in printed documents"), isOn: s.controlCodes)
                    Toggle(L("Leave out a last page that holds only codes"), isOn: s.removeControlPage).disabled(!model.settings.controlCodes)
                    Text(L("Codes: filename, folder, title, author, subject, keywords, action (save, open, assistant), clash, automation. Codes never run commands.")).font(.caption2).foregroundStyle(.secondary)
                }
                Section(L("After saving")) {
                    Toggle(L("Open the saved file"), isOn: s.openAfterSaving)
                    Toggle(L("Show it in Finder"), isOn: s.revealAfterSaving).disabled(model.settings.openAfterSaving)
                    Toggle(L("Close the assistant when its list is empty"), isOn: s.closeAssistantAfterSaving)
                    Toggle(L("Joined documents take the first one’s name"), isOn: s.joinedTakesFirstName)
                    TextField(L("Run a command (the saved file is $1)"), text: s.commandAfterSaving)
                    Text(L("For example: cp \"$1\" ~/Dropbox/Scans. It runs in zsh with your rights each time something is saved.")).font(.caption2).foregroundStyle(.secondary)
                }
                Section(L("Print dialog")) {
                    HStack {
                        Text(model.serviceInstalled ? String(format: L("“%@” is in the PDF menu."), PrintJobs.serviceName(appName: AppInfo.name)) : L("Not in the PDF menu."))
                        Spacer()
                        if model.serviceInstalled { Button(L("Remove")) { model.removeService() } } else { Button(L("Add")) { model.installService() } }
                    }
                }
            }.formStyle(.grouped)
        }
        .frame(width: 560, height: 620)
        .safeAreaInset(edge: .bottom) {
            HStack { Spacer(); Button(L("Done")) { model.remember(); dismiss() }.keyboardShortcut(.defaultAction) }.padding(10)
        }
    }
}
