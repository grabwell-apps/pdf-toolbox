import AppKit
import SwiftUI
import UniformTypeIdentifiers
import PDFToolboxCore

/// The Split tool (T-A2.26–T-A2.33, T-A2.79, T-A2.80): pick a method card, its settings, file names and folder.
final class SplitModel: ObservableObject {
    @Published var url: URL?
    @Published var file: PDFFile?
    @Published var settings = SplitSettings()
    @Published var blankTolerance = 1
    @Published var useSourceFolder = true
    @Published var folder: URL?
    @Published var preview = ""
    @Published var status = ""
    var password: String?
    var gateway: SystemGateway { AppModel.shared.gateway }

    func choose(_ u: URL) {
        guard let f = InputOpener.open(u) else { return }
        url = u; file = f
        refreshPreview()
    }

    var inputs: SplitSettings.Inputs {
        let data = Data(file?.bytes ?? [])
        let pw = password
        let tol = [0, 0.002, 0.01][blankTolerance]
        return SplitSettings.Inputs(
            texts: { PDFTextReader.pages(data, password: pw) },
            blankPages: { PageRender.document(data, password: pw).map { Set(PageRender.blankPages($0, tolerance: tol)) } ?? [] },
            codePages: {
                guard let doc = PageRender.document(data, password: pw) else { return [] }
                return Set((0..<doc.numberOfPages).filter { i in PageRender.barcodes(doc, page: i).contains { $0.uppercased().hasPrefix(SplitModel.separatorCode) } })
            })
    }

    /// Text on the printable divider sheets this tool makes.
    static let separatorCode = "SPLIT-HERE"

    func plan() throws -> [(title: String, pages: [Int])] {
        guard let f = file else { throw PageToolError.invalid(L("Choose a PDF to split.")) }
        try PageJob.check(f, name: url?.lastPathComponent ?? "", assemble: true)
        return try settings.plan(f, inputs: inputs)
    }

    func refreshPreview() {
        guard file != nil else { preview = ""; return }
        // Methods that look at every page are only worked out when the split runs.
        if [.blankPages, .codeSheets, .textChanges, .textMatches].contains(settings.method) {
            preview = L("The parts are worked out when you split."); return
        }
        do {
            let p = try plan()
            let sizes = p.prefix(6).map { $0.pages.count == 1 ? String(format: L("page %d"), $0.pages[0] + 1) : String(format: L("pages %@"), PageRange.describe($0.pages)) }
            preview = String(format: L("%d files: %@"), p.count, sizes.joined(separator: "; ") + (p.count > 6 ? "…" : ""))
        } catch { preview = errorText(error) }
    }

    /// Writes the parts; returns the files written.
    @discardableResult
    func run() -> [URL] {
        guard let f = file, let src = url else { status = L("Choose a PDF to split."); return [] }
        do {
            let plan = try plan()
            guard plan.count > 1 || settings.method == .bookmarks else {
                status = L("That makes only one part: nothing to split."); return []
            }
            // Parts of a signed file can't carry valid signatures (T-A2.90).
            if DocumentNotice.notices(f).contains(where: { $0.kind == .signed }),
               gateway.alert(String(format: L("“%@” is digitally signed"), src.lastPathComponent),
                             L("The parts won’t carry its signatures: a signature covers the whole file. Split it anyway?"),
                             buttons: [L("Split"), L("Cancel")], style: .warning, suppressionID: nil, window: nil) != 0 { return [] }
            let dir: URL
            if useSourceFolder { dir = src.deletingLastPathComponent() }
            else if let d = folder { dir = d }
            else if let d = gateway.chooseItems(folders: true, types: [], multiple: false)?.first { dir = d; folder = d }
            else { return [] }
            let base = src.deletingPathExtension().lastPathComponent
            let parts = try PageTools.split(PageInput(file: f, name: src.lastPathComponent), parts: plan.map(\.pages), titles: plan.map(\.title), producer: AppInfo.producer)
            var written: [URL] = []
            for (k, p) in parts.enumerated() {
                let name = PartNaming.name(settings.naming, base: base, number: k + 1, total: parts.count, firstPage: p.pages.first ?? 0,
                                           lastPage: p.pages.last ?? 0, bookmark: p.title)
                let u = OutputNaming.freeURL(directory: dir, base: name, suffix: nil)
                try p.data.write(to: u, options: .atomic)
                written.append(u)
            }
            status = String(format: L("Saved %d files."), written.count)
            gateway.afterSaving(written, open: false)
            return written
        } catch {
            status = errorText(error)
            return []
        }
    }

    /// A printable divider sheet with a code this tool recognises (T-A2.32).
    func separatorSheet() -> Data {
        let size = CGSize(width: PaperSize.a4.width, height: PaperSize.a4.height)
        return PageGenerator.pdf([(size: size, draw: { ctx, sz in
            if let f = CIFilter(name: "CIQRCodeGenerator") {
                f.setValue(Data(SplitModel.separatorCode.utf8), forKey: "inputMessage")
                if let img = f.outputImage, let cg = CIContext().createCGImage(img, from: img.extent) {
                    ctx.interpolationQuality = .none
                    ctx.draw(cg, in: CGRect(x: sz.width / 2 - 100, y: sz.height / 2 - 100, width: 200, height: 200))
                }
            }
            PageGenerator.drawLine(L("Split here"), .init(size: 28, bold: true), at: CGPoint(x: sz.width / 2 - 70, y: sz.height / 2 + 140), in: ctx)
        })])
    }
}

