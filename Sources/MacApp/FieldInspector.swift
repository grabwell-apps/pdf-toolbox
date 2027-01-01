import AppKit
import SwiftUI
import PDFToolboxCore

/// The field properties panel (T-A5.26–T-A5.37, T-A5.41–T-A5.44, T-A5.73, T-A5.76, T-A5.77). Its tabs depend on the
/// field type (barcode fields have no Format or Validate; several fields of mixed
/// types show only General and Appearance). Changes are applied with Apply; several selected fields take only the
/// properties that were changed (T-A5.25).
final class FieldInspectorModel: ObservableObject {
    weak var controller: FormController?
    @Published var draft = FormField(name: "", kind: .text)
    @Published var count = 0
    @Published var mixedKinds = false
    /// Which widget of the field the look and position tabs edit.
    @Published var widget = 0
    var originalName = ""
    /// Properties changed since loading (what a multi-field Apply carries over).
    var touched = Set<String>()

    // Format / validate / calculate choices, made into the standard scripts on Apply.
    enum FormatKind: String, CaseIterable { case none, number, percent, date, time, special, custom }
    @Published var formatKind: FormatKind = .none
    @Published var decimals = 2
    @Published var sepStyle = 0
    @Published var negStyle = 0
    @Published var currency = ""
    @Published var currencyFirst = true
    @Published var dateFormat = "m/d/yy"
    @Published var timeFormat = "HH:MM"
    @Published var special = 0
    @Published var mask = ""
    @Published var customFormat = ""
    @Published var customKeystroke = ""
    enum ValidateKind: String, CaseIterable { case none, range, custom }
    @Published var validateKind: ValidateKind = .none
    @Published var rangeMin = ""
    @Published var rangeMax = ""
    @Published var customValidate = ""
    enum CalcKind: String, CaseIterable { case none, simple, notation, custom }
    @Published var calcKind: CalcKind = .none
    @Published var calcOp = "SUM"
    @Published var calcFields = Set<String>()
    @Published var notation = ""
    @Published var customCalc = ""
    @Published var barcodeXML = false
    @Published var barcodeNames = false

    init(controller: FormController) { self.controller = controller; reload() }

    var fieldNames: [String] { controller?.form.fields.map(\.name).filter { $0 != originalName } ?? [] }

    func reload() {
        guard let c = controller else { return }
        let fields = c.selectedFields
        count = fields.count
        mixedKinds = Set(fields.map(\.kind)).count > 1
        guard let f = fields.first else { return }
        draft = f
        originalName = f.name
        widget = c.selection.first(where: { $0.field == f.name })?.widget ?? 0
        touched = []
        loadScripts(f)
    }

    func loadScripts(_ f: FormField) {
        formatKind = .none; validateKind = .none; calcKind = .none
        if let js = f.script(.format), let s = FieldScript.parse(js) {
            switch s {
            case .number(let d, let sep, let neg, let cur, let pre): formatKind = .number; decimals = d; sepStyle = sep; negStyle = neg; currency = cur; currencyFirst = pre
            case .percent(let d, let sep, _): formatKind = .percent; decimals = d; sepStyle = sep
            case .date(let fm): formatKind = .date; dateFormat = fm
            case .time(let fm): formatKind = .time; timeFormat = fm
            case .special(let k): formatKind = .special; special = k
            case .mask(let m): formatKind = .special; special = 4; mask = m
            default: formatKind = .custom; customFormat = js; customKeystroke = f.script(.keystroke) ?? ""
            }
        }
        if let js = f.script(.keystroke), case .mask(let m)? = FieldScript.parse(js) { formatKind = .special; special = 4; mask = m }
        if let js = f.script(.validate), let s = FieldScript.parse(js) {
            if case .range(let lo, let hi) = s { validateKind = .range; rangeMin = lo.map { FormSession.numberText($0) } ?? ""; rangeMax = hi.map { FormSession.numberText($0) } ?? "" }
            else { validateKind = .custom; customValidate = js }
        }
        if let js = f.script(.calculate), let s = FieldScript.parse(js) {
            switch s {
            case .simple(let op, let fs): calcKind = .simple; calcOp = op; calcFields = Set(fs)
            case .notation(let n): calcKind = .notation; notation = n
            case .barcode(let fs, let xml, let names): calcFields = Set(fs); barcodeXML = xml; barcodeNames = names
            default: calcKind = .custom; customCalc = js
            }
        }
    }

