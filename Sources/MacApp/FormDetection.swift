import AppKit
import PDFKit
import SwiftUI
import PDFToolboxCore

/// Field detection in the app (T-A5.7, T-A5.53, T-A5.63, T-A5.89): click-to-fill on flat forms, the designer
/// assistant's outlines, the "looks like a form" bar, and Forms > Detect Form Fields.
extension FormController {
    /// Click-to-fill: a flat form (no fields) while filling, with Settings > Forms > fill-in places on.
    var fillAssistActive: Bool {
        mode == .fill && !hasFields && settings.recognizeFields && wc?.comments.tool == nil && pdfView?.tool == .select
    }
    var designAssistActive: Bool { mode == .design && tool != nil && settings.designerAssistant }

    /// The places on a page: cached per document version; worked out in the background (at once in self-tests).
    func places(page i: Int) -> [FieldDetection.Place] {
        guard let d = doc else { return [] }
        if placeCacheVersion != d.dataVersion { placeCache = [:]; placesPending = []; placeCacheVersion = d.dataVersion }
        if let c = placeCache[i] { return c }
        guard let data = try? Data(d.pdfFile().bytes) else { return [] }
        let password = d.password
        var skip: [Int: [CGRect]] = [:]
        if let pg = pdfView?.document?.page(at: i) { skip[i] = pg.annotations.map(\.bounds) }
        var o = FieldDetection.Options(); o.pages = [i]
        if AppModel.shared.isSelfTest {
            placeCache[i] = FieldDetection.detect(data, password: password, options: o, skip: skip)
            return placeCache[i]!
        }
        guard !placesPending.contains(i) else { return [] }
        placesPending.insert(i)
        let version = d.dataVersion
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let found = FieldDetection.detect(data, password: password, options: o, skip: skip)
            DispatchQueue.main.async {
                guard let self, self.placeCacheVersion == version else { return }
                self.placeCache[i] = found
                self.placesPending.remove(i)
                self.refreshOverlays()
            }
        }
        return []
    }

    func updateHoverPlace(_ p: CGPoint, page i: Int) {
        let active = fillAssistActive || designAssistActive
        var place = active ? FieldDetection.place(at: p, page: i, in: places(page: i)) : nil
        // Places already holding a field aren't offered while designing.
        if let pl = place, mode == .design, form.fields.contains(where: { $0.widgets.contains { $0.page == i && $0.rect.intersects(pl.rect.insetBy(dx: 2, dy: 2)) } }) { place = nil }
        if place != hoverPlace {
            hoverPlace = place
            refreshOverlays()
            if let pv = pdfView { pv.window?.invalidateCursorRects(for: pv) }
        }
    }

    func drawHoverPlace(page i: Int, _ ctx: CGContext, _ t: CGAffineTransform) {
        guard let p = hoverPlace, p.page == i, fillAssistActive || designAssistActive else { return }
        ctx.saveGState()
        ctx.setStrokeColor(NSColor.systemBlue.cgColor)
        ctx.setFillColor(NSColor.systemBlue.withAlphaComponent(0.08).cgColor)
        ctx.setLineWidth(1.5)
        let r = p.rect.applying(t)
        ctx.fill(r); ctx.stroke(r)
        ctx.restoreGState()
    }

    /// Click-to-fill (T-A5.7): a text box fitted to the place, ready for typing; check squares get a tick.
    func fillPlace(_ place: FieldDetection.Place) {
        guard let c = wc?.comments else { return }
        hoverPlace = nil
        if place.kind == .checkBox || place.kind == .radio {
            var a = c.make(.freeText, page: place.page, rect: place.rect, tool: .typewriter)
            a.intent = "FreeTextTypeWriter"; a.color = nil; a.borderColor = nil
            a.fontSize = max(6, place.rect.height * 0.8)
            a.contents = "✓"; a.alignment = 1
            a.raw["GPDFFill"] = .bool(true)
            a.needsAppearance = true
            c.commit(L("Add Check Mark"), upserts: [a], select: [])
            refreshOverlays()
            return
        }
        var a = c.make(.freeText, page: place.page, rect: place.rect, tool: .typewriter)
        a.intent = "FreeTextTypeWriter"; a.color = nil; a.borderColor = nil
        a.fontSize = min(12, max(6, (place.rect.height - 4) * 0.75))
        a.raw["GPDFFit"] = .bool(true)
        a.updateRect()
        c.beginTextEdit(a)
    }
}

