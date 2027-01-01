import AppKit
import SwiftUI
import PDFKit
import UniformTypeIdentifiers
import PDFToolboxCore

// MARK: - Standards: check and convert (T-A9.86–T-A9.88, T-A9.120–T-A9.132)

final class StandardsModel: ObservableObject {
    enum Mode: String { case check, convert }
    @Published var mode: Mode
    /// nil = Automatic.
    @Published var standard: PDFStandard?
    @Published var options = StandardsConvert.Options()
    @Published var report: StandardReport?
    @Published var running = false
    @Published var error = ""
    @Published var rasterised: [Int] = []
    let doc: PDFFileDocument
    weak var window: NSWindow?
    /// A converted file that doesn't fully meet the standard, waiting for Keep Anyway.
    var pending: Data?

    init(doc: PDFFileDocument, mode: Mode, standard: PDFStandard? = nil, window: NSWindow?) {
        self.doc = doc; self.mode = mode; self.standard = standard; self.window = window
        options.title = (doc.displayName as NSString).deletingPathExtension
    }

    var claims: String {
        guard let f = try? doc.pdfFile() else { return "" }
        let c = StandardClaims.read(f)
        return c.isEmpty ? L("The document doesn’t claim any standard.") : String(format: L("The document claims %@."), c.summary)
    }

    func check() {
        error = ""; pending = nil
        guard let f = try? doc.pdfFile() else { error = L("The document couldn’t be read."); return }
        report = StandardsCheck.check(f, against: standard ?? StandardsCheck.automatic(f))
    }

    func convert() {
        error = ""; report = nil; pending = nil
        guard doc.editingAllowed(), let data = doc.currentData, let f = try? doc.pdfFile() else { return }
        if PDFOptimizer.isSigned(f) {
            guard AppModel.shared.gateway.alert(String(format: L("“%@” is digitally signed"), doc.displayName),
                L("Converting rewrites the file, so its signatures will no longer be valid. Convert anyway?"),
                buttons: [L("Convert"), L("Cancel")], style: .warning, suppressionID: nil, window: window) == 0 else { return }
        }
        var o = options; o.standard = standard
        running = true
        let work = { Result { try StandardsConvert.convert(f, data: data, options: o, producer: AppInfo.producer) } }
        let done: (Result<StandardsConvert.Result, Error>) -> Void = { [weak self] r in
            guard let self else { return }
            self.running = false
            switch r {
            case .failure(let e): self.error = (e as? StandardsConvert.Failure)?.description ?? errorText(e)
            case .success(let res):
                self.report = res.report; self.rasterised = res.rasterised
                if res.report.meets {
                    self.doc.replaceData(res.data, actionName: String(format: L("Convert to %@"), res.standard.title), keepView: true)
                } else {
                    // Always verified: a shortfall isn't saved silently; the user may keep it anyway.
                    self.pending = res.data
                    self.error = String(format: L("The converted document doesn’t fully meet %@. See the errors below; the document wasn’t changed."), res.standard.title)
                }
            }
        }
        if AppModel.shared.isSelfTest { done(work()); return }
        DispatchQueue.global(qos: .userInitiated).async { let r = work(); DispatchQueue.main.async { done(r) } }
    }

    func keepAnyway() {
        guard let d = pending else { return }
        doc.replaceData(d, actionName: L("Convert to Standard"), keepView: true)
        pending = nil; error = ""
    }

    func saveReport(_ kind: String) {
        guard let r = report else { return }
        let base = (doc.displayName as NSString).deletingPathExtension + " – " + r.standard.title
        let type: UTType = kind == "html" ? .html : kind == "xml" ? .xml : .plainText
        guard let u = AppModel.shared.gateway.saveLocation(suggestedName: base + "." + (kind == "text" ? "txt" : kind), types: [type]) else { return }
        let text = kind == "html" ? r.html() : kind == "xml" ? r.xml() : r.text()
        do { try Data(text.utf8).write(to: u); AppModel.shared.gateway.afterSaving([u], open: false) } catch { self.error = errorText(error) }
    }
}

