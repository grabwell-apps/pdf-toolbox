import AppKit
import PDFKit
import PDFToolboxCore

/// The forms layer of one window (M5): filling fields with our own editors over the page (T-A5.1), highlighting
/// (T-A5.2), keyboard moves (T-A5.78), button actions (T-A5.41–T-A5.45) and scripts (T-A5.40), plus form editing
/// (FormDesign.swift). Every committed value is saved into the bytes at once as one undo step, with appearances
/// our writer draws, so what the page shows is what other readers show.
final class FormController: NSObject {
    weak var wc: DocumentWindowController?
    var doc: PDFFileDocument? { wc?.pdfDoc }
    var viewer: ViewerController? { wc?.viewer }
    var pdfView: ToolboxPDFView? { viewer?.pdfView }
    var settings: FormSettings { AppModel.shared.settings.settings.forms }
    func updateSettings(_ change: (inout FormSettings) -> Void) { AppModel.shared.settings.update { change(&$0.forms) } }
    var gateway: SystemGateway { AppModel.shared.gateway }

    enum Mode { case fill, design }
    private(set) var mode: Mode = .fill

    // The form as the bytes hold it, re-read when they change.
    private var version = -1
    private var cachedForm = PDFForm()
    private var cachedSession: FormSession?
    let host = JSFormHost()
    /// Scripts run in this document (asked once when the setting says so).
    var scriptsAllowed: Bool?

    /// The field with the keyboard focus (focus rectangle; Space ticks it).
    var focused: FormNavigation.Stop?
    var hover: FormNavigation.Stop?
    var editor: FieldEditor?
    /// Design mode state (FormDesign.swift).
    var tool: FieldTool?
    var selection: [FormNavigation.Stop] = []
    var designDrag: DesignDrag = .none
    var showTabNumbers = false
    /// Fill-in places found on each page (detection), for the designer assistant and click-to-fill.
    var placeCache: [Int: [FieldDetection.Place]] = [:]
    var placeCacheVersion = -1
    var placesPending = Set<Int>()
    var hoverPlace: FieldDetection.Place?
    /// The armed Fill & Sign tool and, for predefined text, the line it places.
    var fillTool: FillTool?
    /// Guides shown while a moved field lines up with another (T-A5.17).
    var snapGuides: (page: Int, xs: [CGFloat], ys: [CGFloat])?
    var fillText = ""
    /// "Looks like a form" for the forms prompt: nil until checked for this version.
    var looksLikeForm: Bool?
    var looksLikeFormVersion = -1
    /// Manual tab ordering by clicks: the page and the widgets numbered so far.
    var tabClicks: (page: Int, refs: [PDFRef])?
    /// Inherit Properties is waiting for the click on the field to copy from (T-A5.70).
    var inheriting = false
    var onChange: (() -> Void)?

