import AppKit
import SwiftUI
import PDFKit
import UniformTypeIdentifiers
import PDFToolboxCore

/// Page marks (M8): Add Watermark, Header & Footer, Page Numbers, Bates Numbers and Background, each with a live
/// preview, saved settings and "Apply to Files"; a manager lists the marks a document has, to edit or remove them.
final class PageMarkModel: ObservableObject {
    let doc: PDFFileDocument
    let kind: MarkKind
    weak var window: NSWindow?
    @Published var mark: PageMark { didSet { if mark != oldValue { schedulePreview() } } }
    @Published var target: PageTarget { didSet { if target != oldValue { schedulePreview() } } }
    @Published var previewPage: Int { didSet { if previewPage != oldValue { schedulePreview() } } }
    @Published private(set) var preview: NSImage?
    @Published var error = ""
    @Published var savedName = ""
    /// Editing marks that are already there: they are replaced, not added to.
    let updating: Bool
    let current: Int, selected: [Int]
    private var previewToken = 0
    /// Lines written by Apply to Files (for the result and the self-test).
    private(set) var filesResult = ""
    @Published private(set) var running = false
    @Published private(set) var progress = 0.0
    var cancelled = false
    /// Bates runs over several files also write a list of each file's first and last number (T-A10.18).
    @Published var writeBatesLog = true
    /// Bates runs over several files can name each copy by its first and last number (T-A10.17).
    @Published var nameByBates = false

    init(doc: PDFFileDocument, kind: MarkKind, mark: PageMark? = nil, updating: Bool = false, current: Int, selected: [Int], window: NSWindow?) {
        self.doc = doc; self.kind = kind; self.updating = updating; self.current = current; self.selected = selected; self.window = window
        let s = AppModel.shared.settings.settings.pageMarks
        let m: PageMark = mark ?? {
            switch kind {
            case .watermark: return .watermark(s.watermark)
            case .headerFooter: return .headerFooter(s.headerFooter)
            case .pageNumbers: return .headerFooter(s.pageNumbers)
            case .bates:
                var b = s.bates
                if case .headerFooter(var h) = PageMark.headerFooter(b), let next = s.batesNext[h.bates.prefix] { h.bates.start = next; b = h }
                return .headerFooter(b)
            case .background: return .background(s.background)
            case .lineNumbers: return .lineNumbers(s.lineNumbers)
            }
        }()
        self.mark = m
        let range = m.pagesSetting.range
        self.target = range.isEmpty ? PageTarget(choice: .all, subset: m.pagesSetting.subset) : PageTarget(choice: .typed, text: range, subset: m.pagesSetting.subset)
        self.previewPage = current
        refreshPreview()
    }

    var title: String {
        switch kind {
        case .watermark: return updating ? L("Edit Watermark") : L("Add Watermark")
        case .headerFooter: return updating ? L("Edit Header & Footer") : L("Add Header & Footer")
        case .pageNumbers: return updating ? L("Edit Page Numbers") : L("Add Page Numbers")
        case .bates: return updating ? L("Edit Bates Numbers") : L("Add Bates Numbers")
        case .background: return updating ? L("Edit Background") : L("Add Background")
        case .lineNumbers: return updating ? L("Edit Line Numbers") : L("Add Line Numbers")
        }
    }

    /// The mark with the chosen pages written into it.
    func resolvedMark() throws -> PageMark {
        var m = mark
        let pages: MarkPages
        switch target.choice {
        case .all: pages = MarkPages(range: "", subset: target.subset)
        default:
            let list = try target.resolve(pageCount: doc.pageCount, current: current, selected: selected)
            guard !list.isEmpty else { throw PageToolError.invalid(L("No pages match. Check the page range.")) }
            pages = MarkPages(range: MarkPages.rangeText(list), subset: .all)
        }
        m.pagesSetting = pages
        return m
    }

