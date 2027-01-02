import AppKit
import PDFKit
import SwiftUI
import UniformTypeIdentifiers
import PDFToolboxCore

/// The OCR workspace for hard documents (M18; T-A4.63–T-A4.73, T-A4.75, T-A4.79, T-A4.80, T-A4.87):
/// Tools › OCR Workspace…, or from a document's Tools menu with its pages.
final class OCRWorkspaceModel: ObservableObject {
    enum Tool: String, CaseIterable, Identifiable {
        case select, text, table, picture, barcode, ignore, order
        var id: String { rawValue }
        var title: String {
            switch self {
            case .select: return L("Select")
            case .order: return L("Reading Order")
            default: return kind?.title ?? ""
            }
        }
        var symbol: String {
            switch self {
            case .select: return "cursorarrow"
            case .text: return "text.alignleft"
            case .table: return "tablecells"
            case .picture: return "photo"
            case .barcode: return "barcode"
            case .ignore: return "nosign"
            case .order: return "list.number"
            }
        }
        var kind: OCRAreaKind? {
            switch self {
            case .text: return .text
            case .table: return .table
            case .picture: return .picture
            case .barcode: return .barcode
            case .ignore: return .ignore
            default: return nil
            }
        }
    }

    @Published var project = OCRProject()
    @Published private(set) var pdf: Data?
    @Published var selectedPage = 0
    @Published var selectedArea: UUID?
    @Published var tool = Tool.select
    /// Areas clicked so far with the reading-order tool (T-A4.71).
    @Published var orderClicks: [UUID] = []
    /// The word picked in the text pane, highlighted in the picture and magnified (T-A4.64).
    @Published var pickedWord: (line: Int, word: Int)?
    @Published var zoom = 1.0
    @Published var running = false
    @Published var progress = 0.0
    @Published var message = ""
    @Published var settings: OCRSettings
    /// Where the project was last saved or opened from.
    @Published var projectURL: URL?
    private(set) var password: String?
    /// The document the pages came from; Apply to Document writes the text layer back into it.
    weak var sourceDoc: PDFFileDocument?
    private var cg: CGPDFDocument?
    private var shown: [Int: CGImage] = [:]
    var gateway: SystemGateway { AppModel.shared.gateway }

    init() {
        settings = AppModel.shared.settings.settings.ocr
        project.languages = settings.options.languages.isEmpty ? ["eng"] : settings.options.languages
        project.autoProcess = settings.workspaceAutoProcess
    }

    func remember() {
        let s = settings
        AppModel.shared.settings.update { $0.ocr.languageGroups = s.languageGroups; $0.ocr.areaTemplates = s.areaTemplates; $0.ocr.workspaceAutoProcess = s.workspaceAutoProcess }
    }

    // MARK: pages

    var page: OCRProjectPage? { project.pages.indices.contains(selectedPage) ? project.pages[selectedPage] : nil }
    var area: OCRArea? { page?.areas.first { $0.id == selectedArea } }
    var rightToLeft: Bool { project.languages.contains { OCRLanguages.language($0)?.rightToLeft == true } }

    /// Takes a document's pages (its current bytes, opened with its password).
    func start(with doc: PDFFileDocument) {
        guard let d = doc.currentData else { return }
        sourceDoc = doc
        load(pdf: d, password: doc.password, project: nil)
        project.name = doc.displayName
        message = project.pages.count == 1 ? String(format: L("1 page from “%@”."), doc.displayName)
            : String(format: L("%d pages from “%@”."), project.pages.count, doc.displayName)
        if project.autoProcess { process(pages: Array(project.pages.indices)) }
    }

    func load(pdf d: Data, password pw: String?, project p: OCRProject?) {
        pdf = d; password = pw; shown = [:]
        cg = CGPDFDocument(CGDataProvider(data: d as CFData)!)
        if cg?.isEncrypted == true, let pw { _ = cg?.unlockWithPassword(pw) }
        if let p { project = p } else {
            var n = OCRProject(); n.languages = project.languages; n.autoProcess = project.autoProcess
            n.pages = (0..<(cg?.numberOfPages ?? 0)).map { OCRProjectPage(index: $0) }
            project = n
        }
        selectedPage = 0; selectedArea = nil; orderClicks = []; pickedWord = nil
    }

    /// The page picture shown on the canvas (100 dpi).
    func picture(_ i: Int) -> CGImage? {
        if let p = shown[i] { return p }
        guard let cg, let img = OCRWorkspace.picture(cg, page: i, dpi: 100) else { return nil }
        shown[i] = img
        return img
    }

    /// The warnings of the selected page (T-A4.65).
    var warnings: [String] { page?.warnings ?? [] }

    // MARK: adding pages (T-A4.68, T-A4.66)

    func addPagesAsk() {
        guard let urls = gateway.chooseItems(folders: false, types: [.pdf, .image], multiple: true) else { return }
        addPages(urls)
    }