struct SplitView: View {
    @ObservedObject var model: SplitModel
    let cards: [(SplitSettings.Method, String, String, String)] = [
        (.everyN, "doc.on.doc", L("Every few pages"), L("Files of the same number of pages; 1 makes single pages.")),
        (.afterPages, "scissors", L("After pages"), L("Cut after the pages you list, for example 3, 7, 12.")),
        (.ranges, "list.number", L("By page ranges"), L("Each range you list becomes a file, for example 1-3; 4-10; 11-.")),
        (.afterOdd, "1.square", L("After odd pages"), L("Cut after every odd page.")),
        (.afterEven, "2.square", L("After even pages"), L("Cut after every even page.")),
        (.parts, "square.split.1x2", L("Into equal parts"), L("A number of files with pages spread evenly.")),
        (.size, "externaldrive", L("By file size"), L("Files no bigger than a size, for email limits.")),
        (.bookmarks, "bookmark", L("By bookmarks"), L("A file for each bookmark at a level.")),
        (.blankPages, "doc", L("At blank pages"), L("Blank pages separate the documents in a scan.")),
        (.codeSheets, "qrcode", L("At divider sheets"), L("Sheets with this app’s code separate the documents.")),
        (.textChanges, "text.magnifyingglass", L("When a value changes"), L("A new file whenever, say, the invoice number changes.")),
        (.textMatches, "text.badge.checkmark", L("After matching text"), L("Cut after pages showing text such as “Page 3 of 3”.")),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(model.url?.lastPathComponent ?? L("No file chosen")).font(.headline).lineLimit(1).truncationMode(.middle)
                if let f = model.file { Text(String(format: L("%d pages"), f.pageCount)).foregroundColor(.secondary) }
                Spacer()
                PresetMenu(tool: "split", value: $model.settings)
                Button(L("Choose PDF…")) { if let u = model.gateway.chooseItems(folders: false, types: [.pdf], multiple: false)?.first { model.choose(u) } }
            }
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 170), spacing: 8)], spacing: 8) {
                    ForEach(cards, id: \.0) { c in
                        Button { model.settings.method = c.0; model.refreshPreview() } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                Label(c.2, systemImage: c.1).font(.callout.bold())
                                Text(c.3).font(.caption).foregroundColor(.secondary).multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                            }
                            .frame(maxWidth: .infinity, minHeight: 58, alignment: .topLeading)
                            .padding(8)
                            .background(RoundedRectangle(cornerRadius: 8).fill(model.settings.method == c.0 ? Color.accentColor.opacity(0.15) : Color.secondary.opacity(0.07)))
                            .overlay(RoundedRectangle(cornerRadius: 8).stroke(model.settings.method == c.0 ? Color.accentColor : .clear, lineWidth: 1.5))
                        }.buttonStyle(.plain)
                    }
                }
            }.frame(minHeight: 150, maxHeight: 260)
            Form {
                settingsRows
                TextField(L("File names"), text: $model.settings.naming)
                Text(L("Use [BASENAME], [FILENUMBER], [TOTAL_FILESNUMBER], [CURRENTPAGE], [PAGES], [BOOKMARK_NAME], [TIMESTAMP].")).font(.caption).foregroundColor(.secondary)
                Picker(L("Save in"), selection: $model.useSourceFolder) {
                    Text(L("The PDF’s folder")).tag(true)
                    Text(model.folder?.lastPathComponent ?? L("Another folder…")).tag(false)
                }
            }.formStyle(.grouped)
            HStack {
                Text(model.status.isEmpty ? model.preview : model.status).font(.callout).foregroundColor(.secondary).lineLimit(2)
                Spacer()
                Button(L("Split")) { model.run() }.keyboardShortcut(.defaultAction).disabled(model.file == nil)
            }
        }
        .padding(16)
        .frame(minWidth: 600, minHeight: 520)
        .onChange(of: model.settings) { model.status = ""; model.refreshPreview() }
    }

    @ViewBuilder var settingsRows: some View {
        switch model.settings.method {
        case .everyN: Stepper(String(format: L("Pages per file: %d"), model.settings.n), value: $model.settings.n, in: 1...10000)
        case .parts: Stepper(String(format: L("Number of files: %d"), model.settings.n), value: $model.settings.n, in: 2...1000)
        case .afterPages: TextField(L("Cut after pages"), text: $model.settings.afterPages)
        case .ranges: TextField(L("Ranges (separate with ;)"), text: $model.settings.afterPages)
        case .afterOdd, .afterEven: EmptyView()
        case .size: TextField(L("Largest file (MB)"), value: $model.settings.maxMB, format: .number)
        case .bookmarks:
            Stepper(String(format: L("Bookmark level: %d"), model.settings.bookmarkLevel), value: $model.settings.bookmarkLevel, in: 1...10)
            TextField(L("Only bookmarks matching (regular expression, optional)"), text: $model.settings.bookmarkPattern)
        case .blankPages:
            Picker(L("Blank means"), selection: $model.blankTolerance) {
                Text(L("Strict")).tag(0); Text(L("Normal")).tag(1); Text(L("Tolerant")).tag(2)
            }.pickerStyle(.segmented)
            Toggle(L("Leave the blank pages out"), isOn: $model.settings.removeSeparators)
        case .codeSheets:
            Toggle(L("Leave the divider sheets out"), isOn: $model.settings.removeSeparators)
            Button(L("Save a Divider Sheet to Print…")) {
                if let u = model.gateway.saveLocation(suggestedName: L("Divider sheet.pdf"), types: [.pdf]) { try? model.separatorSheet().write(to: u) }
            }
        case .textChanges:
            TextField(L("Pattern, for example Invoice (\\d+)"), text: $model.settings.textPattern)
            Text(L("Use [BOOKMARK_NAME] in the file names to name each file after the value found.")).font(.caption).foregroundColor(.secondary)
        case .textMatches:
            TextField(L("Pattern, for example Page (\\d+) of \\1"), text: $model.settings.textPattern)
        }
    }
}