    /// The scripts the choices stand for (standard calls other readers understand).
    func scripts() -> [FieldTrigger: String?] {
        var out: [FieldTrigger: String?] = [:]
        func q(_ s: String) -> String { JSFormHost.quote(s) }
        switch formatKind {
        case .none: out[.format] = .some(nil); out[.keystroke] = .some(nil)
        case .number:
            out[.format] = "AFNumber_Format(\(decimals), \(sepStyle), \(negStyle), 0, \(q(currency)), \(currencyFirst));"
            out[.keystroke] = "AFNumber_Keystroke(\(decimals), \(sepStyle), \(negStyle), 0, \(q(currency)), \(currencyFirst));"
        case .percent:
            out[.format] = "AFPercent_Format(\(decimals), \(sepStyle));"; out[.keystroke] = "AFPercent_Keystroke(\(decimals), \(sepStyle));"
        case .date: out[.format] = "AFDate_FormatEx(\(q(dateFormat)));"; out[.keystroke] = "AFDate_KeystrokeEx(\(q(dateFormat)));"
        case .time: out[.format] = "AFTime_FormatEx(\(q(timeFormat)));"; out[.keystroke] = "AFTime_KeystrokeEx(\(q(timeFormat)));"
        case .special:
            if special == 4 { out[.format] = .some(nil); out[.keystroke] = "AFSpecial_KeystrokeEx(\(q(mask)));" }
            else { out[.format] = "AFSpecial_Format(\(special));"; out[.keystroke] = "AFSpecial_Keystroke(\(special));" }
        case .custom:
            out[.format] = customFormat.isEmpty ? .some(nil) : customFormat
            out[.keystroke] = customKeystroke.isEmpty ? .some(nil) : customKeystroke
        }
        switch validateKind {
        case .none: out[.validate] = .some(nil)
        case .range:
            let lo = Double(rangeMin), hi = Double(rangeMax)
            out[.validate] = "AFRange_Validate(\(lo != nil), \(lo.map { FormSession.numberText($0) } ?? "0"), \(hi != nil), \(hi.map { FormSession.numberText($0) } ?? "0"));"
        case .custom: out[.validate] = customValidate.isEmpty ? .some(nil) : customValidate
        }
        if draft.barcode != nil {
            out[.calculate] = BarcodeEncoder.script(fields: fieldNames.filter(calcFields.contains), xml: barcodeXML, names: barcodeNames)
        } else {
            switch calcKind {
            case .none: out[.calculate] = .some(nil)
            case .simple: out[.calculate] = "AFSimple_Calculate(\(q(calcOp)), new Array (\(fieldNames.filter(calcFields.contains).map(q).joined(separator: ", "))));"
            case .notation: out[.calculate] = "/** BVCALC \(notation) EVCALC **/ event.value = AFMakeNumber(0);"
            case .custom: out[.calculate] = customCalc.isEmpty ? .some(nil) : customCalc
            }
        }
        return out
    }

    func touch(_ k: String) { touched.insert(k) }

    func apply() {
        guard let c = controller else { return }
        if count > 1 {
            let d = draft, t = touched
            c.changeFields(L("Change Field Properties")) { f in
                for k in t {
                    switch k {
                    case "readonly": if d.isReadOnly { f.flags.insert(.readOnly) } else { f.flags.remove(.readOnly) }
                    case "required": if d.isRequired { f.flags.insert(.required) } else { f.flags.remove(.required) }
                    case "visibility": for i in f.widgets.indices { f.widgets[i].flags = d.widgets[safe: 0]?.flags ?? 4 }
                    case "borderColor": for i in f.widgets.indices { f.widgets[i].look.borderColor = d.widgets[safe: 0]?.look.borderColor }
                    case "backgroundColor": for i in f.widgets.indices { f.widgets[i].look.backgroundColor = d.widgets[safe: 0]?.look.backgroundColor }
                    case "borderWidth": for i in f.widgets.indices { f.widgets[i].look.borderWidth = d.widgets[safe: 0]?.look.borderWidth ?? 1 }
                    case "borderStyle": for i in f.widgets.indices { f.widgets[i].look.borderStyle = d.widgets[safe: 0]?.look.borderStyle ?? .solid }
                    case "textSize": f.textStyle.size = d.textStyle.size
                    case "textColor": f.textStyle.color = d.textStyle.color
                    case "alignment": f.alignment = d.alignment
                    case "tooltip": f.tooltip = d.tooltip
                    default: break
                    }
                }
            }
            touched = []
            return
        }
        var f = draft
        if f.name.trimmingCharacters(in: .whitespaces).isEmpty { f.name = originalName }
        if let other = c.form.field(named: f.name), f.name != originalName, other.kind != f.kind {
            c.gateway.alert(L("That name is taken"), String(format: L("A field of another type is already called “%@”."), f.name),
                            buttons: [L("OK")], style: .warning, suppressionID: nil, window: nil)
            return
        }
        if f.kind == .text || f.kind == .comboBox || f.barcode != nil {
            for (t, js) in scripts() { f.actions[t] = js.map { .javaScript($0) } }
        }
        // Authoring checks: a default value must pass the field's own format and range.
        if let s = f.script(.keystroke).flatMap(FieldScript.parse), s != .custom(f.script(.keystroke)!), !f.defaultValue.text.isEmpty,
           let msg = s.commitError(f.defaultValue.text, fieldName: f.name) {
            c.gateway.alert(L("The default value doesn’t fit the format"), msg, buttons: [L("OK")], style: .warning, suppressionID: nil, window: nil)
            return
        }
        if c.renameOrUpdate(old: originalName, field: f) { originalName = f.name; touched = [] }
    }

