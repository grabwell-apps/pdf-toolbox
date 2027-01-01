import AppKit
import SwiftUI
import PDFKit
import UniformTypeIdentifiers
import PDFToolboxCore

/// The Forms menu, the forms bar and the Fields pane (M5).
extension DocumentWindowController {
    func setupForms() {
        let f = forms
        viewer.forms = f
        viewer.pdfView.forms = f
        let list = FieldListModel(controller: f)
        sidebar.installPane(NSHostingView(rootView: FieldListView(model: list)), as: .fields)
        f.onChange = { [weak list] in list?.reload() }
        viewer.applyPageBoxes()
        // A document that opens with scripts runs its Open action (T-A5.45) once the window is up.
        DispatchQueue.main.async { [weak self] in self?.runOpenAction() }
    }

    func runOpenAction() {
        guard let d = pdfDoc, let f = try? d.pdfFile(), forms.hasFields || f.catalog["OpenAction"] != nil else { return }
        if let oa = f.dict(f.catalog["OpenAction"]), f.resolve(oa["S"]).nameValue == "JavaScript",
           let js = f.resolve(oa["JS"]).textValue ?? (try? f.streamData(f.resolve(oa["JS"]))).map({ String(decoding: $0, as: UTF8.self) }),
           forms.session.host != nil {
            forms.host.runAction(js, event: FormEvent(name: .open, target: "", value: ""), session: forms.session)
            forms.applyScriptRequests()
        }
    }

    /// The forms bar text (T-A5.3): "This PDF has fillable fields. 3 of 12 filled."
    var formBarText: String {
        let p = forms.session.progress
        let kind = forms.form.hasXFA ? L("This is a static XFA form: you can fill it here, and saving makes it an ordinary PDF form.")
                                     : L("This PDF has fillable fields.")
        return kind + " " + String(format: L("%d of %d filled."), p.filled, p.total)
    }

    // MARK: filling

    @objc func toggleFormHighlight(_ s: Any?) { forms.updateSettings { $0.highlightFields.toggle() }; forms.refreshOverlays(); refreshNotices() }
    @objc func clearForm(_ s: Any?) { forms.reset(nil, exclude: false, ask: true) }
    @objc func resetSelectedFields(_ s: Any?) {
        let names = forms.selectedFields.map(\.name)
        if !names.isEmpty { forms.reset(names, exclude: false, ask: true) }
    }
    @objc func nextField(_ s: Any?) { forms.focus(FormNavigation.next(after: forms.focused, in: forms.tabOrder)) }

    // MARK: data

    @objc func importFormData(_ s: Any?) {
        let types = ["fdf", "xfdf", "xml", "csv", "txt"].compactMap { UTType(filenameExtension: $0) }
        guard let url = AppModel.shared.gateway.chooseItems(folders: false, types: types, multiple: false)?.first else { return }
        importFormData(from: url)
    }

    /// Imports values from a data file (T-A5.48): the format follows the extension; a table with several rows asks
    /// which row; a notice says how many fields were filled and which names had no field.
    @discardableResult
    func importFormData(from url: URL, row: Int? = nil) -> Bool {
        guard let data = try? Data(contentsOf: url) else { return false }
        let ext = url.pathExtension.lowercased()
        let format: FormData.Format = ext == "txt" ? .text : FormData.Format(rawValue: ext) ?? .fdf
        var pick = row ?? 0
        if row == nil, format == .csv || format == .text {
            let t = FormData.rows(data, separator: format == .csv ? "," : "\t")
            if t.rows.count > 1 {
                guard let answer = AppModel.shared.gateway.ask(L("Which row?"), String(format: L("The file has %d rows of data. Type the number of the row to fill in (1 = the first row under the names)."), t.rows.count),
                                                               placeholder: "1", initial: "1", okTitle: L("Import")),
                      let n = Int(answer), n >= 1, n <= t.rows.count else { return false }
                pick = n - 1
            }
        }
        do {
            let pairs = try FormData.read(data, format: format, row: pick)
            let m = FormData.match(pairs, to: forms.form)
            guard !m.values.isEmpty else {
                AppModel.shared.gateway.alert(L("No fields were filled"), L("None of the names in the file match a field of this form."), buttons: [L("OK")], style: .warning, suppressionID: nil, window: window)
                return false
            }
            let s = forms.session
            var updated = s.set(m.values)
            for n in m.values.keys where !updated.contains(n) { updated.append(n) }
            forms.save(updated, actionName: L("Import Form Data"))
            var detail = String(format: L("%d fields were filled."), m.values.count)
            if !m.unmatched.isEmpty { detail += " " + String(format: L("No field for: %@."), m.unmatched.prefix(10).joined(separator: ", ")) }
            viewer.showTip(detail)
            return true
        } catch {
            AppModel.shared.gateway.alert(L("The data couldn’t be read"), errorText(error), buttons: [L("OK")], style: .warning, suppressionID: nil, window: window)
            return false
        }
    }