struct StandardsDialog: View {
    @ObservedObject var model: StandardsModel
    let close: () -> Void
    static let groups: [(String, [PDFStandard])] = [
        (L("Archiving (PDF/A)"), [.pdfa1b, .pdfa1a, .pdfa2b, .pdfa2u, .pdfa2a, .pdfa3b, .pdfa3u, .pdfa3a, .pdfa4, .pdfa4e, .pdfa4f]),
        (L("Printing (PDF/X)"), [.pdfx4, .pdfx3, .pdfx1a]),
        (L("Accessibility"), [.pdfua1]),
    ]
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(model.mode == .check ? L("Check Standards") : L("Convert to a Standard")).font(.headline)
            Text(model.claims).font(.callout).foregroundColor(.secondary)
            Form {
                Picker(L("Standard"), selection: $model.standard) {
                    Text(model.mode == .check ? L("Automatic (the claimed standard, else PDF/A-2b)") : L("Automatic (the part and level that fit)")).tag(PDFStandard?.none)
                    ForEach(Self.groups, id: \.0) { g in
                        Section(g.0) { ForEach(g.1, id: \.self) { Text($0.title).tag(PDFStandard?.some($0)) } }
                    }
                }
                if let s = model.standard { Text(s.purpose).font(.caption).foregroundColor(.secondary) }
                if model.mode == .convert {
                    Toggle(L("Embed missing fonts from this Mac"), isOn: $model.options.embedFonts)
                    Toggle(L("Turn pages the standard can’t take into pictures"), isOn: $model.options.rasteriseWhenNeeded)
                    if model.options.rasteriseWhenNeeded {
                        Stepper(String(format: L("Picture resolution: %d dpi"), Int(model.options.rasterDPI)), value: $model.options.rasterDPI, in: 72...600, step: 50)
                    }
                    if model.standard?.isPDFX == true { Toggle(L("Draw comments and form fields into the pages"), isOn: $model.options.flattenForPrint) }
                    if model.standard == .pdfua1 {
                        TextField(L("Language when none is set (for example en-GB)"), text: $model.options.language)
                    }
                    if model.standard?.isPDFX == true || model.standard == .pdfua1 { TextField(L("Title when the document has none"), text: $model.options.title) }
                    Text(L("Convert before signing: converting removes signatures.")).font(.caption).foregroundColor(.secondary)
                }
            }.formStyle(.grouped)
            if model.running { ProgressView().controlSize(.small) }
            if !model.error.isEmpty { Text(model.error).foregroundColor(.red).font(.callout).fixedSize(horizontal: false, vertical: true) }
            if let r = model.report { StandardReportView(report: r, rasterised: model.rasterised) }
            HStack {
                if model.report != nil {
                    Menu(L("Save Report")) {
                        Button(L("Text…")) { model.saveReport("text") }
                        Button(L("Web Page…")) { model.saveReport("html") }
                        Button(L("XML…")) { model.saveReport("xml") }
                    }.fixedSize()
                }
                if model.pending != nil { Button(L("Keep Anyway")) { model.keepAnyway() } }
                Spacer()
                Button(L("Close"), role: .cancel, action: close).keyboardShortcut(.cancelAction)
                if model.mode == .check {
                    if let r = model.report, !r.meets { Button(L("Convert…")) { model.mode = .convert; model.standard = r.standard; model.report = nil } }
                    Button(L("Check")) { model.check() }.keyboardShortcut(.defaultAction)
                } else {
                    Button(L("Convert")) { model.convert() }.keyboardShortcut(.defaultAction).disabled(model.running)
                }
            }
        }.padding(16).frame(minWidth: 560, minHeight: 420)
    }
}