    // Bindings for flags and widget looks.
    func flag(_ fl: FieldFlags, key: String) -> Binding<Bool> {
        Binding(get: { self.draft.flags.contains(fl) },
                set: { v in if v { self.draft.flags.insert(fl) } else { self.draft.flags.remove(fl) }; self.touch(key); self.objectWillChange.send() })
    }
    var look: Binding<WidgetLook> {
        Binding(get: { self.draft.widgets[safe: self.widget]?.look ?? WidgetLook() },
                set: { v in
                    guard self.draft.widgets.indices.contains(self.widget) else { return }
                    self.draft.widgets[self.widget].look = v
                })
    }
    var rect: Binding<CGRect> {
        Binding(get: { self.draft.widgets[safe: self.widget]?.rect ?? .zero },
                set: { v in if self.draft.widgets.indices.contains(self.widget) { self.draft.widgets[self.widget].rect = v; self.touch("rect") } })
    }
    /// Visible, Hidden, Visible but doesn't print, Hidden but printable (annotation flags).
    var visibility: Binding<Int> {
        Binding(get: {
            let f = self.draft.widgets[safe: self.widget]?.flags ?? 4
            let hidden = f & 2 != 0, prints = f & 4 != 0
            return hidden ? (prints ? 3 : 1) : (prints ? 0 : 2)
        }, set: { v in
            let flags = [4, 2, 0, 6][min(max(v, 0), 3)]
            for i in self.draft.widgets.indices { self.draft.widgets[i].flags = (self.draft.widgets[i].flags & ~6) | flags }
            self.touch("visibility")
        })
    }
}

struct FieldInspectorView: View {
    @ObservedObject var model: FieldInspectorModel
    @State private var tab = "general"

    var tabs: [(String, String)] {
        let f = model.draft
        if model.count > 1 && model.mixedKinds { return [("general", L("General")), ("appearance", L("Appearance"))] }
        var t = [("general", L("General")), ("appearance", L("Appearance")), ("position", L("Position"))]
        if f.kind != .signature { t.append(("options", L("Options"))) }
        if model.count == 1 { t.append(("actions", L("Actions"))) }
        if (f.kind == .text || f.kind == .comboBox) && f.barcode == nil && model.count == 1 {
            t += [("format", L("Format")), ("validate", L("Validate")), ("calculate", L("Calculate"))]
        }
        if f.barcode != nil && model.count == 1 { t.append(("value", L("Value"))) }
        return t
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if model.count == 0 {
                Text(L("Select a field to see its properties.")).foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                Text(model.count > 1 ? String(format: L("%d fields"), model.count) : kindTitle).font(.headline)
                Picker("", selection: $tab) { ForEach(tabs, id: \.0) { Text($0.1).tag($0.0) } }.pickerStyle(.segmented).labelsHidden()
                ScrollView {
                    Group {
                        switch tab {
                        case "appearance": appearance
                        case "position": position
                        case "options": options
                        case "actions": ActionsEditor(model: model)
                        case "format": format
                        case "validate": validate
                        case "calculate": calculate
                        case "value": barcodeValue
                        default: general
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 4)
                }
                HStack { Spacer(); Button(L("Apply")) { model.apply() }.keyboardShortcut(.defaultAction) }
            }
        }
        .padding(12)
        .frame(minWidth: 380, minHeight: 420)
        .onChange(of: model.originalName) { _, _ in if !tabs.contains(where: { $0.0 == tab }) { tab = "general" } }
    }

    var kindTitle: String { FieldDefaults.tool(for: model.draft).title }

    var general: some View {
        Form {
            if model.count == 1 {
                TextField(L("Name"), text: $model.draft.name)
                TextField(L("Tooltip"), text: Binding(get: { model.draft.tooltip ?? "" }, set: { model.draft.tooltip = $0.isEmpty ? nil : $0; model.touch("tooltip") }))
                TextField(L("Name for export"), text: Binding(get: { model.draft.mappingName ?? "" }, set: { model.draft.mappingName = $0.isEmpty ? nil : $0 }))
            }
            Picker(L("Visibility"), selection: model.visibility) {
                Text(L("Visible")).tag(0); Text(L("Hidden")).tag(1); Text(L("Visible but doesn’t print")).tag(2); Text(L("Hidden but printable")).tag(3)
            }
            Picker(L("Orientation"), selection: Binding(get: { model.look.wrappedValue.rotation }, set: { model.look.wrappedValue.rotation = $0 })) {
                ForEach([0, 90, 180, 270], id: \.self) { Text("\($0)°").tag($0) }
            }
            Toggle(L("Read only"), isOn: model.flag(.readOnly, key: "readonly"))
            if model.draft.kind != .pushButton { Toggle(L("Required"), isOn: model.flag(.required, key: "required")) }
            Toggle(L("Leave out of exported data"), isOn: model.flag(.noExport, key: "noexport"))
        }
    }

    func colour(_ get: @escaping () -> [Double]?, _ set: @escaping ([Double]?) -> Void) -> some View {
        HStack {
            Toggle(L("None"), isOn: Binding(get: { get() == nil }, set: { set($0 ? nil : [0]) }))
            if get() != nil {
                ColorPicker("", selection: Binding(get: { Color(nsColor: PDFColour.ns(get() ?? [0])) },
                                                   set: { set(PDFColour.components(NSColor($0))) }), supportsOpacity: false).labelsHidden()
            }
        }
    }

