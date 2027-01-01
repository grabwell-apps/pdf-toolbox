import AppKit
import SwiftUI
import PDFKit
import UniformTypeIdentifiers
import PDFToolboxCore

// MARK: - Export (T-A9.7, T-A9.23, T-A9.44–T-A9.61)

enum ExportFormat: String, CaseIterable, Identifiable {
    case word, excel, powerPoint, text, rtf, html, markdown, xml, csv, epub, images, pictures
    var id: String { rawValue }
    var title: String {
        switch self {
        case .word: L("Word Document (.docx)"); case .excel: L("Excel Workbook (.xlsx)"); case .powerPoint: L("PowerPoint Presentation (.pptx)")
        case .text: L("Plain Text (.txt)"); case .rtf: L("Rich Text (.rtf)"); case .html: L("Web Page (.html)"); case .markdown: L("Markdown (.md)")
        case .xml: L("XML (.xml)"); case .csv: L("Tables as CSV (.csv)"); case .epub: L("E-book (.epub)")
        case .images: L("Page Pictures (PNG, JPEG, TIFF…)"); case .pictures: L("Pictures in the Document")
        }
    }
    var fileExtension: String {
        switch self {
        case .word: "docx"; case .excel: "xlsx"; case .powerPoint: "pptx"; case .text: "txt"; case .rtf: "rtf"; case .html: "html"
        case .markdown: "md"; case .xml: "xml"; case .csv: "csv"; case .epub: "epub"; case .images: "png"; case .pictures: "png"
        }
    }
    /// Formats that carry the page's text: a document without text gets the OCR note first.
    var needsText: Bool { self != .images && self != .pictures }
}

final class ExportModel: ObservableObject {
    @Published var format: ExportFormat
    @Published var target = PageTarget(choice: .all)
    @Published var text = FlowExport.TextOptions()
    @Published var html = FlowExport.HTMLOptions()
    @Published var markdownPictures: FlowExport.HTMLOptions.Pictures = .files
    @Published var sheetLayout: PDFExport.SheetLayout = .sheetPerTable
    @Published var csvOneFile = true
    @Published var epub = FlowExport.EPUBOptions()
    @Published var images: ImageExport.Options = { var o = ImageExport.Options(); o.dpi = 144; return o }()
    @Published var rtfPictures = true
    @Published var running = false
    @Published var progress = 0.0
    @Published var error = ""
    @Published var result = ""
    var cancelled = false
    let doc: PDFFileDocument
    let ctx: PageContext
    weak var window: NSWindow?
    /// Pages with no text but a picture: scanned pages to recognise first.
    let scannedPages: [Int]