/// Fixes, warnings and errors, each with its pages.
struct StandardReportView: View {
    let report: StandardReport
    var rasterised: [Int] = []
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(report.verdict, systemImage: report.meets ? "checkmark.seal" : "xmark.octagon").foregroundColor(report.meets ? .green : .red).font(.headline)
            List {
                if !report.fixes.isEmpty {
                    Section(String(format: L("Fixes (%d)"), report.fixes.count)) { ForEach(report.fixes, id: \.self) { Text($0) } }
                }
                if !report.errors.isEmpty {
                    Section(String(format: L("Errors (%d)"), report.errors.count)) { ForEach(Array(report.errors.enumerated()), id: \.offset) { row($0.element) } }
                }
                if !report.warnings.isEmpty {
                    Section(String(format: L("Warnings (%d)"), report.warnings.count)) { ForEach(Array(report.warnings.enumerated()), id: \.offset) { row($0.element) } }
                }
            }.frame(minHeight: 160)
        }
    }
    func row(_ i: StandardIssue) -> some View {
        VStack(alignment: .leading) {
            Text(i.message)
            if !i.pages.isEmpty { Text(StandardReport.pages(i.pages).trimmingCharacters(in: CharacterSet(charactersIn: " ()"))).font(.caption).foregroundColor(.secondary) }
        }
    }
}

// MARK: - Print production and page effects (T-A9.91–T-A9.97, T-A9.108, T-A9.135, T-A9.171, T-A9.172)

enum PrintTool: String, CaseIterable, Identifiable {
    case convertColours, hairlines, printerMarks, embedFonts, rasterise, recolour, scannerEffect
    var id: String { rawValue }
    var title: String {
        switch self {
        case .convertColours: L("Convert Colours"); case .hairlines: L("Fix Thin Lines"); case .printerMarks: L("Add Printer Marks")
        case .embedFonts: L("Embed Fonts"); case .rasterise: L("Turn Pages into Pictures"); case .recolour: L("Recolour Pages")
        case .scannerEffect: L("Make It Look Scanned")
        }
    }
    var action: String {
        switch self {
        case .convertColours: L("Convert"); case .hairlines: L("Fix"); case .printerMarks: L("Add"); case .embedFonts: L("Embed")
        case .rasterise: L("Turn into Pictures"); case .recolour: L("Recolour"); case .scannerEffect: L("Apply")
        }
    }
}

final class PrintToolModel: ObservableObject {
    @Published var target = PageTarget(choice: .all)
    @Published var colourTarget: ColourConversion.Target = .grey
    @Published var minimumLine = 0.25
    @Published var marks = PrinterMarks.Options()
    @Published var raster = Rasterise.Options()
    @Published var recolourPreset = 0
    @Published var scanner = ScannerEffect.Options()
    @Published var missingFonts: [FontEmbedding.Missing] = []
    @Published var chosenFonts = Set<String>()
    @Published var error = ""
    @Published var note = ""
    let tool: PrintTool
    let doc: PDFFileDocument
    let ctx: PageContext
    weak var window: NSWindow?

    init(tool: PrintTool, doc: PDFFileDocument, ctx: PageContext, window: NSWindow?) {
        self.tool = tool; self.doc = doc; self.ctx = ctx; self.window = window
        if tool == .embedFonts, let f = try? doc.pdfFile() {
            missingFonts = FontEmbedding.missing(f)
            chosenFonts = Set(missingFonts.filter { $0.substitute != nil && $0.reason == nil }.map(\.name))
        }
    }

    var usesPages: Bool { tool != .embedFonts }