    var appearance: some View {
        Form {
            LabeledContent(L("Border colour")) { colour({ model.look.wrappedValue.borderColor }, { model.look.wrappedValue.borderColor = $0; model.touch("borderColor") }) }
            LabeledContent(L("Fill colour")) { colour({ model.look.wrappedValue.backgroundColor }, { model.look.wrappedValue.backgroundColor = $0; model.touch("backgroundColor") }) }
            Picker(L("Line thickness"), selection: Binding(get: { model.look.wrappedValue.borderWidth }, set: { model.look.wrappedValue.borderWidth = $0; model.touch("borderWidth") })) {
                Text(L("None")).tag(0.0); Text(L("Thin")).tag(1.0); Text(L("Medium")).tag(2.0); Text(L("Thick")).tag(3.0)
            }
            Picker(L("Line style"), selection: Binding(get: { model.look.wrappedValue.borderStyle }, set: { model.look.wrappedValue.borderStyle = $0; model.touch("borderStyle") })) {
                Text(L("Solid")).tag(FieldBorderStyle.solid); Text(L("Dashed")).tag(FieldBorderStyle.dashed); Text(L("Beveled")).tag(FieldBorderStyle.beveled)
                Text(L("Inset")).tag(FieldBorderStyle.inset); Text(L("Underline")).tag(FieldBorderStyle.underline)
            }
            if model.draft.kind != .checkBox && model.draft.kind != .radio {
                Picker(L("Font size"), selection: Binding(get: { model.draft.textStyle.size }, set: { model.draft.textStyle.size = $0; model.touch("textSize") })) {
                    Text(L("Auto")).tag(0.0)
                    ForEach([6.0, 8, 9, 10, 11, 12, 14, 16, 18, 24, 36], id: \.self) { Text(FormSession.numberText($0)).tag($0) }
                }
            }
            LabeledContent(L("Text colour")) {
                ColorPicker("", selection: Binding(get: { Color(nsColor: PDFColour.ns(model.draft.textStyle.color)) },
                                                   set: { model.draft.textStyle.color = PDFColour.components(NSColor($0)); model.touch("textColor") }), supportsOpacity: false).labelsHidden()
            }
        }
    }

    var position: some View {
        Form {
            if model.draft.widgets.count > 1 {
                Picker(L("Box"), selection: $model.widget) {
                    ForEach(model.draft.widgets.indices, id: \.self) { i in Text(String(format: L("Box %d (page %d)"), i + 1, model.draft.widgets[i].page + 1)).tag(i) }
                }
            }
            number(L("Left (pt)"), { model.rect.wrappedValue.minX }, { model.rect.wrappedValue.origin.x = $0 })
            number(L("Bottom (pt)"), { model.rect.wrappedValue.minY }, { model.rect.wrappedValue.origin.y = $0 })
            number(L("Width (pt)"), { model.rect.wrappedValue.width }, { model.rect.wrappedValue.size.width = max(4, $0) })
            number(L("Height (pt)"), { model.rect.wrappedValue.height }, { model.rect.wrappedValue.size.height = max(4, $0) })
        }
    }
    func number(_ label: String, _ get: @escaping () -> Double, _ set: @escaping (Double) -> Void) -> some View {
        TextField(label, value: Binding(get: get, set: set), format: .number.precision(.fractionLength(0...2)))
    }