    func schedulePreview() {
        previewToken += 1
        let t = previewToken
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
            guard let self, t == self.previewToken else { return }
            self.refreshPreview()
        }
    }

    func refreshPreview() {
        guard let f = try? doc.pdfFile(), previewPage >= 0, previewPage < f.pageCount else { preview = nil; return }
        do {
            let m = try resolvedMark()
            let data = try PageMarks.preview(m, file: f, page: previewPage, fileName: doc.displayName, removing: updating ? [kind] : [])
            preview = PDFDocument(data: data)?.page(at: 0)?.thumbnail(of: NSSize(width: 300, height: 300), for: .cropBox)
            error = ""
        } catch {
            preview = nil
            self.error = errorText(error)
        }
    }

    /// Adds (or updates) the mark; asks first when the document already has marks of this kind.
    @discardableResult
    func apply() -> Bool {
        do {
            let m = try resolvedMark()
            var replace = updating
            if !updating, let f = try? doc.pdfFile(), PageMarks.find(f).contains(where: { $0.kind == kind }) {
                if kind == .background {
                    // A page has one background: a new one replaces it.
                    let choice = AppModel.shared.gateway.alert(L("This document already has a background"), L("Replace it with the new one?"),
                                                               buttons: [L("Replace"), L("Cancel")], style: .informational, suppressionID: nil, window: window)
                    if choice != 0 { return false }
                    replace = true
                } else {
                    let choice = AppModel.shared.gateway.alert(String(format: L("This document already has %@"), Self.kindPhrase(kind)),
                                                               L("Replace them with the new one, or add it as well? Marks added as well may overlap."),
                                                               buttons: [L("Replace"), L("Add Another"), L("Cancel")], style: .informational,
                                                               suppressionID: nil, window: window)
                    if choice == 2 { return false }
                    replace = choice == 0
                }
            }
            var next: Int?
            let name = updating ? title : Self.addName(kind)
            let ok = doc.rebuildWithJob(name, needs: { $0.canModify }) { f, cur, job in
                var pages = cur
                if replace { pages = PageMarks.remove([kind], from: pages, file: f).pages }
                let r = try PageMarks.apply([m], to: pages, file: f, fileName: doc.displayName, job: job)
                next = r.nextBates
                return r.pages
            }
            guard ok else { return false }
            remember(m, nextBates: next)
            return true
        } catch {
            self.error = errorText(error)
            return false
        }
    }

    func remember(_ m: PageMark, nextBates: Int?) {
        AppModel.shared.settings.update { s in
            switch (kind, m) {
            case (.watermark, .watermark(let w)): s.pageMarks.watermark = w
            case (.headerFooter, .headerFooter(let h)): s.pageMarks.headerFooter = h
            case (.pageNumbers, .headerFooter(let h)): s.pageMarks.pageNumbers = h
            case (.bates, .headerFooter(let h)):
                s.pageMarks.bates = h
                if let nextBates { s.pageMarks.batesNext[h.bates.prefix] = nextBates }
            case (.background, .background(let b)): s.pageMarks.background = b
            case (.lineNumbers, .lineNumbers(let l)): s.pageMarks.lineNumbers = l
            default: break
            }
        }
    }

    /// Marks other PDFs with the same settings and saves them into a folder; a Bates series runs on across them in
    /// the order chosen (T-A10.18, T-A10.41). Runs in the background with progress; Stop ends it after the current file.
    @discardableResult
    func applyToFiles() -> Bool {
        let gw = AppModel.shared.gateway
        guard !running, let files = gw.chooseItems(folders: false, types: [.pdf], multiple: true), !files.isEmpty,
              let folder = gw.chooseItems(folders: true, types: [], multiple: false)?.first else { return false }
        var m: PageMark
        do { m = try resolvedMark() } catch { self.error = errorText(error); return false }
        if target.choice != .all && target.choice != .typed { m.pagesSetting = MarkPages() }
        let kind = self.kind, writeLog = writeBatesLog, byNumbers = nameByBates && kind == .bates
        // Files open here with changes not saved yet: the saved version is what gets marked.
        let unsaved = files.filter { u in NSDocumentController.shared.documents.contains { $0.fileURL?.standardizedFileURL == u.standardizedFileURL && $0.isDocumentEdited } }
        if !unsaved.isEmpty {
            let r = gw.alert(L("Some files have changes that aren’t saved"),
                             String(format: L("%@: the saved version will be marked. Save them first to include the changes."), unsaved.map(\.lastPathComponent).joined(separator: ", ")),
                             buttons: [L("Continue"), L("Cancel")], style: .warning, suppressionID: nil, window: window)
            if r != 0 { return false }
        }
        running = true; progress = 0; cancelled = false; error = ""; filesResult = ""
        let onMain: (() -> Void) -> Void = { f in Thread.isMainThread ? f() : DispatchQueue.main.sync(execute: f) }
        let work: () -> FilesRun = { [weak self] in
            var run = FilesRun()
            var log = [[L("File"), L("First number"), L("Last number")]]
            // A Bates series must not have gaps: every file is opened and checked first, and if one can't be
            // numbered, none is (T-A10.18).
            var preopened: [URL: PDFFile] = [:]
            if kind == .bates {
                for u in files {
                    var opened: PDFFile?
                    onMain { opened = InputOpener.open(u, needOwner: true) }
                    if let f = opened, f.pageCount > 0, (try? f.pageContent(0)) != nil { preopened[u] = f }
                    else { run.failed.append(u.lastPathComponent) }
                }
                if !run.failed.isEmpty { run.noneNumbered = true; return run }
            }
            for (i, u) in files.enumerated() {
                if self?.cancelled ?? true { run.stopped = true; break }
                do {
                    var opened: PDFFile? = preopened.removeValue(forKey: u)
                    if opened == nil { onMain { opened = InputOpener.open(u, needOwner: true) } }
                    guard let f = opened else { throw PageToolError.invalid(L("It couldn’t be opened.")) }
                    if !SignatureValidator.signatureValues(f).isEmpty { run.signed.append(u.lastPathComponent) }
                    let job = PageJob(producer: AppInfo.producer)
                    let r = try PageMarks.apply([m], to: (0..<f.pageCount).map { OutPage(f, $0) }, file: f, fileName: u.lastPathComponent, job: job)
                    let data = try PageTools.rewrite(f, name: u.lastPathComponent, pages: r.pages, producer: AppInfo.producer, job: job)
                    var out = folder.appendingPathComponent(u.lastPathComponent)
                    if byNumbers, case .headerFooter(let h) = m, let next = r.nextBates, next > h.bates.start {
                        out = folder.appendingPathComponent(Self.safeFileName(h.bates.format(h.bates.start) + "–" + h.bates.format(h.bates.last(beforeNext: next))) + ".pdf")
                    }
                    if out.standardizedFileURL == u.standardizedFileURL || FileManager.default.fileExists(atPath: out.path) {
                        let base = out.standardizedFileURL == u.standardizedFileURL || !byNumbers ? u.deletingPathExtension().lastPathComponent + " " + L("marked") : out.deletingPathExtension().lastPathComponent
                        out = OCRSettings.freeURL(next: folder.appendingPathComponent(base + ".pdf"), ext: "pdf")
                    }
                    try data.write(to: out, options: .atomic)
                    run.outs.append(out)
                    run.done.append(out.lastPathComponent)
                    if case .headerFooter(var h) = m, h.kind == .bates, let next = r.nextBates {
                        if next > h.bates.start { log.append([out.lastPathComponent, h.bates.format(h.bates.start), h.bates.format(h.bates.last(beforeNext: next))]) }
                        h.bates.start = next; m = .headerFooter(h)
                        let mm = m
                        onMain { self?.remember(mm, nextBates: next) }
                    }
                } catch {
                    run.failed.append("\(u.lastPathComponent): \(errorText(error))")
                }
                let v = Double(i + 1) / Double(files.count)
                DispatchQueue.main.async { self?.progress = v }
            }
            if kind == .bates, writeLog, log.count > 1 {
                let csv = log.map { $0.map { "\"" + $0.replacingOccurrences(of: "\"", with: "\"\"") + "\"" }.joined(separator: ",") }.joined(separator: "\n") + "\n"
                let u = OCRSettings.freeURL(next: folder.appendingPathComponent(L("Bates numbers") + ".csv"), ext: "csv")
                if (try? csv.write(to: u, atomically: true, encoding: .utf8)) != nil { run.outs.append(u) }
            }
            return run
        }
        if AppModel.shared.isSelfTest { return finishFiles(work()) }
        DispatchQueue.global(qos: .userInitiated).async { let r = work(); DispatchQueue.main.async { self.finishFiles(r) } }
        return true
    }

    struct FilesRun { var done: [String] = [], failed: [String] = [], signed: [String] = [], outs: [URL] = [], stopped = false, noneNumbered = false }

    /// A name with the characters files can't have replaced.
    static func safeFileName(_ s: String) -> String {
        let bad = CharacterSet(charactersIn: "/:\\?%*|\"<>").union(.controlCharacters)
        let t = String(s.unicodeScalars.map { bad.contains($0) ? "_" : Character($0) })
        return t.trimmingCharacters(in: CharacterSet(charactersIn: ". ")).isEmpty ? "_" : t
    }

    @discardableResult
    func finishFiles(_ r: FilesRun) -> Bool {
        running = false
        if r.noneNumbered {
            filesResult = String(format: L("No file was numbered, so the series has no gaps. These files couldn’t be opened or read: %@. Leave them out, or fix them, and run again."),
                                 r.failed.joined(separator: ", "))
            error = filesResult
            objectWillChange.send()
            return false
        }
        filesResult = (r.done.count == 1 ? L("1 file marked.") : String(format: L("%d files marked."), r.done.count))
            + (r.stopped ? " " + L("Stopped before the rest.") : "")
            + (r.failed.isEmpty ? "" : " " + L("Not marked:") + " " + r.failed.joined(separator: "; "))
            + (r.signed.isEmpty ? "" : " " + L("Signatures in the marked copies are no longer valid:") + " " + r.signed.joined(separator: ", ") + ". " + L("The signed originals are unchanged."))
        if !r.outs.isEmpty { AppModel.shared.gateway.afterSaving(r.outs, open: false) }
        if !r.failed.isEmpty { error = filesResult }
        objectWillChange.send()
        return r.failed.isEmpty && !r.stopped
    }

    func saveSettings() {
        guard !savedName.trimmingCharacters(in: .whitespaces).isEmpty, let m = try? resolvedMark() else { return }
        AppModel.shared.settings.update { $0.pageMarks.save(savedName, m) }
        objectWillChange.send()
    }

    func deleteSaved(_ n: NamedMark) {
        AppModel.shared.settings.update { $0.pageMarks.saved.removeAll { $0.id == n.id } }
        objectWillChange.send()
    }

    func use(_ n: NamedMark) {
        mark = n.mark
        let p = n.mark.pagesSetting
        target = p.range.isEmpty ? PageTarget(choice: .all, subset: p.subset) : PageTarget(choice: .typed, text: p.range, subset: p.subset)
        savedName = n.name
    }

    static func addName(_ k: MarkKind) -> String {
        switch k {
        case .watermark: return L("Add Watermark"); case .headerFooter: return L("Add Header & Footer")
        case .pageNumbers: return L("Add Page Numbers"); case .bates: return L("Add Bates Numbers"); case .background: return L("Add Background")
        case .lineNumbers: return L("Add Line Numbers")
        }
    }
    static func kindPhrase(_ k: MarkKind) -> String {
        switch k {
        case .watermark: return L("a watermark"); case .headerFooter: return L("a header or footer")
        case .pageNumbers: return L("page numbers"); case .bates: return L("Bates numbers"); case .background: return L("a background")
        case .lineNumbers: return L("line numbers")
        }
    }
    static func kindName(_ k: MarkKind) -> String {
        switch k {
        case .watermark: return L("Watermark"); case .headerFooter: return L("Header & footer")
        case .pageNumbers: return L("Page numbers"); case .bates: return L("Bates numbers"); case .background: return L("Background")
        case .lineNumbers: return L("Line numbers")
        }
    }
}