    func apply() -> Bool {
        error = ""; note = ""
        guard doc.editingAllowed(), doc.allow(L("changing the document"), { $0.canModify }), let f = try? doc.pdfFile() else { return false }
        let pages: [Int]
        do { pages = try ctx.resolve(target) } catch { self.error = errorText(error); return false }
        let p = AppInfo.producer
        do {
            let out: Data
            switch tool {
            case .convertColours:
                let r = try ColourConversion.convert(f, pages: pages, to: colourTarget, producer: p)
                out = r.data
                if !r.keptSpotColours.isEmpty { note = String(format: L("Spot colours kept: %@."), r.keptSpotColours.sorted().joined(separator: ", ")) }
            case .hairlines:
                let r = try Hairlines.fix(f, pages: pages, minimum: minimumLine, producer: p)
                guard r.changed > 0 else { error = String(format: L("No lines thinner than %.2f pt were found."), minimumLine); return false }
                out = r.data
            case .printerMarks:
                out = try PrinterMarks.apply(f, pages: pages, options: marks, documentName: doc.displayName, producer: p)
            case .embedFonts:
                guard !chosenFonts.isEmpty else { error = L("Choose the fonts to embed."); return false }
                let r = try FontEmbedding.embed(f, names: chosenFonts, producer: p)
                guard !r.embedded.isEmpty else { error = r.failed.map { "\($0.key): \($0.value)" }.joined(separator: "\n"); return false }
                out = r.data
            case .rasterise:
                let r = try Rasterise.apply(f, pages: pages, options: raster, producer: p)
                out = r.data
                if !r.failed.isEmpty { note = L("Some pages couldn’t be drawn and were left as they were") + StandardReport.pages(r.failed) + "." }
            case .recolour:
                out = try Recolour.apply(f, pages: pages, mode: Recolour.Mode.presets[recolourPreset].mode, producer: p).data
            case .scannerEffect:
                out = try ScannerEffect.apply(f, pages: pages, options: scanner, producer: p)
            }
            doc.replaceData(out, actionName: tool.title, keepView: true)
            return true
        } catch { self.error = errorText(error); return false }
    }
}

