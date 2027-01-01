import AppKit
import SwiftUI
import PDFKit
import UniformTypeIdentifiers
import PDFToolboxCore

/// The comment commands that work on the whole file: summarize, export, import, flatten, delete all, a new document
/// or stamp from comments (T-A8.40–T-A8.55, T-A8.70, T-A8.80).
extension CommentController {
    var parentWindow: NSWindow? { wc?.window }

    /// The text under each markup comment (for summaries and exports).
    func markedText(_ list: [Annotation]) -> [String: String] {
        guard let d = pdfView?.document else { return [:] }
        var out: [String: String] = [:]
        for a in list where a.kind?.isTextMarkup == true {
            guard let p = d.page(at: a.page) else { continue }
            let s = a.quads.compactMap { q -> String? in
                let r = Annotation.quadBounds(q).insetBy(dx: 0, dy: Annotation.quadBounds(q).height * 0.25)
                return p.selection(for: r)?.string
            }.joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
            if !s.isEmpty { out[a.id] = s }
        }
        return out
    }

    var pageLabels: [Int: String] {
        guard let d = pdfView?.document else { return [:] }
        var out: [Int: String] = [:]
        for i in 0..<d.pageCount { out[i] = d.page(at: i)?.label ?? String(i + 1) }
        return out
    }

    var baseName: String { ((doc?.displayName ?? "Document") as NSString).deletingPathExtension }

    /// Writes bytes to a file the user picks; returns the place written to.
    @discardableResult
    func saveFile(_ data: Data, name: String, type: UTType, open: Bool = false) -> URL? {
        guard let url = AppModel.shared.gateway.saveLocation(suggestedName: name, types: [type]) else { return nil }
        do { try data.write(to: url, options: .atomic) } catch {
            AppModel.shared.gateway.alert(L("The file couldn’t be saved"), errorText(error), buttons: [L("OK")], style: .warning, suppressionID: nil, window: parentWindow)
            return nil
        }
        AppModel.shared.gateway.afterSaving([url], open: open)
        return url
    }

    // MARK: summarize (T-A8.41)

    func summarizeDialog() {
        if AppModel.shared.isSelfTest { _ = summarize(CommentSummary.Options(), format: nil); return }
        DialogPresenter.present(on: parentWindow) { close in SummarizeView(controller: self, close: close) }
    }

    /// Makes the summary: a PDF (format nil) or text, HTML or Markdown. Opens the PDF as a new document.
    func summarize(_ o: CommentSummary.Options, format: CommentExport.SummaryFormat?, onlyFiltered: Bool = false) -> URL? {
        guard let d = doc, let data = d.currentData else { return nil }
        let list = onlyFiltered ? all.filter { commentList.matches($0, self.list.filter) } : all
        guard list.contains(where: \.isComment) else {
            AppModel.shared.gateway.alert(L("No comments"), L("There are no comments to summarize."), buttons: [L("OK")], style: .informational, suppressionID: nil, window: parentWindow)
            return nil
        }
        let marked = markedText(list)
        if let f = format {
            let text = CommentExport.summary(list, fileName: d.displayName, format: f, markedText: marked, pageLabels: pageLabels)
            let ext: UTType = f == .html ? .html : f == .markdown ? (UTType(filenameExtension: "md") ?? .plainText) : .plainText
            return saveFile(Data(text.utf8), name: "\(baseName) comments.\(ext.preferredFilenameExtension ?? "txt")", type: ext)
        }
        let pdf = CommentSummary.make(source: data, password: d.password, comments: list, fileName: d.displayName, markedText: marked, options: o)
        return saveFile(pdf, name: "\(baseName) comment summary.pdf", type: .pdf, open: true)
    }

    // MARK: export (T-A8.42–T-A8.45, T-A8.82)

    enum ExportKind: String, CaseIterable, Identifiable {
        case xfdf, fdf, csv, tsv, text, html, markdown, measurements
        var id: String { rawValue }
        var title: String {
            switch self {
            case .xfdf: return L("XFDF (Acrobat and other PDF apps)")
            case .fdf: return L("FDF")
            case .csv: return L("Spreadsheet (CSV)")
            case .tsv: return L("Tab-separated text")
            case .text: return L("Plain text summary")
            case .html: return L("Web page summary (HTML)")
            case .markdown: return L("Markdown summary")
            case .measurements: return L("Measurements (CSV)")
            }
        }
        var ext: String {
            switch self {
            case .xfdf: return "xfdf"
            case .fdf: return "fdf"
            case .csv, .measurements: return "csv"
            case .tsv: return "tsv"
            case .text: return "txt"
            case .html: return "html"
            case .markdown: return "md"
            }
        }
    }