    init(doc: PDFFileDocument, ctx: PageContext, format: ExportFormat, window: NSWindow?) {
        self.doc = doc; self.ctx = ctx; self.format = format; self.window = window
        var scanned: [Int] = []
        if let pdf = doc.pdf {
            for i in 0..<pdf.pageCount where (pdf.page(at: i)?.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { scanned.append(i) }
        }
        scannedPages = scanned
    }

    var scannedNote: String? {
        guard format.needsText, !scannedPages.isEmpty else { return nil }
        if scannedPages.count == ctx.pageCount { return L("This document has no text: it looks scanned. Make it searchable first, or the export will be empty.") }
        return String(format: L("%d pages have no text and look scanned. Make the document searchable first to include their text."), scannedPages.count)
    }

    func tick(_ i: Int, _ n: Int) -> Bool {
        let v = n > 0 ? Double(i) / Double(n) : 0
        if Thread.isMainThread { progress = v } else { DispatchQueue.main.async { self.progress = v } }
        return !cancelled
    }

    /// The files to write: the main one first, then pictures and other side files.
    func produce(pages: [Int], base: String) throws -> [(name: String, data: Data)] {
        guard let data = doc.currentData else { throw PageToolError.noPages }
        let pw = doc.password
        let ext = format == .images ? images.format.fileExtension : format.fileExtension
        switch format {
        case .word: return [(base + ".docx", try PDFExport.word(data, password: pw, pages: pages, progress: tick))]
        case .excel: return [(base + ".xlsx", try PDFExport.excel(data, password: pw, pages: pages, layout: sheetLayout, progress: tick))]
        case .powerPoint: return [(base + ".pptx", try PDFExport.powerPoint(data, password: pw, pages: pages, progress: tick))]
        case .text: return [(base + ".txt", try PDFExport.text(data, password: pw, pages: pages, options: text, progress: tick))]
        case .rtf: return [(base + ".rtf", try PDFExport.rtf(data, password: pw, pages: pages, images: rtfPictures, progress: tick))]
        case .html:
            let r = try PDFExport.html(data, password: pw, pages: pages, options: html, imageBase: base + "_files/image", progress: tick)
            return [(base + ".html", Data(r.html.utf8))] + r.files.map { ($0.name, $0.data) }
        case .markdown:
            let r = try PDFExport.markdown(data, password: pw, pages: pages, pictures: markdownPictures, imageBase: base + "_files/image", progress: tick)
            return [(base + ".md", Data(r.markdown.utf8))] + r.files.map { ($0.name, $0.data) }
        case .xml: return [(base + ".xml", Data(try PDFExport.xml(data, password: pw, pages: pages, progress: tick).utf8))]
        case .csv:
            let tables = try PDFExport.csv(data, password: pw, pages: pages, oneFile: csvOneFile, progress: tick)
            return tables.enumerated().map { (tables.count == 1 ? base + ".csv" : "\(base)-\($0 + 1).csv", Data($1.utf8)) }
        case .epub:
            var o = epub; if o.author.isEmpty { o.author = doc.pdf?.documentAttributes?[PDFDocumentAttribute.authorAttribute] as? String ?? "" }
            return [(base + ".epub", try PDFExport.epub(data, password: pw, pages: pages, options: o, progress: tick))]
        case .images:
            let r = try ImageExport.export(data, password: pw, pages: pages, options: images, progress: tick)
            if !r.failed.isEmpty, r.files.isEmpty { throw PageToolError.invalid(L("No page could be drawn.")) }
            return r.files.enumerated().map { k, f in (r.files.count == 1 ? "\(base).\(ext)" : "\(base)-\((f.page ?? k) + 1).\(ext)", f.data) }
        case .pictures:
            let f = try doc.pdfFile()
            let found = ImageExport.embeddedImages(f, pages: pages)
            guard !found.isEmpty else { throw PageToolError.invalid(L("These pages have no pictures.")) }
            return found.enumerated().map { k, img in ("\(base)-p\(img.page + 1)-\(k + 1).\(img.fileExtension)", img.data) }
        }
    }

    /// Asks where to save, converts, writes the files and shows them in the Finder.
    func run() -> Bool {
        error = ""; result = ""
        let pages: [Int]
        do { pages = try ctx.resolve(target) } catch { self.error = errorText(error); return false }
        guard !pages.isEmpty else { error = L("No pages are selected for export."); return false }
        let base = (doc.displayName as NSString).deletingPathExtension
        let ext = format == .images ? images.format.fileExtension : format.fileExtension
        let types = [UTType(filenameExtension: ext) ?? .data]
        guard let url = AppModel.shared.gateway.saveLocation(suggestedName: base + "." + ext, types: types) else { return false }
        let folder = url.deletingLastPathComponent()
        let chosenBase = url.deletingPathExtension().lastPathComponent
        running = true; progress = 0; cancelled = false
        let work = { [self] in Result { try self.produce(pages: pages, base: chosenBase) } }
        let finish: (Result<[(name: String, data: Data)], Error>) -> Void = { [weak self] r in
            guard let self else { return }
            self.running = false
            switch r {
            case .failure(let e): self.error = errorText(e)
            case .success(let files):
                var written: [URL] = []
                do {
                    for f in files {
                        let u = folder.appendingPathComponent(f.name)
                        try FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
                        try f.data.write(to: u)
                        written.append(u)
                    }
                } catch { self.error = errorText(error); return }
                self.result = files.count == 1 ? String(format: L("Saved “%@”."), files[0].name) : String(format: L("Saved %d files."), files.count)
                AppModel.shared.gateway.afterSaving(Array(written.prefix(1)), open: false)
            }
        }
        if AppModel.shared.isSelfTest { finish(work()); return error.isEmpty }
        DispatchQueue.global(qos: .userInitiated).async { let r = work(); DispatchQueue.main.async { finish(r) } }
        return false
    }
}

struct ExportDialog: View {
    @ObservedObject var model: ExportModel
    let close: () -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(L("Export")).font(.headline)
            Form {
                Picker(L("Format"), selection: $model.format) {
                    Section(L("Office")) { ForEach([ExportFormat.word, .excel, .powerPoint]) { Text($0.title).tag($0) } }
                    Section(L("Text and web")) { ForEach([ExportFormat.text, .rtf, .html, .markdown, .xml, .csv, .epub]) { Text($0.title).tag($0) } }
                    Section(L("Pictures")) { ForEach([ExportFormat.images, .pictures]) { Text($0.title).tag($0) } }
                }
                PageTargetView(target: $model.target, hasSelection: model.ctx.selected.count > 1)
                options
            }.formStyle(.grouped)
            if let note = model.scannedNote {
                HStack(alignment: .top) {
                    Image(systemName: "text.viewfinder")
                    Text(note).font(.callout).fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    Button(L("Make Searchable…")) { close(); (model.window?.windowController as? DocumentWindowController)?.makeSearchable(nil) }
                }
            }
            if model.running { ProgressView(value: model.progress) }
            if !model.error.isEmpty { Text(model.error).foregroundColor(.red).font(.callout).fixedSize(horizontal: false, vertical: true) }
            if !model.result.isEmpty { Text(model.result).font(.callout) }
            HStack {
                Text(L("Everything is converted on this Mac; nothing is uploaded.")).font(.caption).foregroundColor(.secondary)
                Spacer()
                if model.running { Button(L("Stop")) { model.cancelled = true } }
                Button(L("Close"), role: .cancel, action: close).keyboardShortcut(.cancelAction)
                Button(L("Export…")) { _ = model.run() }.keyboardShortcut(.defaultAction).disabled(model.running)
            }
        }.padding(16).frame(minWidth: 520)
    }

    @ViewBuilder var options: some View {
        switch model.format {
        case .text:
            Toggle(L("Page numbers between pages"), isOn: $model.text.pageSeparators)
            Toggle(L("Keep line breaks as on the page"), isOn: $model.text.keepLineBreaks)
            Toggle(L("Blank line between paragraphs"), isOn: $model.text.blankLineBetweenParagraphs)
            Toggle(L("Include running headers and footers"), isOn: $model.text.includeHeadersAndFooters)
            Picker(L("Line endings"), selection: $model.text.lineEnding) {
                ForEach(FlowExport.LineEnding.allCases, id: \.self) { Text($0.title).tag($0) }
            }
        case .html:
            Toggle(L("Text only (no colours, fonts or sizes)"), isOn: $model.html.textOnly)
            Picker(L("Pictures"), selection: $model.html.pictures) {
                Text(L("Inside the page")).tag(FlowExport.HTMLOptions.Pictures.embedded)
                Text(L("Files in a folder beside it")).tag(FlowExport.HTMLOptions.Pictures.files)
                Text(L("None")).tag(FlowExport.HTMLOptions.Pictures.none)
            }
            Toggle(L("A rule between pages"), isOn: $model.html.pageBreaks)
        case .markdown:
            Picker(L("Pictures"), selection: $model.markdownPictures) {
                Text(L("Files in a folder beside it")).tag(FlowExport.HTMLOptions.Pictures.files)
                Text(L("Inside the file")).tag(FlowExport.HTMLOptions.Pictures.embedded)
                Text(L("None")).tag(FlowExport.HTMLOptions.Pictures.none)
            }
        case .rtf:
            Toggle(L("Include pictures"), isOn: $model.rtfPictures)
        case .excel:
            Picker(L("Sheets"), selection: $model.sheetLayout) {
                Text(L("One sheet per table")).tag(PDFExport.SheetLayout.sheetPerTable)
                Text(L("One sheet per page")).tag(PDFExport.SheetLayout.sheetPerPage)
                Text(L("Everything on one sheet")).tag(PDFExport.SheetLayout.oneSheet)
            }
        case .csv:
            Toggle(L("All tables in one file"), isOn: $model.csvOneFile)
        case .epub:
            Toggle(L("Start chapters at headings"), isOn: $model.epub.detectChapters)
            Toggle(L("Include pictures"), isOn: $model.epub.pictures)
            TextField(L("Author"), text: $model.epub.author)
        case .images:
            Picker(L("Picture format"), selection: $model.images.format) {
                ForEach(ImageExport.Format.allCases, id: \.self) { Text($0.fileExtension.uppercased()).tag($0) }
            }
            HStack {
                Text(String(format: L("Resolution: %d dpi"), Int(model.images.dpi)))
                Slider(value: $model.images.dpi, in: 50...600, step: 1)
            }
            if model.images.format == .jpeg || model.images.format == .heic || model.images.format == .jpeg2000 {
                HStack { Text(String(format: L("Quality: %d"), Int(model.images.quality * 100))); Slider(value: $model.images.quality, in: 0...1) }
            }
            Picker(L("Colour"), selection: $model.images.color) {
                Text(L("Colour")).tag(ImageExport.ColorMode.colour)
                Text(L("Greyscale")).tag(ImageExport.ColorMode.grey)
                Text(L("Black and white")).tag(ImageExport.ColorMode.blackAndWhite)
            }
            Toggle(L("Include comments and form fields"), isOn: $model.images.annotations)
        case .word, .powerPoint, .xml, .pictures:
            EmptyView()
        }
    }
}