extension PageMark {
    var pagesSetting: MarkPages {
        get { pages }
        set {
            switch self {
            case .watermark(var w): w.pages = newValue; self = .watermark(w)
            case .headerFooter(var h): h.pages = newValue; self = .headerFooter(h)
            case .background(var b): b.pages = newValue; self = .background(b)
            case .lineNumbers(var l): l.pages = newValue; self = .lineNumbers(l)
            }
        }
    }
}

// MARK: shared controls

/// Millimetres in a text field, stored as points.
struct MillimetreField: View {
    let title: String
    @Binding var points: Double
    var body: some View {
        HStack {
            Text(title)
            Spacer()
            TextField("", value: Binding(get: { (points / 72 * 25.4 * 10).rounded() / 10 }, set: { points = $0 / 25.4 * 72 }), format: .number)
                .frame(width: 60).multilineTextAlignment(.trailing)
            Text(L("mm")).foregroundStyle(.secondary)
        }
    }
}

struct MarkColorPicker: View {
    let title: String
    @Binding var color: MarkColor
    var body: some View {
        ColorPicker(title, selection: Binding(get: { Color(red: color.r, green: color.g, blue: color.b) }, set: { c in
            if let n = NSColor(c).usingColorSpace(.sRGB) { color = MarkColor(Double(n.redComponent), Double(n.greenComponent), Double(n.blueComponent)) }
        }), supportsOpacity: false)
    }
}