    func exportDialog() {
        if AppModel.shared.isSelfTest { _ = export(.xfdf); return }
        DialogPresenter.present(on: parentWindow) { close in ExportCommentsView(controller: self, close: close) }
    }

    /// The exported bytes for a kind (without asking where to save).
    func exportData(_ k: ExportKind, onlySelected: Bool = false, fields: [CommentExport.CSVField]? = nil) -> Data? {
        guard let d = doc else { return nil }
        var list = onlySelected ? selected : all
        if onlySelected { list += list.flatMap { commentList.replies(to: $0) } + list.flatMap { commentList.statusHistory($0) } }
        guard list.contains(where: \.isComment) else { return nil }
        let ids = (try? d.pdfFile()).flatMap { f -> [Data]? in
            if case .array(let a) = f.resolve(f.trailer["ID"]) { return a.compactMap { if case .string(let s, _) = f.resolve($0) { return s }; return nil } }
            return nil
        } ?? []
        switch k {
        case .xfdf: return Data(CommentExport.xfdf(withFiles(list), fileName: d.displayName, ids: ids).utf8)
        case .fdf: return CommentExport.fdf(withFiles(list), fileName: d.displayName, ids: ids)
        case .csv: return Data(CommentExport.csv(list, fields: fields ?? CommentExport.CSVField.allCases).utf8)
        case .tsv: return Data(CommentExport.csv(list, fields: fields ?? CommentExport.CSVField.allCases, separator: "\t").utf8)
        case .text, .html, .markdown:
            let f: CommentExport.SummaryFormat = k == .text ? .text : k == .html ? .html : .markdown
            return Data(CommentExport.summary(list, fileName: d.displayName, format: f, markedText: markedText(list), pageLabels: pageLabels).utf8)
        case .measurements:
            let m = list.filter { Measurement.value($0) != nil }
            return m.isEmpty ? nil : Data(Measurement.csv(m).utf8)
        }
    }

    /// Attachments and sounds carry their bytes into XFDF/FDF.
    func withFiles(_ list: [Annotation]) -> [Annotation] {
        guard list.contains(where: { $0.kind == .fileAttachment }), let f = try? doc?.pdfFile() else { return list }
        return list.map { a in
            var b = a
            if a.kind == .fileAttachment, a.fileData == nil, let fs = f.dict(a.raw["FS"]), let ef = f.dict(fs["EF"]), let s = ef["F"] ?? ef["UF"] {
                b.fileData = try? f.streamData(s)
            }
            return b
        }
    }

    @discardableResult
    func export(_ k: ExportKind, onlySelected: Bool = false, fields: [CommentExport.CSVField]? = nil) -> URL? {
        guard let data = exportData(k, onlySelected: onlySelected, fields: fields) else {
            AppModel.shared.gateway.alert(L("Nothing to export"), k == .measurements ? L("There are no measurements in this document.") : L("There are no comments to export."),
                                          buttons: [L("OK")], style: .informational, suppressionID: nil, window: parentWindow)
            return nil
        }
        let type = UTType(filenameExtension: k.ext) ?? .data
        return saveFile(data, name: "\(baseName).\(k.ext)", type: type)
    }

    // MARK: import (T-A8.46, T-A8.47)

    func importComments() {
        let types = ["xfdf", "fdf", "pdf"].compactMap { UTType(filenameExtension: $0) }
        guard let urls = AppModel.shared.gateway.chooseItems(folders: false, types: types, multiple: true) else { return }
        _ = importComments(from: urls)
    }