struct PrintToolDialog: View {
    @ObservedObject var model: PrintToolModel
    let close: () -> Void
    var body: some View {
        DialogFrame(title: model.tool.title, action: model.tool.action, error: $model.error, close: close, run: model.apply) {
            if model.usesPages { PageTargetView(target: $model.target, hasSelection: model.ctx.selected.count > 1) }
            switch model.tool {
            case .convertColours:
                Picker(L("Convert to"), selection: $model.colourTarget) {
                    Text(L("Greyscale")).tag(ColourConversion.Target.grey)
                    Text(L("CMYK for printing")).tag(ColourConversion.Target.cmyk)
                }.pickerStyle(.segmented)
                Text(L("Text stays text; pictures, drawings and comments are converted. Spot colours are kept.")).font(.caption).foregroundColor(.secondary)
            case .hairlines:
                Stepper(String(format: L("Thinnest line: %.2f pt"), model.minimumLine), value: $model.minimumLine, in: 0.05...2, step: 0.05)
            case .printerMarks:
                Toggle(L("Trim marks"), isOn: $model.marks.trimMarks)
                Toggle(L("Bleed marks"), isOn: $model.marks.bleedMarks)
                Toggle(L("Registration marks"), isOn: $model.marks.registrationMarks)
                Toggle(L("Colour bars"), isOn: $model.marks.colourBars)
                Toggle(L("Page information"), isOn: $model.marks.pageInformation)
                Picker(L("Style"), selection: $model.marks.style) { Text(L("Western")).tag(PrinterMarks.Style.western); Text(L("Japanese")).tag(PrinterMarks.Style.japanese) }
                Stepper(String(format: L("Line weight: %.2f pt"), model.marks.lineWeight), value: $model.marks.lineWeight, in: 0.1...2, step: 0.05)
                Stepper(String(format: L("Bleed when the page has none: %.1f mm"), model.marks.bleed * mmPerPoint), value: $model.marks.bleed, in: 0...36, step: pt(0.5))
                Toggle(L("On their own layer"), isOn: $model.marks.ownLayer)
            case .embedFonts:
                if model.missingFonts.isEmpty { Text(L("Every font this document uses is embedded.")) }
                ForEach(model.missingFonts, id: \.name) { m in
                    Toggle(isOn: Binding(get: { model.chosenFonts.contains(m.name) }, set: { if $0 { model.chosenFonts.insert(m.name) } else { model.chosenFonts.remove(m.name) } })) {
                        VStack(alignment: .leading) {
                            Text(m.name)
                            Text(m.reason ?? String(format: L("as %@"), m.substitute ?? "")).font(.caption).foregroundColor(m.reason == nil ? .secondary : .red)
                        }
                    }.disabled(m.reason != nil)
                }
            case .rasterise:
                Stepper(String(format: L("Resolution: %d dpi"), Int(model.raster.dpi)), value: $model.raster.dpi, in: 50...600, step: 25)
                Picker(L("Colour"), selection: $model.raster.colour) {
                    Text(L("Colour")).tag(Rasterise.Colour.colour); Text(L("Greyscale")).tag(Rasterise.Colour.grey); Text(L("Black and white")).tag(Rasterise.Colour.blackAndWhite)
                }
                Picker(L("Compression"), selection: $model.raster.compression) { Text("JPEG").tag(Rasterise.Compression.jpeg); Text(L("Lossless")).tag(Rasterise.Compression.lossless) }
                Picker(L("Comments and fields"), selection: $model.raster.annotations) {
                    Text(L("Keep them on top")).tag(Rasterise.Annotations.keep)
                    Text(L("Draw them into the pictures")).tag(Rasterise.Annotations.burnIn)
                    Text(L("Remove them")).tag(Rasterise.Annotations.remove)
                }
                Text(L("Text on these pages can no longer be selected, searched or changed.")).font(.caption).foregroundColor(.secondary)
            case .recolour:
                Picker(L("Colours"), selection: $model.recolourPreset) {
                    ForEach(Array(Recolour.Mode.presets.enumerated()), id: \.offset) { Text($0.element.name).tag($0.offset) }
                }
                Text(L("Text stays text: it can still be searched and copied.")).font(.caption).foregroundColor(.secondary)
            case .scannerEffect:
                Picker(L("Quality"), selection: $model.scanner.quality) {
                    Text(L("Low")).tag(ScannerEffect.Quality.low); Text(L("Medium")).tag(ScannerEffect.Quality.medium); Text(L("High")).tag(ScannerEffect.Quality.high)
                }.pickerStyle(.segmented)
                Toggle(L("Greyscale"), isOn: $model.scanner.grey)
                Toggle(L("Yellowed paper"), isOn: $model.scanner.yellowed)
                HStack { Text(L("Tilt")); Slider(value: $model.scanner.rotation, in: 0...3) }
                HStack { Text(L("Noise")); Slider(value: $model.scanner.noise, in: 0...1) }
                HStack { Text(L("Blur")); Slider(value: $model.scanner.blur, in: 0...3) }
                HStack { Text(L("Dark edges")); Slider(value: $model.scanner.border, in: 0...1) }
            }
            if !model.note.isEmpty { Text(model.note).font(.callout) }
        }
    }
}

// MARK: - PDF version, layered PDF, structure browser

struct PDFVersionDialog: View {
    let doc: PDFFileDocument
    let close: () -> Void
    @State private var version = "1.7"
    @State private var error = ""
    var body: some View {
        DialogFrame(title: L("PDF Version"), action: L("Change"), error: $error, close: close, run: run) {
            Text(String(format: L("This file is PDF %@."), (try? doc.pdfFile().version) ?? "?"))
            Picker(L("Write as"), selection: $version) { ForEach(StandardsConvert.versions, id: \.self) { Text("PDF " + $0).tag($0) } }
        }
    }
    func run() -> Bool {
        guard doc.editingAllowed(), let f = try? doc.pdfFile() else { return false }
        do {
            let (d, warnings) = try StandardsConvert.setVersion(f, to: version, producer: AppInfo.producer)
            doc.replaceData(d, actionName: L("PDF Version"), keepView: true)
            if !warnings.isEmpty {
                AppModel.shared.gateway.alert(String(format: L("Saved as PDF %@"), version), warnings.joined(separator: "\n"), buttons: [L("OK")], style: .informational, suppressionID: nil, window: nil)
            }
            return true
        } catch { self.error = errorText(error); return false }
    }
}