    func addPages(_ urls: [URL]) {
        if let f = pdf.flatMap({ try? PDFFile(data: $0) }), f.security != nil {
            message = L("Pages can’t be added to a password-protected document. Make a copy without the password first (Document › Security).")
            return
        }
        var pdfs: [(name: String, data: Data, pages: [Int]?)] = [], pics: [(name: String, data: Data)] = []
        for u in urls {
            guard let d = FileManager.default.contents(atPath: u.path) else { continue }
            if UTType(filenameExtension: u.pathExtension)?.conforms(to: .pdf) == true { pdfs.append((u.lastPathComponent, d, nil)) }
            else { pics.append((u.lastPathComponent, d)) }
        }
        guard !pdfs.isEmpty || !pics.isEmpty else { return }
        do {
            let (out, added) = try OCRWorkspace.adding(to: pdf, pdfs: pdfs, pictures: pics, producer: AppInfo.producer)
            let before = project.pages.count
            var p = project
            p.pages += (before..<(before + added)).map { OCRProjectPage(index: $0) }
            load(pdf: out, password: nil, project: p)
            selectedPage = before
            message = added == 1 ? L("1 page added.") : String(format: L("%d pages added."), added)
            if project.autoProcess { process(pages: Array(before..<(before + added))) }
        } catch {
            message = String(format: L("The pages couldn’t be added: %@"), "\(error)")
        }
    }

    // MARK: analysing and recognising (T-A4.69, T-A4.75, T-A4.80)

    func engine(_ ids: [String]) -> (OCREngine, [String])? {
        if let e = AppModel.shared.readTextEngineOverride { return (e, ids) }
        return AppModel.shared.ocrLanguages.engine(ids.isEmpty ? ["eng"] : ids, ppi: Int(project.dpi))
    }

    /// Analyses pages that have no areas yet, then recognises them (in the background, or at once in the self-test).
    func process(pages: [Int], analyse: Bool = true, recognise: Bool = true) {
        guard let cg, !pages.isEmpty, !running else { return }
        running = true; progress = 0
        let snapshot = project, rtl = rightToLeft, dpi = project.dpi
        let engine = self.engine
        let work: (@escaping (Int, OCRProjectPage) -> Void) -> Void = { update in
            for (n, i) in pages.enumerated() where snapshot.pages.indices.contains(i) {
                var pg = snapshot.pages[i]
                guard let img = OCRWorkspace.picture(cg, page: pg.index, dpi: dpi) else {
                    pg.warnings = [L("This page couldn’t be drawn.")]; update(n, pg); continue
                }
                if analyse && (pg.areas.isEmpty || !pg.analysed) {
                    let (areas, w) = OCRWorkspace.analyse(img, rightToLeft: rtl)
                    if pg.areas.isEmpty { pg.areas = areas }
                    pg.analysed = true; pg.warnings = w
                }
                if recognise {
                    let (areas, w) = OCRWorkspace.recognise(img, areas: pg.areas, languages: snapshot.languages, engine: engine)
                    pg.areas = areas; pg.recognised = true
                    pg.warnings = pg.warnings.filter { !$0.hasPrefix(L("Area")) && !$0.contains(L("doubtful")) } + w
                }
                update(n, pg)
            }
        }
        let apply: (Int, OCRProjectPage) -> Void = { [weak self] n, pg in
            guard let self else { return }
            if let k = self.project.pages.firstIndex(where: { $0.id == pg.id }) { self.project.pages[k] = pg }
            self.progress = Double(n + 1) / Double(pages.count)
        }
        let done = { [weak self] in
            guard let self else { return }
            self.running = false
            let n = pages.count
            self.message = recognise ? (n == 1 ? L("1 page read.") : String(format: L("%d pages read."), n))
                : (n == 1 ? L("1 page analysed.") : String(format: L("%d pages analysed."), n))
        }
        if AppModel.shared.isSelfTest { work(apply); done(); return }
        DispatchQueue.global(qos: .userInitiated).async {
            work { n, pg in DispatchQueue.main.async { apply(n, pg) } }
            DispatchQueue.main.async(execute: done)
        }
    }

    func analyseSelected() { clearAreas(); process(pages: [selectedPage], recognise: false) }
    func recogniseSelected() { process(pages: [selectedPage], analyse: false) }
    func recogniseAll() { process(pages: Array(project.pages.indices)) }

    func clearAreas() {
        guard page != nil else { return }
        project.pages[selectedPage].areas = []; project.pages[selectedPage].analysed = false
        project.pages[selectedPage].recognised = false; selectedArea = nil
    }

    // MARK: editing areas (T-A4.70, T-A4.73)

    func addArea(_ kind: OCRAreaKind, rect: CGRect) {
        guard page != nil, rect.width > 0.005, rect.height > 0.005 else { return }
        let a = OCRArea(kind: kind, rect: rect.intersection(CGRect(x: 0, y: 0, width: 1, height: 1)))
        project.pages[selectedPage].areas.append(a)
        selectedArea = a.id
    }