    /// Imports comments from XFDF, FDF or another PDF. Pages that don't exist here are dropped and reported.
    func importComments(from urls: [URL]) -> Int {
        guard let pages = pdfView?.document?.pageCount, pages > 0 else { return 0 }
        var made: [Annotation] = [], dropped = 0, failed: [String] = []
        let existing = Set(all.map(\.id))
        for u in urls {
            guard let data = try? Data(contentsOf: u) else { failed.append(u.lastPathComponent); continue }
            do {
                let r: (annotations: [Annotation], dropped: Int)
                switch u.pathExtension.lowercased() {
                case "fdf": r = try CommentExport.importFDF(data, pageCount: pages)
                case "pdf":
                    let f = try PDFFile(data: data)
                    let got = AnnotationReader.read(f).filter(\.isComment)
                    r = (got.filter { $0.page < pages }.map { var a = $0; a.ref = nil; a.raw = PDFDict(); a.needsAppearance = true; return a }, got.filter { $0.page >= pages }.count)
                default: r = try CommentExport.importXFDF(data, pageCount: pages)
                }
                dropped += r.dropped
                // Comments already here (same name) are replaced only when they changed (T-A8.47 merge).
                made += r.annotations.map { a in
                    var b = a
                    if existing.contains(a.id), let old = annotation(a.id) { b.ref = old.ref }
                    return b
                }
            } catch { failed.append("\(u.lastPathComponent): \(error)") }
        }
        guard !made.isEmpty else {
            AppModel.shared.gateway.alert(L("No comments imported"), failed.isEmpty ? L("The file has no comments.") : failed.joined(separator: "\n"),
                                          buttons: [L("OK")], style: .warning, suppressionID: nil, window: parentWindow)
            return 0
        }
        guard commit(L("Import Comments"), upserts: made, select: made.map(\.id)) else { return 0 }
        if dropped > 0 || !failed.isEmpty {
            var msg = dropped > 0 ? String(format: L("%d comments were left out because their pages aren’t in this document."), dropped) : ""
            if !failed.isEmpty { msg += (msg.isEmpty ? "" : "\n") + failed.joined(separator: "\n") }
            AppModel.shared.gateway.alert(String(format: L("%d comments imported"), made.count), msg, buttons: [L("OK")], style: .informational, suppressionID: nil, window: parentWindow)
        }
        return made.count
    }

    // MARK: flatten (T-A8.48)

    func flattenDialog() {
        if AppModel.shared.isSelfTest { _ = flatten(pages: nil, ids: nil, nonPrinting: .leave); return }
        DialogPresenter.present(on: parentWindow) { close in FlattenView(controller: self, close: close) }
    }

    @discardableResult
    func flatten(pages: [Int]?, ids: Set<String>?, nonPrinting: AnnotationWriter.NonPrinting) -> Bool {
        guard let d = doc else { return false }
        endTextEdit()
        let ok = d.changeCommentData(L("Flatten Comments"), needs: { $0.canModify }, why: L("doesn’t allow changing its content")) { f in
            try AnnotationWriter.flatten(f, pages: pages, ids: ids, nonPrinting: nonPrinting, name: d.displayName, producer: AppInfo.producer)
        }
        if ok { select([]); afterChange() }
        return ok
    }

    func flattenSelected() {
        let ids = Set(selected.filter(\.isComment).map(\.id))
        guard !ids.isEmpty else { return }
        flatten(pages: nil, ids: ids, nonPrinting: .flatten)
    }

    // MARK: delete all (T-A8.49)

    func removeAllComments() {
        guard let d = doc else { return }
        let n = all.filter(\.isComment).count
        guard n > 0 else { return }
        let ok = AppModel.shared.gateway.alert(String(format: L("Delete all %d comments?"), n), L("Links and form fields stay. You can undo this."),
                                               buttons: [L("Delete All"), L("Cancel")], style: .warning, suppressionID: nil, window: parentWindow)
        guard ok == 0 else { return }
        if d.changeCommentData(L("Delete All Comments"), needs: { $0.canAnnotate }, why: L("doesn’t allow changing comments"), { f in
            try AnnotationWriter.removeAll(from: f, name: d.displayName, producer: AppInfo.producer)
        }) { select([]); afterChange() }
    }

    // MARK: new document / stamp from comments (T-A8.55, T-A8.70)

    /// A new PDF with the pages that carry the chosen comments (or all comments).
    func newDocumentFromComments() {
        guard let d = doc else { return }
        let pages = Array(Set((selected.isEmpty ? all.filter(\.isComment) : selected).map(\.page))).sorted()
        guard !pages.isEmpty else { return }
        do {
            let f = try d.pdfFile()
            let out = try PageTools.extract(PageInput(file: f, name: d.displayName, pages: pages), producer: AppInfo.producer)
            saveFile(out, name: "\(baseName) commented pages.pdf", type: .pdf, open: true)
        } catch {
            AppModel.shared.gateway.alert(L("The new document couldn’t be made"), errorText(error), buttons: [L("OK")], style: .warning, suppressionID: nil, window: parentWindow)
        }
    }