    @objc func exportFormData(_ s: Any?) {
        guard let d = pdfDoc else { return }
        let base: String = d.fileURL?.deletingPathExtension().lastPathComponent ?? d.displayName ?? "Form"
        let types = FormData.Format.allCases.compactMap { UTType(filenameExtension: $0.fileExtension) }
        guard let url = AppModel.shared.gateway.saveLocation(suggestedName: base + ".fdf", types: types) else { return }
        exportFormData(to: url)
    }

    /// Exports values (T-A5.49) in the format the file name ends with.
    @discardableResult
    func exportFormData(to url: URL, options: FormData.ExportOptions = FormData.ExportOptions()) -> Bool {
        guard let d = pdfDoc else { return false }
        let ext = url.pathExtension.lowercased()
        let format: FormData.Format = ext == "txt" ? .text : FormData.Format(rawValue: ext) ?? .fdf
        var form = forms.form
        for i in form.fields.indices { form.fields[i] = forms.session.withValue(form.fields[i]) }
        let data = FormData.export(form, format: format, fileName: d.fileURL?.lastPathComponent ?? d.displayName, options: options)
        do { try data.write(to: url); AppModel.shared.gateway.afterSaving([url], open: false); return true }
        catch { AppModel.shared.gateway.alert(L("The data couldn’t be saved"), errorText(error), buttons: [L("OK")], style: .warning, suppressionID: nil, window: window); return false }
    }