extension DocumentWindowController {
    /// Forms > Detect Form Fields… (T-A5.53): finds places on the chosen pages and makes real fields of them, as
    /// one undo step, then opens form editing so they can be checked.
    @objc func detectFormFields(_ s: Any?) {
        guard let d = pdfDoc, let f = try? d.pdfFile() else { return }
        let kit = d.pdf
        let pageCount = kit?.pageCount ?? 1
        guard let o = DetectFieldsDialog.run(pages: pageCount, window: window) else { return }
        let existing = forms.form
        var skip: [Int: [CGRect]] = [:]
        for fl in existing.fields { for w in fl.widgets { skip[w.page, default: []].append(w.rect) } }
        for i in 0..<pageCount { if let pg = kit?.page(at: i) { skip[i, default: []] += pg.annotations.filter { $0.type != "Widget" }.map { $0.bounds } } }
        let data = Data(f.bytes), password = d.password
        let finish: ([FieldDetection.Place]) -> Void = { [weak self] places in
            guard let self else { return }
            let fields = FieldDetection.fields(places, existing: Set(existing.fields.map(\.name)))
            let gw = AppModel.shared.gateway
            guard !fields.isEmpty else {
                gw.alert(existing.fields.isEmpty ? L("No form fields found") : L("No new fields added"),
                         existing.fields.isEmpty ? L("Nothing on these pages looks like a place to fill in. You can add fields with the field tools.")
                                                 : L("Every place found already has a field."),
                         buttons: [L("OK")], style: .informational, suppressionID: nil, window: self.window)
                return
            }
            guard d.changeForm(L("Detect Form Fields"), FormWriter.Changes(upserts: fields)) else { return }
            self.forms.afterChange()
            self.forms.setMode(.design)
            let n = FieldDetection.summary(fields)
            var parts: [String] = []
            if n.text > 0 { parts.append(String(format: L("%d text fields"), n.text)) }
            if n.checkBoxes > 0 { parts.append(String(format: L("%d check boxes"), n.checkBoxes)) }
            if n.radioGroups > 0 { parts.append(String(format: L("%d radio button groups"), n.radioGroups)) }
            gw.alert(String(format: L("%d fields detected"), fields.count),
                     String(format: L("Added %@. Check their names and sizes in form editing; Undo removes them all."), parts.joined(separator: ", ")),
                     buttons: [L("OK")], style: .informational, suppressionID: nil, window: self.window)
        }
        if AppModel.shared.isSelfTest { finish(FieldDetection.detect(data, password: password, options: o, skip: skip)); return }
        viewer.showTip(L("Detecting fields in your document…"))
        DispatchQueue.global(qos: .userInitiated).async {
            let found = FieldDetection.detect(data, password: password, options: o, skip: skip)
            DispatchQueue.main.async { finish(found) }
        }
    }

    @objc func toggleDesignerAssistant(_ s: Any?) { forms.updateSettings { $0.designerAssistant.toggle() }; forms.hoverPlace = nil; forms.refreshOverlays() }

    /// Checks once per version whether a field-less PDF looks like a form, then refreshes the bars (T-A5.63).
    func checkLooksLikeForm() {
        let f = forms
        guard let d = pdfDoc, !f.hasFields, f.settings.recognizeFields, f.looksLikeFormVersion != d.dataVersion else { return }
        f.looksLikeFormVersion = d.dataVersion
        guard let data = try? Data(d.pdfFile().bytes) else { return }
        let password = d.password
        if AppModel.shared.isSelfTest { f.looksLikeForm = FieldDetection.looksLikeForm(data, password: password); return }
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let yes = FieldDetection.looksLikeForm(data, password: password)
            DispatchQueue.main.async { self?.forms.looksLikeForm = yes; if yes { self?.refreshNotices() } }
        }
    }
}

/// Options for Detect Form Fields: pages, sensitivity, radio groups, table cells, label language.
enum DetectFieldsDialog {
    static func run(pages: Int, window: NSWindow?) -> FieldDetection.Options? {
        if AppModel.shared.isSelfTest { return FieldDetection.Options() }
        let model = DetectFieldsModel(pages: pages)
        let host = NSHostingView(rootView: DetectFieldsView(model: model))
        host.frame = NSRect(x: 0, y: 0, width: 380, height: 210)
        let a = NSAlert()
        a.messageText = L("Detect Form Fields")
        a.informativeText = L("Finds boxes, lines to write on, check squares and empty table cells, and makes fields of them, named after their labels.")
        a.accessoryView = host
        a.addButton(withTitle: L("Detect")); a.addButton(withTitle: L("Cancel"))
        guard a.runModal() == .alertFirstButtonReturn else { return nil }
        var o = FieldDetection.Options()
        o.sensitivity = model.sensitivity
        o.findRadioGroups = model.radioGroups
        o.useTableCells = model.tableCells
        o.ocrLanguages = model.language.isEmpty ? [] : [model.language]
        if !model.allPages, let r = try? PageRange.parse(model.range, pageCount: pages) { o.pages = r.pages }
        return o
    }
}

final class DetectFieldsModel: ObservableObject {
    @Published var sensitivity: FieldDetection.Sensitivity = .balanced
    @Published var radioGroups = true
    @Published var tableCells = true
    @Published var allPages = true
    @Published var range = ""
    @Published var language = ""
    let pages: Int
    init(pages: Int) { self.pages = pages; range = "1-\(pages)" }
}

struct DetectFieldsView: View {
    @ObservedObject var model: DetectFieldsModel
    var body: some View {
        Form {
            Picker(L("Sensitivity"), selection: $model.sensitivity) {
                Text(L("Strict")).tag(FieldDetection.Sensitivity.strict)
                Text(L("Balanced")).tag(FieldDetection.Sensitivity.balanced)
                Text(L("Thorough")).tag(FieldDetection.Sensitivity.thorough)
            }
            Toggle(L("Make radio button groups from check squares in a row"), isOn: $model.radioGroups)
            Toggle(L("Make fields of empty table cells"), isOn: $model.tableCells)
            HStack {
                Toggle(L("All pages"), isOn: $model.allPages)
                TextField(L("Pages"), text: $model.range).disabled(model.allPages)
            }
            Picker(L("Label language on scans"), selection: $model.language) {
                Text(L("Automatic")).tag("")
                ForEach(["en-US", "fr-FR", "de-DE", "es-ES", "it-IT", "pt-BR", "zh-Hans", "ja-JP", "ko-KR", "ar-SA"], id: \.self) { Text(Locale.current.localizedString(forIdentifier: $0) ?? $0).tag($0) }
            }
        }.padding(4)
    }
}