    /// Saves the chosen comment's look as a custom stamp.
    func newStampFromComment() {
        guard let a = selected.first, let r = try? AppearanceBuilder.build(a) else { return }
        guard let title = AppModel.shared.gateway.ask(L("New Stamp"), L("Name the stamp."), placeholder: L("Stamp name"), secure: false,
                                                      initial: a.contents.isEmpty ? L(a.kindName) : String(a.contents.prefix(30)), okTitle: L("Save")),
              !title.isEmpty else { return }
        do {
            let e = try AppModel.shared.stampLibrary.add(title: title, category: L("My Stamps"), content: r.pdf)
            stamp = .custom(e.id)
        } catch {
            AppModel.shared.gateway.alert(L("The stamp couldn’t be saved"), errorText(error), buttons: [L("OK")], style: .warning, suppressionID: nil, window: parentWindow)
        }
    }

    // MARK: scales and the adding machine (T-A8.78–T-A8.83)

    func scalesDialog() {
        DialogPresenter.present(on: parentWindow) { close in ScalesView(controller: self, close: close) }
    }

    func showAddingMachine() { AddingMachineWindow.show() }
}

// MARK: - dialog views

struct SummarizeView: View {
    let controller: CommentController
    let close: () -> Void
    @State var options = CommentSummary.Options()
    @State var format = 0          // 0 = PDF, then text, HTML, Markdown
    @State var onlyFiltered = false
    @State var error = ""
    static let papers: [(String, CGSize)] = [("US Letter", CGSize(width: 612, height: 792)), ("A4", CGSize(width: 595, height: 842)),
                                             ("US Letter landscape", CGSize(width: 792, height: 612)), ("A4 landscape", CGSize(width: 842, height: 595))]
    var body: some View {
        DialogFrame(title: L("Summarize Comments"), action: L("Create Summary"), error: $error, close: close, run: {
            let f: CommentExport.SummaryFormat? = [nil, .text, .html, .markdown][format]
            return controller.summarize(options, format: f, onlyFiltered: onlyFiltered) != nil
        }) {
            Picker(L("Make"), selection: $format) {
                Text(L("PDF document")).tag(0); Text(L("Plain text")).tag(1); Text(L("Web page (HTML)")).tag(2); Text(L("Markdown")).tag(3)
            }
            if format == 0 {
                Picker(L("Layout"), selection: $options.layout) {
                    Text(L("Pages with comments beside them, numbered")).tag(CommentSummary.Layout.pageAndComments)
                    Text(L("Comments only")).tag(CommentSummary.Layout.commentsOnly)
                }.pickerStyle(.radioGroup)
                Picker(L("Paper"), selection: Binding(get: { Self.papers.firstIndex { $0.1 == options.paper } ?? 0 },
                                                      set: { options.paper = Self.papers[$0].1 })) {
                    ForEach(Self.papers.indices, id: \.self) { Text(L(Self.papers[$0].0)).tag($0) }
                }
                Picker(L("Font size"), selection: $options.fontSize) { Text(L("Small")).tag(8.0); Text(L("Medium")).tag(9.0); Text(L("Large")).tag(11.0) }
                Toggle(L("Include pages without comments"), isOn: $options.includePagesWithoutComments)
            }
            Picker(L("Sort by"), selection: $options.sort) {
                ForEach(CommentSummary.Sort.allCases, id: \.self) { Text(L($0.rawValue.capitalized)).tag($0) }
            }
            Toggle(L("Include replies"), isOn: $options.includeReplies)
            Toggle(L("Include hidden comments"), isOn: $options.includeHidden)
            Toggle(L("Only comments shown by the list’s filter"), isOn: $onlyFiltered)
        }
    }
}

struct ExportCommentsView: View {
    let controller: CommentController
    let close: () -> Void
    @State var kind = CommentController.ExportKind.xfdf
    @State var onlySelected = false
    @State var fields = Set(CommentExport.CSVField.allCases)
    @State var error = ""
    var body: some View {
        DialogFrame(title: L("Export Comments"), action: L("Export…"), error: $error, close: close, run: {
            let f = CommentExport.CSVField.allCases.filter(fields.contains)
            return controller.export(kind, onlySelected: onlySelected, fields: f) != nil
        }) {
            Picker(L("Format"), selection: $kind) { ForEach(CommentController.ExportKind.allCases) { Text($0.title).tag($0) } }
            Toggle(L("Only the selected comments"), isOn: $onlySelected).disabled(controller.selected.isEmpty)
            if kind == .csv || kind == .tsv {
                Section(L("Columns")) {
                    ForEach(CommentExport.CSVField.allCases, id: \.self) { f in
                        Toggle(L(f.title), isOn: Binding(get: { fields.contains(f) }, set: { if $0 { fields.insert(f) } else { fields.remove(f) } }))
                    }
                }
            }
        }
    }
}

