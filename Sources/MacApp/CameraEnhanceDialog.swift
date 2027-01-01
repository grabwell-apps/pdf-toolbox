import AppKit
import SwiftUI
import PDFKit
import PDFToolboxCore

/// Enhance Camera Pictures (T-A4.56, T-A4.57): pages photographed with a phone, cut to the paper, set square and
/// cleaned. The current page's edges are shown and can be dragged into place.
final class CameraEnhanceModel: ObservableObject {
    enum Pages: String, CaseIterable { case current, all, range }
    @Published var options: CameraEnhance.Options
    @Published var pages: Pages = .current
    @Published var rangeText = ""
    /// Corners on the previewed page (normalised, origin bottom left: bottom left, bottom right, top right, top left).
    @Published var corners: [CGPoint]
    @Published var preview: CGImage?
    @Published var edgesFound = false
    @Published var running = false
    @Published var result: String?
    var cornersMoved = false
    let doc: PDFFileDocument
    let pageIndex: Int
    weak var window: NSWindow?

    static let wholePage = [CGPoint(x: 0, y: 0), CGPoint(x: 1, y: 0), CGPoint(x: 1, y: 1), CGPoint(x: 0, y: 1)]

    init(doc: PDFFileDocument, window: NSWindow?) {
        self.doc = doc; self.window = window
        options = AppModel.shared.settings.settings.cameraEnhance
        pageIndex = doc.viewer?.currentPageIndex ?? 0
        corners = Self.wholePage
        detect()
    }

    /// Renders the current page small and finds the paper's edges on it.
    func detect() {
        guard let data = doc.currentData, let pdf = PageRender.document(data, password: doc.password),
              let img = CameraEnhance.render(pdf, page: pageIndex, scale: 200.0 / 72) else { return }
        preview = img
        if let q = CameraEnhance.corners(img) { corners = q; edgesFound = true } else { corners = Self.wholePage; edgesFound = false }
        cornersMoved = false
    }

    func chosenPages(count: Int) throws -> [Int] {
        switch pages {
        case .current: return [pageIndex]
        case .all: return Array(0..<count)
        case .range: return try PageRange.parse(rangeText, pageCount: count).pages
        }
    }

    func start() {
        guard doc.editingAllowed(), doc.allow(L("changing the document"), { $0.canAssemble }), let f = try? doc.pdfFile(), let data = doc.currentData else { return }
        let list: [Int]
        do { list = try chosenPages(count: f.pageCount) } catch {
            AppModel.shared.gateway.alert(L("Check the page range"), "\(error)", buttons: [L("OK")], style: .warning, suppressionID: nil, window: window); return
        }
        let withText = Set(OCRProcessor.pagesWithText(data, password: doc.password))
        if list.contains(where: withText.contains) {
            guard AppModel.shared.gateway.alert(L("Enhancing removes recognised text"),
                L("The enhanced pages become their corrected pictures, so text found on them goes. Make them searchable again afterwards."),
                buttons: [L("Enhance"), L("Cancel")], style: .warning, suppressionID: nil, window: window) == 0 else { return }
        }
        AppModel.shared.settings.update { $0.cameraEnhance = self.options }
        // The corners shown apply to the previewed page (detected or dragged); other pages find their own.
        let given: [Int: [CGPoint]] = options.perspective ? [pageIndex: corners] : [:]
        let o = options, password = doc.password, name = doc.displayName ?? ""
        running = true; result = nil
        let work = { Result { try CameraEnhance.enhancePages(f, data: data, password: password, pages: list, options: o, corners: given, producer: AppInfo.producer, name: name) } }
        if AppModel.shared.isSelfTest { finish(work()); return }
        DispatchQueue.global(qos: .userInitiated).async { let r = work(); DispatchQueue.main.async { self.finish(r) } }
    }

    func finish(_ r: Result<(data: Data, report: CameraEnhance.Report), Error>) {
        running = false
        switch r {
        case .failure(let e):
            AppModel.shared.gateway.alert(String(format: L("“%@” couldn’t be enhanced"), doc.displayName), "\(e)", buttons: [L("OK")], style: .warning, suppressionID: nil, window: window)
        case .success(let (out, report)):
            doc.replaceData(out, actionName: L("Enhance Camera Pictures"), keepView: true)
            var parts = [String(format: L("%d pages enhanced."), report.pagesEnhanced.count)]
            if !report.noEdges.isEmpty { parts.append(String(format: L("No paper edges found on %d pages; they were cleaned but not cut."), report.noEdges.count)) }
            if !report.textRemoved.isEmpty { parts.append(L("Make them searchable again to find their text.")) }
            result = parts.joined(separator: " ")
        }
    }
}