    @ViewBuilder var options: some View {
        let f = model.draft
        Form {
            switch f.kind {
            case .text:
                if f.barcode != nil { BarcodeOptions(model: model) } else {
                    Picker(L("Alignment"), selection: Binding(get: { model.draft.alignment }, set: { model.draft.alignment = $0; model.touch("alignment") })) {
                        Text(L("Left")).tag(FieldAlignment.left); Text(L("Centre")).tag(FieldAlignment.center); Text(L("Right")).tag(FieldAlignment.right)
                    }
                    TextField(L("Default value"), text: Binding(get: { model.draft.defaultValue.text }, set: { model.draft.defaultValue = $0.isEmpty ? .none : .text($0) }))
                    Toggle(L("Multi-line"), isOn: model.flag(.multiline, key: "multiline")).disabled(f.flags.contains(.password) || f.flags.contains(.fileSelect))
                    Toggle(L("Scroll long text"), isOn: Binding(get: { !model.draft.flags.contains(.doNotScroll) }, set: { v in if v { model.draft.flags.remove(.doNotScroll) } else { model.draft.flags.insert(.doNotScroll) } }))
                    Toggle(L("Password"), isOn: Binding(get: { model.draft.flags.contains(.password) }, set: { v in
                        // Password switches off multi-line, spelling, comb and rich text.
                        if v { model.draft.flags.insert(.password); model.draft.flags.subtract([.multiline, .comb, .richText]); model.draft.flags.insert(.doNotSpellCheck) }
                        else { model.draft.flags.remove(.password) }
                    }))
                    Toggle(L("Check spelling"), isOn: Binding(get: { !model.draft.flags.contains(.doNotSpellCheck) }, set: { v in if v { model.draft.flags.remove(.doNotSpellCheck) } else { model.draft.flags.insert(.doNotSpellCheck) } }))
                        .disabled(f.flags.contains(.password))
                    Toggle(L("Rich text formatting"), isOn: model.flag(.richText, key: "rich")).disabled(f.flags.contains(.password))
                    HStack {
                        Toggle(L("Limit to"), isOn: Binding(get: { model.draft.maxLength != nil }, set: { model.draft.maxLength = $0 ? (model.draft.maxLength ?? 10) : nil }))
                        TextField("", value: Binding(get: { model.draft.maxLength ?? 0 }, set: { model.draft.maxLength = $0 > 0 ? $0 : nil }), format: .number).frame(width: 60)
                        Text(L("characters"))
                    }
                    // Comb needs a limit and no multi-line, password, scrolling, spelling or rich text.
                    Toggle(L("Comb of characters (spread evenly)"), isOn: model.flag(.comb, key: "comb"))
                        .disabled(f.maxLength == nil || f.flags.contains(.multiline) || f.flags.contains(.password) || f.flags.contains(.richText))
                }
            case .comboBox, .listBox: ChoiceOptions(model: model)
            case .checkBox, .radio:
                Picker(L("Style"), selection: Binding(get: { model.look.wrappedValue.checkStyle }, set: { model.look.wrappedValue.checkStyle = $0 })) {
                    ForEach(CheckStyle.allCases, id: \.self) { Text(L($0.rawValue.capitalized)).tag($0) }
                }
                TextField(f.kind == .radio ? L("Button choice") : L("Export value"), text: Binding(
                    get: { model.draft.widgets[safe: model.widget]?.onState ?? "Yes" },
                    set: { v in if model.draft.widgets.indices.contains(model.widget), !v.isEmpty { model.draft.widgets[model.widget].onState = v } }))
                Toggle(L("Selected by default"), isOn: Binding(
                    get: { let on = model.draft.widgets[safe: model.widget]?.onState; return on != nil && model.draft.defaultValue.text == on },
                    set: { v in model.draft.defaultValue = v ? .state(model.draft.widgets[safe: model.widget]?.onState ?? "Yes") : .none }))
                if f.kind == .radio { Toggle(L("Buttons with the same choice select together"), isOn: model.flag(.radiosInUnison, key: "unison")) }
            case .pushButton:
                TextField(L("Label"), text: Binding(get: { model.look.wrappedValue.caption ?? "" }, set: { model.look.wrappedValue.caption = $0 }))
                TextField(L("Label when pressed"), text: Binding(get: { model.look.wrappedValue.downCaption ?? "" }, set: { model.look.wrappedValue.downCaption = $0.isEmpty ? nil : $0 }))
                TextField(L("Label on rollover"), text: Binding(get: { model.look.wrappedValue.rolloverCaption ?? "" }, set: { model.look.wrappedValue.rolloverCaption = $0.isEmpty ? nil : $0 }))
                Picker(L("Highlight"), selection: Binding(get: { model.look.wrappedValue.highlight }, set: { model.look.wrappedValue.highlight = $0 })) {
                    Text(L("None")).tag("N"); Text(L("Invert")).tag("I"); Text(L("Outline")).tag("O"); Text(L("Push")).tag("P")
                }
                Picker(L("Layout"), selection: Binding(get: { model.look.wrappedValue.layout }, set: { model.look.wrappedValue.layout = $0 })) {
                    Text(L("Label only")).tag(0); Text(L("Icon only")).tag(1); Text(L("Icon top, label bottom")).tag(2); Text(L("Label top, icon bottom")).tag(3)
                    Text(L("Icon left, label right")).tag(4); Text(L("Label left, icon right")).tag(5); Text(L("Label over icon")).tag(6)
                }
            case .signature: EmptyView()
            }
        }
    }

    var format: some View {
        Form {
            Picker(L("Format"), selection: $model.formatKind) {
                Text(L("None")).tag(FieldInspectorModel.FormatKind.none); Text(L("Number")).tag(FieldInspectorModel.FormatKind.number)
                Text(L("Percentage")).tag(FieldInspectorModel.FormatKind.percent); Text(L("Date")).tag(FieldInspectorModel.FormatKind.date)
                Text(L("Time")).tag(FieldInspectorModel.FormatKind.time); Text(L("Special")).tag(FieldInspectorModel.FormatKind.special)
                Text(L("Custom script")).tag(FieldInspectorModel.FormatKind.custom)
            }
            switch model.formatKind {
            case .number, .percent:
                Stepper(String(format: L("Decimal places: %d"), model.decimals), value: $model.decimals, in: 0...10)
                Picker(L("Separator style"), selection: $model.sepStyle) {
                    Text("1,234.56").tag(0); Text("1234.56").tag(1); Text("1.234,56").tag(2); Text("1234,56").tag(3); Text("1’234.56").tag(4)
                }
                if model.formatKind == .number {
                    TextField(L("Currency symbol"), text: $model.currency)
                    Toggle(L("Symbol before the number"), isOn: $model.currencyFirst)
                    Picker(L("Negative numbers"), selection: $model.negStyle) {
                        Text("-1,234.01").tag(0); Text(L("Red")).tag(1); Text("(1,234.01)").tag(2); Text(L("Red in brackets")).tag(3)
                    }
                }
            case .date:
                Picker(L("Date format"), selection: $model.dateFormat) {
                    ForEach(FieldScript.dateFormats + ["dd/mm/yyyy", "yyyy-mm-dd", "dd.mm.yyyy", "d mmmm yyyy"], id: \.self) { Text($0).tag($0) }
                }
                TextField(L("Or your own"), text: $model.dateFormat)
            case .time:
                Picker(L("Time format"), selection: $model.timeFormat) { ForEach(FieldScript.timeFormats, id: \.self) { Text($0).tag($0) } }
            case .special:
                Picker(L("Kind"), selection: $model.special) {
                    Text(L("ZIP code")).tag(0); Text(L("ZIP + 4")).tag(1); Text(L("Phone number")).tag(2); Text(L("Social security number")).tag(3)
                    Text(L("Arbitrary mask")).tag(4)
                }
                if model.special == 4 {
                    TextField(L("Mask"), text: $model.mask)
                    Text(L("9 = digit, A = letter, O = letter or digit, X = any character; anything else is typed as is.")).font(.caption).foregroundStyle(.secondary)
                }
            case .custom:
                Text(L("Format script")); TextEditor(text: $model.customFormat).font(.system(.body, design: .monospaced)).frame(height: 80)
                Text(L("Keystroke script")); TextEditor(text: $model.customKeystroke).font(.system(.body, design: .monospaced)).frame(height: 80)
            case .none: EmptyView()
            }
        }
    }

