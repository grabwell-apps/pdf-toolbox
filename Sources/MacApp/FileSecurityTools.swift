import AppKit
import SwiftUI
import UniformTypeIdentifiers
import PDFKit
import PDFToolboxCore

/// Protect or unlock many files at once (T-A12.22). Unlocking needs each file's permissions password; nothing
/// is ever unlocked without it. Originals are never overwritten: results get a suffix next to them (or in the
/// output folder from Settings).
final class FileSecurityModel: ObservableObject {
    enum Mode: String, CaseIterable { case protect, unlock }
    @Published var items: [FileListItem] = []
    @Published var mode = Mode.protect
    @Published var settings = Protection.Settings()
    @Published var user = ""
    @Published var owner = ""
    @Published var restrict = false
    @Published var status = ""
    @Published var selection = Set<UUID>()
    var gateway: SystemGateway { AppModel.shared.gateway }

    @discardableResult
    func add(_ urls: [URL]) -> Int {
        var n = 0
        for u in urls where !items.contains(where: { $0.url == u }) {
            // Unlocking needs the permissions password of each protected file.
            if let f = InputOpener.open(u, needOwner: mode == .unlock) { items.append(FileListItem(url: u, file: f)); n += 1 }
        }
        status = String(format: L("%d files"), items.count)
        return n
    }

    var suffix: String { mode == .protect ? L("locked") : L("unlocked") }

    /// Writes one output per file; returns the files written.
    @discardableResult
    func run() -> [URL] {
        guard !items.isEmpty else { status = L("Add files first."); return [] }
        if mode == .protect {
            if user.isEmpty && !restrict { status = PDFSecurity.PasswordProblem.nothingToProtect.description; return [] }
            do { try PDFSecurity.check(user, level: settings.level); if !owner.isEmpty { try PDFSecurity.check(owner, level: settings.level) } }
            catch { status = "\(error)"; return [] }
        }
        var written: [URL] = [], problems: [String] = []
        let naming = AppModel.shared.settings.settings.output
        var askedFolder: URL?
        for it in items {
            do {
                let data: Data
                switch mode {
                case .protect:
                    var s = settings
                    if !restrict { s.permissions = .all }
                    data = try Protection.protect(it.file, name: it.name, settings: s, userPassword: user,
                                                  ownerPassword: restrict ? (owner.isEmpty ? nil : owner) : (user.isEmpty ? nil : user), producer: AppInfo.producer)
                case .unlock:
                    guard it.file.security != nil else { problems.append(String(format: L("%@: not protected"), it.name)); continue }
                    data = try Protection.remove(it.file, name: it.name, producer: AppInfo.producer)
                }
                var out = naming.output(for: it.url, suffix: suffix)
                if out == nil {
                    if askedFolder == nil { askedFolder = gateway.chooseItems(folders: true, types: [], multiple: false)?.first }
                    guard let dir = askedFolder else { status = ""; return written }
                    out = OutputNaming.freeURL(directory: dir, base: it.url.deletingPathExtension().lastPathComponent, suffix: suffix, separator: naming.separator)
                }
                try data.write(to: out!, options: .atomic)
                written.append(out!)
            } catch { problems.append("\(it.name): \(errorText(error))") }
        }
        status = String(format: L("%d of %d files done."), written.count, items.count)
        if !problems.isEmpty { gateway.alert(L("Some files couldn’t be done"), problems.prefix(12).joined(separator: "\n"), buttons: [L("OK")], style: .warning) }
        gateway.afterSaving(written, open: false)
        return written
    }
}

