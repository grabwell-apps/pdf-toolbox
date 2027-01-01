import AppKit
import SwiftUI
import UniformTypeIdentifiers
import PDFToolboxCore

/// The Forms tool window (Tools > Forms): Populate Forms, one filled copy per table row (T-A5.52), and Collect
/// Form Data from many filled PDFs into one table (T-A5.50).
final class PopulateFormsModel: ObservableObject {
    struct Mapping: Identifiable, Equatable { var id: String { field }; let field: String; var column: Int? }
    @Published var template: URL?
    @Published var templateHasData = false
    @Published var dataFile: URL?
    @Published var header: [String] = []
    @Published var dataRows: [[String]] = []
    @Published var rows = ""
    @Published var mappings: [Mapping] = []
    @Published var folder: URL?
    @Published var options = FormMerge.Options()
    @Published var useDateFormat = false
    @Published var dateFormat = "dd/mm/yyyy"
    @Published var openFolder = true
    @Published var status = ""
    var fields: [FormField] = []
    var templateFile: PDFFile?
    var gateway: SystemGateway { AppModel.shared.gateway }

    func setTemplate(_ u: URL) {
        guard let f = InputOpener.open(u) else { return }
        let form = FormReader.read(f)
        guard !form.fields.isEmpty else {
            gateway.alert(L("This PDF has no form fields"), L("Choose a PDF form, or add fields to this one first (Forms > Prepare Form)."), buttons: [L("OK")], style: .warning, suppressionID: nil, window: nil)
            return
        }
        template = u; templateFile = f; fields = form.fields
        templateHasData = FormMerge.hasData(form)
        if folder == nil { folder = u.deletingLastPathComponent() }
        guessMapping()
    }

    func setData(_ u: URL) {
        guard let data = try? Data(contentsOf: u) else { return }
        let sep = u.pathExtension.lowercased() == "csv" ? "," : "\t"
        let t = FormData.rows(data, separator: sep)
        guard !t.header.isEmpty, !t.rows.isEmpty else {
            gateway.alert(L("No rows to use"), L("The first line of the file must name the columns, and the lines under it hold the values."), buttons: [L("OK")], style: .warning, suppressionID: nil, window: nil)
            return
        }
        dataFile = u; header = t.header; dataRows = t.rows
        guessMapping()
    }

    func guessMapping() {
        let g = FormMerge.guess(fields: fields, headers: header)
        mappings = fields.filter { $0.kind != .pushButton && $0.kind != .signature }.map { Mapping(field: $0.name, column: g[$0.name]) }
    }
    func removeMapping() { for i in mappings.indices { mappings[i].column = nil } }

    var chosenRows: [Int]? { FormMerge.rows(rows, count: dataRows.count) }
    var canRun: Bool { templateFile != nil && !dataRows.isEmpty && folder != nil && chosenRows != nil && mappings.contains { $0.column != nil } }

    /// Makes the copies; returns the files written.
    @discardableResult
    func run() -> [URL] {
        guard canRun, let f = templateFile, let dir = folder, let list = chosenRows, let t = template else { return [] }
        var o = options
        o.dataDateFormat = useDateFormat ? dateFormat : nil
        let map = Dictionary(uniqueKeysWithValues: mappings.compactMap { m in m.column.map { (m.field, $0) } })
        var written: [URL] = [], failed: [String] = []
        let base = t.deletingPathExtension().lastPathComponent
        for r in list {
            let values = dataRows[r]
            let name = FormMerge.fileName(o.namePattern, row: r + 1, file: base, header: header, values: values)
            let url = OutputNaming.freeURL(directory: dir, base: name, suffix: nil)
            do {
                try FormMerge.fill(f, header: header, row: values, mapping: map, options: o, name: base, producer: AppInfo.producer).write(to: url)
                written.append(url)
            } catch { failed.append(String(format: L("row %d: %@"), r + 1, errorText(error))) }
        }
        status = String(format: L("%d filled forms saved in “%@”."), written.count, dir.lastPathComponent)
            + (failed.isEmpty ? "" : " " + String(format: L("Not made: %@."), failed.joined(separator: "; ")))
        if openFolder, !written.isEmpty { gateway.reveal(written) }
        return written
    }
}