    var validate: some View {
        Form {
            Picker(L("Check"), selection: $model.validateKind) {
                Text(L("Nothing")).tag(FieldInspectorModel.ValidateKind.none); Text(L("Value is in a range")).tag(FieldInspectorModel.ValidateKind.range)
                Text(L("Custom script")).tag(FieldInspectorModel.ValidateKind.custom)
            }
            if model.validateKind == .range {
                TextField(L("From (leave empty for no minimum)"), text: $model.rangeMin)
                TextField(L("To (leave empty for no maximum)"), text: $model.rangeMax)
            }
            if model.validateKind == .custom { TextEditor(text: $model.customValidate).font(.system(.body, design: .monospaced)).frame(height: 120) }
        }
    }

    var calculate: some View {
        Form {
            Picker(L("Value"), selection: $model.calcKind) {
                Text(L("Not calculated")).tag(FieldInspectorModel.CalcKind.none); Text(L("Of these fields")).tag(FieldInspectorModel.CalcKind.simple)
                Text(L("Simplified field notation")).tag(FieldInspectorModel.CalcKind.notation); Text(L("Custom script")).tag(FieldInspectorModel.CalcKind.custom)
            }
            switch model.calcKind {
            case .simple:
                Picker(L("Operation"), selection: $model.calcOp) {
                    Text(L("Sum (+)")).tag("SUM"); Text(L("Product (×)")).tag("PRD"); Text(L("Average")).tag("AVG"); Text(L("Minimum")).tag("MIN"); Text(L("Maximum")).tag("MAX")
                }
                FieldChecklist(names: model.fieldNames, chosen: $model.calcFields)
            case .notation:
                TextField(L("For example: price * quantity"), text: $model.notation)
            case .custom:
                TextEditor(text: $model.customCalc).font(.system(.body, design: .monospaced)).frame(height: 120)
            case .none: EmptyView()
            }
        }
    }

    var barcodeValue: some View {
        Form {
            Picker(L("Encode as"), selection: $model.barcodeXML) { Text(L("Tab-delimited text")).tag(false); Text(L("XML")).tag(true) }
            if !model.barcodeXML { Toggle(L("Field names on the first line"), isOn: $model.barcodeNames) }
            Text(L("Fields to encode:"))
            FieldChecklist(names: model.fieldNames, chosen: $model.calcFields)
            Text(L("The barcode redraws whenever one of these fields changes.")).font(.caption).foregroundStyle(.secondary)
        }
    }
}

/// A checklist of field names with Select All / None / Invert.
struct FieldChecklist: View {
    let names: [String]
    @Binding var chosen: Set<String>
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Button(L("Select All")) { chosen = Set(names) }
                Button(L("Deselect All")) { chosen = [] }
                Button(L("Invert")) { chosen = Set(names).subtracting(chosen) }
            }.controlSize(.small)
            ForEach(names, id: \.self) { n in
                Toggle(n, isOn: Binding(get: { chosen.contains(n) }, set: { v in if v { chosen.insert(n) } else { chosen.remove(n) } }))
            }
        }
    }
}

/// Items of a dropdown or list box: export value and display text, order, default, and the choice flags.
struct ChoiceOptions: View {
    @ObservedObject var model: FieldInspectorModel
    @State private var newItem = ""
    @State private var newExport = ""
    @State private var picked: Int?
    var body: some View {
        let f = model.draft
        VStack(alignment: .leading) {
            HStack {
                TextField(L("Item"), text: $newItem)
                TextField(L("Export value (optional)"), text: $newExport)
                Button(L("Add")) {
                    guard !newItem.isEmpty else { return }
                    model.draft.options.append((newExport.isEmpty ? newItem : newExport, newItem)); newItem = ""; newExport = ""
                }
            }
            List(selection: $picked) {
                ForEach(Array(f.options.enumerated()), id: \.offset) { i, o in
                    HStack { Text(o.display); Spacer(); if o.export != o.display { Text(o.export).foregroundStyle(.secondary) }
                        if model.draft.defaultValue.text == o.export { Image(systemName: "checkmark") } }.tag(i)
                }
            }.frame(height: 120)
            HStack {
                Button(L("Delete")) { if let p = picked, p < model.draft.options.count { model.draft.options.remove(at: p); picked = nil } }
                Button(L("Move Up")) { if let p = picked, p > 0 { model.draft.options.swapAt(p, p - 1); picked = p - 1 } }
                Button(L("Move Down")) { if let p = picked, p + 1 < model.draft.options.count { model.draft.options.swapAt(p, p + 1); picked = p + 1 } }
                Button(L("Make Default")) { if let p = picked, p < model.draft.options.count { model.draft.defaultValue = .text(model.draft.options[p].export) } }
            }.controlSize(.small)
            Toggle(L("Sort items"), isOn: model.flag(.sort, key: "sort"))
            if f.kind == .comboBox { Toggle(L("Allow typing your own text"), isOn: model.flag(.edit, key: "edit")) }
            if f.kind == .listBox { Toggle(L("Allow several choices"), isOn: model.flag(.multiSelect, key: "multi")) }
            Toggle(L("Save the choice at once"), isOn: model.flag(.commitOnSelChange, key: "commit"))
        }
    }
}