extension FlowExport.LineEnding {
    var title: String {
        switch self { case .lf: L("Mac and Linux (LF)"); case .crlf: L("Windows (CR LF)"); case .cr: L("Classic Mac (CR)") }
    }
}

// MARK: - Creating PDFs (T-A9.1, T-A9.2, T-A9.3, T-A9.5, T-A9.51)

/// Converts files of any supported kind to PDF, through the office apps on the Mac for Office files.
final class CreateFromFilesModel: ObservableObject {
    @Published var files: [URL] = []
    @Published var combine = true
    @Published var paper: String = PaperSize.usual().name
    @Published var landscape = false
    @Published var running = false
    @Published var progress = 0.0
    @Published var report: [String] = []
    /// Where results go when a document was in front: a new document, or appended to it (T-A9.3).
    @Published var appendTo: PDFFileDocument?
    var opened: [PDFFileDocument] = []
    var openNew: (PDFFile) -> PDFFileDocument? = { ScanImport.openAsNewDocument($0) }

    static var acceptedTypes: [UTType] {
        let exts = ["pdf", "png", "jpg", "jpeg", "tif", "tiff", "heic", "gif", "bmp", "webp", "txt", "md", "markdown", "csv", "tsv", "rtf", "rtfd",
                    "html", "htm", "webarchive", "eml", "emlx", "epub", "svg", "zip"] + Array(OfficeConvert.supportedExtensions)
        return exts.compactMap { UTType(filenameExtension: $0) }
    }