/// Font family, bold and italic, size and colour.
struct MarkFontControls: View {
    @Binding var font: MarkFont
    var allowFit = false
    static let families = NSFontManager.shared.availableFontFamilies
    var family: String { NSFont(name: font.name, size: 12)?.familyName ?? font.name }
    var traits: NSFontTraitMask { NSFont(name: font.name, size: 12).map { NSFontManager.shared.traits(of: $0) } ?? [] }
    func set(family: String? = nil, bold: Bool? = nil, italic: Bool? = nil) {
        let fam = family ?? self.family
        var t: NSFontTraitMask = []
        if bold ?? traits.contains(.boldFontMask) { t.insert(.boldFontMask) }
        if italic ?? traits.contains(.italicFontMask) { t.insert(.italicFontMask) }
        if let f = NSFontManager.shared.font(withFamily: fam, traits: t, weight: 5, size: 12) { font.name = f.fontName }
        else if let f = NSFont(name: fam, size: 12) { font.name = f.fontName }
    }
    var body: some View {
        Picker(L("Font"), selection: Binding(get: { family }, set: { set(family: $0) })) {
            ForEach(Self.families, id: \.self) { Text($0).tag($0) }
            if !Self.families.contains(family) { Text(family).tag(family) }
        }
        HStack {
            Toggle(L("Bold"), isOn: Binding(get: { traits.contains(.boldFontMask) }, set: { set(bold: $0) }))
            Toggle(L("Italic"), isOn: Binding(get: { traits.contains(.italicFontMask) }, set: { set(italic: $0) }))
            Toggle(L("Underline"), isOn: $font.underline)
        }
        if allowFit {
            Toggle(L("Size to the page"), isOn: Binding(get: { font.size <= 0 }, set: { font.size = $0 ? 0 : 48 }))
        }
        if font.size > 0 {
            Stepper(value: $font.size, in: 4...400, step: 1) { Text(String(format: L("Size %.0f pt"), font.size)) }
        }
        MarkColorPicker(title: L("Colour"), color: $font.color)
    }
}

/// Nine places on the page, as a 3 × 3 grid of buttons.
struct AnchorGrid: View {
    @Binding var anchor: MarkAnchor
    var body: some View {
        HStack {
            Text(L("Position"))
            Spacer()
            Grid(horizontalSpacing: 2, verticalSpacing: 2) {
                ForEach(0..<3) { r in
                    GridRow {
                        ForEach(0..<3) { c in
                            let a = MarkAnchor.allCases[r * 3 + c]
                            Button { anchor = a } label: {
                                Image(systemName: anchor == a ? "square.fill" : "square").frame(width: 18, height: 14)
                            }.buttonStyle(.borderless).help(Self.name(a))
                        }
                    }
                }
            }
        }
    }
    static func name(_ a: MarkAnchor) -> String {
        switch a {
        case .topLeft: return L("Top left"); case .top: return L("Top centre"); case .topRight: return L("Top right")
        case .left: return L("Left"); case .center: return L("Centre"); case .right: return L("Right")
        case .bottomLeft: return L("Bottom left"); case .bottom: return L("Bottom centre"); case .bottomRight: return L("Bottom right")
        }
    }
}

/// Text, picture or PDF page as the source of a mark.
struct MarkSourceControls: View {
    @Binding var source: MarkSource
    var allowColor = false
    var allowText = true
    @State private var fileName = ""
    var allowExtras = false
    enum Kind: Hashable { case text, image, pdf, color, qr, grid }
    var kind: Kind {
        switch source {
        case .text: return .text; case .image: return .image; case .pdf: return .pdf; case .color: return .color
        case .qrCode: return .qr; case .grid: return .grid
        }
    }
    var body: some View {
        Picker(L("Use"), selection: Binding(get: { kind }, set: { k in
            switch k {
            case .text: source = .text(L("CONFIDENTIAL"))
            case .color: source = .color(MarkColor(1, 0.98, 0.9))
            case .image: choose(image: true)
            case .pdf: choose(image: false)
            case .qr: source = .qrCode("{filename} · {page}/{pages}")
            case .grid: source = .grid(spacing: 72 / 2.54, color: MarkColor(0.6, 0.75, 0.9))
            }
        })) {
            if allowText { Text(L("Text")).tag(Kind.text) }
            if allowColor { Text(L("Colour")).tag(Kind.color) }
            Text(L("Picture")).tag(Kind.image)
            Text(L("PDF page")).tag(Kind.pdf)
            if allowExtras { Text(L("QR code")).tag(Kind.qr); Text(L("Grid")).tag(Kind.grid) }
        }.pickerStyle(.segmented)
        switch source {
        case .text(let t):
            TextField(L("Text (several lines allowed)"), text: Binding(get: { t }, set: { source = .text($0) }), axis: .vertical).lineLimit(2...5)
        case .color(let c):
            MarkColorPicker(title: L("Colour"), color: Binding(get: { c }, set: { source = .color($0) }))
        case .qrCode(let t):
            HStack {
                TextField(L("Text or web address in the code"), text: Binding(get: { t }, set: { source = .qrCode($0) }))
                MacroMenu { source = .qrCode(t + $0) }
            }
            if t.utf8.count > 1200 { Text(L("Too long to fit in a QR code.")).foregroundColor(.red).font(.caption) }
        case .grid(let sp, let c):
            MillimetreField(title: L("Line every"), points: Binding(get: { sp }, set: { source = .grid(spacing: max(2, $0), color: c) }))
            MarkColorPicker(title: L("Line colour"), color: Binding(get: { c }, set: { source = .grid(spacing: sp, color: $0) }))
        case .image:
            HStack { Text(fileName.isEmpty ? L("Picture chosen") : fileName).lineLimit(1); Spacer(); Button(L("Choose…")) { choose(image: true) } }
        case .pdf(let d, let page):
            HStack { Text(fileName.isEmpty ? L("PDF chosen") : fileName).lineLimit(1); Spacer(); Button(L("Choose…")) { choose(image: false) } }
            let count = (try? PDFFile(data: d).pageCount) ?? 1
            Stepper(String(format: L("Its page %d"), page + 1), value: Binding(get: { page + 1 }, set: { source = .pdf(d, page: $0 - 1) }), in: 1...max(1, count))
        }
    }
    func choose(image: Bool) {
        guard let u = AppModel.shared.gateway.chooseItems(folders: false, types: image ? [.image] : [.pdf], multiple: false)?.first,
              let d = try? Data(contentsOf: u) else { return }
        if !image, let f = try? PDFFile(data: d), let sec = f.security, !sec.isOwner {
            AppModel.shared.gateway.alert(L("That PDF is protected"), L("Open it with its password and save an unprotected copy first."))
            return
        }
        fileName = u.lastPathComponent
        source = image ? .image(d) : .pdf(d, page: 0)
    }
}