    func updateArea(_ change: (inout OCRArea) -> Void) {
        guard let id = selectedArea, page != nil, let k = project.pages[selectedPage].areas.firstIndex(where: { $0.id == id }) else { return }
        change(&project.pages[selectedPage].areas[k])
    }

    func moveArea(_ id: UUID, to rect: CGRect) {
        guard page != nil, let k = project.pages[selectedPage].areas.firstIndex(where: { $0.id == id }) else { return }
        var r = rect
        r.origin.x = min(max(0, r.minX), 1 - r.width); r.origin.y = min(max(0, r.minY), 1 - r.height)
        project.pages[selectedPage].areas[k].rect = r
    }

    func deleteArea() {
        guard let id = selectedArea, page != nil else { return }
        project.pages[selectedPage].areas.removeAll { $0.id == id }
        selectedArea = nil
    }

    func editText(_ text: String) {
        updateArea { $0 = OCRWorkspace.applyEditedText($0, text) }
    }

    // MARK: reading order (T-A4.71)

    func orderClick(_ id: UUID) {
        guard !orderClicks.contains(id) else { return }
        orderClicks.append(id)
        if let p = page, orderClicks.count == p.areas.count { finishOrder() }
    }

    /// Areas clicked come first in the order clicked; the rest keep their order after them.
    func finishOrder() {
        guard page != nil, !orderClicks.isEmpty else { return }
        let areas = project.pages[selectedPage].areas
        let first = orderClicks.compactMap { id in areas.first { $0.id == id } }
        project.pages[selectedPage].areas = first + areas.filter { !orderClicks.contains($0.id) }
        orderClicks = []
        tool = .select
    }

    func automaticOrder() {
        guard page != nil else { return }
        project.pages[selectedPage].areas = OCRWorkspace.readingOrder(project.pages[selectedPage].areas, rightToLeft: rightToLeft)
        orderClicks = []
    }

    func orderNumber(_ id: UUID) -> Int? {
        if tool == .order { return orderClicks.firstIndex(of: id).map { $0 + 1 } }
        return page?.areas.firstIndex { $0.id == id }.map { $0 + 1 }
    }

    // MARK: templates and language groups (T-A4.72, T-A4.79, T-A4.87)

    func saveTemplate(name: String) {
        guard let p = page, !p.areas.isEmpty, !name.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        settings.areaTemplates.removeAll { $0.name == name }
        settings.areaTemplates.append(OCRAreaTemplate(name: name, areas: p.areas))
        remember()
        message = String(format: L("Template “%@” saved."), name)
    }

    func saveTemplateAsk() {
        if let n = gateway.ask(L("Save Areas as Template"), L("The areas of this page can then be put on other pages."), placeholder: L("Name")) { saveTemplate(name: n) }
    }

    /// Puts a template's areas on pages (their own areas and text go).
    func applyTemplate(_ t: OCRAreaTemplate, allPages: Bool) {
        let targets = allPages ? Array(project.pages.indices) : [selectedPage]
        for i in targets where project.pages.indices.contains(i) {
            project.pages[i].areas = t.areas.map(\.layoutOnly)
            project.pages[i].analysed = true; project.pages[i].recognised = false
        }
        selectedArea = nil
        message = targets.count == 1 ? String(format: L("Template “%@” put on 1 page."), t.name)
            : String(format: L("Template “%@” put on %d pages."), t.name, targets.count)
    }

    func deleteTemplate(_ t: OCRAreaTemplate) { settings.areaTemplates.removeAll { $0.id == t.id }; remember() }

    func saveLanguageGroupAsk() {
        guard let n = gateway.ask(L("Save Language Group"), project.languages.compactMap { OCRLanguages.language($0)?.name }.joined(separator: ", "), placeholder: L("Name")),
              !n.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        settings.languageGroups.removeAll { $0.name == n }
        settings.languageGroups.append(OCRLanguageGroup(name: n, languages: project.languages))
        remember()
    }

    func useGroup(_ g: OCRLanguageGroup) { project.languages = g.languages }
    func deleteGroup(_ g: OCRLanguageGroup) { settings.languageGroups.removeAll { $0.id == g.id }; remember() }

    func exportSetup() {
        guard let url = gateway.saveLocation(suggestedName: L("OCR Setup") + "." + OCRSetupFile.fileExtension,
                                             types: [UTType(filenameExtension: OCRSetupFile.fileExtension) ?? .json]) else { return }
        do {
            try OCRSetupFile(languageGroups: settings.languageGroups, templates: settings.areaTemplates).data().write(to: url)
            message = String(format: L("Setup saved: %@"), url.lastPathComponent)
        } catch { message = "\(error)" }
    }