final class StructureBrowserModel: ObservableObject {
    struct Row: Identifiable { let node: StructureBrowser.Node; var children: [Row]?; var id: String { node.id } }
    let file: PDFFile
    let name: String
    @Published var rows: [Row] = []
    @Published var selection: String?
    @Published var fonts: [StructureBrowser.FontRow] = []
    init(file: PDFFile, name: String) {
        self.file = file; self.name = name
        rows = StructureBrowser.root(file).map { row($0, depth: 0) }
        fonts = StructureBrowser.fonts(file)
    }
    /// Children are filled in a few levels deep up front, the rest when the row is shown.
    func row(_ n: StructureBrowser.Node, depth: Int) -> Row {
        guard n.hasChildren else { return Row(node: n, children: nil) }
        let kids = depth < 3 && !n.key.hasPrefix("Parent") && n.key != "P" ? StructureBrowser.children(file, of: n).map { row($0, depth: depth + 1) } : []
        return Row(node: n, children: kids)
    }
    func find(_ id: String, in rows: [Row]) -> Row? {
        for r in rows { if r.id == id { return r }; if let c = r.children, let f = find(id, in: c) { return f } }
        return nil
    }
    func exportStream(decoded: Bool) {
        guard let id = selection, let r = find(id, in: rows), r.node.isStream, let d = try? StructureBrowser.streamData(file, r.node.object, decoded: decoded) else { return }
        let n = (r.node.ref.map { "object-\($0.num)" } ?? "stream") + (decoded ? "-decoded" : "") + ".bin"
        guard let u = AppModel.shared.gateway.saveLocation(suggestedName: n, types: [.data]) else { return }
        try? d.write(to: u)
    }
}

struct StructureBrowserView: View {
    @ObservedObject var model: StructureBrowserModel
    var body: some View {
        TabView {
            VStack(alignment: .leading) {
                List(model.rows, children: \.children, selection: $model.selection) { r in
                    HStack { Text(r.node.key).bold(); Text(r.node.summary).foregroundColor(.secondary).lineLimit(1) }
                }
                HStack {
                    Text(L("Read only: nothing here changes the file.")).font(.caption).foregroundColor(.secondary)
                    Spacer()
                    Button(L("Export Stream as Stored…")) { model.exportStream(decoded: false) }
                    Button(L("Export Decoded Stream…")) { model.exportStream(decoded: true) }
                }
            }.padding(8).tabItem { Text(L("Objects")) }
            Table(model.fonts, columns: {
                TableColumn(L("Font")) { Text($0.name) }
                TableColumn(L("Kind")) { Text($0.subtype) }
                TableColumn(L("Embedded")) { Text($0.embedded ? L("Yes") : L("No")) }
                TableColumn(L("Unicode")) { Text($0.unicode ? L("Yes") : L("No")) }
                TableColumn(L("Pages")) { Text(StandardReport.pages($0.pages).trimmingCharacters(in: CharacterSet(charactersIn: " ()"))) }
            }).padding(8).tabItem { Text(L("Fonts")) }
        }.frame(minWidth: 620, minHeight: 440)
    }
}

extension StructureBrowser.FontRow: Identifiable { public var id: String { "\(ref?.num ?? 0)" + name } }

// MARK: - Commands