/// Macros that a header or footer box understands, inserted at the end of the chosen box.
struct MacroMenu: View {
    let insert: (String) -> Void
    var body: some View {
        Menu(L("Insert")) {
            ForEach(MarkMacros.all, id: \.macro) { m in Button("\(L(m.description))  \(m.macro)") { insert(m.macro) } }
        }.fixedSize()
    }
}

// MARK: dialog

struct PageMarkDialog: View {
    @ObservedObject var model: PageMarkModel
    let close: () -> Void
    @FocusState private var focusedBox: Int?
    @State private var lastBox = 4

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(model.title).font(.headline)
            HStack(alignment: .top, spacing: 14) {
                Form { controls; savedControls; PageTargetView(target: $model.target, hasSelection: !model.selected.isEmpty) }
                    .formStyle(.grouped)
                    .frame(minWidth: 400)
                VStack(spacing: 6) {
                    ZStack {
                        Rectangle().fill(Color(nsColor: .underPageBackgroundColor))
                        if let img = model.preview { Image(nsImage: img).resizable().scaledToFit().shadow(radius: 2).padding(8) }
                        else { Text(L("No preview")).foregroundStyle(.secondary) }
                    }.frame(width: 280, height: 320)
                    Stepper(String(format: L("Page %d of %d"), model.previewPage + 1, model.doc.pageCount),
                            value: $model.previewPage, in: 0...max(0, model.doc.pageCount - 1))
                }
            }
            if !model.error.isEmpty { Text(model.error).foregroundColor(.red).font(.callout).fixedSize(horizontal: false, vertical: true) }
            if model.running { ProgressView(value: model.progress) }
            else if !model.filesResult.isEmpty && model.error.isEmpty { Text(model.filesResult).font(.callout).fixedSize(horizontal: false, vertical: true) }
            HStack {
                if model.running { Button(L("Stop")) { model.cancelled = true } }
                else if !model.updating { Button(L("Apply to Files…")) { model.applyToFiles() } .help(L("Mark other PDFs with these settings and save them into a folder.")) }
                Spacer()
                Button(L("Cancel"), role: .cancel, action: close).keyboardShortcut(.cancelAction).disabled(model.running)
                Button(model.updating ? L("Update") : L("Add")) { if model.apply() { close() } }.keyboardShortcut(.defaultAction).disabled(model.running)
            }
        }
        .padding(16)
        .frame(minHeight: 520)
    }

    @ViewBuilder var controls: some View {
        switch model.mark {
        case .watermark:
            watermarkControls
        case .headerFooter:
            headerControls
        case .background:
            backgroundControls
        case .lineNumbers:
            lineNumberControls
        }
    }

    var ln: Binding<LineNumbers> {
        Binding(get: { if case .lineNumbers(let l) = model.mark { return l }; return LineNumbers() }, set: { model.mark = .lineNumbers($0) })
    }

    @ViewBuilder var lineNumberControls: some View {
        Section(L("Line numbers")) {
            Text(L("Numbers every line of text in the left margin, as in legal documents.")).font(.caption).foregroundStyle(.secondary)
            Picker(L("Number"), selection: ln.every) { Text(L("Every line")).tag(1); Text(L("Every fifth line")).tag(5); Text(L("Every tenth line")).tag(10) }
            Picker(L("Count"), selection: ln.restartEachPage) { Text(L("From 1 on each page")).tag(true); Text(L("On through the pages")).tag(false) }
            Stepper(String(format: L("Start at %d"), ln.wrappedValue.start), value: ln.start, in: 0...99_999)
            MillimetreField(title: L("Numbers end at, from the left edge"), points: ln.distance)
            MillimetreField(title: L("Leave out lines near the top"), points: ln.skipTop)
            MillimetreField(title: L("Leave out lines near the bottom"), points: ln.skipBottom)
        }
        Section(L("Font")) { MarkFontControls(font: ln.font) }
        visibilityPicker(ln.visibility)
    }

    // Watermark

    var w: Binding<Watermark> {
        Binding(get: { if case .watermark(let w) = model.mark { return w }; return Watermark() }, set: { model.mark = .watermark($0) })
    }

    @ViewBuilder var watermarkControls: some View {
        Section(L("Watermark")) {
            MarkSourceControls(source: w.source, allowExtras: true)
            if case .text = w.wrappedValue.source {
                MarkFontControls(font: w.font, allowFit: true)
                Toggle(L("Draw the text as shapes (it can’t be selected or found)"), isOn: w.textAsShapes)
            }
        }
        if case .grid = w.wrappedValue.source {
            Section(L("Appearance")) {
                Picker(L("Put it"), selection: w.placement.behindPage) { Text(L("In front of the page")).tag(false); Text(L("Behind the page")).tag(true) }.pickerStyle(.segmented)
                HStack { Text(L("Opacity")); Slider(value: w.placement.opacity, in: 0.05...1) }
            }
        } else {
            placementControls(w.placement, showScale: { if case .text = w.wrappedValue.source { return w.wrappedValue.font.size <= 0 }; return true }())
            Section { Toggle(L("Hand-stamped look (each page slightly moved and turned)"), isOn: w.placement.handStamp) }
        }
        visibilityPicker(w.visibility)
    }

    func visibilityPicker(_ v: Binding<MarkVisibility>) -> some View {
        Section {
            Picker(L("Show"), selection: v) {
                Text(L("On screen and when printing")).tag(MarkVisibility.always)
                Text(L("Only on screen")).tag(MarkVisibility.screenOnly)
                Text(L("Only when printing")).tag(MarkVisibility.printOnly)
            }
        }
    }

    @ViewBuilder func placementControls(_ p: Binding<MarkPlacement>, showScale: Bool) -> some View {
        Section(L("Appearance and place")) {
            Picker(L("Put it"), selection: p.behindPage) { Text(L("In front of the page")).tag(false); Text(L("Behind the page")).tag(true) }.pickerStyle(.segmented)
            HStack { Text(L("Opacity")); Slider(value: p.opacity, in: 0.05...1); Text(String(format: "%.0f%%", p.wrappedValue.opacity * 100)).frame(width: 44) }
            HStack {
                Text(L("Rotation")); Slider(value: p.rotation, in: -180...180, step: 1); Text(String(format: "%.0f°", p.wrappedValue.rotation)).frame(width: 44)
                Menu("") { ForEach([0.0, 45, 90, -45], id: \.self) { a in Button(String(format: "%.0f°", a)) { p.wrappedValue.rotation = a } } }.fixedSize()
            }
            if showScale {
                HStack {
                    Text(L("Size"))
                    Slider(value: Binding(get: { p.wrappedValue.scale ?? 0.5 }, set: { p.wrappedValue.scale = $0 }), in: 0.05...1.5)
                    Text(String(format: L("%.0f%% of the page width"), (p.wrappedValue.scale ?? 0.5) * 100)).frame(width: 150, alignment: .leading)
                }
            }
            Toggle(L("Repeat over the whole page"), isOn: p.tile)
            if p.wrappedValue.tile {
                MillimetreField(title: L("Gap across"), points: p.tileGapX)
                MillimetreField(title: L("Gap down"), points: p.tileGapY)
            } else {
                AnchorGrid(anchor: p.anchor)
                MillimetreField(title: L("From the side"), points: p.dx)
                MillimetreField(title: L("From the top or bottom"), points: p.dy)
                Toggle(L("Swap left and right on even pages"), isOn: p.mirrorOnEvenPages)
            }
        }
    }

    // Header, footer, page numbers, Bates

    var h: Binding<HeaderFooter> {
        Binding(get: { if case .headerFooter(let h) = model.mark { return h }; return HeaderFooter() }, set: { model.mark = .headerFooter($0) })
    }

    @ViewBuilder var headerControls: some View {
        switch h.wrappedValue.kind {
        case .pageNumbers: pageNumberControls
        case .bates: batesControls
        case .headerFooter:
            Section(L("Text")) {
                ForEach(0..<2) { row in
                    Text(row == 0 ? L("Header") : L("Footer")).font(.caption).foregroundStyle(.secondary)
                    HStack {
                        ForEach(0..<3) { col in
                            let k = row * 3 + col
                            TextField([L("Left"), L("Centre"), L("Right")][col], text: h.texts[k], axis: .vertical)
                                .lineLimit(1...3).focused($focusedBox, equals: k)
                        }
                    }
                }
                HStack {
                    MacroMenu { m in h.wrappedValue.texts[focusedBox ?? lastBox] += m }
                    Text(L("adds to the box you were typing in")).font(.caption).foregroundStyle(.secondary)
                }
            }
            .onChange(of: focusedBox) { _, v in if let v { lastBox = v } }
            numberingControls
        }
        Section(L("Font")) { MarkFontControls(font: h.font) }
        Section(L("Margins")) {
            MillimetreField(title: L("Top"), points: h.top)
            MillimetreField(title: L("Bottom"), points: h.bottom)
            MillimetreField(title: L("Left"), points: h.left)
            MillimetreField(title: L("Right"), points: h.right)
            Toggle(L("Swap left and right on even pages"), isOn: h.mirrorOnEvenPages)
            Toggle(L("Shrink the page content so nothing is covered"), isOn: h.shrinkContent)
        }
        visibilityPicker(h.visibility)
    }

    @ViewBuilder var numberingControls: some View {
        Section(L("Numbers")) {
            Picker(L("Style"), selection: h.numberStyle) {
                Text("1, 2, 3").tag(NumberStyle.decimal); Text("i, ii, iii").tag(NumberStyle.lowerRoman); Text("I, II, III").tag(NumberStyle.upperRoman)
                Text("a, b, c").tag(NumberStyle.lowerLetters); Text("A, B, C").tag(NumberStyle.upperLetters)
            }
            Toggle(L("Count from a number of my own"), isOn: Binding(get: { h.wrappedValue.startNumber != nil }, set: { h.wrappedValue.startNumber = $0 ? 1 : nil }))
            if let s = h.wrappedValue.startNumber {
                Stepper(String(format: L("The first chosen page is %d"), s), value: Binding(get: { s }, set: { h.wrappedValue.startNumber = $0 }), in: 0...999_999)
            }
        }
    }

    static let patterns = ["{page}", "Page {page}", "Page {page} of {pages}", "{page} / {pages}", "{page} of {pages}", "- {page} -"]

    /// The box the number sits in (0–5).
    var numberBox: Binding<Int> {
        Binding(get: { h.wrappedValue.texts.firstIndex { !$0.isEmpty } ?? 4 }, set: { k in
            let text = h.wrappedValue.texts.first { !$0.isEmpty } ?? "{page}"
            var t = ["", "", "", "", "", ""]; t[k] = text; h.wrappedValue.texts = t
        })
    }
    var numberText: Binding<String> {
        Binding(get: { h.wrappedValue.texts.first { !$0.isEmpty } ?? "" }, set: { v in h.wrappedValue.texts[numberBox.wrappedValue] = v })
    }

    @ViewBuilder var positionPicker: some View {
        Picker(L("Position"), selection: numberBox) {
            Text(L("Top left")).tag(0); Text(L("Top centre")).tag(1); Text(L("Top right")).tag(2)
            Text(L("Bottom left")).tag(3); Text(L("Bottom centre")).tag(4); Text(L("Bottom right")).tag(5)
        }
    }

    @ViewBuilder var pageNumberControls: some View {
        Section(L("Page numbers")) {
            positionPicker
            Picker(L("Pattern"), selection: numberText) {
                ForEach(Self.patterns, id: \.self) { p in Text(L(p)).tag(L(p)) }
                if !Self.patterns.map({ L($0) }).contains(numberText.wrappedValue) { Text(numberText.wrappedValue).tag(numberText.wrappedValue) }
            }
            HStack { TextField(L("Or type your own"), text: numberText); MacroMenu { numberText.wrappedValue += $0 } }
        }
        numberingControls
    }

    var bates: Binding<BatesSettings> { h.bates }

    @ViewBuilder var batesControls: some View {
        Section(L("Bates numbers")) {
            positionPicker
            TextField(L("Prefix"), text: bates.prefix)
            TextField(L("Suffix"), text: bates.suffix)
            HStack {
                TextField(L("Start at"), value: Binding(get: { bates.wrappedValue.start }, set: { bates.wrappedValue.start = max(0, min(999_999_999, $0)) }), format: .number)
                Stepper("", value: bates.start, in: 0...999_999_999).labelsHidden()
            }
            Stepper(String(format: L("%d digits"), bates.wrappedValue.digits), value: bates.digits, in: 1...15)
            Stepper(String(format: L("Step %d"), bates.wrappedValue.step), value: bates.step, in: 1...9_999)
            Text(String(format: L("First number: %@"), bates.wrappedValue.format(bates.wrappedValue.start))).foregroundStyle(.secondary)
            if let next = AppModel.shared.settings.settings.pageMarks.batesNext[bates.wrappedValue.prefix], next != bates.wrappedValue.start {
                Button(String(format: L("Continue the series at %d"), next)) { bates.wrappedValue.start = next }
            }
            Toggle(L("With Apply to Files, also save a list of each file’s first and last number"), isOn: $model.writeBatesLog)
            Toggle(L("With Apply to Files, name each file by its first and last number"), isOn: $model.nameByBates)
            Text(L("Pages added later get no number, and moving or deleting pages breaks the series. Number the final document.")).font(.caption).foregroundStyle(.secondary)
        }
    }

    // Background

    var b: Binding<Background> {
        Binding(get: { if case .background(let b) = model.mark { return b }; return Background() }, set: { model.mark = .background($0) })
    }

    @ViewBuilder var backgroundControls: some View {
        Section(L("Background")) {
            MarkSourceControls(source: b.source, allowColor: true, allowText: false)
            Text(L("A page that is one big picture (a scan) hides what is behind it.")).font(.caption).foregroundStyle(.secondary)
        }
        if case .color = b.wrappedValue.source {
            Section(L("Appearance")) {
                HStack { Text(L("Opacity")); Slider(value: b.placement.opacity, in: 0.05...1); Text(String(format: "%.0f%%", b.wrappedValue.placement.opacity * 100)).frame(width: 44) }
                Picker(L("Put it"), selection: b.placement.behindPage) { Text(L("Behind the page")).tag(true); Text(L("In front of the page")).tag(false) }.pickerStyle(.segmented)
            }
        } else {
            placementControls(b.placement, showScale: true)
        }
        visibilityPicker(b.visibility)
    }

    // Saved settings

    @ViewBuilder var savedControls: some View {
        let saved = AppModel.shared.settings.settings.pageMarks.saved(model.kind)
        Section(L("Saved settings")) {
            if !saved.isEmpty {
                Menu(L("Use Saved Settings")) {
                    ForEach(saved) { n in Button(n.name) { model.use(n) } }
                }
            }
            HStack {
                TextField(L("Name"), text: $model.savedName)
                Button(L("Save")) { model.saveSettings() }.disabled(model.savedName.trimmingCharacters(in: .whitespaces).isEmpty)
                if let n = saved.first(where: { $0.name == model.savedName }), !PageMarkSettings.builtIn.contains(n) {
                    Button(L("Delete")) { model.deleteSaved(n) }
                }
            }
        }
    }
}