struct FlattenView: View {
    let controller: CommentController
    let close: () -> Void
    @State var target = PageTarget(choice: .all)
    @State var nonPrinting = AnnotationWriter.NonPrinting.leave
    @State var onlySelected = false
    @State var error = ""
    var body: some View {
        DialogFrame(title: L("Flatten Comments"), action: L("Flatten"), error: $error, close: close, run: {
            guard let d = controller.doc else { return false }
            do {
                let pages = try target.resolve(pageCount: d.pageCount, current: controller.viewer?.currentPageIndex ?? 0, selected: [])
                let ids = onlySelected ? Set(controller.selected.map(\.id)) : nil
                return controller.flatten(pages: target.choice == .all && target.subset == .all ? nil : pages, ids: ids, nonPrinting: nonPrinting)
            } catch { self.error = errorText(error); return false }
        }) {
            Text(L("Comments become part of the page: they can no longer be moved, edited or deleted as comments. Links and form fields stay."))
                .font(.callout).foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true)
            PageTargetView(target: $target, hasSelection: false)
            Toggle(L("Only the selected comments"), isOn: $onlySelected).disabled(controller.selected.isEmpty)
            Picker(L("Comments that don’t print"), selection: $nonPrinting) {
                Text(L("Leave them as comments")).tag(AnnotationWriter.NonPrinting.leave)
                Text(L("Flatten them too")).tag(AnnotationWriter.NonPrinting.flatten)
                Text(L("Delete them")).tag(AnnotationWriter.NonPrinting.delete)
            }
        }
    }
}

/// Measurement scales: the current scale, saved scales, calibration (T-A8.78–T-A8.80).
struct ScalesView: View {
    let controller: CommentController
    let close: () -> Void
    @State var paper = 1.0
    @State var paperUnit = "in"
    @State var real = 1.0
    @State var realUnit = "ft"
    @State var precision = 2
    @State var saved: [MeasureScale] = AppModel.shared.settings.settings.comments.savedScales
    @State var error = ""
    @State var typed = ""
    let units = Measurement.units.map(\.name)
    var body: some View {
        DialogFrame(title: L("Measurement Scale"), action: L("Use Scale"), error: $error, close: close, run: {
            guard paper > 0, real > 0 else { error = L("Both sides of the scale must be more than zero."); return false }
            let s = Measurement.scale(paper: paper, paperUnit: paperUnit, real: real, realUnit: realUnit, precision: precision)
            controller.updateSettings { $0.scale = s }
            return true
        }) {
            Text(String(format: L("Current scale: %@"), controller.settings.scale.ratio)).font(.callout)
            HStack {
                TextField(L("Page"), value: $paper, format: .number).frame(width: 70)
                Picker("", selection: $paperUnit) { ForEach(units, id: \.self) { Text($0).tag($0) } }.labelsHidden().frame(width: 70)
                Text("=")
                TextField(L("Real"), value: $real, format: .number).frame(width: 70)
                Picker("", selection: $realUnit) { ForEach(units, id: \.self) { Text($0).tag($0) } }.labelsHidden().frame(width: 70)
            }
            Stepper(String(format: L("Decimal places: %d"), precision), value: $precision, in: 0...6)
            HStack {
                TextField(L("Or type a scale: 1:50, 1/4\" = 1'-0\", 1 cm = 2 m"), text: $typed)
                Button(L("Use Typed Scale")) {
                    let unit = ["mm", "cm", "m", "km"].contains(realUnit) ? realUnit : "m"
                    guard let s = ScaleDetect.typed(typed, metricUnit: unit, precision: precision) else { error = L("That isn’t a scale. Type it like 1:50, 1/4\" = 1'-0\" or 1 cm = 2 m."); return }
                    controller.updateSettings { $0.scale = s; if !$0.savedScales.contains(s) { $0.savedScales.append(s) } }
                    close()
                }.disabled(typed.isEmpty)
            }
            Button(L("Calibrate by measuring a known distance on the page…")) { close(); controller.startCalibration() }
            Section(L("Common scales")) {
                ForEach(ScaleDetect.presets, id: \.ratio) { p in
                    HStack { Text(p.ratio); Spacer(); Button(L("Use")) { controller.updateSettings { $0.scale = p }; close() } }
                }
            }
            Section(L("Saved scales")) {
                ForEach(saved.indices, id: \.self) { i in
                    HStack {
                        Text(saved[i].ratio)
                        Spacer()
                        Button(L("Use")) { controller.updateSettings { $0.scale = saved[i] }; close() }
                        Button(L("Delete")) { saved.remove(at: i); let s = saved; controller.updateSettings { $0.savedScales = s } }
                    }
                }
                Button(L("Save This Scale")) {
                    let s = Measurement.scale(paper: paper, paperUnit: paperUnit, real: real, realUnit: realUnit, precision: precision)
                    if !saved.contains(where: { $0.ratio == s.ratio }) { saved.append(s); let all = saved; controller.updateSettings { $0.savedScales = all } }
                }
            }
        }
    }
}