struct FileSecurityView: View {
    @ObservedObject var model: FileSecurityModel
    @State private var showPW = false
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Picker("", selection: $model.mode) {
                Text(L("Protect with password")).tag(FileSecurityModel.Mode.protect)
                Text(L("Remove protection")).tag(FileSecurityModel.Mode.unlock)
            }.pickerStyle(.segmented).labelsHidden()
                .onChange(of: model.mode) { _, _ in model.items = []; model.status = "" }
            Text(model.mode == .protect ? L("Each file gets the same passwords and permissions. Results are saved next to the originals with “locked” added to the name.")
                                        : L("You’ll be asked for each protected file’s permissions password. Results are saved with “unlocked” added to the name."))
                .font(.caption).foregroundColor(.secondary)
            Table(model.items, selection: $model.selection) {
                TableColumn(L("Name")) { i in HStack { if i.isProtected { Image(systemName: "lock.fill").foregroundColor(.secondary) }; Text(i.name) } }
                TableColumn(L("Pages")) { i in Text("\(i.pageCount)") }.width(50)
                TableColumn(L("Protection")) { i in Text(i.file.security.map { $0.level.title } ?? L("None")) }.width(160)
            }
            .onDeleteCommand { model.items.removeAll { model.selection.contains($0.id) } }
            .overlay(model.items.isEmpty ? Text(L("Add PDF files.")).foregroundColor(.secondary) : nil)
            .frame(minHeight: 140)
            HStack {
                Button(L("Add Files…")) { if let u = model.gateway.chooseItems(folders: false, types: [.pdf], multiple: true) { model.add(u) } }
                Button(L("Add Folder…")) { if let d = model.gateway.chooseItems(folders: true, types: [], multiple: false)?.first { model.add(FolderSearchModel.pdfs(in: d, subfolders: true)) } }
                Spacer()
                Button(L("Clear")) { model.items = [] }
            }
            if model.mode == .protect {
                Form {
                    HStack {
                        if showPW { TextField(L("Password to open (optional)"), text: $model.user) } else { SecureField(L("Password to open (optional)"), text: $model.user) }
                        Toggle(L("Show"), isOn: $showPW).toggleStyle(.checkbox)
                    }
                    Toggle(L("Restrict printing, changes and copying"), isOn: $model.restrict)
                    if model.restrict {
                        if showPW { TextField(L("Permissions password"), text: $model.owner) } else { SecureField(L("Permissions password"), text: $model.owner) }
                        Picker(L("Printing"), selection: $model.settings.permissions.printing) { ForEach(PDFPermissions.Printing.allCases, id: \.self) { Text($0.title).tag($0) } }
                        Picker(L("Changes allowed"), selection: $model.settings.permissions.changes) { ForEach(PDFPermissions.Changes.allCases, id: \.self) { Text($0.title).tag($0) } }
                        Toggle(L("Allow copying of content"), isOn: $model.settings.permissions.copying)
                    }
                    Picker(L("Encryption"), selection: $model.settings.level) { ForEach(PDFSecurity.Level.offered(fips: AppModel.shared.settings.settings.fipsMode), id: \.self) { Text($0.title).tag($0) } }
                    HStack { Spacer(); PresetMenu(tool: "security", value: $model.settings) }
                }.formStyle(.grouped).frame(maxHeight: 300)
            }
            HStack {
                Text(model.status).font(.callout).foregroundColor(.secondary).lineLimit(2)
                Spacer()
                Button(model.mode == .protect ? L("Protect") : L("Remove Protection")) { model.run() }.keyboardShortcut(.defaultAction).disabled(model.items.isEmpty)
            }
        }
        .padding(16)
        .frame(minWidth: 600, minHeight: 480)
    }
}

/// Metadata of many files in a table, exported as tab-separated text; files can be renamed to their titles
/// (T-A11.7, T-A11.28).
final class MetadataTableModel: ObservableObject {
    struct Row: Identifiable { let id = UUID(); let url: URL; var values: [String]; let title: String; let firstLine: String }
    @Published var rows: [Row] = []
    @Published var fields: [MetadataTable.Field] = [.fileName, .title, .author, .subject, .keywords, .creator, .producer, .created, .modified, .pages]
    @Published var status = ""
    @Published var useFirstLine = true
    var gateway: SystemGateway { AppModel.shared.gateway }

    func add(_ urls: [URL]) {
        for u in urls where !rows.contains(where: { $0.url == u }) {
            guard let f = InputOpener.open(u) else { continue }
            let m = DocumentMetadata.read(f)
            let first = f.pageCount > 0 ? (PDFTextReader.firstLine(u, password: nil) ?? "") : ""
            rows.append(Row(url: u, values: fields.map { MetadataTable.value($0, m, file: f, name: u.lastPathComponent) }, title: m.title, firstLine: first))
        }
        status = String(format: L("%d files"), rows.count)
    }

    func refreshColumns() { let urls = rows.map(\.url); rows = []; add(urls) }

    var tsv: String { MetadataTable.tsv(rows.map(\.values), fields: fields) }

    func export() {
        guard let u = gateway.saveLocation(suggestedName: L("Metadata.tsv"), types: [.tabSeparatedText]) else { return }
        do { try tsv.write(to: u, atomically: true, encoding: .utf8); status = String(format: L("Saved “%@”."), u.lastPathComponent) }
        catch { status = errorText(error) }
    }