// MARK: manager

/// The marks a document has, to edit or remove them (T-A10.7, T-A10.12, T-A10.19, T-A10.23, T-A10.38).
final class PageMarksManagerModel: ObservableObject {
    let doc: PDFFileDocument
    weak var controller: DocumentWindowController?
    @Published private(set) var found: [FoundMark] = []
    init(doc: PDFFileDocument, controller: DocumentWindowController?) { self.doc = doc; self.controller = controller; reload() }
    func reload() { found = (try? doc.pdfFile()).map(PageMarks.find) ?? [] }

    func pagesText(_ m: FoundMark) -> String {
        m.pages.count == doc.pageCount ? L("all pages") : String(format: L("pages %@"), MarkPages.rangeText(m.pages))
    }

    /// Draws our own marks again from their settings: page numbers, totals, dates and file names follow the
    /// document as it is now (T-A10.50).
    @discardableResult
    func refresh() -> Bool {
        let ours = found.compactMap { m in m.settings.map { (m.kind, $0) } }
        guard !ours.isEmpty else { return false }
        let ok = doc.rebuildWithJob(L("Refresh Page Marks"), needs: { $0.canModify }) { f, cur, job in
            var pages = PageMarks.remove(Set(ours.map(\.0)), from: cur, file: f).pages
            for (_, var mark) in ours {
                // A range that no longer fits the document falls back to all pages.
                if (try? mark.pages.pages(count: pages.count)) == nil { mark.pagesSetting = MarkPages() }
                pages = try PageMarks.apply([mark], to: pages, file: f, fileName: doc.displayName, job: job).pages
            }
            return pages
        }
        reload()
        return ok
    }

