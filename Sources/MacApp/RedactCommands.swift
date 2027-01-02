import AppKit
import PDFKit
import SwiftUI
import UniformTypeIdentifiers
import PDFToolboxCore

// MARK: - Making marks (T-A7.1, T-A7.3, T-A7.37, T-A7.50)

extension CommentController {
    var redaction: RedactionSettings { AppModel.shared.settings.settings.redaction }
    var redactionMarks: [Annotation] { all.filter { $0.kind == .redact } }

    /// New marks with the default look; applied at once in instant mode.
    func markForRedaction(page: Int, rects: [CGRect] = [], quads: [[CGPoint]] = [], text: String = "") {
        let s = redaction
        var a = Annotation.redactionMark(page: page, rect: rects.count == 1 ? rects[0] : nil, quads: quads.isEmpty && rects.count > 1 ? rects.map(Annotation.quad) : quads,
                                         look: s.look, author: author, outline: AnnotColor(hex: s.outline) ?? .red,
                                         contents: settings.copyMarkedText ? text : "")
        a.subject = L("Redact")
        guard commit(L("Mark for Redaction"), upserts: [a], select: s.instant ? [] : [a.id]) else { return }
        if s.instant, let made = all.first(where: { $0.id == a.id }) ?? redactionMarks.last {
            wc?.applyMarks([made], ask: false)
        }
        if !s.stayInTool { setTool(nil) }
    }

    func markSelectionForRedaction(_ sel: PDFSelection) {
        guard let d = pdfView?.document else { return }
        for page in sel.pages {
            let i = d.index(for: page)
            let lines = sel.selectionsByLine().filter { $0.pages.contains(page) }
            let quads = lines.map { Annotation.quad($0.bounds(for: page).insetBy(dx: -0.5, dy: -0.5)) }.filter { Annotation.quadBounds($0).width > 0.5 }
            guard !quads.isEmpty else { continue }
            markForRedaction(page: i, quads: quads, text: lines.compactMap(\.string).joined(separator: " "))
        }
    }

    /// A click with the area tool marks the picture under the pointer, else the word (T-A7.37).
    func markClickForRedaction(page i: Int, at p: CGPoint) {
        guard let page = pdfView?.document?.page(at: i) else { return }
        if let f = try? doc?.pdfFile(), let box = RedactionMarks.imageBounds(f, page: i).first(where: { $0.contains(p) }) {
            markForRedaction(page: i, rects: [box]); return
        }
        if let w = page.selectionForWord(at: p), let s = w.string, !s.trimmingCharacters(in: .whitespaces).isEmpty {
            markSelectionForRedaction(w)
        }
    }

    // MARK: Whiteout (T-A7.61)

    /// Removes what is under the areas at once (the redaction engine, so the content really goes) and fills them
    /// with the colour around them. Asked once; undo until the document is closed; saving makes a new copy.
    func whiteout(page: Int, rects: [CGRect] = [], quads: [[CGPoint]] = [], text: String = "") {
        guard let pdf = pdfView?.document, let p = pdf.page(at: page) else { return }
        let r = AppModel.shared.gateway.alert(L("Whiteout removes content for good"),
            L("What is under the area is removed from the file, not just covered, and the area takes the colour around it. You can undo until the document is closed. Hidden data such as metadata stays: Remove Hidden Information removes it."),
            buttons: [L("Whiteout"), L("Cancel")], style: .warning, suppressionID: "whiteout-explainer", window: wc?.window)
        guard r == 0 else { return }
        let areas = quads.isEmpty ? rects : quads.map(Annotation.quadBounds)
        let b = p.bounds(for: .cropBox)
        var look = RedactionLook()
        look.fill = RedactionMarks.backgroundColour(pdf, page: page, box: [b.minX, b.minY, b.maxX, b.maxY], areas: areas)
        var a = Annotation.redactionMark(page: page, rect: rects.count == 1 && quads.isEmpty ? rects[0] : nil,
                                         quads: quads.isEmpty && rects.count > 1 ? rects.map(Annotation.quad) : quads,
                                         look: look, author: author, outline: AnnotColor(hex: look.fill ?? "FFFFFF") ?? .white,
                                         contents: settings.copyMarkedText ? text : "")
        a.subject = L("Whiteout")
        guard commit(L("Whiteout"), upserts: [a], select: []) else { return }
        guard let made = all.first(where: { $0.id == a.id }) ?? redactionMarks.last else { return }
        wc?.applyMarks([made], ask: false, sanitize: false, whiteout: true)
        if !redaction.stayInTool { setTool(nil) }
    }

    func whiteoutSelection(_ sel: PDFSelection) {
        guard let d = pdfView?.document else { return }
        for page in sel.pages {
            let lines = sel.selectionsByLine().filter { $0.pages.contains(page) }
            let quads = lines.map { Annotation.quad($0.bounds(for: page).insetBy(dx: -0.5, dy: -0.5)) }.filter { Annotation.quadBounds($0).width > 0.5 }
            guard !quads.isEmpty else { continue }
            whiteout(page: d.index(for: page), quads: quads, text: lines.compactMap(\.string).joined(separator: " "))
        }
    }