    func add(_ urls: [URL]) {
        for u in urls where !files.contains(u) {
            var isDir: ObjCBool = false
            if FileManager.default.fileExists(atPath: u.path, isDirectory: &isDir), isDir.boolValue {
                let inside = (FileManager.default.enumerator(at: u, includingPropertiesForKeys: nil)?.allObjects as? [URL] ?? [])
                    .filter { PDFCreate.kind(forExtension: $0.pathExtension) != .unsupported }.sorted { $0.path < $1.path }
                files += inside.filter { !files.contains($0) }
            } else { files.append(u) }
        }
    }

    func choose() {
        if let urls = AppModel.shared.gateway.chooseItems(folders: true, types: Self.acceptedTypes, multiple: true) { add(urls) }
    }

    /// Layout choices for pictures, text and tables (T-A9.11–T-A9.16, T-A9.31–T-A9.33, T-A9.36).
    @Published var images = PDFCreate.ImageLayout()
    @Published var imageLabels = false
    @Published var text = PDFCreate.TextOptions()
    @Published var columns = 1
    @Published var divider = false
    @Published var marginMM = 19.0
    @Published var csv = PDFCreate.CSVOptions()

    /// Which kinds of file are in the list, so the window shows only the options that matter.
    var kinds: Set<PDFCreate.SourceKind> { Set(files.map { PDFCreate.kind(forExtension: $0.pathExtension) }) }