    /// E-mail Form Data (T-A5.51): the data as FDF attached to a new message in the mail app.
    @objc func emailFormData(_ s: Any?) {
        guard let d = pdfDoc else { return }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("GPDF-mail-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent((d.fileURL?.deletingPathExtension().lastPathComponent ?? "Form") + " data.fdf")
        guard exportFormDataQuietly(to: url) else { return }
        FormSubmit.mail(to: "", subject: String(format: L("Form data from %@"), d.displayName), body: L("The filled-in form data is attached."), attachment: url)
    }
    func exportFormDataQuietly(to url: URL) -> Bool {
        guard let d = pdfDoc else { return false }
        var form = forms.form
        for i in form.fields.indices { form.fields[i] = forms.session.withValue(form.fields[i]) }
        let ext = url.pathExtension.lowercased()
        let data = FormData.export(form, format: ext == "txt" ? .text : FormData.Format(rawValue: ext) ?? .fdf, fileName: d.fileURL?.lastPathComponent ?? d.displayName)
        return (try? data.write(to: url)) != nil
    }

    // MARK: flatten, unlock

    /// Flatten Form Fields (T-A5.13, T-A5.14): flatten or remove, on all or chosen pages; signatures warn first.
    /// Forms > Print Form Fields Only… (T-A5.64): prints just the values, for pre-printed paper.
    @objc func printFormFieldsOnly(_ s: Any?) {
        guard let d = pdfDoc, d.allow(L("printing"), { $0.canPrint }), let f = try? d.pdfFile() else { return }
        forms.endEditing(commit: true)
        guard let data = try? FormWriter.fieldsOnly(f, producer: AppInfo.producer), let copy = PDFDocument(data: data) else { return }
        lastFieldsOnlyPrint = data
        guard !AppModel.shared.isSelfTest, let op = copy.printOperation(for: d.printInfo, scalingMode: .pageScaleToFit, autoRotate: true) else { return }
        op.jobTitle = d.displayName
        op.runModal(for: window!, delegate: nil, didRun: nil, contextInfo: nil)
    }
    var lastFieldsOnlyPrint: Data? {
        get { objc_getAssociatedObject(self, &FieldsOnlyKey.k) as? Data }
        set { objc_setAssociatedObject(self, &FieldsOnlyKey.k, newValue, .OBJC_ASSOCIATION_RETAIN) }
    }

    @objc func flattenFormFields(_ s: Any?) {
        let pageCount = viewer.pdfView.document?.pageCount ?? 1
        let v = FlattenFieldsDialog(pageCount: pageCount)
        guard let choice = v.run(window: window) else { return }
        flattenFormFields(mode: choice.mode, pages: choice.pages)
    }
    @discardableResult
    func flattenFormFields(mode: FormWriter.FieldFlatten, pages: [Int]?) -> Bool {
        guard let d = pdfDoc else { return false }
        if forms.form.fields.contains(where: { $0.kind == .signature && $0.value != .none }) {
            let r = AppModel.shared.gateway.alert(L("This form is signed"), L("Flattening draws the signature fields into the pages; the signatures can no longer be checked."),
                                                  buttons: [L("Flatten"), L("Cancel")], style: .warning, suppressionID: nil, window: window)
            if r != 0 { return false }
        }
        forms.endEditing(commit: true)
        let ok = d.changeCommentData(mode == .flatten ? L("Flatten Form Fields") : L("Remove Form Fields"), needs: { $0.canModify },
                                     why: L("doesn’t allow changing the document")) { f in
            try FormWriter.flatten(f, pages: pages, mode: mode, name: d.displayName, producer: AppInfo.producer)
        }
        forms.afterChange()
        return ok
    }
    @objc func unlockFormFields(_ s: Any?) {
        guard let d = pdfDoc else { return }
        _ = d.changeCommentData(L("Remove Read-Only Flags"), needs: { $0.canAnnotate && $0.canModify }, why: L("doesn’t allow changing form fields")) { f in
            try FormWriter.clearReadOnly(f, name: d.displayName, producer: AppInfo.producer)
        }
        forms.afterChange()
    }

    // MARK: form editing

    @objc func togglePrepareForm(_ s: Any?) {
        forms.setMode(forms.mode == .design ? .fill : .design)
        viewer.showTip(forms.mode == .design ? L("Form editing: choose a field tool in Forms > Add Field, or select fields to move, resize and change them.") : "")
    }
    @objc func chooseFieldTool(_ i: NSMenuItem) {
        guard let r = i.representedObject as? String, let t = FieldTool(rawValue: r) else { return }
        forms.setTool(forms.tool == t ? nil : t)
    }
    @objc func fieldProperties(_ s: Any?) {
        if forms.mode != .design { forms.setMode(.design) }
        if forms.selection.isEmpty, let f = forms.focused { forms.select([f]) }
        forms.showInspector()
    }
    @objc func alignFields(_ i: NSMenuItem) { forms.align(Arrange.Align.allCases[min(max(i.tag, 0), 5)]) }
    @objc func distributeFields(_ i: NSMenuItem) { forms.distribute(horizontally: i.tag == 0) }
    @objc func sameSizeFields(_ i: NSMenuItem) { forms.sameSize(width: i.tag != 2, height: i.tag != 1) }
    @objc func centreFields(_ i: NSMenuItem) { forms.centreOnPage(horizontally: i.tag != 2, vertically: i.tag != 1) }
    @objc func duplicateFields(_ s: Any?) { forms.duplicate() }
    @objc func copyFields(_ s: Any?) { forms.copySelected() }
    @objc func pasteFields(_ s: Any?) { forms.paste(linked: false) }
    @objc func pasteLinkedFields(_ s: Any?) { forms.paste(linked: true) }
    @objc func multipleCopies(_ s: Any?) {
        guard let a = AppModel.shared.gateway.ask(L("Create Multiple Copies"), L("Copies down × across, and the gap between them in points (for example “3 × 2, 6”)."),
                                                  placeholder: "3 × 2, 6", initial: "2 × 1, 6", okTitle: L("Create")) else { return }
        let nums = a.split(whereSeparator: { !$0.isNumber && $0 != "." }).compactMap { Double($0) }
        guard nums.count >= 2 else { return }
        _ = forms.makeCopies(down: Int(nums[0]), across: Int(nums[1]), gapX: nums.count > 2 ? nums[2] : 6, gapY: nums.count > 2 ? nums[2] : 6)
    }
    @objc func duplicateFieldsOnPages(_ s: Any?) {
        let n = viewer.pdfView.document?.pageCount ?? 1
        guard let a = AppModel.shared.gateway.ask(L("Duplicate on Pages"), L("Pages to put linked copies on (for example “2-5, 8”, or “all”, “odd”, “even”)."),
                                                  placeholder: "all", initial: "all", okTitle: L("Duplicate")) else { return }
        let pages: [Int]
        switch a.lowercased().trimmingCharacters(in: .whitespaces) {
        case "all", "": pages = Array(0..<n)
        case "odd": pages = stride(from: 0, to: n, by: 2).map { $0 }
        case "even": pages = stride(from: 1, to: n, by: 2).map { $0 }
        default: pages = (try? PageRange.parse(a, pageCount: n))?.pages ?? []
        }
        forms.duplicateOnPages(pages)
    }
    @objc func setTabOrderMenu(_ i: NSMenuItem) {
        let orders: [TabOrder] = [.rows, .columns, .structure, .unspecified]
        forms.setTabOrder(orders[min(max(i.tag, 0), 3)])
    }
    @objc func orderTabsByClicking(_ s: Any?) { forms.startTabClicks() }
    @objc func toggleTabNumbers(_ s: Any?) { forms.showTabNumbers.toggle(); if forms.showTabNumbers { forms.setMode(.design) }; forms.refreshOverlays() }
    @objc func makeFieldDefault(_ s: Any?) {
        guard let f = forms.selectedFields.first, let w = f.widgets.first else { return }
        FieldDefaults.shared[FieldDefaults.tool(for: f)] = .init(flags: f.flags.subtracting([.readOnly]), textStyle: f.textStyle, alignment: f.alignment, look: w.look)
        viewer.showTip(String(format: L("New %@s get these properties."), FieldDefaults.tool(for: f).title))
    }
    @objc func calculationOrderDialog(_ s: Any?) {
        let calc = forms.session.calculationOrder
        guard !calc.isEmpty else { return }
        let dlg = OrderListDialog(title: L("Calculation Order"), message: L("Calculated fields run in this order. Put a field after the fields it reads."), items: calc)
        guard let order = dlg.run(window: window), order != calc else { return }
        pdfDoc?.changeForm(L("Calculation Order"), FormWriter.Changes(calculationOrder: order))
        forms.afterChange()
    }
    /// Add Tooltip (T-A5.71): every field without a description gets one from its name.
    @objc func addTooltips(_ s: Any?) {
        let ups = forms.form.fields.filter { ($0.tooltip ?? "").isEmpty && $0.kind != .pushButton }.map { f -> FormField in
            var g = f
            g.tooltip = f.partialName.replacingOccurrences(of: "_", with: " ")
            return g
        }
        guard !ups.isEmpty else { viewer.showTip(L("Every field already has a tooltip.")); return }
        pdfDoc?.changeForm(L("Add Tooltips"), FormWriter.Changes(upserts: ups))
        forms.afterChange()
    }

    /// Inherit Properties (T-A5.70): the next field clicked gives its properties to the selected fields.
    @objc func inheritFieldProperties(_ s: Any?) {
        guard !forms.selection.isEmpty else { return }
        forms.inheriting = true
        viewer.showTip(L("Click the field whose properties the selected fields should take. Esc cancels."))
    }

    /// Select Fields of a kind (T-A5.10): every field of the chosen kind on every page, or all fields.
    @objc func selectFieldsOfKind(_ s: Any?) {
        let kind = ((s as? NSMenuItem)?.representedObject as? String).flatMap(FieldKind.init(rawValue:))
        forms.setMode(.design)
        forms.select(forms.form.fields.filter { kind == nil || $0.kind == kind }.flatMap { f in
            f.widgets.indices.compactMap { forms.stop(f.name, widget: $0) }
        })
    }

    /// Migrate Typewritten Text (T-A5.87): typewriter and text-box comments sitting over form fields become the
    /// fields' values ("x", "✓" or "✔" ticks a check box), and the comments are removed. One undo step.
    @objc func migrateTypewriterText(_ s: Any?) {
        guard let d = pdfDoc, let file = try? d.pdfFile() else { return }
        let fields = forms.form.fields.filter { !$0.isReadOnly && ($0.kind == .text || $0.kind == .checkBox || $0.kind == .comboBox) }
        var values: [String: FieldValue] = [:], moved: [Annotation] = []
        for a in AnnotationReader.read(file) where a.kind == .freeText && (a.intent == nil || a.intent == "FreeTextTypeWriter") {
            let text = a.contents.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { continue }
            let c = CGPoint(x: a.rect.midX, y: a.rect.midY)
            for f in fields where values[f.name] == nil {
                guard let w = f.widgets.first(where: { $0.page == a.page && $0.rect.insetBy(dx: -3, dy: -3).contains(c) }) else { continue }
                if f.kind == .checkBox {
                    guard ["x", "✓", "✔", "✗", "✘"].contains(text.lowercased()), let on = w.onState else { break }
                    values[f.name] = .state(on)
                } else if f.kind == .comboBox, !f.flags.contains(.edit), !f.options.contains(where: { $0.export == text || $0.display == text }) {
                    break
                } else {
                    values[f.name] = .text(f.flags.contains(.multiline) ? text : text.replacingOccurrences(of: "\n", with: " "))
                }
                moved.append(a)
                break
            }
        }
        guard !moved.isEmpty else {
            AppModel.shared.gateway.alert(L("Migrate Typewritten Text"), L("No typewritten text was found over form fields."), window: window)
            return
        }
        let go = AppModel.shared.gateway.alert(L("Migrate Typewritten Text"),
            String(format: L("Move the text of %d typewritten comments into the form fields under them? The comments are removed."), moved.count),
            buttons: [L("Move Text"), L("Cancel")], window: window)
        guard go == 0 else { return }
        d.changeCommentData(L("Migrate Typewritten Text"), needs: { $0.canAnnotate && $0.canFillForms },
                            why: L("doesn’t allow filling in forms")) { f in
            let mid = try AnnotationWriter.apply(.init(deletions: moved), to: f, name: d.displayName, producer: AppInfo.producer)
            return try FormWriter.apply(FormWriter.Changes(values: values), to: PDFFile(data: mid), name: d.displayName, producer: AppInfo.producer)
        }
        forms.afterChange()
        viewer.showTip(String(format: L("%d fields filled from typewritten text."), values.count))
    }

    // MARK: scripts

    @objc func javaScriptConsole(_ s: Any?) { JSConsoleWindow.show(for: forms) }

    // MARK: menu state

    func validateFormItem(_ item: NSMenuItem) -> Bool? {
        let f = forms
        let has = f.hasFields
        let design = f.mode == .design
        let sel = f.selection.count
        switch item.action {
        case #selector(toggleFormHighlight(_:)): item.state = f.settings.highlightFields ? .on : .off; return has
        case #selector(clearForm(_:)), #selector(exportFormData(_:)), #selector(emailFormData(_:)), #selector(nextField(_:)): return has
        case #selector(importFormData(_:)): return has
        case #selector(flattenFormFields(_:)), #selector(printFormFieldsOnly(_:)): return has
        case #selector(inheritFieldProperties(_:)): return design && sel > 0
        case #selector(selectFieldsOfKind(_:)): return has
        case #selector(migrateTypewriterText(_:)): return has
        case #selector(unlockFormFields(_:)): return f.form.fields.contains(where: \.isReadOnly)
        case #selector(togglePrepareForm(_:)): item.state = design ? .on : .off; return true
        case #selector(detectFormFields(_:)): return pdfDoc != nil
        case #selector(toggleDesignerAssistant(_:)): item.state = f.settings.designerAssistant ? .on : .off; return true
        case #selector(chooseFieldTool(_:)): item.state = (item.representedObject as? String) == f.tool?.rawValue ? .on : .off; return true
        case #selector(fieldProperties(_:)): return sel > 0 || f.focused != nil
        case #selector(resetSelectedFields(_:)): return sel > 0
        // Align and same size need two or more fields, distribute three.
        case #selector(alignFields(_:)), #selector(sameSizeFields(_:)): return design && sel >= 2
        case #selector(distributeFields(_:)): return design && sel >= 3
        case #selector(centreFields(_:)), #selector(duplicateFields(_:)), #selector(copyFields(_:)), #selector(multipleCopies(_:)),
             #selector(duplicateFieldsOnPages(_:)): return design && sel >= 1
        case #selector(makeFieldDefault(_:)): return design && Set(f.selectedFields.map(\.name)).count == 1
        case #selector(pasteFields(_:)), #selector(pasteLinkedFields(_:)): return design && !FormController.clipboard.isEmpty
        case #selector(setTabOrderMenu(_:)), #selector(orderTabsByClicking(_:)): return has
        case #selector(toggleTabNumbers(_:)): item.state = f.showTabNumbers ? .on : .off; return has
        case #selector(calculationOrderDialog(_:)): return !f.session.calculationOrder.isEmpty
        case #selector(addTooltips(_:)): return has
        case #selector(javaScriptConsole(_:)): return true
        default: return nil
        }
    }
}

/// Forms menu items (built in MainMenu).
enum FormMenus {
    static func toolMenu() -> NSMenu {
        let m = NSMenu(title: L("Add Field"))
        for t in FieldTool.allCases {
            let i = NSMenuItem(title: t.title, action: #selector(DocumentWindowController.chooseFieldTool(_:)), keyEquivalent: "")
            i.representedObject = t.rawValue
            i.image = NSImage(systemSymbolName: t.symbol, accessibilityDescription: nil)
            m.addItem(i)
        }
        return m
    }
}

// MARK: - Fields pane (T-A5.46)

final class FieldListModel: ObservableObject {
    weak var controller: FormController?
    struct Row: Identifiable, Hashable { var id: String; var name: String; var kind: String; var page: Int; var symbol: String; var widget: Int }
    @Published var rows: [Row] = []
    @Published var filled = ""
    init(controller: FormController) { self.controller = controller; reload() }
    func reload() {
        guard let c = controller else { return }
        var out: [Row] = []
        for f in c.form.fields {
            let tool = FieldDefaults.tool(for: f)
            for (i, w) in f.widgets.enumerated() {
                let label: String = f.widgets.count > 1 ? "\(f.name) (\(i + 1))" : f.name
                out.append(Row(id: "\(f.name)#\(i)", name: label, kind: tool.title, page: w.page, symbol: tool.symbol, widget: i))
            }
        }
        out.sort { (a: Row, b: Row) -> Bool in
            if a.page != b.page { return a.page < b.page }
            return a.name.localizedStandardCompare(b.name) == .orderedAscending
        }
        rows = out
        let p = c.session.progress
        filled = rows.isEmpty ? "" : String(format: L("%d of %d filled"), p.filled, p.total)
    }
    func pick(_ r: Row) {
        guard let c = controller, let s = c.stop(String(r.id.split(separator: "#").dropLast().joined(separator: "#")), widget: r.widget) else { return }
        if c.mode == .design { c.select([s], scrollTo: true) } else { c.focus(s) }
    }
}

struct FieldListView: View {
    @ObservedObject var model: FieldListModel
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if model.rows.isEmpty {
                Text(L("This document has no form fields. Choose Forms > Prepare Form to add some.")).foregroundStyle(.secondary).padding()
                Spacer()
            } else {
                Text(model.filled).font(.caption).foregroundStyle(.secondary).padding(.horizontal, 8)
                List {
                    ForEach(Array(Set(model.rows.map(\.page))).sorted(), id: \.self) { p in
                        Section(String(format: L("Page %d"), p + 1)) {
                            ForEach(model.rows.filter { $0.page == p }) { r in
                                Button { model.pick(r) } label: {
                                    Label { VStack(alignment: .leading) { Text(r.name); Text(r.kind).font(.caption2).foregroundStyle(.secondary) } } icon: { Image(systemName: r.symbol) }
                                }.buttonStyle(.plain)
                            }
                        }
                    }
                }
            }
        }
    }
}