    /// A click whites out the picture under the pointer, else the word.
    func whiteoutClick(page i: Int, at p: CGPoint) {
        guard let page = pdfView?.document?.page(at: i) else { return }
        if let f = try? doc?.pdfFile(), let box = RedactionMarks.imageBounds(f, page: i).first(where: { $0.contains(p) }) {
            whiteout(page: i, rects: [box]); return
        }
        if let w = page.selectionForWord(at: p), let s = w.string, !s.trimmingCharacters(in: .whitespaces).isEmpty { whiteoutSelection(w) }
    }

    /// A box or highlight that looks like redaction but hides nothing (T-A7.24): offer the real thing.
    func checkLookalike(_ made: [Annotation]) {
        guard redaction.warnLookalike, let a = made.first(where: RedactionMarks.looksLikeRedaction) else { return }
        let r = AppModel.shared.gateway.alert(L("This box doesn’t remove anything"),
            L("The content behind it will not be deleted: anyone can remove the box or copy the text under it. To remove content for good, mark it for redaction and apply the marks."),
            buttons: [L("Redact Instead"), L("Continue")], style: .warning, suppressionID: "redaction-lookalike", window: wc?.window)
        guard r == 0, let saved = all.first(where: { $0.id == a.id }) else { return }
        var m = Annotation.redactionMark(page: saved.page, rect: saved.kind == .square || saved.kind == .ink || saved.kind == .polygon ? saved.rect : nil,
                                         quads: saved.quads, look: redaction.look, author: author, outline: AnnotColor(hex: redaction.outline) ?? .red)
        m.subject = L("Redact")
        commit(L("Mark for Redaction"), upserts: [m], deletions: [saved], select: [m.id])
    }
}

// MARK: - Commands

extension DocumentWindowController {
    var redactionSettings: RedactionSettings { AppModel.shared.settings.settings.redaction }

    /// Said once, the first time a mark tool is chosen (T-A7.36).
    func explainRedactionOnce() {
        AppModel.shared.gateway.alert(L("Marking for redaction"),
            L("Marks show what will be removed; nothing is removed yet. Select text, drag over an area, or click a picture or word. When the marks are right, choose Apply Redactions: then what is under them is removed for good."),
            buttons: [L("OK")], style: .informational, suppressionID: "redaction-explainer", window: window)
    }

    @objc func markTextForRedaction(_ s: Any?) {
        explainRedactionOnce()
        if let sel = viewer.pdfView.currentSelection, !(sel.string ?? "").isEmpty {
            comments.markSelectionForRedaction(sel); viewer.pdfView.clearSelection(); return
        }
        comments.setTool(.redactText)
    }
    @objc func markAreaForRedaction(_ s: Any?) { explainRedactionOnce(); comments.setTool(.redactArea) }

    /// Whiteout (T-A7.61): selected text at once, else the tool.
    @objc func whiteoutTool(_ s: Any?) {
        if let sel = viewer.pdfView.currentSelection, !(sel.string ?? "").isEmpty {
            comments.whiteoutSelection(sel); viewer.pdfView.clearSelection(); return
        }
        comments.setTool(.whiteout)
    }

    /// Whole pages (T-A7.2): one mark covering each page, so it can be reviewed like the others.
    @objc func markPagesForRedaction(_ s: Any?) {
        guard let ctx = pageContext else { return }
        DialogPresenter.present(on: window) { close in RedactPagesDialog(ctx: ctx, controller: self, close: close) }
    }

    func markPages(_ pages: [Int]) {
        guard let pdf = viewer.pdfView.document else { return }
        let s = redactionSettings
        let made = pages.compactMap { i -> Annotation? in
            guard let p = pdf.page(at: i) else { return nil }
            var a = Annotation.redactionMark(page: i, rect: p.bounds(for: .mediaBox), look: s.look, author: comments.author,
                                             outline: AnnotColor(hex: s.outline) ?? .red)
            a.subject = L("Redact")
            return a
        }
        guard !made.isEmpty else { return }
        comments.commit(made.count == 1 ? L("Mark Page for Redaction") : String(format: L("Mark %d Pages for Redaction"), made.count), upserts: made)
    }

    @objc func applyRedactions(_ s: Any?) {
        guard let d = pdfDoc, let f = try? d.pdfFile() else { return }
        guard RedactionMarks.count(f) > 0 else {
            AppModel.shared.gateway.alert(L("There are no redaction marks"), L("Mark text, areas or pages for redaction first, or use Search and Redact."),
                                          buttons: [L("OK")], style: .informational, suppressionID: nil, window: window)
            return
        }
        let m = ApplyRedactionsModel(wc: self)
        DialogPresenter.present(on: window) { close in ApplyRedactionsDialog(model: m, close: close) }
    }