final class CollectFormDataModel: ObservableObject {
    enum Output: String, CaseIterable { case csv, text, xlsx }
    @Published var files: [URL] = []
    @Published var output: Output = .csv
    @Published var appendTo: URL?
    @Published var status = ""
    var gateway: SystemGateway { AppModel.shared.gateway }

    func add(_ urls: [URL]) { for u in urls where u.pathExtension.lowercased() == "pdf" && !files.contains(u) { files.append(u) } }

    /// The table of every form's data, or the existing CSV with the new rows added.
    func table() -> (data: Data, skipped: [String]) {
        var forms: [(file: String, form: PDFForm)] = [], skipped: [String] = []
        for u in files {
            guard let d = try? Data(contentsOf: u), let f = try? PDFFile(data: d) else { skipped.append(u.lastPathComponent); continue }
            let form = FormReader.read(f)
            if form.fields.isEmpty { skipped.append(u.lastPathComponent) } else { forms.append((u.lastPathComponent, form)) }
        }
        if let a = appendTo, var csv = try? String(contentsOf: a, encoding: .utf8) {
            for (n, f) in forms { csv = FormMerge.append(f, file: n, to: csv) }
            return (Data(csv.utf8), skipped)
        }
        switch output {
        case .csv: return (Data(FormData.table(forms).utf8), skipped)
        case .text: return (Data(FormData.table(forms, separator: "\t").utf8), skipped)
        case .xlsx:
            let rows = FormData.parseTable(FormData.table(forms, separator: "\t"), separator: "\t").filter { !$0.allSatisfy(\.isEmpty) }
            return (XLSXWriter.workbook(rows: rows), skipped)
        }
    }

    @discardableResult
    func run() -> URL? {
        guard !files.isEmpty else { return nil }
        let (data, skipped) = table()
        let target: URL?
        if let a = appendTo { target = a } else {
            let ext = output == .csv ? "csv" : output == .text ? "txt" : "xlsx"
            target = gateway.saveLocation(suggestedName: L("Form data") + "." + ext, types: [UTType(filenameExtension: ext) ?? .data])
        }
        guard let u = target else { return nil }
        do {
            try data.write(to: u)
            status = String(format: L("Data of %d forms saved in “%@”."), files.count - skipped.count, u.lastPathComponent)
                + (skipped.isEmpty ? "" : " " + String(format: L("Skipped (no form fields or unreadable): %@."), skipped.joined(separator: ", ")))
            return u
        } catch { status = errorText(error); return nil }
    }
}