    init(window: DocumentWindowController) {
        wc = window
        super.init()
        host.alert = { [weak self] msg, title, icon, buttons in self?.scriptAlert(msg, title: title, icon: icon, buttons: buttons) ?? 1 }
        host.beep = { if !AppModel.shared.isSelfTest { NSSound.beep() } }
        NotificationCenter.default.addObserver(self, selector: #selector(viewChanged), name: .PDFViewScaleChanged, object: nil)
    }

    @objc func viewChanged(_ n: Notification) {
        guard n.object as? PDFView === pdfView else { return }
        editor?.reposition()
    }

    var form: PDFForm { refresh(); return cachedForm }
    var session: FormSession {
        refresh()
        if let s = cachedSession { return s }
        let s = FormSession(form: cachedForm)
        cachedSession = s
        return s
    }
    var hasFields: Bool { !form.fields.isEmpty }

    /// Settings > Forms changed: applies calculation, script and highlight changes to this document at once.
    func settingsChanged() {
        if cachedSession != nil {
            cachedSession?.autoCalculate = settings.autoCalculate
            host.timeLimit = settings.scriptTimeLimit
            cachedSession?.host = wantsScripts ? host : nil
        }
        refreshOverlays()
        wc?.refreshNotices()
    }

    /// Re-reads the form when the bytes changed.
    func refresh() {
        guard let d = doc, d.dataVersion != version else { return }
        version = d.dataVersion
        cachedForm = (try? d.pdfFile()).map(FormReader.read) ?? PDFForm()
        let s = FormSession(form: cachedForm)
        s.autoCalculate = settings.autoCalculate
        host.timeLimit = settings.scriptTimeLimit
        host.pageCount = d.pdf?.pageCount ?? 1
        host.documentTitle = d.displayName
        host.documentPath = d.fileURL?.path ?? ""
        if wantsScripts { s.host = host }
        cachedSession = s
        if let f = focused, cachedForm.field(named: f.field) == nil { focused = nil }
        selection = selection.filter { cachedForm.field(named: $0.field) != nil }
    }

    /// Whether this document's scripts run: the setting, then (when asked to) the user's answer for this document.
    var wantsScripts: Bool {
        guard settings.enableJavaScript else { return false }
        if let a = scriptsAllowed { return a }
        guard settings.askBeforeRunningScripts, let name = doc?.displayName, !settings.trustedScriptDocuments.contains(name) else { return true }
        guard form.fields.contains(where: { $0.actions.values.contains { if case .javaScript(let js) = $0 { return FieldScript.parse(js) == .custom(js) }; return false } }) else { return true }
        let r = gateway.alert(L("Run this form’s scripts?"),
                              String(format: L("“%@” has JavaScript that calculates, checks or formats fields. Scripts run without access to files, the network or other apps."), name),
                              buttons: [L("Trust Once"), L("Trust Always"), L("Don’t Trust")], style: .warning, suppressionID: nil, window: wc?.window)
        if r == 1 { updateSettings { $0.trustedScriptDocuments.append(name) } }
        scriptsAllowed = r != 2
        return r != 2
    }

    // MARK: finding fields

    struct Hit { var field: FormField; var widget: FormWidget; var stop: FormNavigation.Stop }

    func locate(_ event: NSEvent) -> (page: PDFPage, index: Int, point: CGPoint)? {
        guard let pv = pdfView, let d = pv.document else { return nil }
        let p = pv.convert(event.locationInWindow, from: nil)
        guard let page = pv.page(for: p, nearest: false) else { return nil }
        return (page, d.index(for: page), pv.convert(p, to: page))
    }

    /// The topmost widget under a page point (hidden ones only while designing).
    func hit(_ p: CGPoint, page i: Int, includeHidden: Bool = false) -> Hit? {
        for fl in form.fields.reversed() {
            for (wi, w) in fl.widgets.enumerated().reversed() where w.page == i && (includeHidden || !w.isHidden) {
                if w.rect.insetBy(dx: -1, dy: -1).contains(p) {
                    return Hit(field: fl, widget: w, stop: .init(field: fl.name, widget: wi, page: i, rect: w.rect))
                }
            }
        }
        return nil
    }

    func stop(_ name: String, widget: Int = 0) -> FormNavigation.Stop? {
        guard let fl = form.field(named: name), widget < fl.widgets.count else { return nil }
        let w = fl.widgets[widget]
        return .init(field: name, widget: widget, page: w.page, rect: w.rect)
    }

    // MARK: mouse (fill mode)

    /// Returns true when the forms layer took the click.
    func mouseDown(_ e: NSEvent) -> Bool {
        if mode == .design { return designMouseDown(e) }
        // An armed comment tool draws over fields; the zoom and snapshot tools never fill.
        if wc?.comments.tool != nil { return false }
        guard let pv = pdfView, pv.tool == .select || pv.tool == .hand else { return false }
        if let t = fillTool, let (_, i, p) = locate(e), hit(p, page: i) == nil {
            placeFillItem(t, page: i, at: p)
            return true
        }
        if fillAssistActive, let (_, i, p) = locate(e), let place = FieldDetection.place(at: p, page: i, in: places(page: i)) {
            fillPlace(place)
            return true
        }
        guard let (_, i, p) = locate(e), let h = hit(p, page: i) else {
            if editor != nil { endEditing(commit: true) }
            return false
        }
        if let ed = editor, ed.stop == h.stop { return false }
        endEditing(commit: true)
        guard canFill() else { return true }
        let fl = h.field
        focused = h.stop
        runAction(fl, .mouseDown)
        if fl.isReadOnly && fl.kind != .pushButton { refreshOverlays(); return true }
        switch fl.kind {
        case .text:
            if fl.barcode == nil { beginEditing(h.stop) }
        case .comboBox:
            if fl.flags.contains(.edit) { beginEditing(h.stop) } else { showChoices(fl, h) }
        case .listBox: showChoices(fl, h)
        case .checkBox, .radio: toggle(fl, widget: h.stop.widget)
        case .pushButton:
            if !fl.isReadOnly { pressed = h.stop }
        case .signature:
            viewer?.showTip(L("Signing fields arrives with the signing tools. You can place and name signature fields now."))
        }
        refreshOverlays()
        return true
    }
    private var pressed: FormNavigation.Stop?

    func mouseUp(_ e: NSEvent) -> Bool {
        if mode == .design { return designMouseUp(e) }
        guard let p = pressed else { return false }
        pressed = nil
        if let (_, i, pt) = locate(e), let h = hit(pt, page: i), h.stop == p { press(h.field) }
        return true
    }
    func mouseDragged(_ e: NSEvent) -> Bool {
        if mode == .design { return designMouseDragged(e) }
        return pressed != nil
    }

    func mouseMoved(_ e: NSEvent) {
        guard let (_, i, p) = locate(e) else { if hover != nil || hoverPlace != nil { hover = nil; hoverPlace = nil; refreshOverlays() }; return }
        updateHoverPlace(p, page: i)
        let h = hit(p, page: i, includeHidden: mode == .design)
        if h?.stop != hover {
            if let old = hover, let fl = form.field(named: old.field), mode == .fill { runAction(fl, .mouseExit) }
            hover = h?.stop
            if let h, mode == .fill { runAction(h.field, .mouseEnter) }
            refreshOverlays()
            pdfView?.window?.invalidateCursorRects(for: pdfView!)
        }
        if mode == .design { designMouseMoved(e) }
    }

    var cursor: NSCursor? {
        if mode == .design { return tool != nil ? .crosshair : nil }
        if hoverPlace != nil, fillAssistActive { return .iBeam }
        guard let h = hover, let fl = form.field(named: h.field), wc?.comments.tool == nil else { return nil }
        if fl.isReadOnly { return .arrow }
        switch fl.kind {
        case .text: return fl.barcode == nil ? .iBeam : .arrow
        case .comboBox where fl.flags.contains(.edit): return .iBeam
        default: return .pointingHand
        }
    }

    /// The permission gate (T-A5.8): a file that doesn't allow filling explains why and asks for the owner password.
    func canFill() -> Bool {
        doc?.allow(L("filling in its form"), { $0.canFillForms }) ?? false
    }

    // MARK: keyboard (fill mode)

    /// Tab moves between fields; Space or Return ticks check boxes and radios or presses buttons; arrows move within
    /// a radio group; Down opens a list (T-A5.1, forward-pass findings).
    func keyDown(_ e: NSEvent) -> Bool {
        if mode == .design { return designKeyDown(e) }
        if e.keyCode == 53, fillTool != nil { fillTool = nil; viewer?.showTip(""); return true }
        guard let f = focused, let fl = form.field(named: f.field) else {
            if e.keyCode == 48, hasFields, wc?.comments.tool == nil { focus(FormNavigation.next(after: nil, in: tabOrder, back: e.modifierFlags.contains(.shift))); return true }
            return false
        }
        switch e.keyCode {
        case 48: // Tab
            focus(FormNavigation.next(after: f, in: tabOrder, back: e.modifierFlags.contains(.shift))); return true
        case 53: focused = nil; refreshOverlays(); return true
        case 49, 36, 76: // Space, Return, Enter
            guard !fl.isReadOnly else { return true }
            switch fl.kind {
            case .checkBox, .radio: toggle(fl, widget: f.widget)
            case .pushButton: press(fl)
            case .text, .comboBox:
                if fl.kind == .comboBox, !fl.flags.contains(.edit), let h = hitFor(f) { showChoices(fl, h) } else { beginEditing(f) }
            case .listBox: if let h = hitFor(f) { showChoices(fl, h) }
            case .signature: viewer?.showTip(L("Signing fields arrives with the signing tools."))
            }
            return true
        case 123, 124, 125, 126 where fl.kind == .radio && !fl.isReadOnly:
            let n = fl.widgets.count
            guard n > 1 else { return true }
            let step = e.keyCode == 123 || e.keyCode == 126 ? n - 1 : 1
            let next = (f.widget + step) % n
            if !e.modifierFlags.contains(.control) { setRadio(fl, widget: next) }
            focused = stop(fl.name, widget: next)
            refreshOverlays(); return true
        case 125 where fl.kind.isChoice:
            if let h = hitFor(f) { showChoices(fl, h) }; return true
        default:
            // Typing into a focused text field starts editing with that character.
            if (fl.kind == .text || fl.kind == .comboBox && fl.flags.contains(.edit)), !fl.isReadOnly, fl.barcode == nil,
               let c = e.characters, !c.isEmpty, e.modifierFlags.intersection([.command, .control]).isEmpty, c.unicodeScalars.allSatisfy({ $0.value >= 32 && $0.value != 127 }) {
                beginEditing(f, typing: c); return true
            }
            return false
        }
    }

    var tabOrder: [FormNavigation.Stop] { FormNavigation.order(form, automatic: settings.automaticTabOrder) }

    func hitFor(_ s: FormNavigation.Stop) -> Hit? {
        guard let fl = form.field(named: s.field), s.widget < fl.widgets.count else { return nil }
        return Hit(field: fl, widget: fl.widgets[s.widget], stop: s)
    }

    /// Moves the focus to a field: scrolls it into view, runs blur/focus actions and opens text fields for typing.
    func focus(_ s: FormNavigation.Stop?) {
        endEditing(commit: true)
        if let old = focused, let fl = form.field(named: old.field) { runAction(fl, .blur) }
        focused = s
        guard let s, let fl = form.field(named: s.field) else { refreshOverlays(); return }
        if let page = pdfView?.document?.page(at: s.page) { pdfView?.go(to: s.rect.insetBy(dx: -20, dy: -20), on: page) }
        runAction(fl, .focus)
        if !fl.isReadOnly, fl.kind == .text && fl.barcode == nil || fl.kind == .comboBox && fl.flags.contains(.edit) { beginEditing(s) }
        refreshOverlays()
    }

    // MARK: values

    /// Commits a value through the session (keystroke check, validation, calculations) and saves it.
    @discardableResult
    func commit(_ name: String, _ value: FieldValue) -> Bool {
        let s = session
        switch s.commit(name, value) {
        case .rejected(let msg):
            host.beep()
            gateway.alert(L("Invalid Value"), msg, buttons: [L("OK")], style: .warning, suppressionID: nil, window: wc?.window)
            return false
        case .accepted(let updated):
            if case .text(let t) = value { updateSettings { $0.remember(t) } }
            return save(updated, actionName: String(format: L("Fill “%@”"), form.field(named: name)?.partialName ?? name))
        }
    }

    /// Writes the session's values of these fields (and the display text of custom formats) into the bytes.
    @discardableResult
    func save(_ names: [String], actionName: String) -> Bool {
        let s = session
        var ch = FormWriter.Changes()
        for n in names { ch.values[n] = s.value(n) }
        for n in names { if let fl = s.field(n), let js = fl.script(.format), FieldScript.parse(js) == .custom(js) { ch.display[n] = s.display(n) } }
        guard !ch.values.isEmpty else { return true }
        let ok = doc?.changeForm(actionName, ch) ?? false
        afterChange()
        return ok
    }

    func toggle(_ fl: FormField, widget: Int) {
        guard widget < fl.widgets.count, let on = fl.widgets[widget].onState else { return }
        if fl.kind == .radio {
            if fl.value.text == on, fl.flags.contains(.noToggleToOff) { return }
            commit(fl.name, .state(fl.value.text == on ? "Off" : on))
        } else {
            commit(fl.name, .state(fl.value.text == on ? "Off" : on))
        }
        runAction(fl, .mouseUp)
    }
    func setRadio(_ fl: FormField, widget: Int) {
        guard widget < fl.widgets.count, let on = fl.widgets[widget].onState, fl.value.text != on else { return }
        commit(fl.name, .state(on))
    }

    /// The list of a dropdown or list box as a menu at the field (several choices toggle in multi-select lists).
    func showChoices(_ fl: FormField, _ h: Hit) {
        guard let pv = pdfView, let page = pv.document?.page(at: h.stop.page), !fl.options.isEmpty else { host.beep(); return }
        let menu = NSMenu()
        let current: [String] = { if case .list(let l) = fl.value { return l }; return fl.value.text.isEmpty ? [] : [fl.value.text] }()
        for o in fl.options {
            let i = NSMenuItem(title: o.display.isEmpty ? o.export : o.display, action: #selector(choose(_:)), keyEquivalent: "")
            i.target = self; i.representedObject = [fl.name, o.export]
            i.state = current.contains(o.export) ? .on : .off
            menu.addItem(i)
        }
        let r = pv.convert(h.widget.rect, from: page)
        if AppModel.shared.isSelfTest { lastMenu = menu; return }
        menu.minimumWidth = r.width
        menu.popUp(positioning: nil, at: NSPoint(x: r.minX, y: r.minY), in: pv)
    }
    /// The last choice menu built (the self-test picks from it instead of showing it).
    var lastMenu: NSMenu?

    @objc func choose(_ i: NSMenuItem) {
        guard let pair = i.representedObject as? [String], pair.count == 2, let fl = form.field(named: pair[0]) else { return }
        if fl.kind == .listBox, fl.flags.contains(.multiSelect) {
            var l: [String] = { if case .list(let l) = fl.value { return l }; return fl.value.text.isEmpty ? [] : [fl.value.text] }()
            if let k = l.firstIndex(of: pair[1]) { l.remove(at: k) } else { l.append(pair[1]) }
            commit(fl.name, .list(fl.options.map(\.export).filter(l.contains)))
        } else {
            commit(fl.name, .text(pair[1]))
        }
    }

    // MARK: editing text

    func beginEditing(_ s: FormNavigation.Stop, typing: String? = nil) {
        guard let pv = pdfView, let fl = form.field(named: s.field), !fl.isReadOnly else { return }
        endEditing(commit: true)
        let ed = FieldEditor(controller: self, field: fl, stop: s, pdfView: pv)
        editor = ed
        ed.start(typing: typing)
        focused = s
        refreshOverlays()
    }

    /// Ends text editing; `commit` saves the text (false = Esc, the old value stays).
    func endEditing(commit doCommit: Bool) {
        guard let ed = editor else { return }
        editor = nil
        let text = ed.text
        ed.remove()
        if doCommit, let fl = form.field(named: ed.stop.field), text != session.value(fl.name).text {
            commit(fl.name, .text(text))
        }
        refreshOverlays()
    }

    /// Whether a typed change is allowed (keystroke event); refused keys beep and are dropped.
    func allows(_ name: String, current: String, change: String) -> Bool {
        let ok = session.allowsKeystroke(name, current: current, change: change)
        if !ok { host.beep() }
        return ok
    }

    // MARK: buttons and actions

    func press(_ fl: FormField) {
        guard canFill() else { return }
        // An image field: its only job is picking a picture, which works with scripts off too (T-A5.75).
        if let js = fl.script(.mouseUp), js.contains("buttonImportIcon"),
           js.replacingOccurrences(of: "event.target.buttonImportIcon();", with: "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            chooseButtonImage(fl.name)
            return
        }
        runAction(fl, .mouseUp)
    }

    /// Image fields (T-A5.75): an empty one opens a picker; one with a picture asks Change / Clear / Cancel.
    func chooseButtonImage(_ name: String) {
        guard let fl = form.field(named: name), fl.kind == .pushButton, let d = doc, canFill() else { return }
        var image: Data?
        if fl.widgets.contains(where: \.hasIcon) {
            switch gateway.alert(String(format: L("Change the picture in “%@”?"), fl.tooltip ?? fl.name), L("Choose another picture, or clear this one."),
                                 buttons: [L("Change…"), L("Clear"), L("Cancel")], style: .informational, suppressionID: nil, window: wc?.window) {
            case 0: break
            case 1:
                _ = d.changeCommentData(L("Clear Picture"), needs: { $0.canFillForms }, why: L("doesn’t allow filling in forms")) { f in
                    try FormWriter.setButtonImage(f, field: name, image: nil, name: d.displayName, producer: AppInfo.producer)
                }
                afterChange()
                return
            default: return
            }
        }
        guard let url = gateway.chooseItems(folders: false, types: [.image, .pdf], multiple: false)?.first else { return }
        guard let data = try? Data(contentsOf: url) else { return }
        image = data
        let ok = d.changeCommentData(L("Add Picture"), needs: { $0.canFillForms }, why: L("doesn’t allow filling in forms")) { f in
            try FormWriter.setButtonImage(f, field: name, image: image, name: d.displayName, producer: AppInfo.producer)
        }
        if !ok { return }
        afterChange()
    }

    /// Runs a field's action for a trigger (the widget's own mouse-up action is the field's /A).
    func runAction(_ fl: FormField, _ t: FieldTrigger) {
        guard let a = fl.actions[t] else { return }
        perform(a, field: fl.name, trigger: t)
    }

    func perform(_ a: FieldAction, field: String, trigger: FieldTrigger) {
        let s = session
        switch a {
        case .javaScript(let js):
            guard s.host != nil else { return }
            let name: FormEvent.Name = [.mouseUp: .mouseUp, .mouseDown: .mouseDown, .mouseEnter: .mouseEnter, .mouseExit: .mouseExit,
                                        .focus: .focus, .blur: .blur][trigger] ?? .mouseUp
            let before = s.values
            host.runAction(js, event: FormEvent(name: name, target: field, value: s.value(field).text), session: s)
            saveScriptChanges(since: before)
            applyScriptRequests()
        case .resetForm(let fields, let exclude):
            reset(fields.isEmpty ? nil : fields, exclude: exclude, ask: false)
        case .submitForm(let url, let fields, let exclude, let flags):
            submit(url: url, fields: fields, exclude: exclude, flags: flags)
        case .hide(let fields, let hide):
            setHidden(fields, hide)
        case .named(let n): runNamed(n)
        case .uri(let u): if let url = URL(string: u) { viewer?.pdfViewWillClick(onLink: pdfView!, with: url) }
        case .goToPage(let p): viewer?.go(toPage: p)
        case .launch(let what):
            gateway.alert(L("This button wasn’t run"), String(format: L("It asks to open “%@”. Forms can’t open files or apps."), what),
                          buttons: [L("OK")], style: .warning, suppressionID: nil, window: wc?.window)
        case .other: break
        }
    }

    /// Saves the values a script changed (and what they recalculate).
    func saveScriptChanges(since before: [String: FieldValue]) {
        let s = session
        var all = s.values.keys.filter { s.values[$0] != before[$0] }
        if !all.isEmpty, s.autoCalculate { for n in s.recalculate() where !all.contains(n) { all.append(n) } }
        if !all.isEmpty { save(all, actionName: L("Run Form Script")) }
    }

    /// What scripts asked for: resets, prints, submits, menu commands, focus, property changes.
    func applyScriptRequests() {
        let reqs = host.requests
        host.clearRequests()
        for r in reqs {
            if r.hasPrefix("reset:") {
                let json = String(r.dropFirst(6))
                let names = (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String] ?? []
                reset(names.isEmpty ? nil : names, exclude: false, ask: false)
            } else if r == "print" {
                let ok = gateway.alert(L("This document is trying to print"), L("Allow it to open the Print dialog?"),
                                       buttons: [L("Allow"), L("Don’t Allow")], style: .warning, suppressionID: nil, window: wc?.window) == 0
                if ok { doc?.printDocument(nil) }
            } else if r.hasPrefix("submit:") {
                submit(url: String(r.dropFirst(7)), fields: [], exclude: false, flags: 0)
            } else if r.hasPrefix("menu:") { runNamed(String(r.dropFirst(5))) }
            else if r.hasPrefix("focus:"), let s = stop(String(r.dropFirst(6))) { focus(s) }
            else if r.hasPrefix("spawn:") { spawnFromScript(String(r.dropFirst(6))) }
            else if r.hasPrefix("icon:") { chooseButtonImage(String(r.dropFirst(5))) }
            else if r == "calculate" { let u = session.recalculate(); if !u.isEmpty { save(u, actionName: L("Calculate")) } }
        }
        let props = host.takePropertyChanges()
        if !props.isEmpty { applyProperties(props) }
    }

    /// Field properties scripts changed (hidden, read-only, required, colours) become field changes.
    func applyProperties(_ props: [String: [String: Any]]) {
        var ups: [FormField] = []
        for (name, p) in props {
            guard var fl = form.field(named: name) else { continue }
            var changed = false
            func flag(_ f: FieldFlags, _ on: Any?) { if let b = on as? Bool { if b { fl.flags.insert(f) } else { fl.flags.remove(f) }; changed = true } }
            flag(.readOnly, p["readonly"]); flag(.required, p["required"])
            let hidden: Bool? = (p["hidden"] as? Bool) ?? (p["display"] as? Int).map { $0 == 1 || $0 == 3 }
            if let h = hidden { for i in fl.widgets.indices { fl.widgets[i].flags = h ? (fl.widgets[i].flags | 2) & ~4 : (fl.widgets[i].flags & ~2) | 4 }; changed = true }
            if let c = p["fillColor"] as? [Any] { let v = Self.colour(c); for i in fl.widgets.indices { fl.widgets[i].look.backgroundColor = v }; changed = true }
            if let c = p["strokeColor"] as? [Any] { let v = Self.colour(c); for i in fl.widgets.indices { fl.widgets[i].look.borderColor = v }; changed = true }
            if let c = p["textColor"] as? [Any], let v = Self.colour(c) { fl.textStyle.color = v; changed = true }
            if changed { ups.append(fl) }
        }
        guard !ups.isEmpty else { return }
        // Script property changes need only fill rights in practice; they're saved as field changes when allowed.
        doc?.changeForm(L("Run Form Script"), FormWriter.Changes(upserts: ups))
        afterChange()
    }
    static func colour(_ c: [Any]) -> [Double]? {
        guard let space = c.first as? String else { return nil }
        let v = c.dropFirst().compactMap { ($0 as? NSNumber)?.doubleValue }
        return space == "T" ? nil : v
    }

    func setHidden(_ names: [String], _ hide: Bool) {
        var props: [String: [String: Any]] = [:]
        for n in names { props[n] = ["hidden": hide] }
        applyProperties(props)
    }

    func runNamed(_ n: String) {
        switch n {
        case "NextPage": viewer?.go(toPage: (viewer?.currentPageIndex ?? 0) + 1)
        case "PrevPage": viewer?.go(toPage: (viewer?.currentPageIndex ?? 0) - 1)
        case "FirstPage": viewer?.go(toPage: 0)
        case "LastPage": viewer?.go(toPage: (pdfView?.document?.pageCount ?? 1) - 1)
        case "GoBack": pdfView?.goBack(nil)
        case "GoForward": pdfView?.goForward(nil)
        case "Print": doc?.printDocument(nil)
        case "SaveAs": doc?.saveAs(nil)
        case "Close": wc?.window?.performClose(nil)
        default: viewer?.showTip(String(format: L("The form asked for the command “%@”, which isn’t available."), n))
        }
    }

    /// Clear Form / reset actions (T-A5.9, T-A5.42). The form's own Reset button asks first; scripts don't.
    func reset(_ names: [String]?, exclude: Bool, ask: Bool) {
        endEditing(commit: false)
        if ask, gateway.alert(L("Reset the form?"), L("Every field goes back to its default value."), buttons: [L("Reset"), L("Cancel")],
                              style: .warning, suppressionID: nil, window: wc?.window) != 0 { return }
        guard let d = doc, canFill() else { return }
        _ = d.changeCommentData(L("Reset Form"), needs: { $0.canFillForms }, why: L("doesn’t allow filling in forms")) { f in
            try FormWriter.reset(f, names: names, exclude: exclude, name: d.displayName, producer: AppInfo.producer)
        }
        afterChange()
    }

    /// Submit (T-A5.11, T-A5.44): required fields first, then the data is prepared; sending to web addresses goes
    /// through the link rules, e-mail through the mail app.
    func submit(url: String, fields: [String], exclude: Bool, flags: Int) {
        endEditing(commit: true)
        let missing = session.missingRequired
        if !missing.isEmpty {
            updateSettings { $0.highlightFields = true }
            gateway.alert(L("Some required fields are empty"),
                          String(format: L("Fill in the highlighted required fields first: %@."), missing.map { form.field(named: $0)?.tooltip ?? $0 }.joined(separator: ", ")),
                          buttons: [L("OK")], style: .warning, suppressionID: nil, window: wc?.window)
            focus(stop(missing[0]))
            return
        }
        FormSubmit.run(self, url: url, fields: fields, exclude: exclude, flags: flags)
    }

    // MARK: after changes

    func afterChange() {
        refresh()
        refreshOverlays()
        wc?.refreshNotices()
        onChange?()
        if mode == .design { inspector?.reload() }
    }
    weak var inspector: FieldInspectorWindow?

    func setMode(_ m: Mode) {
        endEditing(commit: true)
        guard m != mode else { return }
        mode = m
        selection = []; tool = nil; designDrag = .none; tabClicks = nil
        if m == .design { wc?.comments.setTool(nil) }
        refreshOverlays()
        pdfView?.window?.invalidateCursorRects(for: pdfView!)
        onChange?()
    }

    // MARK: overlays

    var overlays: [ObjectIdentifier: CommentController.WeakOverlay] = [:]
    func register(_ o: PageBoxesOverlay, for page: PDFPage) { overlays[ObjectIdentifier(page)] = .init(o) }
    func refreshOverlays() {
        overlays = overlays.filter { $0.value.view != nil }
        for o in overlays.values { o.view?.needsDisplay = true }
    }

    /// Highlighting, required outlines, hover and focus (fill mode); boxes, names, selection and tab numbers (design).
    func drawOverlay(for page: PDFPage, in ctx: CGContext, transform t: CGAffineTransform) {
        guard let d = page.document else { return }
        let i = d.index(for: page)
        drawHoverPlace(page: i, ctx, t)
        if mode == .design, let g = snapGuides, g.page == i {
            ctx.saveGState()
            ctx.setStrokeColor(NSColor.systemPink.cgColor); ctx.setLineWidth(1); ctx.setLineDash(phase: 0, lengths: [4, 3])
            let b = page.bounds(for: .cropBox)
            for x in g.xs { ctx.move(to: CGPoint(x: x, y: b.minY).applying(t)); ctx.addLine(to: CGPoint(x: x, y: b.maxY).applying(t)) }
            for y in g.ys { ctx.move(to: CGPoint(x: b.minX, y: y).applying(t)); ctx.addLine(to: CGPoint(x: b.maxX, y: y).applying(t)) }
            ctx.strokePath()
            ctx.restoreGState()
        }
        if mode == .design { drawDesign(page: i, ctx, t); return }
        let s = settings
        ctx.saveGState(); defer { ctx.restoreGState() }
        let hl = NSColor(red: s.highlightColor[safe: 0] ?? 0.65, green: s.highlightColor[safe: 1] ?? 0.79, blue: s.highlightColor[safe: 2] ?? 0.94, alpha: 0.38)
        let req = NSColor(red: s.requiredColor[safe: 0] ?? 1, green: s.requiredColor[safe: 1] ?? 0, blue: s.requiredColor[safe: 2] ?? 0, alpha: 1)
        for fl in form.fields {
            for (wi, w) in fl.widgets.enumerated() where w.page == i && !w.isHidden {
                let r = w.rect.applying(t)
                let signed = fl.kind == .signature && fl.value != .none
                if s.highlightFields, !fl.isReadOnly, fl.kind != .pushButton, !signed, !s.highlightRequiredOnly || fl.isRequired {
                    ctx.setFillColor(hl.cgColor); ctx.fill(r)
                }
                if s.highlightFields, fl.isRequired, !fl.isReadOnly {
                    ctx.setStrokeColor(req.cgColor); ctx.setLineWidth(2); ctx.setLineDash(phase: 0, lengths: []); ctx.stroke(r.insetBy(dx: -1, dy: -1))
                }
                if s.showOverflowMarker, fl.kind == .text, !fl.flags.contains(.multiline), overflows(fl, w) {
                    let plus = NSAttributedString(string: "+", attributes: [.font: NSFont.boldSystemFont(ofSize: 10), .foregroundColor: NSColor.systemRed])
                    plus.draw(at: NSPoint(x: r.maxX + 2, y: r.minY))
                }
                let st = FormNavigation.Stop(field: fl.name, widget: wi, page: i, rect: w.rect)
                if s.hoverBorder, hover == st, !fl.isReadOnly {
                    ctx.setStrokeColor(NSColor.controlAccentColor.cgColor); ctx.setLineWidth(1); ctx.setLineDash(phase: 0, lengths: []); ctx.stroke(r)
                }
                if s.showFocusRectangle, focused == st, editor == nil {
                    ctx.setStrokeColor(NSColor.keyboardFocusIndicatorColor.cgColor); ctx.setLineWidth(1.5)
                    ctx.setLineDash(phase: 0, lengths: [2, 2]); ctx.stroke(r.insetBy(dx: -2, dy: -2))
                }
            }
        }
    }

    /// Whether a single-line value is wider than its field at the field's font size.
    func overflows(_ fl: FormField, _ w: FormWidget) -> Bool {
        let text = session.display(fl.name).text
        guard !text.isEmpty, fl.textStyle.size > 0, !fl.flags.contains(.comb) else { return false }
        let width = (text as NSString).size(withAttributes: [.font: NSFont(name: "Helvetica", size: fl.textStyle.size) ?? .systemFont(ofSize: fl.textStyle.size)]).width
        return width > w.rect.width - 4
    }

    // MARK: script messages

    func scriptAlert(_ msg: String, title: String, icon: Int, buttons: Int) -> Int {
        // nType: 0 OK, 1 OK-Cancel, 2 Yes-No, 3 Yes-No-Cancel. Returns 1 OK, 2 Cancel, 3 No, 4 Yes.
        let sets: [[(String, Int)]] = [[(L("OK"), 1)], [(L("OK"), 1), (L("Cancel"), 2)], [(L("Yes"), 4), (L("No"), 3)],
                                        [(L("Yes"), 4), (L("No"), 3), (L("Cancel"), 2)]]
        let set = sets[min(max(buttons, 0), 3)]
        let style: NSAlert.Style = icon == 0 ? .critical : icon == 1 ? .warning : .informational
        let r = gateway.alert(title.isEmpty ? L("Form") : title, msg, buttons: set.map(\.0), style: style, suppressionID: nil, window: wc?.window)
        return set[min(max(r, 0), set.count - 1)].1
    }
}

extension Array {
    subscript(safe i: Int) -> Element? { indices.contains(i) ? self[i] : nil }
}

/// The text editor laid over a text field or editable dropdown while filling: keystrokes go through the field's
/// checks, Tab and Shift-Tab move on, Return commits (a new line in multi-line fields), Esc cancels.
final class FieldEditor: NSObject, NSTextFieldDelegate {
    unowned let controller: FormController
    let field: FormField
    let stop: FormNavigation.Stop
    weak var pdfView: PDFView?
    let textField: FilteringTextField
    var cancelled = false

    init(controller: FormController, field: FormField, stop: FormNavigation.Stop, pdfView: PDFView) {
        self.controller = controller; self.field = field; self.stop = stop; self.pdfView = pdfView
        textField = field.flags.contains(.password) ? FilteringSecureTextField() : FilteringTextField()
        super.init()
    }

    var text: String { textField.stringValue }

    func start(typing: String?) {
        guard let pv = pdfView, let doc = pv.document?.page(at: stop.page) else { return }
        _ = doc
        let initial = controller.session.value(field.name).text
        textField.stringValue = initial
        lastText = initial
        textField.delegate = self
        textField.editor = self
        textField.isBordered = false
        textField.focusRingType = .none
        textField.drawsBackground = true
        textField.backgroundColor = NSColor.textBackgroundColor
        textField.textColor = NSColor.textColor
        textField.usesSingleLineMode = !field.flags.contains(.multiline)
        textField.cell?.wraps = field.flags.contains(.multiline)
        textField.cell?.isScrollable = !field.flags.contains(.multiline)
        textField.alignment = field.alignment == .center ? .center : field.alignment == .right ? .right : .natural
        textField.baseWritingDirection = .natural
        textField.setAccessibilityLabel(field.tooltip ?? field.name)
        if let js = field.script(.format), case .date(let fmt) = FieldScript.parse(js) {
            // Date fields get a calendar button beside them (T-A5.35).
            dateFormat = fmt
            let b = NSButton(image: NSImage(systemSymbolName: "calendar", accessibilityDescription: L("Choose a Date")) ?? NSImage(), target: self, action: #selector(showCalendar(_:)))
            b.isBordered = false
            b.toolTip = L("Choose a Date")
            calendarButton = b
        }
        reposition()
        pv.documentView?.addSubview(textField)
        if let b = calendarButton { pv.documentView?.addSubview(b) }
        pv.window?.makeFirstResponder(textField)
        if let t = typing, let ed = textField.currentEditor() as? NSTextView {
            ed.selectedRange = NSRange(location: 0, length: (textField.stringValue as NSString).length)
            ed.insertText(t, replacementRange: ed.selectedRange)
            _ = checkChange()
        }
    }

    /// Puts the editor over the field at the current zoom.
    func reposition() {
        guard let pv = pdfView, let page = pv.document?.page(at: stop.page), let dv = pv.documentView else { return }
        let r = pv.convert(pv.convert(stop.rect, from: page), to: dv)
        textField.frame = r
        calendarButton?.frame = NSRect(x: r.maxX + 2, y: r.midY - 9, width: 18, height: 18)
        let scale = pv.scaleFactor
        let size = field.textStyle.size > 0 ? field.textStyle.size : min(12, max(8, stop.rect.height * 0.6))
        textField.font = NSFont(name: "Helvetica", size: max(6, size * scale)) ?? .systemFont(ofSize: size * scale)
    }

    var calendarButton: NSButton?
    var dateFormat = ""
    var calendarPopover: NSPopover?

    @objc func showCalendar(_ s: Any?) {
        guard let b = calendarButton else { return }
        let picker = NSDatePicker()
        picker.datePickerStyle = .clockAndCalendar
        picker.datePickerElements = .yearMonthDay
        picker.dateValue = FieldScript.parseDate(textField.stringValue, format: dateFormat) ?? Date()
        picker.target = self; picker.action = #selector(pickedDate(_:))
        picker.sizeToFit()
        let vc = NSViewController(); vc.view = picker
        let pop = NSPopover(); pop.contentViewController = vc; pop.behavior = .transient
        calendarPopover = pop
        pop.show(relativeTo: b.bounds, of: b, preferredEdge: .maxY)
    }
    @objc func pickedDate(_ p: NSDatePicker) { pick(p.dateValue) }
    /// Writes the chosen date in the field's own format and commits it.
    func pick(_ d: Date) {
        calendarPopover?.close()
        textField.stringValue = FieldScript.formatDate(d, dateFormat)
        lastText = textField.stringValue
        controller.endEditing(commit: true)
    }

    func remove() {
        calendarButton?.removeFromSuperview()
        textField.delegate = nil
        textField.editor = nil
        let pv = pdfView
        textField.removeFromSuperview()
        pv?.window?.makeFirstResponder(pv)
    }

    /// The keystroke check, the character limit and comb fields.
    func shouldChange(current: String, range: NSRange, replacement: String) -> Bool {
        let ns = current as NSString
        let next = ns.replacingCharacters(in: range, with: replacement)
        if let max = field.maxLength, max > 0, next.count > max, replacement.count > 0 { controller.host.beep(); return false }
        guard !replacement.isEmpty else { return true }
        let before = ns.substring(to: range.location)
        return controller.allows(field.name, current: before + ns.substring(from: range.location + range.length), change: replacement)
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy sel: Selector) -> Bool {
        switch sel {
        case #selector(NSResponder.insertTab(_:)):
            let s = stop
            controller.endEditing(commit: true)
            controller.focus(FormNavigation.next(after: s, in: controller.tabOrder)); return true
        case #selector(NSResponder.insertBacktab(_:)):
            let s = stop
            controller.endEditing(commit: true)
            controller.focus(FormNavigation.next(after: s, in: controller.tabOrder, back: true)); return true
        case #selector(NSResponder.cancelOperation(_:)):
            cancelled = true
            controller.endEditing(commit: false); return true
        case #selector(NSResponder.insertNewline(_:)):
            if field.flags.contains(.multiline) { textView.insertNewlineIgnoringFieldEditor(nil); return true }
            let s = stop
            controller.endEditing(commit: true)
            controller.focused = s; controller.refreshOverlays(); return true
        case #selector(NSResponder.moveDown(_:)) where field.kind == .comboBox:
            if let h = controller.hitFor(stop) { controller.showChoices(field, h) }; return true
        default: return false
        }
    }

    /// Checks a change after it happened: the text before and after give the typed change; a refused change is
    /// undone (the key is dropped with a beep).
    func checkChange() -> Bool {
        let old = lastText, new = textField.stringValue
        guard old != new else { return true }
        let o = Array(old), n = Array(new)
        var p = 0
        while p < o.count && p < n.count && o[p] == n[p] { p += 1 }
        var sfx = 0
        while sfx < o.count - p && sfx < n.count - p && o[o.count - 1 - sfx] == n[n.count - 1 - sfx] { sfx += 1 }
        let replacement = String(n[p..<(n.count - sfx)])
        let range = NSRange(location: (String(o[..<p]) as NSString).length, length: (String(o[p..<(o.count - sfx)]) as NSString).length)
        if shouldChange(current: old, range: range, replacement: replacement) { lastText = new; return true }
        textField.stringValue = old
        if let ed = textField.currentEditor() { ed.selectedRange = NSRange(location: range.location, length: 0) }
        return false
    }
    var lastText = ""

    func controlTextDidChange(_ n: Notification) {
        guard checkChange() else { return }
        // Auto-Complete (T-A5.59): Basic completes in place; Advanced offers a list.
        let s = controller.settings
        guard s.autoComplete != .off, field.kind == .text, !field.flags.contains(.password), let ed = textField.currentEditor() as? NSTextView else { return }
        let typed = textField.stringValue
        guard ed.selectedRange.location == (typed as NSString).length, let first = s.suggestions(for: typed).first else { return }
        if s.autoComplete == .basic {
            textField.stringValue = first
            ed.selectedRange = NSRange(location: (typed as NSString).length, length: (first as NSString).length - (typed as NSString).length)
        } else if !AppModel.shared.isSelfTest {
            ed.complete(nil)
        }
    }
    func control(_ control: NSControl, textView: NSTextView, completions words: [String], forPartialWordRange r: NSRange, indexOfSelectedItem i: UnsafeMutablePointer<Int>) -> [String] {
        controller.settings.suggestions(for: textView.string)
    }

    func controlTextDidEndEditing(_ n: Notification) {
        // Clicking elsewhere or switching windows commits (unless Esc cancelled).
        if controller.editor === self, !cancelled {
            DispatchQueue.main.async { [weak self] in
                guard let self, self.controller.editor === self else { return }
                self.controller.endEditing(commit: true)
            }
        }
    }
}

/// The text field of the field editor (a separate class so password fields can use the secure cell).
class FilteringTextField: NSTextField {
    weak var editor: FieldEditor?
}
final class FilteringSecureTextField: FilteringTextField {
    override class var cellClass: AnyClass? { get { NSSecureTextFieldCell.self } set {} }
}