/// Barcode settings with the decode-condition presets (T-A5.33, T-A5.76).
struct BarcodeOptions: View {
    @ObservedObject var model: FieldInspectorModel
    var settings: Binding<BarcodeSettings> {
        Binding(get: { model.draft.barcode ?? BarcodeSettings() }, set: { model.draft.barcode = $0 })
    }
    var body: some View {
        Picker(L("Symbology"), selection: settings.symbology) { ForEach(BarcodeSymbology.allCases, id: \.self) { Text($0.label).tag($0) } }
        Menu(L("Decode condition")) {
            ForEach(BarcodeSettings.presets(for: settings.wrappedValue.symbology), id: \.name) { p in
                Button(p.name) { var s = settings.wrappedValue; s.moduleSize = p.moduleSize; s.yxRatio = p.yxRatio; s.errorCorrection = p.errorCorrection; settings.wrappedValue = s }
            }
            let custom = AppModel.shared.settings.settings.forms.barcodePresets.filter { $0.symbology == settings.wrappedValue.symbology }
            if !custom.isEmpty { Divider() }
            ForEach(custom) { p in
                Button(p.name) { var s = settings.wrappedValue; s.moduleSize = p.moduleSize; s.yxRatio = p.yxRatio; s.errorCorrection = p.errorCorrection; settings.wrappedValue = s }
            }
        }
        Toggle(L("Fit the field (no fixed module size)"), isOn: Binding(get: { settings.wrappedValue.moduleSize == nil }, set: { settings.wrappedValue.moduleSize = $0 ? nil : 1 }))
        if let m = settings.wrappedValue.moduleSize {
            TextField(L("Module size (pt)"), value: Binding(get: { m }, set: { settings.wrappedValue.moduleSize = max(0.25, $0) }), format: .number)
        }
        switch settings.wrappedValue.symbology {
        case .qr:
            Picker(L("Error correction"), selection: settings.errorCorrection) { Text("L").tag(0); Text("M").tag(1); Text("Q").tag(2); Text("H").tag(3) }
        case .pdf417:
            Stepper(String(format: L("Error correction: %d"), settings.wrappedValue.errorCorrection), value: settings.errorCorrection, in: 0...8)
            TextField(L("Row height to module width (Y/X)"), value: settings.yxRatio, format: .number)
        case .dataMatrix:
            Text(L("Data Matrix uses fixed error correction (ECC 200).")).font(.caption).foregroundStyle(.secondary)
        }
        Toggle(L("Compress the data first"), isOn: settings.compress)
        if settings.wrappedValue.compress { Text(L("Handheld scanners can’t read compressed data; use this with document scanners and decoding software.")).font(.caption).foregroundStyle(.orange) }
    }
}

/// Field actions by trigger (T-A5.41–T-A5.44, T-A5.85).
struct ActionsEditor: View {
    @ObservedObject var model: FieldInspectorModel
    @State private var trigger: FieldTrigger = .mouseUp
    @State private var adding = "javascript"
    @State private var text = ""
    @State private var fields = Set<String>()
    @State private var hide = true