    var options: PDFCreate.ConvertOptions {
        var o = PDFCreate.ConvertOptions()
        let size = PaperSize.all.first { $0.name == paper } ?? PaperSize.usual()
        o.layout.setup.paper = size
        o.layout.setup.landscape = landscape
        o.layout.setup.margins = .init(pt(marginMM))
        o.layout.columns = columns
        o.layout.divider = divider
        o.text = text
        o.csv = csv
        o.images = images
        o.images.setup.paper = size
        o.images.setup.landscape = landscape
        o.images.label = imageLabels ? (images.label ?? "{file}") : nil
        o.officeHost = AppModel.shared.gateway
        return o
    }

    /// Converts one file; a missing Automation permission asks to open System Settings and try again.
    func convert(_ u: URL) -> [(name: String, data: Data)]? {
        while true {
            do {
                let data = try Data(contentsOf: u)
                return try PDFCreate.convert(name: u.lastPathComponent, data: data, options: options)
            } catch let f as OfficeConvert.Failure where f.isPermission {
                let b = AppModel.shared.gateway.alert(L("Allow access to the office app"), f.description,
                    buttons: [L("Open System Settings"), L("Try Again"), L("Skip")], style: .warning, suppressionID: nil, window: nil)
                if b == 0 { AppModel.shared.gateway.openAutomationSettings(); continue }
                if b == 1 { continue }
                report.append(String(format: L("%@: skipped (no permission)."), u.lastPathComponent)); return nil
            } catch {
                report.append(String(format: L("%@: %@"), u.lastPathComponent, errorText(error))); return nil
            }
        }
    }

    func run() {
        guard !files.isEmpty else { return }
        running = true; report = []; opened = []
        var made: [(name: String, data: Data)] = []
        // Pictures that share pages go in together, so several can sit on one page (T-A9.12).
        let shared = (combine || appendTo != nil) && images.sizing == .paper && images.columns * images.rows > 1
        var k = 0, converted = 0
        while k < files.count {
            progress = Double(k) / Double(files.count)
            let u = files[k]
            if shared, PDFCreate.kind(forExtension: u.pathExtension) == .image {
                var group = [u]
                while k + 1 < files.count, PDFCreate.kind(forExtension: files[k + 1].pathExtension) == .image { k += 1; group.append(files[k]) }
                if group.count > 1 {
                    let inputs = group.compactMap { g in (try? Data(contentsOf: g)).map { PDFCreate.ImageInput(name: g.lastPathComponent, data: $0) } }
                    do {
                        let r = try PDFCreate.images(inputs, layout: options.images, info: DocumentInfo())
                        made.append((name: group[0].deletingPathExtension().lastPathComponent, data: r.data))
                        converted += group.count - r.failed.count
                        report += r.failed.map { String(format: L("%@: not a picture that can be read."), $0) }
                    } catch { report.append(errorText(error)) }
                } else if let r = convert(u) { made += r; converted += 1 }
            } else if let r = convert(u) { made += r; converted += 1 }
            k += 1
        }
        progress = 1
        running = false
        guard !made.isEmpty else { if report.isEmpty { report.append(L("Nothing was converted.")) }; return }
        let pdfs = made.compactMap { m in (try? PDFFile(data: m.data)).map { (m.name, $0) } }
        if let target = appendTo {
            // Pages go at the end of the document in front.
            do {
                let current = try target.pdfFile()
                var o = MergeOptions(); o.bookmarks = .keep
                let out = try PageTools.merge([PageInput(file: current, name: target.displayName)] + pdfs.map { PageInput(file: $0.1, name: $0.0) },
                                              options: o, producer: AppInfo.producer)
                target.replaceData(out, actionName: L("Append Files"), goTo: current.pageCount)
                report.append(String(format: L("%d files added at the end of “%@”."), pdfs.count, target.displayName))
            } catch { report.append(errorText(error)) }
            return
        }
        if combine, pdfs.count > 1 {
            var o = MergeOptions(); o.bookmarks = .perFileWithInner
            do {
                let out = try PageTools.merge(pdfs.map { PageInput(file: $0.1, name: ($0.0 as NSString).deletingPathExtension) }, options: o, producer: AppInfo.producer)
                if let f = try? PDFFile(data: out), let d = openNew(f) { opened.append(d) }
            } catch { report.append(errorText(error)) }
        } else {
            for p in pdfs { if let d = openNew(p.1) { opened.append(d) } }
        }
        report.append(String(format: L("%d of %d files converted."), converted, files.count))
    }
}