    @discardableResult
    func remove(_ kinds: Set<MarkKind>, ask: Bool = true) -> Bool {
        if ask {
            let what = kinds.count > 1 ? L("all page marks") : PageMarkModel.kindPhrase(kinds.first ?? .watermark)
            let c = AppModel.shared.gateway.alert(String(format: L("Remove %@?"), what), L("You can undo this."),
                                                  buttons: [L("Remove"), L("Cancel")], style: .warning, suppressionID: nil, window: controller?.window)
            guard c == 0 else { return false }
        }
        let name = kinds.count > 1 ? L("Remove Page Marks") : String(format: L("Remove %@"), PageMarkModel.kindName(kinds.first ?? .watermark))
        let ok = doc.rebuildWithJob(name, needs: { $0.canModify }) { f, cur, _ in PageMarks.remove(kinds, from: cur, file: f).pages }
        reload()
        return ok
    }
}

struct PageMarksManager: View {
    @ObservedObject var model: PageMarksManagerModel
    let close: () -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(L("Page Marks")).font(.headline)
            if model.found.isEmpty {
                Text(L("This document has no watermarks, headers, footers, page numbers, Bates numbers or backgrounds.")).foregroundStyle(.secondary)
            }
            ForEach(model.found, id: \.kind) { m in
                HStack {
                    VStack(alignment: .leading) {
                        Text(PageMarkModel.kindName(m.kind))
                        Text(model.pagesText(m) + (m.settings == nil ? " · " + L("made by another app: it can be removed, not edited") : ""))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button(L("Select Pages")) { model.controller?.selectPages(m.pages) }
                        .help(L("Selects the pages that carry this mark."))
                    if let s = m.settings {
                        Button(L("Edit…")) { close(); model.controller?.openPageMarkDialog(m.kind, mark: s, updating: true) }
                    }
                    Button(L("Remove")) { model.remove([m.kind]) }
                }
            }
            HStack {
                Button(L("Remove All")) { model.remove(Set(MarkKind.allCases)) }.disabled(model.found.isEmpty)
                Button(L("Refresh")) { model.refresh() }.disabled(!model.found.contains { $0.settings != nil })
                    .help(L("Draws page numbers, totals, dates and file names again, after pages were added, moved or removed."))
                Spacer()
                Button(L("Done"), action: close).keyboardShortcut(.defaultAction)
            }
        }.padding(16).frame(minWidth: 460)
    }
}