    /// Applies some marks with the saved options (instant mode, Apply This Mark, Apply & Save).
    @discardableResult
    func applyMarks(_ marks: [Annotation]?, ask: Bool, sanitize: Bool? = nil, whiteout: Bool = false) -> Bool {
        let m = ApplyRedactionsModel(wc: self)
        m.whiteout = whiteout
        m.only = marks.map { Set($0.compactMap { $0.ref?.num }) }
        m.rememberChoices = false
        if let sanitize { m.thenRemoveHidden = sanitize }
        if ask {
            let n = marks?.count ?? m.markCount
            let r = AppModel.shared.gateway.alert(n == 1 ? L("Apply this redaction mark?") : String(format: L("Apply %d redaction marks?"), n),
                L("What is under the marks will be removed for good. You can undo until the document is closed, but not after it is saved and closed."),
                buttons: [L("Apply"), L("Cancel")], style: .warning, suppressionID: nil, window: window)
            guard r == 0 else { return false }
        }
        return m.run()
    }

    @objc func searchAndRedact(_ s: Any?) {
        guard let d = pdfDoc else { return }
        let m = SearchRedactModel(wc: self, doc: d)
        if let sel = viewer.pdfView.currentSelection?.string?.trimmingCharacters(in: .whitespacesAndNewlines), !sel.isEmpty, sel.count < 200 {
            m.termsText = sel
        }
        DialogPresenter.present(on: window) { close in SearchRedactDialog(model: m, close: close) }
    }

    @objc func removeHiddenInformation(_ s: Any?) {
        guard let d = pdfDoc else { return }
        let m = HiddenInfoModel(wc: self, doc: d)
        m.examine()
        DialogPresenter.present(on: window) { close in HiddenInfoDialog(model: m, close: close) }
    }

    @objc func redactionProperties(_ s: Any?) {
        let ids = comments.selected.filter { $0.kind == .redact }
        DialogPresenter.present(on: window) { close in RedactionLookDialog(controller: self, marks: ids, close: close) }
    }

    @objc func nextRedactionMark(_ s: Any?) { stepRedactionMark(by: (s as? NSMenuItem)?.tag == -1 ? -1 : 1) }
    func stepRedactionMark(by step: Int) {
        let marks = comments.redactionMarks.sorted { ($0.page, -$0.rect.maxY, $0.rect.minX) < ($1.page, -$1.rect.maxY, $1.rect.minX) }
        guard !marks.isEmpty else { return }
        let cur = comments.selected.first.flatMap { s in marks.firstIndex { $0.id == s.id } }
        let next = cur.map { ($0 + step + marks.count) % marks.count } ?? (step > 0 ? 0 : marks.count - 1)
        comments.select([marks[next].id], scrollTo: true)
    }

    /// The name proposed for the redacted copy, and whether plain Save must become Save As (T-A7.52).
    var redactedSaveName: String? {
        guard let d = pdfDoc, d.appliedRedaction else { return nil }
        let name = d.fileURL?.lastPathComponent ?? d.displayName + ".pdf"
        let proposed = redactionSettings.redactedName(name)
        return proposed == name ? nil : proposed
    }

    // MARK: context menu of a mark (T-A7.15, T-A7.38, T-A7.39, T-A7.47)