/// The previewed page with the paper's edges; each corner can be dragged.
struct CornerEditor: View {
    let image: CGImage
    @Binding var corners: [CGPoint]
    var moved: () -> Void

    var body: some View {
        GeometryReader { geo in
            let size = fitted(geo.size)
            let origin = CGPoint(x: (geo.size.width - size.width) / 2, y: (geo.size.height - size.height) / 2)
            // Normalised (origin bottom left) → view (origin top left).
            let toView = { (p: CGPoint) in CGPoint(x: origin.x + p.x * size.width, y: origin.y + (1 - p.y) * size.height) }
            ZStack(alignment: .topLeading) {
                Image(decorative: image, scale: 1).resizable().frame(width: size.width, height: size.height).offset(x: origin.x, y: origin.y)
                Path { path in
                    let pts = corners.map(toView)
                    path.move(to: pts[0]); for q in pts.dropFirst() { path.addLine(to: q) }; path.closeSubpath()
                }.stroke(Color.accentColor, lineWidth: 2)
                ForEach(0..<4, id: \.self) { k in
                    Circle().fill(Color.accentColor).frame(width: 14, height: 14)
                        .position(toView(corners[k]))
                        .gesture(DragGesture().onChanged { g in
                            let x = (g.location.x - origin.x) / size.width, y = 1 - (g.location.y - origin.y) / size.height
                            corners[k] = CGPoint(x: min(1, max(0, x)), y: min(1, max(0, y)))
                            moved()
                        })
                        .accessibilityLabel(Text(String(format: L("Corner %d"), k + 1)))
                }
            }
        }
    }

    func fitted(_ box: CGSize) -> CGSize {
        let a = CGFloat(image.width) / CGFloat(max(1, image.height))
        return box.width / box.height > a ? CGSize(width: box.height * a, height: box.height) : CGSize(width: box.width, height: box.width / a)
    }
}

struct CameraEnhanceDialog: View {
    @ObservedObject var model: CameraEnhanceModel
    let close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(L("Enhance Camera Pictures")).font(.headline)
            Text(L("For pages photographed with a phone or camera: cut to the paper, set square, background whitened and cleaned.")).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if let img = model.preview {
                CornerEditor(image: img, corners: $model.corners, moved: { model.cornersMoved = true }).frame(minHeight: 220, maxHeight: 320)
                HStack {
                    Text(model.edgesFound || model.cornersMoved ? L("Drag the corners onto the paper’s corners.") : L("No paper edges found: drag the corners onto them, or keep the whole page."))
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    Button(L("Find Edges")) { model.detect() }
                    Button(L("Whole Page")) { model.corners = CameraEnhanceModel.wholePage; model.cornersMoved = true }
                }
            }
            Picker(L("Pages"), selection: $model.pages) {
                Text(L("Current page")).tag(CameraEnhanceModel.Pages.current)
                Text(L("All")).tag(CameraEnhanceModel.Pages.all)
                Text(L("Range")).tag(CameraEnhanceModel.Pages.range)
            }.pickerStyle(.segmented)
            if model.pages == .range { TextField(L("For example 1-3, 7"), text: $model.rangeText).textFieldStyle(.roundedBorder) }
            if model.pages != .current { Text(L("Other pages find their own edges.")).font(.caption).foregroundStyle(.secondary) }
            Picker(L("Content"), selection: $model.options.content) {
                Text(L("Automatic")).tag(CameraEnhance.Content.automatic)
                Text(L("Document")).tag(CameraEnhance.Content.document)
                Text(L("Whiteboard")).tag(CameraEnhance.Content.whiteboard)
            }
            HStack { Text(L("Enhancement")); Slider(value: $model.options.level, in: 0...1) }
            Toggle(L("Correct perspective (cut to the paper)"), isOn: $model.options.perspective)
            Toggle(L("Remove shadows and background"), isOn: $model.options.removeBackground)
            Toggle(L("Reduce noise"), isOn: $model.options.reduceNoise)
            Toggle(L("Sharpen"), isOn: $model.options.sharpen)
            if model.running { ProgressView().controlSize(.small) }
            if let r = model.result { Text(r).font(.callout).fixedSize(horizontal: false, vertical: true) }
            HStack {
                Spacer()
                Button(model.result == nil ? L("Cancel") : L("Done")) { close() }.keyboardShortcut(.cancelAction)
                Button(L("Enhance")) { model.start() }.keyboardShortcut(.defaultAction).disabled(model.running)
            }
        }.padding(16).frame(minWidth: 480)
    }
}

extension DocumentWindowController {
    @objc func enhanceCameraPictures(_ s: Any?) {
        guard let d = pdfDoc else { return }
        let m = CameraEnhanceModel(doc: d, window: window)
        DialogPresenter.present(on: window) { close in CameraEnhanceDialog(model: m, close: close) }
    }
}