    let triggers: [(FieldTrigger, String)] = [(.mouseUp, L("Mouse Up")), (.mouseDown, L("Mouse Down")), (.mouseEnter, L("Mouse Enter")),
                                             (.mouseExit, L("Mouse Exit")), (.focus, L("On Focus")), (.blur, L("On Blur"))]
    var body: some View {
        Form {
            Picker(L("When"), selection: $trigger) { ForEach(triggers, id: \.0) { Text($0.1).tag($0.0) } }
            if let a = model.draft.actions[trigger] {
                LabeledContent(L("Action")) { Text(Self.describe(a)).lineLimit(3) }
                Button(L("Remove Action")) { model.draft.actions[trigger] = nil }
            } else {
                Picker(L("Add"), selection: $adding) {
                    Text(L("Run a JavaScript")).tag("javascript"); Text(L("Reset a form")).tag("reset"); Text(L("Submit a form")).tag("submit")
                    Text(L("Show or hide a field")).tag("hide"); Text(L("Open a web link")).tag("uri"); Text(L("Go to a page")).tag("page")
                    Text(L("Run a menu command")).tag("named")
                }
                switch adding {
                case "javascript": TextEditor(text: $text).font(.system(.body, design: .monospaced)).frame(height: 90)
                case "reset", "hide":
                    if adding == "hide" { Picker("", selection: $hide) { Text(L("Hide")).tag(true); Text(L("Show")).tag(false) }.pickerStyle(.segmented) }
                    FieldChecklist(names: model.fieldNames + [model.originalName], chosen: $fields)
                case "submit":
                    TextField(L("Web address (https:// or mailto:)"), text: $text)
                case "uri": TextField(L("Web address"), text: $text)
                case "page": TextField(L("Page number"), text: $text)
                default:
                    Picker(L("Command"), selection: $text) {
                        Text(L("Next Page")).tag("NextPage"); Text(L("Previous Page")).tag("PrevPage"); Text(L("First Page")).tag("FirstPage")
                        Text(L("Last Page")).tag("LastPage"); Text(L("Go Back")).tag("GoBack"); Text(L("Print")).tag("Print")
                    }
                }
                Button(L("Add Action")) { add() }
            }
        }
    }
    func add() {
        let a: FieldAction?
        switch adding {
        case "javascript": a = text.isEmpty ? nil : .javaScript(text)
        case "reset": a = .resetForm(fields: Array(fields).sorted(), exclude: false)
        case "hide": a = fields.isEmpty ? nil : .hide(fields: Array(fields).sorted(), hide: hide)
        case "submit":
            if let u = URL(string: text), ["https", "http", "mailto"].contains(u.scheme?.lowercased() ?? "") { a = .submitForm(url: text, fields: [], exclude: false, flags: 4) }
            else { AppModel.shared.gateway.alert(L("That web address isn’t valid"), L("Use an address starting with https:// or mailto:."), buttons: [L("OK")], style: .warning, suppressionID: nil, window: nil); a = nil }
        case "uri": a = URL(string: text) != nil && !text.isEmpty ? .uri(text) : nil
        case "page": a = Int(text).map { .goToPage(max(0, $0 - 1)) }
        default: a = text.isEmpty ? nil : .named(text)
        }
        if let a { model.draft.actions[trigger] = a; text = ""; fields = [] }
    }
    static func describe(_ a: FieldAction) -> String {
        switch a {
        case .javaScript(let s): return String(format: L("Run a JavaScript: %@"), String(s.prefix(80)))
        case .resetForm(let f, _): return f.isEmpty ? L("Reset the whole form") : String(format: L("Reset: %@"), f.joined(separator: ", "))
        case .submitForm(let u, _, _, _): return String(format: L("Submit to %@"), u)
        case .hide(let f, let h): return String(format: h ? L("Hide %@") : L("Show %@"), f.joined(separator: ", "))
        case .named(let n): return String(format: L("Menu command %@"), n)
        case .uri(let u): return String(format: L("Open %@"), u)
        case .goToPage(let p): return String(format: L("Go to page %d"), p + 1)
        case .launch(let w): return String(format: L("Open a file: %@ (not run)"), w)
        case .other: return L("Another kind of action (kept as it is)")
        }
    }
}

/// PDF colour components ↔ AppKit colours.
enum PDFColour {
    static func ns(_ c: [Double]) -> NSColor {
        switch c.count {
        case 1: return NSColor(white: c[0], alpha: 1)
        case 4: return NSColor(deviceCyan: c[0], magenta: c[1], yellow: c[2], black: c[3], alpha: 1)
        case 3: return NSColor(red: c[0], green: c[1], blue: c[2], alpha: 1)
        default: return .black
        }
    }
    static func components(_ c: NSColor) -> [Double] {
        guard let s = c.usingColorSpace(.sRGB) else { return [0] }
        let v = [Double(s.redComponent), Double(s.greenComponent), Double(s.blueComponent)].map { ($0 * 1000).rounded() / 1000 }
        return v[0] == v[1] && v[1] == v[2] ? [v[0]] : v
    }
}

/// The floating panel that holds the inspector.
final class FieldInspectorWindow: NSPanel {
    let model: FieldInspectorModel
    init(controller: FormController) {
        model = FieldInspectorModel(controller: controller)
        super.init(contentRect: NSRect(x: 0, y: 0, width: 420, height: 520), styleMask: [.titled, .closable, .resizable, .utilityWindow],
                   backing: .buffered, defer: true)
        title = L("Field Properties")
        isFloatingPanel = true
        hidesOnDeactivate = true
        isReleasedWhenClosed = false
        contentView = NSHostingView(rootView: FieldInspectorView(model: model))
        contentMinSize = NSSize(width: 380, height: 420)
    }
    func reload() { model.reload() }
}

extension FormController {
    func showInspector() {
        let w = inspector ?? {
            let w = FieldInspectorWindow(controller: self)
            inspectorStrong = w
            return w
        }()
        inspector = w
        w.reload()
        if AppModel.shared.isSelfTest { return }
        if !w.isVisible { w.center() }
        w.orderFront(nil)
    }
    var inspectorStrong: FieldInspectorWindow? {
        get { objc_getAssociatedObject(self, &inspectorKey) as? FieldInspectorWindow }
        set { objc_setAssociatedObject(self, &inspectorKey, newValue, .OBJC_ASSOCIATION_RETAIN) }
    }
}
private var inspectorKey = 0