    func importSetup() {
        guard let url = gateway.chooseItems(folders: false, types: [UTType(filenameExtension: OCRSetupFile.fileExtension) ?? .json], multiple: false)?.first else { return }
        do {
            let s = try OCRSetupFile.read(try Data(contentsOf: url))
            for g in s.languageGroups { settings.languageGroups.removeAll { $0.name == g.name }; settings.languageGroups.append(g) }
            for t in s.templates { settings.areaTemplates.removeAll { $0.name == t.name }; settings.areaTemplates.append(t) }
            remember()
            message = String(format: L("%d language groups and %d templates added."), s.languageGroups.count, s.templates.count)
        } catch {
            message = L("This isn’t an OCR setup file.")
        }
    }

    // MARK: projects (T-A4.67)

    static var projectType: UTType { UTType(filenameExtension: OCRProject.fileExtension, conformingTo: .package) ?? .folder }

    func saveProject() {
        guard let pdf else { return }
        // The project keeps the document as it is; a password stays on it.
        let name = (project.name.isEmpty ? L("OCR Project") : (project.name as NSString).deletingPathExtension) + "." + OCRProject.fileExtension
        guard let url = projectURL ?? gateway.saveLocation(suggestedName: name, types: [Self.projectType]) else { return }
        do {
            try project.save(to: url, pdf: pdf)
            projectURL = url
            message = String(format: L("Project saved: %@"), url.lastPathComponent)
        } catch { message = String(format: L("The project couldn’t be saved: %@"), "\(error)") }
    }

    func saveProjectAs() { projectURL = nil; saveProject() }

    func openProjectAsk() {
        guard let url = gateway.chooseItems(folders: true, types: [], multiple: false)?.first else { return }
        openProject(url)
    }

    func openProject(_ url: URL) {
        do {
            let (p, d) = try OCRProject.open(url)
            var pw: String?
            if let f = try? PDFFile(data: d), f.needsPassword {
                guard let typed = gateway.ask(L("This project’s document has a password"), url.lastPathComponent, secure: true),
                      f.authenticate(password: typed) else { message = L("The project stays closed without the right password."); return }
                pw = typed
            }
            sourceDoc = nil
            load(pdf: d, password: pw, project: p)
            projectURL = url
            message = String(format: L("Project opened: %@"), url.lastPathComponent)
        } catch {
            message = L("This isn’t an OCR project, or a part of it is missing.")
        }
    }

    // MARK: results

    func searchable() throws -> Data? {
        guard let pdf else { return nil }
        return try OCRWorkspace.searchablePDF(project, pdf: pdf, password: password, producer: AppInfo.producer)
    }

    func saveSearchablePDF() {
        guard project.pages.contains(where: \.recognised) else { message = L("Recognise the pages first."); return }
        let base = project.name.isEmpty ? L("Recognised") : (project.name as NSString).deletingPathExtension
        guard let url = gateway.saveLocation(suggestedName: base + ".pdf", types: [.pdf]) else { return }
        do {
            guard let out = try searchable() else { return }
            try out.write(to: url)
            gateway.afterSaving([url], open: true)
            message = String(format: L("Saved: %@"), url.lastPathComponent)
        } catch { message = String(format: L("The PDF couldn’t be made: %@"), "\(error)") }
    }

    func exportText() {
        guard project.pages.contains(where: \.recognised) else { message = L("Recognise the pages first."); return }
        let base = project.name.isEmpty ? L("Recognised") : (project.name as NSString).deletingPathExtension
        guard let url = gateway.saveLocation(suggestedName: base + ".txt", types: [.plainText]) else { return }
        do {
            try OCRWorkspace.text(project).write(to: url, atomically: true, encoding: .utf8)
            gateway.afterSaving([url], open: false)
            message = String(format: L("Saved: %@"), url.lastPathComponent)
        } catch { message = "\(error)" }
    }

    func copyText() { gateway.copy(string: OCRWorkspace.text(project)) }

    /// Writes the recognised text into the document the pages came from (one undo step).
    func applyToDocument() {
        guard let doc = sourceDoc else { return }
        guard doc.editingAllowed(), doc.allow(L("changing the document"), { $0.canModify }) else { return }
        do {
            guard let out = try searchable() else { return }
            doc.replaceData(out, actionName: L("OCR Workspace"), keepView: true)
            for p in project.pages where p.recognised { doc.ocrLines[p.index] = OCRWorkspace.lines(p) }
            let n = project.pages.filter(\.recognised).count
            message = n == 1 ? String(format: L("The text of 1 page was put in “%@”."), doc.displayName)
                : String(format: L("The text of %d pages was put in “%@”."), n, doc.displayName)
        } catch { message = String(format: L("The text couldn’t be put in the document: %@"), "\(error)") }
    }

    // MARK: words (T-A4.64)

    /// The words of the selected area, line by line.
    var words: [[OCRWord]] { area?.lines.map(\.words) ?? [] }