extension DocumentWindowController {
    @objc func checkStandards(_ s: Any?) {
        guard let d = pdfDoc else { return }
        let m = StandardsModel(doc: d, mode: .check, window: window)
        m.check()
        DialogPresenter.present(on: window) { close in StandardsDialog(model: m, close: close) }
    }
    /// Tag 0 = PDF/A (Automatic), 1 = PDF/X-4, 2 = PDF/UA-1.
    @objc func convertToStandard(_ s: Any?) {
        guard let d = pdfDoc else { return }
        let tag = (s as? NSMenuItem)?.tag ?? 0
        let m = StandardsModel(doc: d, mode: .convert, standard: tag == 1 ? .pdfx4 : tag == 2 ? .pdfua1 : nil, window: window)
        DialogPresenter.present(on: window) { close in StandardsDialog(model: m, close: close) }
    }
    @objc func removeStandardClaims(_ s: Any?) {
        guard let d = pdfDoc, d.editingAllowed(), let f = try? d.pdfFile() else { return }
        guard !StandardClaims.read(f).isEmpty else {
            AppModel.shared.gateway.alert(L("The document doesn’t claim any standard"), "", buttons: [L("OK")], style: .informational, suppressionID: nil, window: window)
            return
        }
        do { d.replaceData(try StandardsConvert.removeClaims(f, producer: AppInfo.producer), actionName: L("Remove Standard Claims"), keepView: true) }
        catch { AppModel.shared.gateway.alert(L("The claims couldn’t be removed"), errorText(error), buttons: [L("OK")], style: .warning, suppressionID: nil, window: window) }
    }
    @objc func changePDFVersion(_ s: Any?) {
        guard let d = pdfDoc else { return }
        DialogPresenter.present(on: window) { close in PDFVersionDialog(doc: d, close: close) }
    }
    @objc func printProductionTool(_ s: Any?) {
        guard let d = pdfDoc, let ctx = pageContext, let tool = PrintTool(rawValue: (s as? NSMenuItem)?.representedObject as? String ?? "") else { return }
        let m = PrintToolModel(tool: tool, doc: d, ctx: ctx, window: window)
        DialogPresenter.present(on: window) { close in PrintToolDialog(model: m, close: close) }
    }
    @objc func makeLayeredPDF(_ s: Any?) {
        guard let d = pdfDoc, let f = try? d.pdfFile() else { return }
        guard let urls = AppModel.shared.gateway.chooseItems(folders: false, types: [.pdf], multiple: true), !urls.isEmpty else { return }
        var inputs = [LayeredPDF.Input(file: f, name: (d.displayName as NSString).deletingPathExtension)]
        for u in urls { if let data = try? Data(contentsOf: u), let g = try? PDFFile(data: data) { inputs.append(.init(file: g, name: u.deletingPathExtension().lastPathComponent)) } }
        do {
            let out = try LayeredPDF.make(inputs, producer: AppInfo.producer)
            if let g = try? PDFFile(data: out) { _ = ScanImport.openAsNewDocument(g) }
        } catch { AppModel.shared.gateway.alert(L("The layered PDF couldn’t be made"), errorText(error), buttons: [L("OK")], style: .warning, suppressionID: nil, window: window) }
    }
    @objc func showStructureBrowser(_ s: Any?) {
        guard let d = pdfDoc, let f = try? d.pdfFile() else { return }
        let m = StructureBrowserModel(file: f, name: d.displayName)
        ToolWindow.open["structure"]?.window?.close()
        ToolWindow.show(id: "structure", title: String(format: L("Structure of “%@”"), d.displayName), size: NSSize(width: 760, height: 560)) { StructureBrowserView(model: m) }
    }
    @objc func recreateByRedrawing(_ s: Any?) {
        guard let d = pdfDoc, d.editingAllowed(), let data = d.currentData else { return }
        guard AppModel.shared.gateway.alert(L("Recreate the document by redrawing it?"),
            L("Each page is drawn into a fresh file. Comments are copied back and bookmarks kept, but form fields, tags and attachments are lost. Use this when a damaged file shows wrongly elsewhere."),
            buttons: [L("Recreate"), L("Cancel")], style: .informational, suppressionID: nil, window: window) == 0 else { return }
        guard let out = Repair.recreate(data, password: d.password, producer: AppInfo.producer) else {
            AppModel.shared.gateway.alert(L("The document couldn’t be recreated"), L("macOS can’t draw its pages."), buttons: [L("OK")], style: .warning, suppressionID: nil, window: window)
            return
        }
        d.replaceData(out, actionName: L("Recreate by Redrawing"), keepView: true)
    }
}