// MARK: - dialogs

/// Flatten Form Fields: flatten or remove, all pages or a range.
final class FlattenFieldsDialog {
    let pageCount: Int
    init(pageCount: Int) { self.pageCount = pageCount }
    func run(window: NSWindow?) -> (mode: FormWriter.FieldFlatten, pages: [Int]?)? {
        let a = NSAlert()
        a.messageText = L("Flatten Form Fields")
        a.informativeText = L("Flattening draws the fields and their values into the pages; they can no longer be filled in. Removing deletes the fields and their values.")
        let mode = NSPopUpButton(frame: .zero, pullsDown: false)
        mode.addItems(withTitles: [L("Flatten fields into the page"), L("Remove the fields")])
        let pages = NSTextField(string: "")
        pages.placeholderString = L("All pages, or e.g. 1-3, 5")
        let stack = NSStackView(views: [mode, pages])
        stack.orientation = .vertical; stack.alignment = .leading
        stack.frame = NSRect(x: 0, y: 0, width: 300, height: 56)
        pages.widthAnchor.constraint(equalToConstant: 300).isActive = true
        a.accessoryView = stack
        a.addButton(withTitle: L("Flatten")); a.addButton(withTitle: L("Cancel"))
        if AppModel.shared.isSelfTest { return (.flatten, nil) }
        guard a.runModal() == .alertFirstButtonReturn else { return nil }
        let text = pages.stringValue.trimmingCharacters(in: .whitespaces)
        let list = text.isEmpty ? nil : (try? PageRange.parse(text, pageCount: pageCount))?.pages
        return (mode.indexOfSelectedItem == 0 ? .flatten : .remove, list)
    }
}