    func redactionMenuItems(_ a: Annotation, into m: NSMenu) {
        guard a.kind == .redact else { return }
        m.addItem(.separator())
        func add(_ title: String, _ action: Selector, _ obj: Any? = nil) {
            let it = m.addItem(withTitle: title, action: action, keyEquivalent: ""); it.target = self; it.representedObject = obj
        }
        add(L("Apply This Mark…"), #selector(menuApplyMark(_:)), a.id)
        add(L("Apply All Marks…"), #selector(applyRedactions(_:)))
        let codes = NSMenuItem(title: L("Redaction Codes"), action: nil, keyEquivalent: ""); let cm = NSMenu()
        let current = Set(a.redactionLook.overlayText.components(separatedBy: ", "))
        for set in redactionSettings.allCodeSets {
            let si = NSMenuItem(title: set.name, action: nil, keyEquivalent: ""); let sm = NSMenu()
            for code in set.codes {
                let it = sm.addItem(withTitle: code, action: #selector(menuToggleCode(_:)), keyEquivalent: "")
                it.target = self; it.representedObject = [a.id, code]; it.state = current.contains(code) ? .on : .off
            }
            si.submenu = sm; cm.addItem(si)
        }
        codes.submenu = cm; m.addItem(codes)
        add(L("Repeat Mark Across Pages…"), #selector(menuRepeatMark(_:)), a.id)
        add(L("Redaction Properties…"), #selector(redactionProperties(_:)))
        add(L("Use This Look for New Marks"), #selector(menuMarkLookDefault(_:)), a.id)
    }

    @objc func menuApplyMark(_ i: NSMenuItem) {
        guard let id = i.representedObject as? String, let a = comments.annotation(id) else { return }
        applyMarks([a], ask: true)
    }
    @objc func menuToggleCode(_ i: NSMenuItem) {
        guard let v = i.representedObject as? [String], v.count == 2, let a = comments.annotation(v[0]) else { return }
        var b = a
        var look = b.redactionLook
        var codes = look.overlayText.components(separatedBy: ", ").filter { !$0.isEmpty }
        if let k = codes.firstIndex(of: v[1]) { codes.remove(at: k) } else { codes.append(v[1]) }
        look.overlayText = codes.joined(separator: ", ")
        b.redactionLook = look
        comments.commit(L("Change Redaction Code"), upserts: [b])
    }
    @objc func menuRepeatMark(_ i: NSMenuItem) {
        guard let id = i.representedObject as? String, let a = comments.annotation(id), let d = pdfDoc else { return }
        DialogPresenter.present(on: window) { close in RepeatMarkDialog(controller: self, mark: a, pageCount: d.pageCount, close: close) }
    }
    @objc func menuMarkLookDefault(_ i: NSMenuItem) {
        guard let id = i.representedObject as? String, let a = comments.annotation(id) else { return }
        AppModel.shared.settings.update { $0.redaction.look = a.redactionLook; if let c = a.color { $0.redaction.outline = c.hex.replacingOccurrences(of: "#", with: "") } }
    }
}

// MARK: - Apply (T-A7.16–T-A7.19, T-A7.49, T-A7.51, T-A7.53)

final class ApplyRedactionsModel: ObservableObject {
    weak var wc: DocumentWindowController?
    @Published var target = PageTarget(choice: .all)
    @Published var text = true
    @Published var images = true
    @Published var drawings = true
    @Published var removeOverlapping: Bool
    @Published var thenRemoveHidden: Bool
    @Published var error = ""
    /// Only these marks (object numbers); nil = all marks on the chosen pages.
    var only: Set<Int>?
    /// The dialog's choices are kept for next time; quick applies don't change them.
    var rememberChoices = true
    /// A whiteout: its own undo name, and no report unless nothing was found under it.
    var whiteout = false
    private(set) var report: RedactionReport?

    init(wc: DocumentWindowController) {
        self.wc = wc
        let s = AppModel.shared.settings.settings.redaction
        removeOverlapping = s.removeOverlapping
        thenRemoveHidden = s.sanitizeAfterApply
    }

    var markCount: Int { (try? wc?.pdfDoc?.pdfFile()).flatMap { $0.map(RedactionMarks.count) } ?? 0 }

    func run() -> Bool {
        guard let wc, let d = wc.pdfDoc, d.editingAllowed() else { return false }
        error = ""
        do {
            let f = try d.pdfFile()
            if let sec = f.security, !sec.isOwner, !sec.canModify {
                guard d.askOwnerPassword(f, reason: L("doesn’t allow changes")) else { return false }
            }
            let g = try d.pdfFile()
            var pages: [Int]?
            if only == nil, let ctx = wc.pageContext { pages = try ctx.resolve(target) }
            var marks = Redactor.marks(in: g, pages: pages)
            if let only { marks = marks.filter { $0.annotation.map(only.contains) ?? false } }
            guard !marks.isEmpty else { error = L("There are no marks on these pages."); return false }
            var o = RedactionOptions()
            o.text = text; o.images = images; o.drawings = drawings
            o.comments = removeOverlapping; o.formFields = removeOverlapping; o.links = removeOverlapping
            guard text || images || drawings else { error = L("Choose at least one kind of content to remove."); return false }
            let r = try Redactor.apply(g, marks: marks, options: o, producer: AppInfo.producer)
            report = r.report
            if rememberChoices {
                AppModel.shared.settings.update { $0.redaction.removeOverlapping = removeOverlapping; $0.redaction.sanitizeAfterApply = thenRemoveHidden }
            }
            d.replaceData(r.data, actionName: whiteout ? L("Whiteout") : marks.count == 1 ? L("Apply Redaction") : L("Apply Redactions"), keepView: true)
            d.appliedRedaction = true
            AppModel.shared.lastRedactionReport = r.report
            let summary = Self.summary(r.report, marks: marks.count)
            if whiteout {
                if r.report.nothingFound {
                    AppModel.shared.gateway.alert(L("Nothing was found under the whiteout"),
                        L("The area is filled, but no text, picture or drawing was found under it. If something still shows there, it may be part of a scanned page picture that the area only partly covered."),
                        buttons: [L("OK")], style: .informational, suppressionID: nil, window: wc.window)
                }
            } else if thenRemoveHidden {
                DispatchQueue.main.async { [weak wc] in wc?.removeHiddenInformation(nil) }
            } else {
                AppModel.shared.gateway.alert(L("Redaction applied"), summary, buttons: [L("OK")], style: .informational, suppressionID: "redaction-applied", window: wc.window)
            }
            return true
        } catch let e as Redactor.Failure {
            error = e.description
        } catch {
            self.error = errorText(error)
        }
        return false
    }

    static func summary(_ r: RedactionReport, marks: Int) -> String {
        var parts: [String] = []
        if r.glyphs > 0 { parts.append(String(format: L("%d characters"), r.glyphs)) }
        if r.imagesRemoved + r.imagesCut > 0 { parts.append(String(format: L("%d pictures removed or cut"), r.imagesRemoved + r.imagesCut)) }
        if r.drawingsRemoved + r.drawingsCut > 0 { parts.append(String(format: L("%d drawings removed or cut"), r.drawingsRemoved + r.drawingsCut)) }
        if r.annotations > 0 { parts.append(String(format: L("%d comments, links or fields"), r.annotations)) }
        var s = String(format: L("%d marks applied."), marks) + " "
        s += parts.isEmpty ? L("Nothing was under them.") : L("Removed: ") + parts.joined(separator: ", ") + "."
        if !r.rasterised.isEmpty {
            let pages = r.rasterised.keys.sorted().map { String($0 + 1) }.joined(separator: ", ")
            s += " " + String(format: L("Pages %@ couldn’t be cleaned object by object and became pictures (their text is no longer searchable)."), pages)
        }
        s += " " + L("Save the document to keep the result; it is saved as a new copy.")
        return s
    }
}

struct ApplyRedactionsDialog: View {
    @ObservedObject var model: ApplyRedactionsModel
    let close: () -> Void
    var body: some View {
        DialogFrame(title: L("Apply Redactions"), action: L("Apply"), error: $model.error, close: close, run: model.run) {
            Text(model.markCount == 1 ? L("1 mark in this document.") : String(format: L("%d marks in this document."), model.markCount)).foregroundColor(.secondary)
            PageTargetView(target: $model.target, hasSelection: false)
            Section(L("Remove under the marks")) {
                Toggle(L("Text"), isOn: $model.text)
                Toggle(L("Pictures"), isOn: $model.images)
                Toggle(L("Drawings"), isOn: $model.drawings)
                Toggle(L("Comments, links and form fields that overlap a mark"), isOn: $model.removeOverlapping)
            }
            Toggle(L("Then remove hidden information (metadata, attachments, scripts…)"), isOn: $model.thenRemoveHidden)
            Text(L("What is under the marks is removed for good: it can’t be recovered from the saved file. Pages that can’t be cleaned object by object become pictures. The result is saved as a new copy."))
                .font(.caption).foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }
}

// MARK: - Pages, look, repeat

struct RedactPagesDialog: View {
    let ctx: PageContext
    let controller: DocumentWindowController
    let close: () -> Void
    @State var target = PageTarget(choice: .current)
    @State var error = ""
    var body: some View {
        DialogFrame(title: L("Mark Pages for Redaction"), action: L("Mark"), error: $error, close: close, run: run) {
            PageTargetView(target: $target, hasSelection: !ctx.selected.isEmpty)
            Text(L("Everything on these pages will be removed when the marks are applied.")).font(.caption).foregroundColor(.secondary)
        }
    }
    func run() -> Bool {
        do { controller.markPages(try ctx.resolve(target)); return true } catch { self.error = errorText(error); return false }
    }
}

/// How an applied area looks: a colour, blank, or a blurred or pixelated picture (T-A7.14).
enum AreaStyle: Hashable {
    case fill, blank, effect(RedactionLook.Effect)
    static func name(_ e: RedactionLook.Effect) -> String {
        switch e {
        case .blur: return L("Blurred"); case .extraBlur: return L("Blurred strongly")
        case .pixelate: return L("Pixelated"); case .extraPixelate: return L("Pixelated strongly")
        }
    }
}

/// Mark look (T-A7.13–T-A7.15, T-A7.39): the selected marks, or the defaults for new marks.
struct RedactionLookDialog: View {
    let controller: DocumentWindowController
    let marks: [Annotation]
    let close: () -> Void
    @State var look: RedactionLook
    @State var fill: Color
    @State var style: AreaStyle
    @State var textColour: Color
    @State var outline: Color
    @State var autoSize: Bool
    @State var size: Double
    @State var error = ""
    @State var makeDefault = false

    init(controller: DocumentWindowController, marks: [Annotation], close: @escaping () -> Void) {
        self.controller = controller; self.marks = marks; self.close = close
        let s = AppModel.shared.settings.settings.redaction
        let l = marks.first?.redactionLook ?? s.look
        _look = State(initialValue: l)
        _fill = State(initialValue: Color(hex: l.fill ?? "000000"))
        _style = State(initialValue: l.effect.map(AreaStyle.effect) ?? (l.fill == nil ? .blank : .fill))
        _textColour = State(initialValue: Color(hex: l.textColour))
        _outline = State(initialValue: Color(hex: marks.first?.color?.hex ?? s.outline))
        _autoSize = State(initialValue: l.fontSize == nil)
        _size = State(initialValue: l.fontSize ?? 10)
    }

    var body: some View {
        DialogFrame(title: marks.isEmpty ? L("Default Look of Redaction Marks") : L("Redaction Properties"), action: L("OK"), error: $error, close: close, run: run) {
            Section(L("Before applying")) {
                ColorPicker(L("Outline"), selection: $outline, supportsOpacity: false)
            }
            Section(L("After applying")) {
                Picker(L("Area"), selection: $style) {
                    Text(L("Filled with a colour")).tag(AreaStyle.fill)
                    Text(L("Left blank")).tag(AreaStyle.blank)
                    Divider()
                    ForEach(RedactionLook.Effect.allCases, id: \.self) { e in Text(AreaStyle.name(e)).tag(AreaStyle.effect(e)) }
                }
                if style == .fill { ColorPicker(L("Fill"), selection: $fill, supportsOpacity: false) }
                if case .effect = style {
                    Text(L("What is under the mark is still removed from the file; the area then shows a blurred or pixelated picture of it. For text that must not be guessed, a solid fill is the safest."))
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    ColorPicker(L("Fill in other apps"), selection: $fill, supportsOpacity: false)
                        .help(L("Other PDF apps don’t know blur or pixelate; they fill the area with this colour when they apply the mark."))
                }
                TextField(L("Overlay text"), text: $look.overlayText)
                Menu(L("Insert Code")) {
                    ForEach(AppModel.shared.settings.settings.redaction.allCodeSets) { set in
                        Menu(set.name) {
                            ForEach(set.codes, id: \.self) { c in
                                Button(c) { look.overlayText = look.overlayText.isEmpty ? c : look.overlayText + ", " + c }
                            }
                        }
                    }
                }
                ColorPicker(L("Text colour"), selection: $textColour, supportsOpacity: false)
                Toggle(L("Fit text to the area"), isOn: $autoSize)
                if !autoSize { Stepper(String(format: L("Size: %.0f pt"), size), value: $size, in: 4...72) }
                Picker(L("Alignment"), selection: $look.alignment) {
                    Text(L("Left")).tag(RedactionLook.Alignment.left)
                    Text(L("Centre")).tag(RedactionLook.Alignment.center)
                    Text(L("Right")).tag(RedactionLook.Alignment.right)
                }
                Toggle(L("Repeat the text to fill the area"), isOn: $look.repeatText)
            }
            if !marks.isEmpty { Toggle(L("Also use this look for new marks"), isOn: $makeDefault) }
        }
    }

    func run() -> Bool {
        var l = look
        l.fill = style == .blank ? nil : fill.hexString
        if case .effect(let e) = style { l.effect = e } else { l.effect = nil }
        l.textColour = textColour.hexString
        l.fontSize = autoSize ? nil : size
        Self.save(l, outline: outline.hexString, marks: marks, makeDefault: makeDefault, controller: controller)
        return true
    }

    static func save(_ l: RedactionLook, outline out: String, marks: [Annotation], makeDefault: Bool, controller: DocumentWindowController) {
        if marks.isEmpty || makeDefault { AppModel.shared.settings.update { $0.redaction.look = l; $0.redaction.outline = out } }
        if !marks.isEmpty {
            let changed = marks.map { a -> Annotation in var b = a; b.redactionLook = l; b.color = AnnotColor(hex: out); return b }
            controller.comments.commit(L("Change Redaction Properties"), upserts: changed)
        }
    }
}

struct RepeatMarkDialog: View {
    let controller: DocumentWindowController
    let mark: Annotation
    let pageCount: Int
    let close: () -> Void
    @State var from = 1
    @State var to = 1
    @State var subset = RedactionMarks.Subset.all
    @State var error = ""
    var body: some View {
        DialogFrame(title: L("Repeat Mark Across Pages"), action: L("Repeat"), error: $error, close: close, run: run) {
            Stepper(String(format: L("From page %d"), from), value: $from, in: 1...max(1, pageCount))
            Stepper(String(format: L("To page %d"), to), value: $to, in: 1...max(1, pageCount))
            Picker(L("Pages"), selection: $subset) {
                Text(L("All")).tag(RedactionMarks.Subset.all); Text(L("Odd")).tag(RedactionMarks.Subset.odd); Text(L("Even")).tag(RedactionMarks.Subset.even)
            }.pickerStyle(.segmented)
            Text(L("The mark is placed at the same spot on each page.")).font(.caption).foregroundColor(.secondary)
        }.onAppear { to = pageCount }
    }
    func run() -> Bool {
        let pages = RedactionMarks.pages(from: from, to: to, subset: subset, count: pageCount)
        let made = RedactionMarks.repeated(mark, on: pages, author: controller.comments.author)
        guard !made.isEmpty else { error = L("Choose pages other than the mark’s own."); return false }
        controller.comments.commit(String(format: L("Repeat Mark on %d Pages"), made.count), upserts: made)
        return true
    }
}

// MARK: - Search and redact (T-A7.6–T-A7.11, T-A7.45)

final class SearchRedactModel: ObservableObject {
    weak var wc: DocumentWindowController?
    let doc: PDFFileDocument
    @Published var termsText: String
    @Published var query: RedactSearch.Query
    @Published var locale: RedactSearch.Locale
    @Published var target = PageTarget(choice: .all)
    @Published var hits: [RedactSearch.Hit] = []
    @Published var checked: Set<String> = []
    @Published var searched = false
    @Published var error = ""
    @Published var pagesWithoutText = 0
    @Published var overlay = ""

    init(wc: DocumentWindowController, doc: PDFFileDocument) {
        self.wc = wc; self.doc = doc
        let s = AppModel.shared.settings.settings.redaction
        query = s.search
        termsText = s.search.terms.joined(separator: "\n")
        locale = s.locale
        overlay = s.look.overlayText
    }

    var terms: [String] { termsText.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty } }

    func find() {
        error = ""
        var q = query
        q.terms = terms
        guard !q.isEmpty else { error = L("Type words or phrases, or choose patterns to look for."); return }
        guard let pdf = doc.pdf else { return }
        do {
            if let ctx = wc?.pageContext { q.pages = try ctx.resolve(target) }
            hits = try RedactSearch.find(pdf, query: q)
            checked = Set(hits.map(\.id))
            searched = true
            pagesWithoutText = (q.pages ?? Array(0..<pdf.pageCount)).filter { (pdf.page(at: $0)?.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }.count
            q.pages = nil
            AppModel.shared.settings.update { $0.redaction.search = q; $0.redaction.locale = locale }
            if hits.isEmpty { error = L("No text matched.") }
        } catch { self.error = errorText(error) }
    }

    var chosen: [RedactSearch.Hit] { hits.filter { checked.contains($0.id) } }

    /// Marks for the checked hits (T-A7.10: mark for review), or applies them at once.
    func mark(apply: Bool) -> Bool {
        guard let wc, !chosen.isEmpty else { error = L("Check the results to redact."); return false }
        var look = AppModel.shared.settings.settings.redaction.look
        look.overlayText = overlay
        let s = AppModel.shared.settings.settings.redaction
        let made = chosen.map { h -> Annotation in
            var a = Annotation.redactionMark(page: h.page, quads: h.rects.map { Annotation.quad($0.insetBy(dx: -0.5, dy: -0.5)) }, look: look,
                                             author: wc.comments.author, outline: AnnotColor(hex: s.outline) ?? .red, contents: h.text)
            a.subject = L("Redact")
            return a
        }
        guard wc.comments.commit(String(format: L("Mark %d Search Results for Redaction"), made.count), upserts: made) else { return false }
        if apply {
            let ids = Set(made.map(\.id))
            return wc.applyMarks(wc.comments.redactionMarks.filter { ids.contains($0.id) }, ask: true)
        }
        return true
    }

    func loadList() {
        guard let url = AppModel.shared.gateway.chooseItems(folders: false, types: [.plainText, .commaSeparatedText], multiple: false)?.first,
              let s = try? String(contentsOf: url, encoding: .utf8) else { return }
        let words = s.components(separatedBy: .newlines).flatMap { $0.components(separatedBy: url.pathExtension.lowercased() == "csv" ? "," : "\n") }
            .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        guard words.count <= 5000 else { error = L("The list is too long: at most 5,000 words or phrases."); return }
        termsText = (terms + words).joined(separator: "\n")
    }

    func saveList() {
        guard !terms.isEmpty, let url = AppModel.shared.gateway.saveLocation(suggestedName: L("Redaction words") + ".txt", types: [.plainText]) else { return }
        do { try terms.joined(separator: "\n").write(to: url, atomically: true, encoding: .utf8) } catch { self.error = errorText(error) }
    }
}

struct SearchRedactDialog: View {
    @ObservedObject var model: SearchRedactModel
    let close: () -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(L("Search and Redact")).font(.headline)
            HStack(alignment: .top, spacing: 14) {
                Form {
                    Section(L("Words or phrases (one per line)")) {
                        TextEditor(text: $model.termsText).font(.body).frame(minHeight: 70, maxHeight: 110)
                        HStack {
                            Button(L("Load List…"), action: model.loadList)
                            Button(L("Save List…"), action: model.saveList).disabled(model.terms.isEmpty)
                        }
                        Toggle(L("Match case"), isOn: $model.query.matchCase)
                        Toggle(L("Whole words only"), isOn: $model.query.wholeWords)
                        Toggle(L("Regular expressions"), isOn: $model.query.regex)
                        Toggle(L("Mark the whole word around a hit"), isOn: $model.query.wholeWordAroundHit)
                    }
                    Section(L("Patterns")) {
                        Picker(L("Region"), selection: $model.locale) {
                            ForEach(RedactSearch.Locale.allCases) { Text($0.title).tag($0) }
                        }
                        ForEach(model.locale.patterns) { p in
                            Toggle(isOn: Binding(get: { model.query.patterns.contains(p) },
                                                 set: { on in if on { model.query.patterns.insert(p) } else { model.query.patterns.remove(p) } })) {
                                VStack(alignment: .leading) { Text(p.title); Text(p.example).font(.caption).foregroundColor(.secondary) }
                            }
                        }
                    }
                    PageTargetView(target: $model.target, hasSelection: false)
                    TextField(L("Overlay text"), text: $model.overlay)
                }.formStyle(.grouped).frame(width: 340)
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Button(L("Find")) { model.find() }.keyboardShortcut(.defaultAction)
                        Spacer()
                        if !model.hits.isEmpty {
                            Text(String(format: L("%d of %d checked"), model.checked.count, model.hits.count)).foregroundColor(.secondary).font(.caption)
                            Button(L("All")) { model.checked = Set(model.hits.map(\.id)) }
                            Button(L("None")) { model.checked = [] }
                        }
                    }
                    List(model.hits) { h in
                        Toggle(isOn: Binding(get: { model.checked.contains(h.id) },
                                             set: { on in if on { model.checked.insert(h.id) } else { model.checked.remove(h.id) } })) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(h.text).bold()
                                Text(String(format: L("Page %d · %@"), h.page + 1, h.source)).font(.caption).foregroundColor(.secondary)
                                Text(h.context).font(.caption).lineLimit(2)
                            }
                        }
                        .contextMenu { Button(L("Show on Page")) { model.wc?.viewer.go(toPage: h.page) } }
                    }.frame(minWidth: 320, minHeight: 280)
                    if model.searched, model.pagesWithoutText > 0 {
                        HStack {
                            Text(String(format: L("%d pages have no text to search; make them searchable first to find words on them."), model.pagesWithoutText))
                                .font(.caption).foregroundColor(.orange).fixedSize(horizontal: false, vertical: true)
                            Button(L("Make Searchable…")) { close(); model.wc?.makeSearchable(nil) }.controlSize(.small)
                        }
                    }
                }
            }
            if !model.error.isEmpty { Text(model.error).foregroundColor(model.hits.isEmpty && model.searched ? .secondary : .red).font(.callout) }
            HStack {
                Spacer()
                Button(L("Close"), role: .cancel, action: close).keyboardShortcut(.cancelAction)
                Button(L("Mark Checked")) { if model.mark(apply: false) { close() } }.disabled(model.checked.isEmpty)
                Button(L("Redact Checked Now…")) { if model.mark(apply: true) { close() } }.disabled(model.checked.isEmpty)
            }
        }.padding(16).frame(minWidth: 720, minHeight: 520)
    }
}

// MARK: - Remove Hidden Information (T-A7.25–T-A7.27, T-A7.58)

final class HiddenInfoModel: ObservableObject {
    weak var wc: DocumentWindowController?
    let doc: PDFFileDocument
    @Published var found: [DocumentSanitizer.Finding] = []
    @Published var chosen: Set<DocumentSanitizer.Kind> = []
    @Published var error = ""
    @Published var signed = false
    private(set) var removed: [DocumentSanitizer.Finding] = []