struct CreateFromFilesView: View {
    @ObservedObject var model: CreateFromFilesModel
    let close: () -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(L("Create PDF from Files")).font(.headline)
            List {
                ForEach(model.files, id: \.self) { u in
                    HStack {
                        Image(nsImage: NSWorkspace.shared.icon(forFile: u.path)).resizable().frame(width: 16, height: 16)
                        Text(u.lastPathComponent)
                        Spacer()
                        Text(u.pathExtension.uppercased()).foregroundColor(.secondary).font(.caption)
                    }
                }
                .onMove { model.files.move(fromOffsets: $0, toOffset: $1) }
                .onDelete { model.files.remove(atOffsets: $0) }
            }.frame(minHeight: 160)
            HStack {
                Button(L("Add Files…")) { model.choose() }
                Button(L("Remove All")) { model.files = [] }.disabled(model.files.isEmpty)
                Spacer()
                Text(String(format: L("%d files"), model.files.count)).foregroundColor(.secondary)
            }
            Form {
                if let t = model.appendTo {
                    Picker(L("Put the result"), selection: Binding(get: { model.appendTo != nil }, set: { if !$0 { model.appendTo = nil } })) {
                        Text(String(format: L("At the end of “%@”"), t.displayName)).tag(true)
                        Text(L("In a new document")).tag(false)
                    }
                } else {
                    Toggle(L("Combine into one PDF"), isOn: $model.combine)
                }
                Picker(L("Paper for text, web pages and pictures"), selection: $model.paper) { ForEach(PaperSize.all) { Text($0.name).tag($0.name) } }
                Picker(L("Orientation"), selection: $model.landscape) { Text(L("Portrait")).tag(false); Text(L("Landscape")).tag(true) }.pickerStyle(.segmented)
                let k = model.kinds
                if k.contains(.image) || k.contains(.zip) {
                    Section(L("Pictures")) {
                        Picker(L("Page size"), selection: $model.images.sizing) {
                            Text(L("Each page the size of its picture")).tag(PDFCreate.ImageLayout.PageSizing.picture)
                            Text(L("The paper size above")).tag(PDFCreate.ImageLayout.PageSizing.paper)
                        }
                        if model.images.sizing == .paper {
                            Stepper(String(format: L("Pictures across: %d"), model.images.columns), value: $model.images.columns, in: 1...6)
                            Stepper(String(format: L("Pictures down: %d"), model.images.rows), value: $model.images.rows, in: 1...8)
                            Picker(L("Size in its place"), selection: $model.images.fit) {
                                Text(L("Shrink if too big")).tag(PDFCreate.ImageLayout.Fit.reduce)
                                Text(L("Fit")).tag(PDFCreate.ImageLayout.Fit.fit)
                                Text(L("Fill (may cut edges)")).tag(PDFCreate.ImageLayout.Fit.fill)
                                Text(L("Actual size")).tag(PDFCreate.ImageLayout.Fit.off)
                            }
                            Picker(L("Across"), selection: $model.images.hAlign) {
                                Text(L("Left")).tag(PDFCreate.ImageLayout.HAlign.left); Text(L("Centre")).tag(PDFCreate.ImageLayout.HAlign.center); Text(L("Right")).tag(PDFCreate.ImageLayout.HAlign.right)
                            }.pickerStyle(.segmented)
                            Picker(L("Down"), selection: $model.images.vAlign) {
                                Text(L("Top")).tag(PDFCreate.ImageLayout.VAlign.top); Text(L("Middle")).tag(PDFCreate.ImageLayout.VAlign.middle); Text(L("Bottom")).tag(PDFCreate.ImageLayout.VAlign.bottom)
                            }.pickerStyle(.segmented)
                            Toggle(L("Turn the page for wide pictures"), isOn: $model.images.autoOrientation)
                        }
                        Toggle(L("Label each picture"), isOn: $model.imageLabels)
                        if model.imageLabels {
                            TextField(L("Label ({file}, {name}, {page}, {n})"), text: Binding(get: { model.images.label ?? "{file}" }, set: { model.images.label = $0 }))
                            Picker(L("Label"), selection: $model.images.labelBelow) { Text(L("Below")).tag(true); Text(L("Above")).tag(false) }.pickerStyle(.segmented)
                        }
                        Toggle(L("A bookmark for each picture"), isOn: $model.images.bookmarks)
                    }
                }
                if !k.isDisjoint(with: [.text, .markdown, .rtf, .html, .email, .epub]) {
                    Section(L("Text")) {
                        if k.contains(.text) {
                            Picker(L("Paragraphs"), selection: $model.text.rule) {
                                Text(L("Automatic")).tag(PDFCreate.ParagraphRule.auto)
                                Text(L("Every line break")).tag(PDFCreate.ParagraphRule.eachNewline)
                                Text(L("Blank lines only")).tag(PDFCreate.ParagraphRule.blankLine)
                            }
                            Toggle(L("Fixed-width font"), isOn: $model.text.monospaced)
                            Stepper(String(format: L("Font size: %.0f pt"), model.text.fontSize), value: $model.text.fontSize, in: 6...36)
                        }
                        Stepper(String(format: L("Columns: %d"), model.columns), value: $model.columns, in: 1...4)
                        if model.columns > 1 { Toggle(L("Line between columns"), isOn: $model.divider) }
                        Stepper(String(format: L("Margins: %.0f mm"), model.marginMM), value: $model.marginMM, in: 0...50)
                    }
                }
                if k.contains(.csv) {
                    Section(L("Tables (CSV)")) {
                        Picker(L("Separator"), selection: $model.csv.delimiter) {
                            Text(L("Detect")).tag(String?.none); Text(L("Comma")).tag(String?.some(","))
                            Text(L("Semicolon")).tag(String?.some(";")); Text(L("Tab")).tag(String?.some("\t"))
                        }
                        Toggle(L("First row is a header (repeated on every page)"), isOn: $model.csv.headerRow)
                        Toggle(L("Grid lines"), isOn: $model.csv.gridLines)
                        Stepper(String(format: L("Font size: %.0f pt"), model.csv.fontSize), value: $model.csv.fontSize, in: 5...24)
                    }
                }
            }.formStyle(.grouped)
            Text(L("Office, Pages, Numbers and Keynote files are converted by the app installed for them (Microsoft Office, iWork or LibreOffice). Everything stays on this Mac."))
                .font(.caption).foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true)
            if model.running { ProgressView(value: model.progress) }
            ForEach(model.report, id: \.self) { Text($0).font(.callout) }
            HStack {
                Spacer()
                Button(L("Close"), role: .cancel, action: close).keyboardShortcut(.cancelAction)
                Button(L("Create")) { model.run(); if model.report.allSatisfy({ !$0.contains(":") }) && !model.opened.isEmpty { close() } }
                    .keyboardShortcut(.defaultAction).disabled(model.files.isEmpty || model.running)
            }
        }.padding(16).frame(minWidth: 560, minHeight: 520)
    }
}