    /// The picked word's line, magnified from the page picture.
    func magnified() -> NSImage? {
        guard let pw = pickedWord, let a = area, a.lines.indices.contains(pw.line), let img = picture(selectedPage) else { return nil }
        let q = a.lines[pw.line].words.flatMap(\.quad)
        guard !q.isEmpty else { return nil }
        let xs = q.map(\.x), ys = q.map(\.y)
        let r = CGRect(x: xs.min()!, y: ys.min()!, width: xs.max()! - xs.min()!, height: ys.max()! - ys.min()!).insetBy(dx: -0.01, dy: -0.01)
        let w = Double(img.width), h = Double(img.height)
        let px = CGRect(x: r.minX * w, y: (1 - r.maxY) * h, width: r.width * w, height: r.height * h).integral
        guard let crop = img.cropping(to: px) else { return nil }
        return NSImage(cgImage: crop, size: NSSize(width: crop.width, height: crop.height))
    }

    func wordQuad() -> [CGPoint]? {
        guard let pw = pickedWord, let a = area, a.lines.indices.contains(pw.line), a.lines[pw.line].words.indices.contains(pw.word) else { return nil }
        return a.lines[pw.line].words[pw.word].quad
    }
}

extension AppDelegate {
    static let ocrWorkspaceModel = OCRWorkspaceModel()
    @objc func showOCRWorkspace(_ s: Any?) {
        ToolWindow.show(id: "ocr-workspace", title: L("OCR Workspace"), size: NSSize(width: 1180, height: 820)) { OCRWorkspaceView(model: AppDelegate.ocrWorkspaceModel) }
    }
}

extension DocumentWindowController {
    /// Opens the OCR workspace with this document's pages.
    @objc func openInOCRWorkspace(_ s: Any?) {
        guard let d = pdfDoc else { return }
        let m = AppDelegate.ocrWorkspaceModel
        m.start(with: d)
        (NSApp.delegate as? AppDelegate)?.showOCRWorkspace(nil)
    }
}

// MARK: views

struct OCRWorkspaceView: View {
    @ObservedObject var model: OCRWorkspaceModel
    @State private var showingLanguages = false

    var body: some View {
        VStack(spacing: 0) {
            toolbar
            Divider()
            HSplitView {
                pageList.frame(minWidth: 130, idealWidth: 150, maxWidth: 220)
                OCRCanvas(model: model).frame(minWidth: 420)
                OCRSidePanel(model: model).frame(minWidth: 300, idealWidth: 340, maxWidth: 460)
            }
            Divider()
            HStack {
                if model.running { ProgressView(value: model.progress).frame(width: 160) }
                Text(model.message).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                Spacer()
                Text(L("Zoom")).font(.caption)
                Slider(value: $model.zoom, in: 0.5...4).frame(width: 120)
            }.padding(.horizontal, 10).padding(.vertical, 5)
        }
        .frame(minWidth: 900, minHeight: 560)
        .sheet(isPresented: $showingLanguages) { OCRWorkspaceLanguages(model: model) }
    }

    var toolbar: some View {
        HStack(spacing: 8) {
            Menu(L("Project")) {
                Button(L("Add Pages…")) { model.addPagesAsk() }
                Divider()
                Button(L("Open Project…")) { model.openProjectAsk() }
                Button(L("Save Project")) { model.saveProject() }.disabled(model.pdf == nil)
                Button(L("Save Project As…")) { model.saveProjectAs() }.disabled(model.pdf == nil)
                Divider()
                Button(L("Save OCR Setup…")) { model.exportSetup() }
                Button(L("Load OCR Setup…")) { model.importSetup() }
            }.fixedSize()
            Picker("", selection: $model.tool) {
                ForEach(OCRWorkspaceModel.Tool.allCases) { t in Image(systemName: t.symbol).help(t.title).tag(t) }
            }.pickerStyle(.segmented).fixedSize().onChange(of: model.tool) { _, _ in model.orderClicks = [] }
            if model.tool == .order {
                Button(L("Done")) { model.finishOrder() }
                Button(L("Automatic Order")) { model.automaticOrder() }
            }
            Spacer()
            Button(L("Languages…")) { showingLanguages = true }
            Button(L("Analyse Page")) { model.analyseSelected() }.disabled(model.page == nil || model.running)
            Button(L("Read Page")) { model.recogniseSelected() }.disabled(model.page == nil || model.running)
            Button(L("Read All")) { model.recogniseAll() }.disabled(model.project.pages.isEmpty || model.running)
            Menu(L("Save")) {
                Button(L("Searchable PDF…")) { model.saveSearchablePDF() }
                Button(L("Text…")) { model.exportText() }
                Button(L("Copy Text")) { model.copyText() }
                if model.sourceDoc != nil {
                    Divider()
                    Button(L("Put Text in the Document")) { model.applyToDocument() }
                }
            }.fixedSize()
        }.padding(8)
    }