    init(wc: DocumentWindowController, doc: PDFFileDocument) { self.wc = wc; self.doc = doc }

    func examine() {
        guard let f = try? doc.pdfFile() else { return }
        found = DocumentSanitizer.examine(f)
        let usual = AppModel.shared.settings.settings.redaction.sanitizeKinds
        chosen = Set(found.map(\.kind)).intersection(usual)
        signed = PDFOptimizer.isSigned(f)
    }

    func run() -> Bool {
        error = ""
        guard !chosen.isEmpty else { error = L("Choose what to remove."); return false }
        guard doc.editingAllowed() else { return false }
        do {
            let f = try doc.pdfFile()
            if let sec = f.security, !sec.isOwner, !sec.canModify {
                guard doc.askOwnerPassword(f, reason: L("doesn’t allow changes")) else { return false }
            }
            let r = try DocumentSanitizer.apply(try doc.pdfFile(), kinds: chosen, producer: AppInfo.producer)
            removed = r.removed
            let ticked = chosen
            AppModel.shared.settings.update { s in
                // Kinds the user left unticked stay unticked next time; kinds not present keep their state.
                let present = Set(self.found.map(\.kind))
                s.redaction.sanitizeKinds = s.redaction.sanitizeKinds.subtracting(present).union(ticked)
            }
            doc.replaceData(r.data, actionName: L("Remove Hidden Information"), keepView: true)
            return true
        } catch { self.error = errorText(error) }
        return false
    }
}

struct HiddenInfoDialog: View {
    @ObservedObject var model: HiddenInfoModel
    let close: () -> Void
    var body: some View {
        DialogFrame(title: L("Remove Hidden Information"), action: L("Remove"), error: $model.error, close: close, run: model.run) {
            if model.found.isEmpty {
                Text(L("No hidden information was found in this document.")).foregroundColor(.secondary)
            } else {
                HStack {
                    Text(L("Found in this document:")).foregroundColor(.secondary)
                    Spacer()
                    Button(L("Select All")) { model.chosen = Set(model.found.map(\.kind)) }.controlSize(.small)
                }
                ForEach(model.found, id: \.kind) { f in
                    Toggle(isOn: Binding(get: { model.chosen.contains(f.kind) },
                                         set: { on in if on { model.chosen.insert(f.kind) } else { model.chosen.remove(f.kind) } })) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("\(f.kind.title) (\(f.count))")
                            Text(f.kind.explanation).font(.caption).foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                let absent = DocumentSanitizer.Kind.allCases.filter { k in !model.found.contains { $0.kind == k } }
                if !absent.isEmpty {
                    Text(L("Not found: ") + absent.map(\.title).joined(separator: ", ")).font(.caption).foregroundColor(.secondary)
                }
                if model.signed {
                    Text(L("This document is signed: removing anything breaks its signatures.")).font(.caption).foregroundColor(.orange)
                }
                Text(L("The whole file is rewritten, so earlier versions kept inside it go too. Save the document to keep the result."))
                    .font(.caption).foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

// MARK: - Colour helpers

extension Color {
    init(hex: String) {
        let c = AnnotColor(hex: hex) ?? .black
        self.init(red: c.r, green: c.g, blue: c.b)
    }
    var hexString: String {
        let c = NSColor(self).usingColorSpace(.sRGB) ?? .black
        return String(format: "%02X%02X%02X", Int((c.redComponent * 255).rounded()), Int((c.greenComponent * 255).rounded()), Int((c.blueComponent * 255).rounded()))
    }
}