/// The adding machine with a paper tape (T-A8.83): measurements can be sent to it from the context menu.
final class AddingMachineModel: ObservableObject {
    @Published var m = AddingMachine()
    @Published var entry = ""
    func enter(_ op: Character) {
        guard let v = Double(entry.replacingOccurrences(of: ",", with: ".")) else { return }
        m.enter(v, op); entry = ""
    }
    func send(_ v: Double) { m.enter(v, "+") }
}

struct AddingMachineView: View {
    @ObservedObject var model: AddingMachineModel
    var body: some View {
        VStack(spacing: 8) {
            ScrollViewReader { proxy in
                List(Array(model.m.tape.enumerated()), id: \.offset) { i, line in
                    Text(line).font(.system(.body, design: .monospaced)).frame(maxWidth: .infinity, alignment: .trailing).id(i)
                }
                .onChange(of: model.m.tape.count) { _, n in proxy.scrollTo(n - 1) }
            }.frame(minHeight: 160)
            Text(String(format: "%.\(model.m.digits)f", model.m.accumulator)).font(.system(.title2, design: .monospaced)).frame(maxWidth: .infinity, alignment: .trailing)
            TextField(L("Number"), text: $model.entry).textFieldStyle(.roundedBorder).onSubmit { model.enter("+") }
            Grid {
                GridRow { b("+") { model.enter("+") }; b("−") { model.enter("-") }; b("×") { model.enter("*") }; b("÷") { model.enter("/") } }
                GridRow { b("◇") { _ = model.m.subtotal() }; b("✱") { _ = model.m.total() }; b("G✱") { _ = model.m.grand() }; b("C") { model.m.clear() } }
                GridRow { b("M+") { model.m.memoryAdd() }; b("M−") { model.m.memorySubtract() }; b("MR") { model.entry = String(model.m.memoryRecall()) }; b("MC") { model.m.memoryClear() } }
                GridRow { b("+TAX") { model.m.addTax() }; b("−TAX") { model.m.subtractTax() }; b("√") { model.m.squareRoot() }; b("±") { model.m.changeSign() } }
            }
            HStack {
                Text(L("Tax %"))
                TextField("", value: $model.m.taxRate, format: .number).frame(width: 60)
                Spacer()
                Button(L("Clear Tape")) { model.m.clearTape() }
                Button(L("Copy Tape")) { AppModel.shared.gateway.copy(string: model.m.tape.joined(separator: "\n")) }
            }
        }.padding(12).frame(width: 300)
    }
    func b(_ t: String, _ act: @escaping () -> Void) -> some View { Button(t, action: act).frame(maxWidth: .infinity) }
}

enum AddingMachineWindow {
    static let model = AddingMachineModel()
    static var panel: NSPanel?
    static func show() {
        guard !AppModel.shared.isSelfTest else { return }
        if panel == nil {
            let p = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 300, height: 460), styleMask: [.titled, .closable, .utilityWindow, .resizable], backing: .buffered, defer: true)
            p.title = L("Adding Machine")
            p.isReleasedWhenClosed = false
            p.contentViewController = NSHostingController(rootView: AddingMachineView(model: model))
            p.center()
            panel = p
        }
        panel?.makeKeyAndOrderFront(nil)
    }
}