/// A list to reorder with Move Up / Move Down (calculation order).
final class OrderListDialog: NSObject, NSTableViewDataSource, NSTableViewDelegate {
    let title: String, message: String
    var items: [String]
    let table = NSTableView()
    init(title: String, message: String, items: [String]) { self.title = title; self.message = message; self.items = items }
    func run(window: NSWindow?) -> [String]? {
        if AppModel.shared.isSelfTest { return items }
        let a = NSAlert()
        a.messageText = title; a.informativeText = message
        let col = NSTableColumn(identifier: .init("n")); col.width = 260; table.addTableColumn(col)
        table.headerView = nil; table.dataSource = self; table.delegate = self
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 30, width: 300, height: 180)); scroll.documentView = table; scroll.hasVerticalScroller = true
        let up = NSButton(title: L("Move Up"), target: self, action: #selector(moveUp)); up.frame = NSRect(x: 0, y: 0, width: 100, height: 24)
        let down = NSButton(title: L("Move Down"), target: self, action: #selector(moveDown)); down.frame = NSRect(x: 110, y: 0, width: 100, height: 24)
        let box = NSView(frame: NSRect(x: 0, y: 0, width: 300, height: 212)); box.addSubview(scroll); box.addSubview(up); box.addSubview(down)
        a.accessoryView = box
        a.addButton(withTitle: L("OK")); a.addButton(withTitle: L("Cancel"))
        return a.runModal() == .alertFirstButtonReturn ? items : nil
    }
    func numberOfRows(in t: NSTableView) -> Int { items.count }
    func tableView(_ t: NSTableView, viewFor c: NSTableColumn?, row: Int) -> NSView? { NSTextField(labelWithString: items[row]) }
    @objc func moveUp() { let r = table.selectedRow; guard r > 0 else { return }; items.swapAt(r, r - 1); table.reloadData(); table.selectRowIndexes([r - 1], byExtendingSelection: false) }
    @objc func moveDown() { let r = table.selectedRow; guard r >= 0, r + 1 < items.count else { return }; items.swapAt(r, r + 1); table.reloadData(); table.selectRowIndexes([r + 1], byExtendingSelection: false) }
}