    /// Renames each file to its title (or first text line); never replaces another file.
    @discardableResult
    func renameToTitles() -> Int {
        var done = 0, skipped: [String] = []
        for (i, r) in rows.enumerated() {
            let source = r.title.isEmpty && useFirstLine ? r.firstLine : r.title
            guard let name = MetadataTable.fileName(fromTitle: source) else { skipped.append(String(format: L("%@: no title"), r.url.lastPathComponent)); continue }
            let dir = r.url.deletingLastPathComponent()
            guard name != r.url.lastPathComponent else { continue }
            let target = OutputNaming.freeURL(directory: dir, base: (name as NSString).deletingPathExtension, suffix: nil)
            do {
                try FileManager.default.moveItem(at: r.url, to: target)
                rows[i] = Row(url: target, values: r.values.enumerated().map { fields[$0.offset] == .fileName ? target.lastPathComponent : $0.element },
                              title: r.title, firstLine: r.firstLine)
                done += 1
            } catch { skipped.append("\(r.url.lastPathComponent): \(error.localizedDescription)") }
        }
        status = String(format: L("%d files renamed."), done)
        if !skipped.isEmpty { gateway.alert(L("Some files weren’t renamed"), skipped.prefix(12).joined(separator: "\n")) }
        return done
    }
}

extension PDFTextReader {
    /// The first non-empty line of text in a file (for naming).
    static func firstLine(_ url: URL, password: String?) -> String? {
        guard let d = try? Data(contentsOf: url) else { return nil }
        let doc = PDFDocument(data: d)
        if doc?.isLocked == true, !(password.map { doc!.unlock(withPassword: $0) } ?? false) { return nil }
        let text = doc?.page(at: 0)?.string ?? ""
        return text.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }.first { !$0.isEmpty }
    }
}
struct MetadataTableView: View {
    @ObservedObject var model: MetadataTableModel
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ScrollView([.horizontal, .vertical]) {
                Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 4) {
                    GridRow { ForEach(model.fields, id: \.self) { Text($0.rawValue).font(.headline) } }
                    Divider()
                    ForEach(model.rows) { r in
                        GridRow { ForEach(r.values.indices, id: \.self) { Text(r.values[$0]).lineLimit(1).frame(maxWidth: 220, alignment: .leading).textSelection(.enabled) } }
                    }
                }.padding(6)
            }
            .frame(minHeight: 220)
            .overlay(model.rows.isEmpty ? Text(L("Add PDF files to read their metadata.")).foregroundColor(.secondary) : nil)
            .border(Color(nsColor: .separatorColor))
            HStack {
                Button(L("Add Files…")) { if let u = model.gateway.chooseItems(folders: false, types: [.pdf], multiple: true) { model.add(u) } }
                Button(L("Add Folder…")) { if let d = model.gateway.chooseItems(folders: true, types: [], multiple: false)?.first { model.add(FolderSearchModel.pdfs(in: d, subfolders: true)) } }
                Menu(L("Columns")) {
                    ForEach(MetadataTable.Field.allCases, id: \.self) { f in
                        Button((model.fields.contains(f) ? "✓ " : "") + f.rawValue) {
                            if let i = model.fields.firstIndex(of: f) { model.fields.remove(at: i) } else { model.fields.append(f) }
                            model.refreshColumns()
                        }
                    }
                }.frame(width: 100)
                Button(L("Clear")) { model.rows = [] }
                Spacer()
            }
            HStack {
                Text(model.status).font(.callout).foregroundColor(.secondary)
                Spacer()
                Toggle(L("Use the first line of text when there’s no title"), isOn: $model.useFirstLine).toggleStyle(.checkbox)
                Button(L("Rename to Titles…")) {
                    if model.gateway.alert(L("Rename the files to their titles?"), L("Files without a title keep their names. No file is replaced."),
                                           buttons: [L("Rename"), L("Cancel")]) == 0 { model.renameToTitles() }
                }.disabled(model.rows.isEmpty)
                Button(L("Copy")) { model.gateway.copy(string: model.tsv) }.disabled(model.rows.isEmpty)
                Button(L("Export…")) { model.export() }.keyboardShortcut(.defaultAction).disabled(model.rows.isEmpty)
            }
        }
        .padding(16)
        .frame(minWidth: 640, minHeight: 420)
    }
}