    var pageList: some View {
        VStack(spacing: 0) {
            List(selection: Binding(get: { model.selectedPage }, set: { model.selectedPage = $0; model.selectedArea = nil; model.pickedWord = nil; model.orderClicks = [] })) {
                ForEach(Array(model.project.pages.enumerated()), id: \.element.id) { k, p in
                    VStack(spacing: 2) {
                        if let img = model.picture(p.index) {
                            Image(nsImage: NSImage(cgImage: img, size: NSSize(width: img.width, height: img.height))).resizable().scaledToFit().frame(height: 90)
                        }
                        HStack(spacing: 3) {
                            Text(String(format: L("Page %d"), p.index + 1)).font(.caption)
                            if p.recognised { Image(systemName: "checkmark.circle.fill").foregroundColor(.green).font(.caption2) }
                            if !p.warnings.isEmpty { Image(systemName: "exclamationmark.triangle.fill").foregroundColor(.orange).font(.caption2) }
                        }
                    }.frame(maxWidth: .infinity).tag(k)
                }
            }
            Toggle(L("Read added pages at once"), isOn: Binding(get: { model.project.autoProcess }, set: { model.project.autoProcess = $0; model.settings.workspaceAutoProcess = $0; model.remember() }))
                .font(.caption).padding(6)
        }
    }
}

/// The page picture with its areas: draw with an area tool, click to select, drag to move, the corner to resize,
/// click areas in turn with the order tool.
struct OCRCanvas: View {
    @ObservedObject var model: OCRWorkspaceModel
    @State private var drawing: CGRect?
    @State private var dragStart: CGRect?
    @State private var resizing = false

    var body: some View {
        GeometryReader { g in
            ScrollView([.horizontal, .vertical]) {
                if let p = model.page, let img = model.picture(p.index) {
                    let fit = min((g.size.width - 20) / CGFloat(img.width), (g.size.height - 20) / CGFloat(img.height))
                    let size = CGSize(width: CGFloat(img.width) * fit * model.zoom, height: CGFloat(img.height) * fit * model.zoom)
                    ZStack(alignment: .topLeading) {
                        Image(nsImage: NSImage(cgImage: img, size: NSSize(width: img.width, height: img.height))).resizable()
                            .frame(width: size.width, height: size.height).border(Color.secondary.opacity(0.4))
                        ForEach(p.areas) { a in areaView(a, size: size) }
                        if let q = model.wordQuad() {
                            let r = viewRect(bounds(q), size)
                            Rectangle().stroke(Color.red, lineWidth: 2).frame(width: r.width, height: r.height).offset(x: r.minX, y: r.minY)
                        }
                        if let d = drawing {
                            let r = viewRect(d, size)
                            Rectangle().stroke(Color.accentColor, style: StrokeStyle(lineWidth: 1, dash: [4])).frame(width: r.width, height: r.height).offset(x: r.minX, y: r.minY)
                        }
                    }
                    .frame(width: size.width, height: size.height)
                    .contentShape(Rectangle())
                    .gesture(model.tool.kind == nil ? nil : DragGesture(minimumDistance: 3).onChanged { v in
                        drawing = pageRect(v.startLocation, v.location, size)
                    }.onEnded { _ in
                        if let d = drawing, let k = model.tool.kind { model.addArea(k, rect: d) }
                        drawing = nil
                    })
                    .onTapGesture { if model.tool == .select { model.selectedArea = nil; model.pickedWord = nil } }
                    .padding(10)
                } else {
                    VStack(spacing: 8) {
                        Text(L("Add scanned pages or pictures to start.")).foregroundStyle(.secondary)
                        Button(L("Add Pages…")) { model.addPagesAsk() }
                    }.frame(width: g.size.width, height: g.size.height)
                }
            }
        }
    }

    func colour(_ k: OCRAreaKind) -> Color {
        switch k {
        case .text: return .green
        case .table: return .blue
        case .picture: return .red
        case .barcode: return .purple
        case .ignore: return .gray
        }
    }