// MARK: - Commands

extension DocumentWindowController {
    @objc func exportDocument(_ s: Any?) {
        // Exporting copies the content out: a file that forbids copying needs its permissions password (never bypassed).
        guard let d = pdfDoc, let ctx = pageContext, d.allow(L("copying its content"), { $0.canCopy }) else { return }
        let format = (s as? ExportFormat) ?? (s as? NSMenuItem).flatMap { ExportFormat(rawValue: $0.representedObject as? String ?? "") } ?? .word
        let m = ExportModel(doc: d, ctx: ctx, format: format, window: window)
        DialogPresenter.present(on: window) { close in ExportDialog(model: m, close: close) }
    }
    @objc func appendFilesToDocument(_ s: Any?) {
        guard let d = pdfDoc, d.editingAllowed(), d.allow(L("adding pages"), { $0.canAssemble }) else { return }
        let m = CreateFromFilesModel()
        m.appendTo = d
        m.choose()
        DialogPresenter.present(on: window) { close in CreateFromFilesView(model: m, close: close) }
    }
}

extension AppDelegate {
    @objc func newBlankDocument(_ s: Any?) {
        ToolWindow.open["newBlank"]?.window?.close()
        ToolWindow.show(id: "newBlank", title: L("New Blank Document"), size: NSSize(width: 420, height: 300)) {
            NewBlankView { setup, pages in
                ToolWindow.open["newBlank"]?.window?.close()
                _ = Self.makeBlank(setup, pages: pages)
            }
        }
    }

