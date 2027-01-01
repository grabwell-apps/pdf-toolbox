import AppKit
import PDFKit
import CoreText
import PDFToolboxCore

/// M5 self-tests: making a form with the field tools, filling it with the mouse and keyboard, scripts, data,
/// submit, reset, flatten and the permission gate — in a real window, with dialogs answered by the recording gateway
/// and files written only in the test folder.
extension SelfTest {
    static func formTests(_ dir: URL, _ gw: RecordingGateway) throws {
        let url = dir.appendingPathComponent("form.pdf")
        try samplePDF(pages: 2).write(to: url)
        let original = try Data(contentsOf: url)
        let (doc, wc) = try makeController(url)
        doc.undoManager?.groupsByEvent = false
        let f = wc.forms
        let pv = wc.viewer.pdfView
        check(pv.forms === f && wc.viewer.forms === f, "the forms layer is attached to the view")
        check(!f.hasFields, "a plain PDF has no fields")
        func ev(_ type: NSEvent.EventType, _ p: CGPoint, page i: Int = 0, clicks: Int = 1, mods: NSEvent.ModifierFlags = []) -> NSEvent {
            let page = pv.document!.page(at: i)!
            let w = pv.convert(pv.convert(p, from: page), to: nil)
            return NSEvent.mouseEvent(with: type, location: w, modifierFlags: mods, timestamp: ProcessInfo.processInfo.systemUptime,
                                      windowNumber: wc.window?.windowNumber ?? 0, context: nil, eventNumber: 0, clickCount: clicks, pressure: 1)!
        }
        func click(_ p: CGPoint, page: Int = 0, mods: NSEvent.ModifierFlags = []) {
            _ = f.mouseDown(ev(.leftMouseDown, p, page: page, mods: mods)); _ = f.mouseUp(ev(.leftMouseUp, p, page: page, mods: mods))
        }
        func drag(_ a: CGPoint, _ b: CGPoint, page: Int = 0) {
            _ = f.mouseDown(ev(.leftMouseDown, a, page: page))
            _ = f.mouseDragged(ev(.leftMouseDragged, CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2), page: page))
            _ = f.mouseDragged(ev(.leftMouseDragged, b, page: page))
            _ = f.mouseUp(ev(.leftMouseUp, b, page: page))
        }
        func key(_ code: UInt16, _ chars: String, mods: NSEvent.ModifierFlags = []) -> Bool {
            let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: mods, timestamp: 0, windowNumber: wc.window?.windowNumber ?? 0,
                                     context: nil, characters: chars, charactersIgnoringModifiers: chars, isARepeat: false, keyCode: code)!
            return f.keyDown(e)
        }

        // Form editing: a click places a text field at the standard size, named Text1.
        wc.togglePrepareForm(nil)
        check(f.mode == .design, "Prepare Form switches to form editing")
        f.setTool(.text)
        check(f.cursor == .crosshair, "a field tool shows a crosshair")
        click(CGPoint(x: 60, y: 700))
        guard let t1 = f.form.field(named: "Text1") else { check(false, "a click places Text1"); return }
        check(abs(t1.widgets[0].rect.width - 150) < 1 && abs(t1.widgets[0].rect.height - 22) < 1, "the standard size is used")
        check(f.tool == nil, "the tool goes back after one field")
        check(f.selection.first?.field == "Text1", "the new field is selected")
        check(Array(try doc.data(ofType: "com.adobe.pdf").prefix(original.count)) == Array(original), "fields are appended: the original bytes stay")
        check(PDFDocument(data: try doc.data(ofType: "com.adobe.pdf"))?.page(at: 0)?.annotations.contains { $0.fieldName == "Text1" } == true, "macOS sees the field")

        // Rename it and make it required through the inspector.
        f.showInspector()
        guard let insp = f.inspector?.model else { check(false, "the inspector opens"); return }
        insp.draft.name = "name"; insp.draft.flags.insert(.required); insp.draft.tooltip = "Your name"
        insp.apply()
        check(f.form.field(named: "name")?.isRequired == true && f.form.field(named: "Text1") == nil, "rename and mark required")

        // Drag a dropdown; place a check box; two radio buttons make one group.
        f.setTool(.comboBox)
        drag(CGPoint(x: 60, y: 640), CGPoint(x: 220, y: 618))
        check(f.form.field(named: "Dropdown1")?.kind == .comboBox, "drag places a dropdown")
        f.setTool(.checkBox); click(CGPoint(x: 60, y: 600))
        f.setTool(.radio); click(CGPoint(x: 60, y: 570))
        f.setTool(.radio); click(CGPoint(x: 100, y: 570))
        check(f.form.field(named: "Group1")?.widgets.count == 2 && f.form.field(named: "Group2") == nil, "a radio placed while one is selected joins its group")
        check(f.form.field(named: "Group1")?.onStates == ["Choice1", "Choice2"], "radio buttons get their own choices")

        // Number fields with a sum, through the inspector's Format and Calculate tabs.
        for (n, x) in [("a", 60.0), ("b", 230.0), ("total", 400.0)] {
            f.setTool(.text); click(CGPoint(x: x, y: 520))
            if let s = f.selection.first, var fl = f.form.field(named: s.field) { fl.name = n; f.renameOrUpdate(old: s.field, field: fl) }
        }
        for n in ["a", "b", "total"] {
            f.select([f.stop(n)!]); insp.reload()
            insp.formatKind = .number; insp.decimals = 2; insp.currency = "$"
            if n == "total" { insp.calcKind = .simple; insp.calcOp = "SUM"; insp.calcFields = ["a", "b"] }
            insp.apply()
        }
        check(FieldScript.parse(f.form.field(named: "total")?.script(.calculate) ?? "") == .simple(op: "SUM", fields: ["a", "b"]), "the Calculate tab writes a sum")
        check(f.session.calculationOrder == ["total"], "calculated fields are known")

        // Move, nudge, resize, undo.
        let r0 = f.stop("a")!.rect
        f.select([f.stop("a")!])
        drag(CGPoint(x: r0.midX, y: r0.midY), CGPoint(x: r0.midX + 20, y: r0.midY - 10))
        check(abs(f.stop("a")!.rect.minX - r0.minX - 20) < 1, "drag moves a field")
        _ = key(124, "", mods: [.shift])
        check(abs(f.stop("a")!.rect.minX - r0.minX - 30) < 1, "Shift-arrow nudges by 10")
        doc.undoManager?.undo(); doc.undoManager?.undo()
        check(abs(f.stop("a")!.rect.minX - r0.minX) < 1, "undo puts the field back")
        let ra = f.stop("a")!.rect
        drag(CGPoint(x: ra.maxX, y: ra.maxY), CGPoint(x: ra.maxX + 30, y: ra.maxY + 8))
        check(f.stop("a")!.rect.width > ra.width + 20, "a corner handle resizes")

        // Align: menu items follow the selection count; align tops.
        let alignItem = menuItem(#selector(DocumentWindowController.alignFields(_:)))
        f.select([f.stop("a")!])
        check(wc.validateFormItem(alignItem) == false, "Align needs two fields")
        f.select([f.stop("a")!, f.stop("b")!, f.stop("total")!])
        check(wc.validateFormItem(alignItem) == true, "Align is enabled for two or more")
        f.align(.top)
        check(Set([f.stop("a")!.rect.maxY, f.stop("b")!.rect.maxY, f.stop("total")!.rect.maxY].map { Int($0.rounded()) }).count == 1, "align tops")

        // Copies, duplicate, paste, delete.
        f.select([f.stop("Dropdown1")!])
        f.duplicate()
        check(f.form.field(named: "Dropdown1_1") != nil, "duplicate makes a copy with a new name")
        f.deleteSelected()
        check(f.form.field(named: "Dropdown1_1") == nil, "delete removes the selected field")
        f.select([f.stop("name")!])
        f.copySelected(); f.paste(linked: true)
        check(f.form.field(named: "name")?.widgets.count == 2, "paste as linked copy adds a box to the same field")
        doc.undoManager?.undo()
        check(f.form.field(named: "name")?.widgets.count == 1, "undo the paste")

        // A barcode field that encodes the name, and a submit button.
        f.setTool(.barcode); click(CGPoint(x: 400, y: 700))
        if let s = f.selection.first { f.select([s]); insp.reload(); insp.calcFields = ["name", "a"]; insp.apply() }
        check(f.form.field(named: "Barcode1")?.barcode?.symbology == .qr, "barcode field placed")
        f.setTool(.button); click(CGPoint(x: 60, y: 450))
        if let s = f.selection.first, var b = f.form.field(named: s.field) {
            b.actions[.mouseUp] = .submitForm(url: "https://example.org/form", fields: [], exclude: false, flags: 4)
            f.renameOrUpdate(old: b.name, field: b)
        }

        // Tab order and tab numbers.
        wc.setTabOrderMenu(menuItem(#selector(DocumentWindowController.setTabOrderMenu(_:)), tag: 1))
        check(f.form.pageTabs[0] == "C", "tab order by columns is saved on the page")
        wc.setTabOrderMenu(menuItem(#selector(DocumentWindowController.setTabOrderMenu(_:)), tag: 0))
        check(f.form.pageTabs[0] == "R", "tab order by rows")

        // Filling.
        wc.togglePrepareForm(nil)
        check(f.mode == .fill, "back to filling")
        check(wc.viewer.infoBarKinds.contains(.form), "the forms bar shows")
        check(wc.formBarText.contains("0 of"), "the bar counts filled fields")
        let nameRect = f.stop("name")!.rect
        let filledBefore = f.session.progress.filled
        click(CGPoint(x: nameRect.midX, y: nameRect.midY))
        guard let ed = f.editor else { check(false, "clicking a text field opens an editor"); return }
        ed.textField.stringValue = "Ada Lovelace"
        ed.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification))
        // Tab commits and moves on.
        check(ed.control(ed.textField, textView: NSTextView(), doCommandBy: #selector(NSResponder.insertTab(_:))), "Tab is handled in the editor")
        check(f.form.field(named: "name")?.value == .text("Ada Lovelace"), "Tab commits the typed value")
        check(f.focused != nil && f.focused?.field != "name", "Tab moves to the next field")
        let filledNow = f.session.progress.filled  // calculated fields (barcode) may fill with it
        check(filledNow > filledBefore && wc.formBarText.contains("\(filledNow) of"), "the bar counts the filled field")

        // A number field refuses letters while typing; the total calculates and shows formatted.
        f.focus(f.stop("a"))
        if let e2 = f.editor {
            e2.textField.stringValue = "12"; e2.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification))
            e2.textField.stringValue = "12x"; e2.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification))
            check(e2.textField.stringValue == "12", "a letter typed into a number field is refused")
        } else { check(false, "focusing a text field opens the editor") }
        f.endEditing(commit: true)
        f.commit("b", .text("30.5"))
        check(f.session.value("total") == .text("42.5"), "the total calculates")
        check(appearanceText(try doc.data(ofType: "com.adobe.pdf"), field: "total").contains("$42.50"), "the saved field shows the formatted total")
        check(f.session.value("Barcode1").text == "Ada Lovelace\t12", "the barcode follows the fields it encodes")

        // Check box and radio by click; Space toggles the focused box; arrows move within the group.
        let cb = f.stop("Check Box1")!.rect
        click(CGPoint(x: cb.midX, y: cb.midY))
        check(f.form.field(named: "Check Box1")?.value.text == "Yes", "clicking a check box ticks it")
        _ = key(49, " ")
        check(f.form.field(named: "Check Box1")?.value.text == "Off", "Space unticks the focused check box")
        let rb = f.stop("Group1", widget: 0)!.rect
        click(CGPoint(x: rb.midX, y: rb.midY))
        check(f.form.field(named: "Group1")?.value.text == "Choice1", "clicking a radio button chooses it")
        _ = key(124, "")
        check(f.form.field(named: "Group1")?.value.text == "Choice2", "the right arrow moves within the radio group")

        // Dropdown: the menu of items; choosing one saves it.
        let dd = f.stop("Dropdown1")!.rect
        click(CGPoint(x: dd.midX, y: dd.midY))
        if let item = f.lastMenu?.items.last { f.choose(item) }
        check(f.form.field(named: "Dropdown1")?.value.text == L("Item 2"), "choose from a dropdown")

        // Submit: required fields first, then the user agrees and the data goes to the web address.
        f.reset(["name"], exclude: false, ask: false)
        let btn = f.form.fields.first { $0.kind == .pushButton }!
        gw.log.removeAll()
        f.press(btn)
        check(gw.log.contains("alert Some required fields are empty"), "submit stops at an empty required field")
        check(f.focused?.field == "name", "the view goes to the empty required field")
        f.endEditing(commit: false)
        f.commit("name", .text("Ada"))
        gw.buttonAnswers = [0]
        f.press(btn)
        check(gw.log.contains("alert Send this form?") && gw.log.contains("open https://example.org/form"), "submit asks, then sends to the address")
        check(String(decoding: f.lastSubmission?.1 ?? Data(), as: UTF8.self).contains("name=Ada"), "the data is sent as form fields")

        // Export, clear, import.
        let dataURL = dir.appendingPathComponent("data.xfdf")
        check(wc.exportFormData(to: dataURL), "export form data")
        gw.buttonAnswers = [0]
        wc.clearForm(nil)
        check(f.form.field(named: "name")?.value.isEmpty == true && f.session.value("a").isEmpty, "Clear Form empties the fields")
        check(wc.importFormData(from: dataURL), "import form data")
        check(f.form.field(named: "name")?.value == .text("Ada") && f.session.value("total") == .text("42.5"), "imported values come back")

        // Scripts: a custom calculation, an alert, and the console.
        var c2 = f.form.field(named: "b")!
        c2.actions[.validate] = .javaScript("if (Number(event.value) > 1000) { app.alert('Too much'); event.rc = false; }")
        f.renameOrUpdate(old: "b", field: c2)
        gw.log.removeAll()
        check(!f.commit("b", .text("2000")), "a validate script can refuse a value")
        check(gw.log.contains { $0.hasPrefix("alert ") } && f.session.value("b") == .text("30.5"), "its message is shown and the old value stays")
        let console = JSConsoleWindowTestHook.run(f, "this.getField('name').value + '!'")
        check(console == "Ada!", "the JavaScript console evaluates against the form")
        _ = JSConsoleWindowTestHook.run(f, "this.getField('name').value = 'Grace';")
        check(f.form.field(named: "name")?.value == .text("Grace"), "a script changing a value is saved")

        // Flatten: the fields become page content.
        check(wc.flattenFormFields(mode: .flatten, pages: nil), "flatten form fields")
        check(!f.hasFields, "no fields remain after flattening")
        check(PDFDocument(data: try doc.data(ofType: "com.adobe.pdf"))?.page(at: 0)?.string?.contains("Grace") == true, "the values stay on the page")
        doc.undoManager?.undo()
        check(f.hasFields, "undo brings the fields back")

        // The permission gate: a file that forbids filling asks for the owner password.
        var s = Protection.Settings(level: .aes256)
        s.permissions = PDFPermissions(printing: .highResolution, changes: .none, copying: true)
        check(doc.changeDocument("Protect", newPassword: "boss") { file in
            try Protection.protect(file, name: "p", settings: s, userPassword: "", ownerPassword: "boss", producer: AppInfo.producer)
        }, "protect the form against changes")
        let lockedURL = dir.appendingPathComponent("locked-form.pdf")
        try doc.data(ofType: "com.adobe.pdf").write(to: lockedURL)
        doc.close()
        let (d3, wc3) = try makeController(lockedURL)
        gw.log.removeAll(); gw.answers = [nil]
        let n3 = wc3.forms.stop("name")!.rect
        _ = wc3.forms.mouseDown(ev3(wc3, .leftMouseDown, CGPoint(x: n3.midX, y: n3.midY)))
        check(gw.log.contains("ask Owner Password Required") && wc3.forms.editor == nil, "filling a form that forbids it asks for the owner password")
        gw.answers = ["boss"]
        _ = wc3.forms.mouseDown(ev3(wc3, .leftMouseDown, CGPoint(x: n3.midX, y: n3.midY)))
        check(wc3.forms.editor != nil, "the owner password allows filling")
        wc3.forms.endEditing(commit: false)
        d3.close()
        try imageAndDataFileTests(dir, gw)
        try detectionTests(dir, gw)
        try formsToolTests(dir, gw)
        try templateTests(dir, gw)
        try fillSignTests(dir, gw)
        try checklistTests(dir, gw)
    }

    /// Inherit Properties, Select Fields of a kind, Migrate Typewritten Text.
    static func designExtrasTests(_ dir: URL, _ gw: RecordingGateway) throws {
        var name = FormField(name: "name", kind: .text); name.widgets = [FormWidget(page: 0, rect: CGRect(x: 40, y: 300, width: 150, height: 22))]
        var src = FormField(name: "styled", kind: .text); src.widgets = [FormWidget(page: 0, rect: CGRect(x: 40, y: 250, width: 150, height: 22))]
        src.widgets[0].look.backgroundColor = [1, 1, 0]; src.textStyle.size = 17; src.maxLength = 8; src.tooltip = "tip"
        var box = FormField(name: "agree", kind: .checkBox); box.widgets = [FormWidget(page: 0, rect: CGRect(x: 40, y: 200, width: 14, height: 14))]
        box.widgets[0].onState = "Yes"; box.widgets[0].state = "Off"
        var tw = Annotation(kind: .freeText, page: 0, rect: CGRect(x: 45, y: 303, width: 80, height: 16)); tw.intent = "FreeTextTypeWriter"; tw.contents = "Ada Lovelace"
        var tick = Annotation(kind: .freeText, page: 0, rect: CGRect(x: 41, y: 201, width: 12, height: 12)); tick.intent = "FreeTextTypeWriter"; tick.contents = "X"
        var away = Annotation(kind: .freeText, page: 0, rect: CGRect(x: 400, y: 600, width: 80, height: 16)); away.intent = "FreeTextTypeWriter"; away.contents = "elsewhere"
        let base = try FormWriter.apply(FormWriter.Changes(upserts: [name, src, box]), to: PDFFile(data: samplePDF(pages: 1)), producer: AppInfo.producer)
        let url = dir.appendingPathComponent("design-extras.pdf")
        try AnnotationWriter.apply(.init(upserts: [tw, tick, away]), to: PDFFile(data: base), producer: AppInfo.producer).write(to: url)
        let (doc, wc) = try makeController(url)
        let f = wc.forms
        // Select Fields of a kind.
        let pick = NSMenuItem(); pick.representedObject = FieldKind.checkBox.rawValue
        wc.selectFieldsOfKind(pick)
        check(f.mode == .design && f.selection.map(\.field) == ["agree"], "Select Fields picks every field of one kind")
        wc.selectFieldsOfKind(NSMenuItem())
        check(f.selection.count == 3, "or all fields")
        // Inherit Properties: click the source field after choosing the command.
        f.select([f.stop("name")!])
        wc.inheritFieldProperties(nil)
        check(f.inheriting, "Inherit Properties waits for a click")
        f.inheriting = false; f.inheritProperties(from: "styled")
        let n = f.form.field(named: "name")
        check(n?.textStyle.size == 17 && n?.maxLength == 8 && n?.widgets.first?.look.backgroundColor == [1, 1, 0] && n?.name == "name",
              "the selected field takes the other field's properties and keeps its name")
        f.setMode(.fill)
        // Migrate Typewritten Text.
        gw.buttonAnswers = [0]
        wc.migrateTypewriterText(nil)
        check(f.form.field(named: "name")?.value == .text("Ada Lovelace") && f.form.field(named: "agree")?.value == .state("Yes"),
              "typewritten text over fields becomes their values (an X ticks a check box)")
        let left = AnnotationReader.read(try PDFFile(data: doc.currentData!)).filter { $0.kind == .freeText }.map(\.contents)
        check(left == ["elsewhere"], "the moved comments are removed; others stay")
        doc.undoManager?.undo()
        let restored = AnnotationReader.read(try PDFFile(data: doc.currentData!)).filter { $0.kind == .freeText }.count
        check(f.form.field(named: "name")?.value != .text("Ada Lovelace") && restored == 3,
              "one undo puts it all back")
        doc.close()
    }

    /// Smaller checklist items: snapping, the date calendar, printing fields only, CSV formulas, server replies.
    static func checklistTests(_ dir: URL, _ gw: RecordingGateway) throws {
        var a = FormField(name: "left", kind: .text); a.widgets = [FormWidget(page: 0, rect: CGRect(x: 20, y: 200, width: 100, height: 20))]
        var b = FormField(name: "when", kind: .text); b.widgets = [FormWidget(page: 0, rect: CGRect(x: 23, y: 150, width: 100, height: 20))]
        b.actions[.format] = .javaScript("AFDate_FormatEx(\"dd/mm/yyyy\");")
        b.actions[.keystroke] = .javaScript("AFDate_KeystrokeEx(\"dd/mm/yyyy\");")
        let url = dir.appendingPathComponent("checklist.pdf")
        try FormWriter.apply(FormWriter.Changes(upserts: [a, b]), to: PDFFile(data: samplePDF(pages: 1)), producer: AppInfo.producer).write(to: url)
        let (doc, wc) = try makeController(url)
        let f = wc.forms
        // Snapping: "when" dragged near "left"'s left edge lines up with it.
        f.setMode(.design)
        f.select([f.stop("when")!])
        let start = CGPoint(x: 60, y: 160)
        let snapped = f.snapMove(page: 0, start: start, to: CGPoint(x: start.x - 1, y: start.y))
        check(abs(snapped.x - (start.x - 3)) < 0.01 && f.snapGuides?.xs == [20], "moved fields snap to other fields' edges, with a guide")
        f.snapGuides = nil
        f.setMode(.fill)
        // The calendar.
        f.beginEditing(f.stop("when")!)
        check(f.editor?.calendarButton != nil, "date fields get a calendar button")
        var comps = DateComponents(); comps.year = 2026; comps.month = 12; comps.day = 31
        f.editor?.pick(Calendar(identifier: .gregorian).date(from: comps)!)
        check(f.form.field(named: "when")?.value == .text("31/12/2026"), "the picked date is written in the field's format")
        f.beginEditing(f.stop("left")!)
        check(f.editor?.calendarButton == nil, "other fields don't")
        f.endEditing(commit: false)
        // Print form fields only.
        wc.printFormFieldsOnly(nil)
        let copy = wc.lastFieldsOnlyPrint.flatMap { PDFDocument(data: $0) }
        check(copy?.page(at: 0)?.string?.contains("Page 1") == false && copy?.page(at: 0)?.annotations.contains { $0.fieldName == "when" } == true,
              "printing fields only leaves out the page and keeps the fields")
        doc.close()
        // CSV cells that look like formulas.
        var formula = PDFForm(); var fx = FormField(name: "x", kind: .text); fx.value = .text("=HYPERLINK(\"http://x\")"); var fn = FormField(name: "n", kind: .text); fn.value = .text("-12.5")
        formula.fields = [fx, fn]
        let csv = String(decoding: FormData.export(formula, format: .csv, fileName: "f.pdf"), as: UTF8.self)
        check(csv.contains("'=HYPERLINK") && csv.contains("-12.5") && !csv.contains("'-12.5"), "formula-looking CSV cells are neutralised, numbers kept")
        check((try? FormData.read(Data(csv.utf8), format: .csv))?.first { $0.0 == "x" }?.1.text == "=HYPERLINK(\"http://x\")", "and read back as typed")
        try designExtrasTests(dir, gw)
        check(FormSubmit.replyText(Data("<html><style>p{}</style><body><h1>Thanks</h1><p>We got it &amp; more</p></body></html>".utf8)) == "Thanks We got it & more",
              "a server's reply is shown as plain text")
    }

    /// Fill & Sign on a flat page: symbols, date, predefined text, comb text, Larger, Esc.
    static func fillSignTests(_ dir: URL, _ gw: RecordingGateway) throws {
        let url = dir.appendingPathComponent("plain-for-fill.pdf")
        try samplePDF(pages: 1).write(to: url)
        let (doc, wc) = try makeController(url)
        doc.undoManager?.groupsByEvent = false
        let f = wc.forms, c = wc.comments
        AppModel.shared.settings.update { $0.forms.fillItemSize = 12; $0.forms.recognizeFields = false }
        func arm(_ t: FillTool, _ text: String? = nil) {
            let i = NSMenuItem(); i.representedObject = t.rawValue; i.toolTip = text
            wc.chooseFillTool(i)
        }
        func click(_ p: CGPoint) { _ = f.mouseDown(ev3(wc, .leftMouseDown, p)) }
        let menu = wc.fillSignMenu()
        check(menu.items.contains { $0.title == L("Check Mark") } && menu.items.contains { $0.title == L("Predefined Text") }, "Forms > Fill & Sign lists the tools")
        arm(.check); click(CGPoint(x: 50, y: 200))
        check(c.all.last?.contents == "✓" && doc.undoManager?.undoActionName == L("Add ") + L("Check Mark"), "the check tool places a tick where clicked")
        check(f.fillTool == .check, "the tool stays armed for the next item")
        wc.fillItemsLarger(nil)
        check(abs((c.all.last?.fontSize ?? 0) - 14.4) < 0.01 && abs(f.settings.fillItemSize - 14.4) < 0.01, "Larger grows the item and sets the next size")
        arm(.date); click(CGPoint(x: 50, y: 150))
        check(c.all.last?.contents == f.fillDate, "the date tool writes today’s date")
        check(f.predefinedEntries.first == f.fillDate, "predefined text starts with today’s date")
        arm(.predefined, "Ada Lovelace"); click(CGPoint(x: 50, y: 120))
        check(c.all.last?.contents == "Ada Lovelace", "predefined text places the chosen line")
        gw.answers = ["6"]
        arm(.comb); click(CGPoint(x: 50, y: 90))
        check(c.inlineEditor != nil, "comb text starts typing in a row of boxes")
        c.endTextEdit()
        check(f.keyDown(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
                                         characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53)!) && f.fillTool == nil,
              "Esc puts the tool away")
        // Comb drawing spreads the characters.
        var comb = Annotation(kind: .freeText, page: 0, rect: CGRect(x: 0, y: 0, width: 120, height: 20))
        comb.contents = "123456"; comb.raw["GPDFComb"] = .int(6); comb.color = nil; comb.borderColor = nil
        check(AppearanceBuilder.build(comb) != nil, "comb text has an appearance")
        AppModel.shared.settings.update { $0.forms.fillItemSize = 12; $0.forms.recognizeFields = true }
        doc.close()
    }

    /// Page templates: add, hide, show, spawn (also from a script), rename, delete.
    static func templateTests(_ dir: URL, _ gw: RecordingGateway) throws {
        var line = FormField(name: "item", kind: .text)
        line.widgets = [FormWidget(page: 1, rect: CGRect(x: 20, y: 250, width: 150, height: 20))]
        let url = dir.appendingPathComponent("order.pdf")
        try FormWriter.apply(FormWriter.Changes(upserts: [line]), to: PDFFile(data: samplePDF(pages: 2)), producer: AppInfo.producer).write(to: url)
        let (doc, wc) = try makeController(url)
        doc.undoManager?.groupsByEvent = false
        wc.showPageTemplates(nil)
        guard let m = wc.pageTemplatesModel else { check(false, "the templates window opens"); return }
        wc.viewer.go(toPage: 1)
        gw.answers = ["Line"]
        m.add()
        check(m.templates.map(\.name) == ["Line"] && m.templates[0].page == 1, "the current page becomes a named template")
        m.selection = "Line"
        m.setHidden("Line", true)
        check(doc.pdf?.pageCount == 1 && m.templates[0].isHidden, "hiding a template takes its page out")
        wc.viewer.go(toPage: 0)
        m.spawn(renameFields: true)
        check(doc.pdf?.pageCount == 2 && wc.forms.form.field(named: "P1.Line.item") != nil, "a new page from the template has fields of its own")
        doc.undoManager?.undo()
        check(doc.pdf?.pageCount == 1, "undo removes the new page")
        // A script asks for a page.
        wc.forms.scriptsAllowed = true
        wc.forms.perform(.javaScript("this.getTemplate('Line').spawn({nPage: this.numPages, bRename: true, bOverlay: false});"), field: "item", trigger: .mouseUp)
        check(doc.pdf?.pageCount == 2, "scripts can add pages from templates")
        m.setHidden("Line", false)
        check(doc.pdf?.pageCount == 3 && m.templates[0].page == 2, "showing it again puts the page back at the end")
        gw.answers = ["Order line"]
        m.rename()
        check(m.templates.map(\.name) == ["Order line"], "templates can be renamed")
        gw.buttonAnswers = [0]
        m.delete()
        check(m.templates.isEmpty && doc.pdf?.pageCount == 3, "deleting a template keeps its page")
        doc.close()
    }

    /// The Forms tool: Populate Forms from a CSV, then Collect Form Data from the copies.
    static func formsToolTests(_ dir: URL, _ gw: RecordingGateway) throws {
        var fields: [FormField] = []
        for (i, n) in ["Name", "City"].enumerated() {
            var fl = FormField(name: n, kind: .text)
            fl.widgets = [FormWidget(page: 0, rect: CGRect(x: 20, y: 250 - Double(i) * 30, width: 150, height: 20))]
            fields.append(fl)
        }
        let template = dir.appendingPathComponent("letter.pdf")
        try FormWriter.apply(FormWriter.Changes(upserts: fields), to: PDFFile(data: samplePDF(pages: 1)), producer: AppInfo.producer).write(to: template)
        let csv = dir.appendingPathComponent("people.csv")
        try "name,city\nAda Lovelace,London\nGrace Hopper,New York\nAlan Turing,Wilmslow\n".write(to: csv, atomically: true, encoding: .utf8)
        let out = dir.appendingPathComponent("merged", isDirectory: true)
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        let m = PopulateFormsModel()
        m.setTemplate(template); m.setData(csv)
        check(m.mappings.first { $0.field == "Name" }?.column == 0 && m.mappings.first { $0.field == "City" }?.column == 1, "Populate Forms guesses which column fills which field")
        m.folder = out; m.openFolder = false; m.rows = "1,3"; m.options.namePattern = "{file} {name}"
        check(m.canRun, "ready once form, data, rows and folder are set")
        m.rows = "1-9"
        check(!m.canRun, "rows outside the table are refused")
        m.rows = "1,3"
        let made = m.run()
        check(made.map(\.lastPathComponent).sorted() == ["letter Ada Lovelace.pdf", "letter Alan Turing.pdf"], "one copy per chosen row, named from the pattern")
        let first = FormReader.read(try PDFFile(data: Data(contentsOf: made[0])))
        check(first.field(named: "City")?.value == .text("London") || first.field(named: "City")?.value == .text("Wilmslow"), "each copy holds its row")
        // Collect them again.
        let c = CollectFormDataModel()
        c.add(made + [template, csv])
        check(c.files.count == 3, "only PDFs are added")
        let table = dir.appendingPathComponent("collected.csv")
        gw.saveAnswers = [table]
        c.run()
        let rows = FormData.parseTable(try String(contentsOf: table, encoding: .utf8), separator: ",").filter { !$0.allSatisfy(\.isEmpty) }
        check(rows.count == 4 && rows[0] == ["File", "Name", "City"], "Collect Form Data writes one row per form")
        check(rows.contains { $0.first == "letter Ada Lovelace.pdf" && $0.last == "London" }, "with each form's values")
        c.files = [made[1]]; c.appendTo = table
        c.run()
        let again = FormData.parseTable(try String(contentsOf: table, encoding: .utf8), separator: ",").filter { !$0.allSatisfy(\.isEmpty) }
        check(again.count == 5, "rows can be added to an existing table")
    }

    /// A printed-style form with no fields: a labelled line, a box, a yes/no pair, a check square.
    static func flatFormPDF() -> Data {
        PageGenerator.pdf([(size: CGSize(width: 612, height: 792), draw: { ctx, _ in
            let font = CTFontCreateWithName("Helvetica" as CFString, 11, nil)
            func text(_ s: String, _ x: CGFloat, _ y: CGFloat) {
                ctx.textPosition = CGPoint(x: x, y: y)
                CTLineDraw(CTLineCreateWithAttributedString(NSAttributedString(string: s, attributes: [.init(kCTFontAttributeName as String): font])), ctx)
            }
            ctx.setStrokeColor(gray: 0, alpha: 1); ctx.setLineWidth(1)
            text("Full name:", 60, 690); ctx.move(to: CGPoint(x: 120, y: 688)); ctx.addLine(to: CGPoint(x: 400, y: 688)); ctx.strokePath()
            ctx.stroke(CGRect(x: 60, y: 600, width: 340, height: 60)); text("Address", 64, 646)
            text("Do you smoke?", 60, 520)
            ctx.stroke(CGRect(x: 160, y: 518, width: 10, height: 10)); text("Yes", 174, 520)
            ctx.stroke(CGRect(x: 210, y: 518, width: 10, height: 10)); text("No", 224, 520)
            ctx.stroke(CGRect(x: 60, y: 480, width: 10, height: 10)); text("I agree to the terms", 74, 482)
            text("Signature", 60, 260); ctx.move(to: CGPoint(x: 130, y: 258)); ctx.addLine(to: CGPoint(x: 330, y: 258)); ctx.strokePath()
        })])
    }

    /// Field detection in the app: the forms prompt, click-to-fill, the designer assistant, Detect Form Fields.
    static func detectionTests(_ dir: URL, _ gw: RecordingGateway) throws {
        let url = dir.appendingPathComponent("flat-form.pdf")
        try flatFormPDF().write(to: url)
        let (doc, wc) = try makeController(url)
        doc.undoManager?.groupsByEvent = false
        let f = wc.forms
        wc.refreshNotices()
        check(!f.hasFields && wc.viewer.infoBarKinds.contains(.flatForm), "a flat PDF that looks like a form gets the forms prompt")
        let mv = { (p: CGPoint) in f.mouseMoved(ev3(wc, .mouseMoved, p)) }
        // Click-to-fill.
        check(f.fillAssistActive, "flat forms offer fill-in places while filling")
        mv(CGPoint(x: 250, y: 695))
        check(f.hoverPlace?.label == "Full name", "hovering a blank outlines its place")
        check(f.cursor == .iBeam, "with a text cursor")
        _ = f.mouseDown(ev3(wc, .leftMouseDown, CGPoint(x: 250, y: 695)))
        check(wc.comments.inlineEditor != nil, "a click on the blank starts a text box there")
        wc.comments.endTextEdit()
        let before = wc.comments.all.count
        mv(CGPoint(x: 65, y: 485))
        _ = f.mouseDown(ev3(wc, .leftMouseDown, CGPoint(x: 65, y: 485)))
        check(wc.comments.all.count == before + 1 && doc.undoManager?.undoActionName == L("Add Check Mark"), "a click on a check square ticks it")
        doc.undoManager?.undo()
        // The designer assistant.
        f.setMode(.design); f.setTool(.text)
        mv(CGPoint(x: 230, y: 265))
        check(f.hoverPlace?.label == "Signature", "with a field tool, places that look like fields are outlined")
        _ = f.mouseDown(ev3(wc, .leftMouseDown, CGPoint(x: 230, y: 265))); _ = f.mouseUp(ev3(wc, .leftMouseUp, CGPoint(x: 230, y: 265)))
        let made = f.form.fields.first
        check(f.form.fields.count == 1 && made.map { abs($0.widgets[0].rect.width - 200) < 4 } == true, "a click makes a field that fits the place")
        doc.undoManager?.undo()
        check(!f.hasFields, "undo removes it")
        f.setTool(nil); f.setMode(.fill)
        // Detect Form Fields.
        gw.log.removeAll()
        wc.detectFormFields(nil)
        let names = Set(f.form.fields.map(\.name))
        check(names.isSuperset(of: ["Full name", "Address", "Signature", "I agree to the terms", "Do you smoke?"]), "Detect Form Fields names fields after their labels: \(names.sorted())")
        check(f.form.field(named: "Do you smoke?")?.kind == .radio, "a yes/no pair becomes a radio group")
        check(f.mode == .design && gw.log.contains { $0.hasPrefix("alert ") && $0.hasSuffix("fields detected") }, "the result is counted and form editing opens")
        wc.refreshNotices()
        check(!wc.viewer.infoBarKinds.contains(.flatForm) && wc.viewer.infoBarKinds.contains(.form), "the prompt gives way to the forms bar")
        gw.log.removeAll()
        wc.detectFormFields(nil)
        check(gw.log.contains("alert No new fields added"), "running it again adds nothing")
        doc.undoManager?.undo()
        check(!f.hasFields, "one undo removes the detected fields")
        f.setMode(.fill)
        doc.close()
    }

    /// Image fields, opening an FDF, and Settings > Forms applying at once.
    static func imageAndDataFileTests(_ dir: URL, _ gw: RecordingGateway) throws {
        var name = FormField(name: "name", kind: .text)
        name.widgets = [FormWidget(page: 0, rect: CGRect(x: 20, y: 250, width: 150, height: 20))]
        var photo = FormField(name: "photo", kind: .pushButton)
        var pw = FormWidget(page: 0, rect: CGRect(x: 20, y: 100, width: 80, height: 60)); pw.look.caption = "Photo"; pw.look.borderColor = [0]
        photo.widgets = [pw]
        photo.actions[.mouseUp] = .javaScript("event.target.buttonImportIcon();")
        let url = dir.appendingPathComponent("photo-form.pdf")
        try FormWriter.apply(FormWriter.Changes(upserts: [name, photo]), to: PDFFile(data: samplePDF(pages: 1)), producer: AppInfo.producer).write(to: url)
        let png = dir.appendingPathComponent("face.png")
        let ctx = CGContext(data: nil, width: 30, height: 30, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(NSColor.systemOrange.cgColor); ctx.fill(CGRect(x: 0, y: 0, width: 30, height: 30))
        try NSBitmapImageRep(cgImage: ctx.makeImage()!).representation(using: .png, properties: [:])!.write(to: png)

        let (doc, wc) = try makeController(url)
        let f = wc.forms
        gw.log.removeAll(); gw.chooseAnswers = [[png]]
        f.press(f.form.field(named: "photo")!)
        check(gw.log.contains("open-panel") && f.form.field(named: "photo")?.widgets.first?.hasIcon == true, "an empty image field picks a picture")
        check(doc.undoManager?.undoActionName == L("Add Picture"), "adding a picture is an undo step")
        gw.log.removeAll(); gw.buttonAnswers = [1]
        f.press(f.form.field(named: "photo")!)
        check(gw.log.contains { $0.hasPrefix("alert Change the picture") } && f.form.field(named: "photo")?.widgets.first?.hasIcon == false,
              "an image field with a picture offers to clear it")
        gw.buttonAnswers = [2]
        f.press(f.form.field(named: "photo")!)
        check(f.form.field(named: "photo")?.widgets.first?.hasIcon == false, "Cancel leaves it as it is")
        // A script asking for a picture goes through the same picker.
        f.scriptsAllowed = true
        gw.chooseAnswers = [[png]]
        f.perform(.javaScript("this.getField('photo').buttonImportIcon();"), field: "name", trigger: .mouseUp)
        check(f.form.field(named: "photo")?.widgets.first?.hasIcon == true, "a script's picture request opens the picker")

        // Settings > Forms apply to open documents at once.
        check(wc.viewer.infoBarKinds.contains(.form), "the forms bar shows")
        AppModel.shared.settings.update { $0.forms.showFormBar = false }; wc.settingsChanged()
        check(!wc.viewer.infoBarKinds.contains(.form), "turning the forms bar off hides it at once")
        AppModel.shared.settings.update { $0.forms.showFormBar = true; $0.forms.autoCalculate = false }; wc.settingsChanged()
        check(wc.viewer.infoBarKinds.contains(.form) && f.session.autoCalculate == false, "calculation setting reaches the open form")
        AppModel.shared.settings.update { $0.forms.autoCalculate = true }; wc.settingsChanged()

        // Opening an FDF opens the PDF it names and fills it in (T-A5.94).
        let fdf = dir.appendingPathComponent("answers.fdf")
        var filled = f.form
        if let i = filled.fields.firstIndex(where: { $0.name == "name" }) { filled.fields[i].value = .text("Ada") }
        try FormData.export(filled, format: .fdf, fileName: "photo-form.pdf").write(to: fdf)
        doc.close()
        gw.log.removeAll()
        var opened: NSDocument?
        var done = false
        ToolboxDocumentController.pdfOpener = { u, _, cb in
            if let (d, _) = try? makeController(u) { cb(d, false, nil) } else { cb(nil, false, nil) }
        }
        defer { ToolboxDocumentController.pdfOpener = nil }
        ToolboxDocumentController().openDocument(withContentsOf: fdf, display: false) { d, _, e in opened = d; done = true; if let e { print("open error: \(e)") } }
        let until = Date().addingTimeInterval(5)
        while !done, Date() < until { RunLoop.current.run(until: Date().addingTimeInterval(0.05)) }
        let od = opened as? PDFFileDocument
        let owc = od?.windowControllers.first as? DocumentWindowController
        check(od?.fileURL?.lastPathComponent == "photo-form.pdf", "an FDF opens the PDF it names")
        check(owc?.forms.form.field(named: "name")?.value == .text("Ada"), "and fills its fields from the file")
        od?.close()
        // An FDF whose PDF is missing asks for it.
        let lost = dir.appendingPathComponent("lost.fdf")
        try FormData.export(filled, format: .fdf, fileName: "gone.pdf").write(to: lost)
        gw.log.removeAll(); gw.buttonAnswers = [1]
        ToolboxDocumentController().openDocument(withContentsOf: lost, display: false) { d, _, _ in check(d == nil, "cancelled when its PDF is missing") }
        check(gw.log.contains { $0.hasPrefix("alert Fill in a form with") }, "a missing PDF is asked for")
    }

    /// The text in a field's saved appearance (what other readers show).
    static func appearanceText(_ data: Data, field: String) -> String {
        guard let file = try? PDFFile(data: data), let fl = FormReader.read(file).field(named: field), let r = fl.widgets.first?.ref,
              let w = file.dict(.ref(r)), let ap = file.dict(w["AP"]), let s = try? file.streamData(file.resolve(ap["N"])) else { return "" }
        return String(decoding: s, as: UTF8.self)
    }

    static func ev3(_ wc: DocumentWindowController, _ type: NSEvent.EventType, _ p: CGPoint) -> NSEvent {
        let pv = wc.viewer.pdfView
        let page = pv.document!.page(at: 0)!
        let w = pv.convert(pv.convert(p, from: page), to: nil)
        return NSEvent.mouseEvent(with: type, location: w, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                  windowNumber: wc.window?.windowNumber ?? 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
    }
}

/// Runs console code without showing the window.
enum JSConsoleWindowTestHook {
    static func run(_ f: FormController, _ code: String) -> String {
        let w = JSConsoleWindow(forms: f)
        return w.run(code)
    }
}

extension SelfTest {
    static func menuItem(_ sel: Selector, tag: Int) -> NSMenuItem { let i = menuItem(sel); i.tag = tag; return i }
}