/// The JavaScript console (T-A5.82): type code, Run shows the result or the error; the output of console.println.
final class JSConsoleWindow: NSPanel {
    private static var open: [ObjectIdentifier: JSConsoleWindow] = [:]
    weak var forms: FormController?
    let input = NSTextView()
    let output = NSTextView()
    static func show(for f: FormController) {
        let w = open[ObjectIdentifier(f)] ?? JSConsoleWindow(forms: f)
        open[ObjectIdentifier(f)] = w
        if !AppModel.shared.isSelfTest { w.center(); w.makeKeyAndOrderFront(nil) }
    }
    init(forms: FormController) {
        self.forms = forms
        super.init(contentRect: NSRect(x: 0, y: 0, width: 520, height: 420), styleMask: [.titled, .closable, .resizable, .utilityWindow], backing: .buffered, defer: true)
        title = L("JavaScript Console")
        isReleasedWhenClosed = false
        contentMinSize = NSSize(width: 360, height: 260)
        for t in [input, output] { t.font = .monospacedSystemFont(ofSize: 12, weight: .regular); t.isRichText = false; t.isAutomaticQuoteSubstitutionEnabled = false }
        output.isEditable = false
        let s1 = NSScrollView(); s1.documentView = input; s1.hasVerticalScroller = true
        let s2 = NSScrollView(); s2.documentView = output; s2.hasVerticalScroller = true
        input.autoresizingMask = [.width]; output.autoresizingMask = [.width]
        let run = NSButton(title: L("Run"), target: self, action: #selector(runCode)); run.keyEquivalent = "\r"; run.keyEquivalentModifierMask = [.command]
        let clear = NSButton(title: L("Clear"), target: self, action: #selector(clearAll))
        let buttons = NSStackView(views: [clear, run])
        let stack = NSStackView(views: [NSTextField(labelWithString: L("Code (⌘Return runs it):")), s1, NSTextField(labelWithString: L("Output:")), s2, buttons])
        stack.orientation = .vertical; stack.alignment = .leading; stack.edgeInsets = NSEdgeInsets(top: 10, left: 10, bottom: 10, right: 10)
        for s in [s1, s2] { s.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -20).isActive = true }
        s1.heightAnchor.constraint(equalTo: s2.heightAnchor).isActive = true
        contentView = stack
    }
    @objc func runCode() { _ = run(input.string) }
    /// Runs code and appends the console lines and the result.
    func run(_ code: String) -> String {
        guard let f = forms else { return "" }
        f.host.clearConsole()
        let before = f.session.values
        let r = f.host.console(code, session: f.session)
        let lines = f.host.console + [r]
        output.string += lines.joined(separator: "\n") + "\n"
        f.saveScriptChanges(since: before)
        f.applyScriptRequests()
        return r
    }
    @objc func clearAll() { input.string = ""; output.string = "" }
}

/// Sending form data (T-A5.11, T-A5.44): e-mail goes to the mail app with the data attached; web addresses go
/// through the link rules, with the data sent as a form post only after the user agrees.
enum FormSubmit {
    static func run(_ c: FormController, url: String, fields: [String], exclude: Bool, flags: Int) {
        guard let d = c.doc else { return }
        var form = c.form
        for i in form.fields.indices { form.fields[i] = c.session.withValue(form.fields[i]) }
        if !fields.isEmpty {
            form.fields = form.fields.filter { f in (fields.contains(f.name) || fields.contains { f.name.hasPrefix($0 + ".") }) != exclude }
        }
        // Signature fields are never sent.
        form.fields.removeAll { $0.kind == .signature }
        // Flags: 4 = HTML pairs, 32 = XFDF, 256 = whole PDF; otherwise FDF.
        let format: FormData.Format = flags & 32 != 0 ? .xfdf : flags & 4 != 0 ? .html : .fdf
        let lower = url.lowercased()
        if lower.hasPrefix("mailto:") {
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent("GPDF-mail-\(UUID().uuidString)")
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let file: URL
            if flags & 256 != 0 {
                file = dir.appendingPathComponent(d.fileURL?.lastPathComponent ?? "Form.pdf")
                try? (try? d.data(ofType: "com.adobe.pdf"))?.write(to: file)
            } else {
                file = dir.appendingPathComponent((d.fileURL?.deletingPathExtension().lastPathComponent ?? "Form") + "." + (format == .html ? "txt" : format.fileExtension))
                try? FormData.export(form, format: format, fileName: d.fileURL?.lastPathComponent ?? d.displayName).write(to: file)
            }
            let comps = URLComponents(string: url)
            let to = comps?.path ?? ""
            let subject = comps?.queryItems?.first { $0.name.lowercased() == "subject" }?.value ?? String(format: L("Form from %@"), d.displayName)
            mail(to: to, subject: subject, body: L("The filled-in form is attached."), attachment: file)
            return
        }
        guard let target = URL(string: url), ["http", "https"].contains(target.scheme?.lowercased() ?? "") else {
            c.gateway.alert(L("The form couldn’t be sent"), url.isEmpty ? L("The submit button has no web address.") : String(format: L("“%@” isn’t a web address forms can send to."), url),
                            buttons: [L("OK")], style: .warning, suppressionID: nil, window: c.wc?.window)
            return
        }
        // Sending data to a server needs the user's consent, every time.
        let r = c.gateway.alert(L("Send this form?"), String(format: L("The form wants to send its data (%d fields) to %@."), form.fields.count, target.host ?? url),
                                buttons: [L("Send"), L("Cancel")], style: .warning, suppressionID: nil, window: c.wc?.window)
        guard r == 0 else { return }
        let body = format == .html ? Data(FormData.urlEncoded(form).utf8) : FormData.export(form, format: format, fileName: d.fileURL?.lastPathComponent ?? d.displayName)
        c.lastSubmission = (target, body)
        if AppModel.shared.isSelfTest { c.gateway.open(target); return }
        var req = URLRequest(url: target)
        req.httpMethod = "POST"
        req.setValue(format == .html ? "application/x-www-form-urlencoded" : format == .xfdf ? "application/vnd.adobe.xfdf" : "application/vnd.fdf", forHTTPHeaderField: "Content-Type")
        req.httpBody = body
        let window = c.wc?.window
        URLSession.shared.dataTask(with: req) { body, resp, err in
            DispatchQueue.main.async {
                let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
                // The server's answer as plain text (tags removed), so its own message shows (T-A5.44).
                let reply = FormSubmit.replyText(body)
                if err == nil, (200..<300).contains(code) {
                    AppModel.shared.gateway.alert(L("Form sent"), String(format: L("%@ received the form."), target.host ?? url) + (reply.isEmpty ? "" : "\n\n" + reply),
                                                  buttons: [L("OK")], style: .informational, suppressionID: nil, window: window)
                } else {
                    AppModel.shared.gateway.alert(L("The form couldn’t be sent"), (err.map(errorText) ?? String(format: L("The server answered with code %d."), code)) + (reply.isEmpty ? "" : "\n\n" + reply),
                                                  buttons: [L("OK")], style: .warning, suppressionID: nil, window: window)
                }
            }
        }.resume()
    }