    /// A new untitled document of blank pages (T-A9.1).
    @discardableResult static func makeBlank(_ setup: PageSetup, pages: Int) -> PDFFileDocument? {
        guard let f = try? PDFFile(data: PDFCreate.blank(setup, pages: pages, info: DocumentInfo())) else {
            AppModel.shared.gateway.alert(L("A new document couldn’t be created"), "", buttons: [L("OK")], style: .warning, suppressionID: nil, window: nil)
            return nil
        }
        return ScanImport.openAsNewDocument(f)
    }

    @objc func newFromFiles(_ s: Any?) {
        let m = CreateFromFilesModel()
        // With a document in front, ask where the new pages go (T-A9.3).
        if let d = (NSApp.mainWindow?.windowController as? DocumentWindowController)?.pdfDoc, d.editingAllowed() {
            let b = AppModel.shared.gateway.alert(L("Create a new document or add to this one?"),
                String(format: L("The converted files can become a new PDF, or their pages can go at the end of “%@”."), d.displayName),
                buttons: [L("Create New Document"), L("Append to Current Document"), L("Cancel")], style: .informational, suppressionID: nil, window: nil)
            if b == 2 { return }
            if b == 1 { m.appendTo = d }
        }
        m.choose()
        guard !m.files.isEmpty else { return }
        ToolWindow.open["createFromFiles"]?.window?.close()
        ToolWindow.show(id: "createFromFiles", title: L("Create PDF from Files"), size: NSSize(width: 620, height: 600)) {
            CreateFromFilesView(model: m, close: { ToolWindow.open["createFromFiles"]?.window?.close() })
        }
    }

    @objc func newFromClipboard(_ s: Any?) {
        let c = AppModel.shared.gateway.clipboardContents()
        var data: Data?
        if let pdf = c.pdf { data = pdf }
        else if let img = c.image, let tiff = img.tiffRepresentation {
            data = try? PDFCreate.images([PDFCreate.ImageInput(name: L("Clipboard"), data: tiff)], layout: PDFCreate.ImageLayout(), info: DocumentInfo()).data
        } else if let t = c.text, !t.isEmpty {
            data = PDFCreate.text(t, options: PDFCreate.TextOptions(), layout: PDFCreate.TextLayout(), info: DocumentInfo())
        }
        guard let data, let f = try? PDFFile(data: data) else {
            AppModel.shared.gateway.alert(L("The clipboard has nothing to make a PDF from"), L("Copy a picture, text or PDF pages first."),
                                          buttons: [L("OK")], style: .informational, suppressionID: nil, window: nil)
            return
        }
        _ = ScanImport.openAsNewDocument(f)
    }
}

struct NewBlankView: View {
    let create: (PageSetup, Int) -> Void
    @State private var paper = PaperSize.usual().name
    @State private var landscape = false
    @State private var custom = false
    @State private var widthMM = 210.0
    @State private var heightMM = 297.0
    @State private var pages = 1
    var body: some View {
        VStack(alignment: .leading) {
            Form {
                Toggle(L("Custom size"), isOn: $custom)
                if custom {
                    TextField(L("Width (mm)"), value: $widthMM, format: .number)
                    TextField(L("Height (mm)"), value: $heightMM, format: .number)
                } else {
                    Picker(L("Paper"), selection: $paper) { ForEach(PaperSize.all) { Text($0.name).tag($0.name) } }
                    Picker(L("Orientation"), selection: $landscape) { Text(L("Portrait")).tag(false); Text(L("Landscape")).tag(true) }.pickerStyle(.segmented)
                }
                Stepper(String(format: L("Pages: %d"), pages), value: $pages, in: 1...500)
            }.formStyle(.grouped)
            HStack {
                Spacer()
                Button(L("Create")) {
                    var s = PageSetup()
                    if custom {
                        let w = min(max(widthMM, 10), 5080), h = min(max(heightMM, 10), 5080)
                        s.paper = PaperSize(L("Custom"), pt(w), pt(h))
                    } else {
                        s.paper = PaperSize.all.first { $0.name == paper } ?? PaperSize.usual(); s.landscape = landscape
                    }
                    create(s, pages)
                }.keyboardShortcut(.defaultAction)
            }
        }.padding(16).frame(minWidth: 380, minHeight: 260)
    }
}