    @ViewBuilder func areaView(_ a: OCRArea, size: CGSize) -> some View {
        let r = viewRect(a.rect, size)
        let selected = model.selectedArea == a.id
        ZStack(alignment: .topLeading) {
            Rectangle().fill(colour(a.kind).opacity(selected ? 0.18 : 0.08))
            Rectangle().stroke(colour(a.kind), lineWidth: selected ? 2.5 : 1.2)
            if let n = model.orderNumber(a.id) {
                // Just above the area's corner, so it never hides the first letters.
                Text("\(n)").font(.caption2.bold()).foregroundColor(.white).padding(.horizontal, 4).background(colour(a.kind))
                    .alignmentGuide(.top) { $0[.bottom] }
            }
            if selected && model.tool == .select {
                Rectangle().fill(colour(a.kind)).frame(width: 9, height: 9).offset(x: r.width - 9, y: r.height - 9)
                    .gesture(DragGesture().onChanged { v in
                        if dragStart == nil { dragStart = a.rect }
                        guard let s = dragStart else { return }
                        let dw = v.translation.width / size.width, dh = v.translation.height / size.height
                        let w = max(0.01, s.width + dw), h = max(0.01, s.height + dh)
                        model.moveArea(a.id, to: CGRect(x: s.minX, y: s.maxY - h, width: w, height: h))
                    }.onEnded { _ in dragStart = nil })
            }
        }
        .frame(width: r.width, height: r.height)
        .offset(x: r.minX, y: r.minY)
        .onTapGesture {
            if model.tool == .order { model.orderClick(a.id) } else { model.selectedArea = a.id; model.pickedWord = nil }
        }
        .gesture(model.tool == .select && selected ? DragGesture(minimumDistance: 2).onChanged { v in
            if dragStart == nil { dragStart = a.rect }
            guard let s = dragStart else { return }
            model.moveArea(a.id, to: s.offsetBy(dx: v.translation.width / size.width, dy: -v.translation.height / size.height))
        }.onEnded { _ in dragStart = nil } : nil)
    }

    func bounds(_ q: [CGPoint]) -> CGRect {
        let xs = q.map(\.x), ys = q.map(\.y)
        return CGRect(x: xs.min() ?? 0, y: ys.min() ?? 0, width: (xs.max() ?? 0) - (xs.min() ?? 0), height: (ys.max() ?? 0) - (ys.min() ?? 0))
    }
    /// Normalised page (bottom left) to view points (top left).
    func viewRect(_ r: CGRect, _ s: CGSize) -> CGRect {
        CGRect(x: r.minX * s.width, y: (1 - r.maxY) * s.height, width: r.width * s.width, height: r.height * s.height)
    }
    func pageRect(_ a: CGPoint, _ b: CGPoint, _ s: CGSize) -> CGRect {
        let x0 = max(0, min(a.x, b.x)) / s.width, x1 = min(s.width, max(a.x, b.x)) / s.width
        let y0 = max(0, min(a.y, b.y)) / s.height, y1 = min(s.height, max(a.y, b.y)) / s.height
        return CGRect(x: x0, y: 1 - y1, width: x1 - x0, height: y1 - y0)
    }
}