    /// A new message in the mail app with an attachment (through the system's sharing service).
    static func mail(to: String, subject: String, body: String, attachment: URL) {
        if AppModel.shared.isSelfTest { AppModel.shared.gateway.open(URL(string: "mailto:\(to)")!); return }
        guard let svc = NSSharingService(named: .composeEmail) else { return }
        if !to.isEmpty { svc.recipients = [to] }
        svc.subject = subject
        svc.perform(withItems: [body, attachment])
    }
}

extension FormController {
    var lastSubmission: (URL, Data)? {
        get { objc_getAssociatedObject(self, &submissionKey) as? (URL, Data) }
        set { objc_setAssociatedObject(self, &submissionKey, newValue.map { $0 as Any }, .OBJC_ASSOCIATION_RETAIN) }
    }
}
private var submissionKey = 0

extension FormSubmit {
    /// A server reply as short plain text: HTML tags and scripts removed, spaces collapsed, at most 600 characters.
    static func replyText(_ d: Data?) -> String {
        guard let d, !d.isEmpty else { return "" }
        var t = String(decoding: d.prefix(200_000), as: UTF8.self)
        t = t.replacingOccurrences(of: "(?is)<(script|style)[^>]*>.*?</\\1>", with: " ", options: .regularExpression)
        t = t.replacingOccurrences(of: "(?s)<[^>]*>", with: " ", options: .regularExpression)
        t = t.replacingOccurrences(of: "&nbsp;", with: " ").replacingOccurrences(of: "&amp;", with: "&").replacingOccurrences(of: "&lt;", with: "<").replacingOccurrences(of: "&gt;", with: ">")
        t = t.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return t.count > 600 ? String(t.prefix(600)) + "…" : t
    }
}

enum FieldsOnlyKey { nonisolated(unsafe) static var k = 0 }