struct FormsToolView: View {
    @ObservedObject var populate: PopulateFormsModel
    @ObservedObject var collect: CollectFormDataModel
    @State private var tab = 0
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Picker("", selection: $tab) {
                Text(L("Populate Forms")).tag(0)
                Text(L("Collect Form Data")).tag(1)
            }.pickerStyle(.segmented).labelsHidden()
            if tab == 0 { populateView } else { collectView }
        }.padding(16)
    }

    func pick(_ types: [UTType], _ done: (URL) -> Void) {
        if let u = AppModel.shared.gateway.chooseItems(folders: false, types: types, multiple: false)?.first { done(u) }
    }

    var populateView: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(L("Makes one filled copy of a form for each row of a table (CSV or tab-separated text). The first row names the columns."))
                .font(.caption).foregroundColor(.secondary)
            HStack {
                Text(L("Form:")); Text(populate.template?.lastPathComponent ?? L("none")).foregroundColor(.secondary)
                if populate.templateHasData { Label(L("already holds data; it will be replaced"), systemImage: "exclamationmark.triangle").foregroundColor(.orange).font(.caption) }
                Spacer(); Button(L("Choose…")) { pick([.pdf]) { populate.setTemplate($0) } }
            }
            HStack {
                Text(L("Data:")); Text(populate.dataFile.map { String(format: L("%@ (%d rows)"), $0.lastPathComponent, populate.dataRows.count) } ?? L("none")).foregroundColor(.secondary)
                Spacer(); Button(L("Choose…")) { pick([.commaSeparatedText, .tabSeparatedText, .plainText]) { populate.setData($0) } }
            }
            HStack {
                TextField(L("Rows to use, e.g. 1,3,5-12 (blank = all)"), text: $populate.rows)
                if populate.chosenRows == nil, !populate.dataRows.isEmpty { Text(L("not valid")).foregroundColor(.red).font(.caption) }
            }
            Table(populate.mappings) {
                TableColumn(L("Field")) { m in Text(m.field) }
                TableColumn(L("Column")) { m in
                    Picker("", selection: Binding(get: { m.column ?? -1 }, set: { v in
                        if let i = populate.mappings.firstIndex(of: m) { populate.mappings[i].column = v < 0 ? nil : v }
                    })) {
                        Text(L("(none)")).tag(-1)
                        ForEach(Array(populate.header.enumerated()), id: \.offset) { Text($0.element).tag($0.offset) }
                    }.labelsHidden()
                }
            }.frame(minHeight: 140)
            HStack {
                Button(L("Guess")) { populate.guessMapping() }
                Button(L("Remove All")) { populate.removeMapping() }
                Spacer()
            }
            Form {
                HStack {
                    Text(L("Save in:")); Text(populate.folder?.lastPathComponent ?? L("none")).foregroundColor(.secondary)
                    Spacer(); Button(L("Choose…")) { if let d = AppModel.shared.gateway.chooseItems(folders: true, types: [], multiple: false)?.first { populate.folder = d } }
                }
                TextField(L("File names ({row}, {file}, {Column})"), text: $populate.options.namePattern)
                Toggle(L("Flatten (burn values into the pages)"), isOn: $populate.options.flatten)
                Toggle(L("Make fields read-only"), isOn: $populate.options.readOnly).disabled(populate.options.flatten)
                Toggle(L("Remove repeated spaces"), isOn: $populate.options.collapseSpaces)
                Toggle(L("Hide empty fields"), isOn: $populate.options.hideEmpty)
                HStack {
                    Toggle(L("Dates in the table are written as"), isOn: $populate.useDateFormat)
                    Picker("", selection: $populate.dateFormat) { ForEach(FieldScript.dateFormats, id: \.self) { Text($0).tag($0) } }.labelsHidden().disabled(!populate.useDateFormat)
                }
                Toggle(L("Show the folder when done"), isOn: $populate.openFolder)
            }
            HStack {
                Text(populate.status).font(.caption).foregroundColor(.secondary).lineLimit(3)
                Spacer()
                Button(L("Make Forms")) { populate.run() }.keyboardShortcut(.defaultAction).disabled(!populate.canRun)
            }
        }
    }

    var collectView: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(L("Puts the values of many filled forms into one table: one row per file, one column per field. Fields that differ between forms get their own columns; signature fields are left out."))
                .font(.caption).foregroundColor(.secondary)
            List(collect.files, id: \.self) { Text($0.lastPathComponent) }
                .overlay(collect.files.isEmpty ? Text(L("Add filled PDF forms.")).foregroundColor(.secondary) : nil)
                .frame(minHeight: 160)
            HStack {
                Button(L("Add Files…")) { if let u = collect.gateway.chooseItems(folders: false, types: [.pdf], multiple: true) { collect.add(u) } }
                Button(L("Add Folder…")) { if let d = collect.gateway.chooseItems(folders: true, types: [], multiple: false)?.first { collect.add(FolderSearchModel.pdfs(in: d, subfolders: true)) } }
                Button(L("Add Open Documents")) {
                    collect.add(NSDocumentController.shared.documents.compactMap(\.fileURL))
                }
                Spacer()
                Button(L("Clear")) { collect.files = [] }
            }
            Form {
                Picker(L("Save as"), selection: $collect.output) {
                    Text(L("CSV (comma-separated)")).tag(CollectFormDataModel.Output.csv)
                    Text(L("Tab-separated text")).tag(CollectFormDataModel.Output.text)
                    Text(L("Excel workbook")).tag(CollectFormDataModel.Output.xlsx)
                }.disabled(collect.appendTo != nil)
                HStack {
                    Text(L("Add to an existing CSV:")); Text(collect.appendTo?.lastPathComponent ?? L("no")).foregroundColor(.secondary)
                    Spacer()
                    if collect.appendTo != nil { Button(L("Don’t Add")) { collect.appendTo = nil } }
                    Button(L("Choose…")) { pick([.commaSeparatedText]) { collect.appendTo = $0 } }
                }
            }
            HStack {
                Text(collect.status).font(.caption).foregroundColor(.secondary).lineLimit(3)
                Spacer()
                Button(collect.appendTo == nil ? L("Save Table…") : L("Add Rows")) { collect.run() }.keyboardShortcut(.defaultAction).disabled(collect.files.isEmpty)
            }
        }
    }
}