/// The selected area's text, words, properties, and the page's warnings.
struct OCRSidePanel: View {
    @ObservedObject var model: OCRWorkspaceModel
    @State private var draft = ""
    @State private var draftFor: UUID?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let a = model.area {
                areaProperties(a)
                Divider()
                if a.kind.readsText {
                    Text(L("Text")).font(.headline)
                    TextEditor(text: $draft).font(.body).frame(minHeight: 120)
                        .onAppear { load(a) }
                        .onChange(of: model.selectedArea) { _, _ in if let a = model.area { load(a) } }
                        .onChange(of: a.text) { _, t in if draftFor == a.id && !a.edited { draft = t } }
                    HStack {
                        if a.edited { Label(L("Corrected by hand"), systemImage: "pencil").font(.caption).foregroundStyle(.secondary) }
                        Spacer()
                        Button(L("Revert")) { load(a) }.disabled(draft == a.text)
                        Button(L("Use This Text")) { model.editText(draft) }.disabled(draft == a.text)
                    }
                    wordList
                }
            } else {
                Text(L("Click an area to see its text and settings. Draw new areas with the area tools; Analyse Page finds them for you."))
                    .font(.callout).foregroundStyle(.secondary)
                templates
            }
            Spacer(minLength: 4)
            Divider()
            Text(L("Warnings")).font(.headline)
            if model.warnings.isEmpty { Text(L("None for this page.")).font(.caption).foregroundStyle(.secondary) }
            ScrollView {
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(Array(model.warnings.enumerated()), id: \.offset) { _, w in
                        Label(w, systemImage: "exclamationmark.triangle").font(.caption).foregroundColor(.orange)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }.frame(maxHeight: 110)
        }.padding(10)
    }

    func load(_ a: OCRArea) { draft = a.text; draftFor = a.id }

    @ViewBuilder func areaProperties(_ a: OCRArea) -> some View {
        Text(L("Area")).font(.headline)
        Picker(L("Type"), selection: Binding(get: { a.kind }, set: { k in model.updateArea { $0.kind = k } })) {
            ForEach(OCRAreaKind.allCases, id: \.self) { Text($0.title).tag($0) }
        }
        if a.kind == .text {
            Picker(L("Function"), selection: Binding(get: { a.function }, set: { f in model.updateArea { $0.function = f } })) {
                ForEach(OCRAreaFunction.allCases, id: \.self) { Text($0.title).tag($0) }
            }
        }
        if a.kind.readsText && a.kind != .barcode {
            Picker(L("Text runs"), selection: Binding(get: { a.rotation }, set: { r in model.updateArea { $0.rotation = r } })) {
                Text(L("Level")).tag(0); Text(L("Down (turned right)")).tag(90); Text(L("Upside down")).tag(180); Text(L("Up (turned left)")).tag(270)
            }
            Toggle(L("Light text on a dark background"), isOn: Binding(get: { a.inverted }, set: { v in model.updateArea { $0.inverted = v } }))
            Menu(a.languages.map { $0.compactMap { OCRLanguages.language($0)?.name }.joined(separator: ", ") }.map { String(format: L("Languages: %@"), $0) } ?? L("Languages: as the project")) {
                Button(L("As the Project")) { model.updateArea { $0.languages = nil } }
                ForEach(model.settings.languageGroups) { g in Button(g.name) { model.updateArea { $0.languages = g.languages } } }
                Divider()
                ForEach(OCRLanguages.all.filter { model.project.languages.contains($0.id) || ["eng", "ara", "urd", "chi_sim", "deu", "fra", "spa"].contains($0.id) }, id: \.id) { l in
                    Button(l.name) { model.updateArea { $0.languages = [l.id] } }
                }
            }
        }
        HStack {
            Button(L("Read Area")) {
                model.process(pages: [model.selectedPage], analyse: false)
            }.disabled(!a.kind.readsText || model.running)
            Spacer()
            Button(role: .destructive) { model.deleteArea() } label: { Text(L("Delete Area")) }
        }
    }

    var wordList: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let img = model.magnified() {
                Image(nsImage: img).resizable().scaledToFit().frame(maxHeight: 70).border(Color.secondary.opacity(0.3))
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(Array(model.words.enumerated()), id: \.offset) { li, line in
                        FlowWords(words: line, picked: model.pickedWord?.line == li ? model.pickedWord?.word : nil) { wi in model.pickedWord = (li, wi) }
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }.frame(maxHeight: 120)
            Text(L("Click a word to find it on the page. Doubtful words are orange.")).font(.caption2).foregroundStyle(.secondary)
        }
    }

    var templates: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(L("Area Templates")).font(.headline).padding(.top, 6)
            Button(L("Save This Page’s Areas…")) { model.saveTemplateAsk() }.disabled(model.page?.areas.isEmpty ?? true)
            ForEach(model.settings.areaTemplates) { t in
                HStack {
                    Text(t.name).lineLimit(1)
                    Spacer()
                    Button(L("This Page")) { model.applyTemplate(t, allPages: false) }
                    Button(L("All Pages")) { model.applyTemplate(t, allPages: true) }
                    Button { model.deleteTemplate(t) } label: { Image(systemName: "trash") }.buttonStyle(.borderless)
                }.font(.caption)
            }
        }
    }
}

/// A line of words as small buttons.
struct FlowWords: View {
    let words: [OCRWord]
    let picked: Int?
    let pick: (Int) -> Void
    var body: some View {
        HStack(spacing: 3) {
            ForEach(Array(words.enumerated()), id: \.offset) { k, w in
                Text(w.text).font(.caption)
                    .padding(.horizontal, 3).padding(.vertical, 1)
                    .background(RoundedRectangle(cornerRadius: 3).fill(picked == k ? Color.accentColor.opacity(0.3) : (w.confidence < 0.5 || w.notInDictionary ? Color.orange.opacity(0.25) : Color.clear)))
                    .onTapGesture { pick(k) }
            }
        }
    }
}

/// The project's languages and the saved language groups (T-A4.79).
struct OCRWorkspaceLanguages: View {
    @ObservedObject var model: OCRWorkspaceModel
    @Environment(\.dismiss) var dismiss
    @State private var filter = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(L("Languages of the project")).font(.headline)
            if !model.settings.languageGroups.isEmpty {
                HStack {
                    Text(L("Groups:")).font(.caption)
                    ForEach(model.settings.languageGroups) { g in
                        Button(g.name) { model.useGroup(g) }.contextMenu { Button(L("Delete Group")) { model.deleteGroup(g) } }
                    }
                }
            }
            TextField(L("Search"), text: $filter)
            List {
                ForEach(OCRLanguages.all.filter { filter.isEmpty || $0.name.lowercased().contains(filter.lowercased()) || model.project.languages.contains($0.id) }, id: \.id) { l in
                    Toggle(l.name, isOn: Binding(get: { model.project.languages.contains(l.id) }, set: { on in
                        if on { model.project.languages.append(l.id) } else { model.project.languages.removeAll { $0 == l.id } }
                    }))
                }
            }.frame(minHeight: 260)
            HStack {
                Button(L("Save as Group…")) { model.saveLanguageGroupAsk() }.disabled(model.project.languages.isEmpty)
                Spacer()
                Button(L("Done")) { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }.padding(14).frame(width: 380)
    }
}