// MARK: commands

extension DocumentWindowController {
    @objc func addWatermark(_ s: Any?) { openPageMarkDialog(.watermark) }
    @objc func addHeaderFooter(_ s: Any?) { openPageMarkDialog(.headerFooter) }
    @objc func addPageNumbers(_ s: Any?) { openAddOrEdit(.pageNumbers) }
    @objc func addBatesNumbers(_ s: Any?) { openAddOrEdit(.bates) }
    @objc func addBackground(_ s: Any?) { openAddOrEdit(.background) }

    /// Page numbers, Bates numbers and backgrounds: edits ours when the document has them, else adds.
    @discardableResult
    func openAddOrEdit(_ kind: MarkKind) -> PageMarkModel? {
        if let m = pdfDoc?.foundMarks().first(where: { $0.kind == kind })?.settings { return openPageMarkDialog(kind, mark: m, updating: true) }
        return openPageMarkDialog(kind)
    }

    static func pageMarkMenuTitle(_ kind: MarkKind, editing: Bool) -> String {
        switch kind {
        case .pageNumbers: return editing ? L("Edit Page Numbers…") : L("Add Page Numbers…")
        case .bates: return editing ? L("Edit Bates Numbers…") : L("Add Bates Numbers…")
        case .background: return editing ? L("Edit Background…") : L("Add Background…")
        default: return PageMarkModel.addName(kind) + "…"
        }
    }
    @objc func addLineNumbers(_ s: Any?) { openPageMarkDialog(.lineNumbers) }
    @objc func managePageMarks(_ s: Any?) {
        guard let d = pdfDoc else { return }
        let m = PageMarksManagerModel(doc: d, controller: self)
        DialogPresenter.present(on: window) { close in PageMarksManager(model: m, close: close) }
    }
    /// Shows the page grid with these pages selected.
    func selectPages(_ pages: [Int]) {
        showGrid(true)
        pageGrid.select(pages)
    }
    @objc func refreshPageMarks(_ s: Any?) {
        guard let d = pdfDoc else { return }
        if !PageMarksManagerModel(doc: d, controller: self).refresh() {
            AppModel.shared.gateway.alert(L("Nothing to refresh"), L("Only page marks added with this app can be drawn again."), window: window)
        }
    }
    @objc func removeAllPageMarks(_ s: Any?) {
        guard let d = pdfDoc else { return }
        PageMarksManagerModel(doc: d, controller: self).remove(Set(MarkKind.allCases))
    }

    @discardableResult
    func openPageMarkDialog(_ kind: MarkKind, mark: PageMark? = nil, updating: Bool = false) -> PageMarkModel? {
        guard let d = pdfDoc else { return nil }
        let m = PageMarkModel(doc: d, kind: kind, mark: mark, updating: updating, current: viewer.currentPageIndex,
                              selected: selectedPageIndices, window: window)
        DialogPresenter.present(on: window) { close in PageMarkDialog(model: m, close: close) }
        return m
    }
}
