import Foundation
import CoreGraphics

/// Reads a document's interactive form (/AcroForm) into `PDFForm`: walks the field tree with inherited entries
/// (ISO 32000-2 §12.7.4), finds each widget's page and reads values, options, looks and actions.
public enum FormReader {
    public static func read(_ f: PDFFile) -> PDFForm {
        var form = PDFForm()
        guard let acro = f.dict(f.catalog["AcroForm"]) else { return form }
        form.needAppearances = f.resolve(acro["NeedAppearances"]).boolValue ?? false
        form.signatureFlags = f.resolve(acro["SigFlags"]).intValue ?? 0
        if let da = f.resolve(acro["DA"]).textValue { form.defaultStyle = FieldTextStyle(da: da) }
        form.hasXFA = acro["XFA"] != nil

        // Page of every widget, from the pages' /Annots.
        var pageOf: [Int: Int] = [:]
        for (i, p) in f.pages.enumerated() {
            for a in f.array(p.dict["Annots"]) ?? [] { if let r = a.refValue { pageOf[r.num] = i; form.annotOrder[i, default: []].append(r.num) } }
            if let t = f.resolve(p.dict["Tabs"]).nameValue { form.pageTabs[i] = t }
        }
        let pageRefs = f.pages.map { $0.ref?.num }

        var seen = Set<Int>()
        func visit(_ obj: PDFObject, parentName: String, inherited: PDFDict, depth: Int) {
            guard depth < 32, let d = f.dict(obj) else { return }
            if let r = obj.refValue { if seen.contains(r.num) { return }; seen.insert(r.num) }
            var inh = inherited
            for k in ["FT", "Ff", "V", "DV", "DA", "Q", "Opt", "MaxLen", "DS", "RV"] where d[k] != nil { inh[k] = d[k] }
            let partial = f.resolve(d["T"]).textValue
            let name = partial.map { parentName.isEmpty ? $0 : parentName + "." + $0 } ?? parentName
            let kids = f.array(d["Kids"]) ?? []
            // Kids that have their own /T are fields; kids without are widgets of this field.
            let fieldKids = kids.filter { f.dict($0)?["T"] != nil }
            if !fieldKids.isEmpty || (partial != nil && kids.contains { f.dict($0)?["T"] != nil }) {
                for k in fieldKids { visit(k, parentName: name, inherited: inh, depth: depth + 1) }
                return
            }
            guard !name.isEmpty || d["FT"] != nil || inh["FT"] != nil else { return }
            var widgetObjs = kids
            if kids.isEmpty, d.name("Subtype") == "Widget" || d["Rect"] != nil { widgetObjs = [obj] }
            form.fields.append(field(f, ref: obj.refValue, dict: d, name: name, inherited: inh, widgets: widgetObjs,
                                     pageOf: pageOf, pageRefs: pageRefs))
        }
        for top in f.array(acro["Fields"]) ?? [] { visit(top, parentName: "", inherited: PDFDict(), depth: 0) }

        if let co = f.array(acro["CO"]) {
            let byRef = Dictionary(form.fields.compactMap { fl in fl.ref.map { ($0.num, fl.name) } }, uniquingKeysWith: { a, _ in a })
            form.calculationOrder = co.compactMap { $0.refValue.flatMap { byRef[$0.num] } }
        }
        form.isDynamicXFA = form.hasXFA && form.fields.allSatisfy { $0.widgets.isEmpty }
        return form
    }

    static func field(_ f: PDFFile, ref: PDFRef?, dict d: PDFDict, name: String, inherited inh: PDFDict, widgets: [PDFObject],
                      pageOf: [Int: Int], pageRefs: [Int?]) -> FormField {
        let flags = FieldFlags(rawValue: f.resolve(inh["Ff"]).intValue ?? 0)
        let kind: FieldKind
        switch f.resolve(inh["FT"]).nameValue {
        case "Btn": kind = flags.contains(.pushButton) ? .pushButton : flags.contains(.radio) ? .radio : .checkBox
        case "Ch": kind = flags.contains(.combo) ? .comboBox : .listBox
        case "Sig": kind = .signature
        default: kind = .text
        }
        var fl = FormField(ref: ref, name: name, kind: kind)
        fl.flags = flags
        fl.value = value(f, inh["V"], kind: kind)
        fl.defaultValue = value(f, inh["DV"], kind: kind)
        fl.maxLength = f.resolve(inh["MaxLen"]).intValue
        fl.alignment = FieldAlignment(rawValue: f.resolve(inh["Q"]).intValue ?? 0) ?? .left
        if let da = f.resolve(inh["DA"]).textValue ?? f.dict(f.catalog["AcroForm"]).flatMap({ f.resolve($0["DA"]).textValue }) {
            fl.textStyle = FieldTextStyle(da: da)
        }
        fl.tooltip = f.resolve(d["TU"]).textValue
        fl.mappingName = f.resolve(d["TM"]).textValue
        let rv = f.resolve(inh["RV"])
        if case .stream = rv { fl.richValue = (try? f.streamData(rv)).map { String(decoding: $0, as: UTF8.self) } } else { fl.richValue = rv.textValue }
        fl.topIndex = f.resolve(d["TI"]).intValue ?? 0
        if kind == .text, let pmd = f.dict(d["PMD"]) ?? f.dict(inh["PMD"]) { fl.barcode = BarcodeSettings(pmd: pmd, file: f) }
        for o in f.array(inh["Opt"]) ?? [] {
            if let pair = f.array(o), pair.count >= 2 {
                fl.options.append((f.resolve(pair[0]).textValue ?? "", f.resolve(pair[1]).textValue ?? ""))
            } else if let s = f.resolve(o).textValue {
                fl.options.append((s, s))
            }
        }
        // Actions: the field's /AA (value events), and the widget's /A and /AA (mouse and focus events).
        var actions: [FieldTrigger: FieldAction] = [:]
        if let aa = f.dict(d["AA"]) { for t in FieldTrigger.allCases { if let a = aa[t.rawValue] { actions[t] = action(f, a) } } }
        for (i, w) in widgets.enumerated() {
            guard let wd = f.dict(w) else { continue }
            var widget = FormWidget(ref: w.refValue, page: 0, rect: AnnotationReader.rect(AnnotationReader.numbers(wd["Rect"], f)) ?? .zero)
            if let r = w.refValue, let p = pageOf[r.num] { widget.page = p }
            else if let pr = f.resolve(wd["P"]).refValue ?? wd["P"]?.refValue, let p = pageRefs.firstIndex(of: pr.num) { widget.page = p }
            widget.flags = f.resolve(wd["F"]).intValue ?? 0
            widget.state = f.resolve(wd["AS"]).nameValue
            if kind == .checkBox || kind == .radio, let ap = f.dict(wd["AP"]), let n = f.dict(ap["N"]) ?? f.dict(ap["D"]) {
                widget.onState = n.keys.first { $0 != "Off" }
            }
            widget.look = look(f, wd)
            widget.hasIcon = f.dict(wd["MK"])?["I"] != nil
            fl.widgets.append(widget)
            if i == 0 {
                if let a = wd["A"] { actions[.mouseUp] = action(f, a) }
                if let aa = f.dict(wd["AA"]) {
                    for t in [FieldTrigger.mouseUp, .mouseDown, .mouseEnter, .mouseExit, .focus, .blur] { if let a = aa[t.rawValue] { actions[t] = action(f, a) } }
                }
            }
        }
        fl.actions = actions
        // A check box with export values in /Opt: the state names stay, the export values are shown.
        return fl
    }

    static func value(_ f: PDFFile, _ o: PDFObject?, kind: FieldKind) -> FieldValue {
        let v = f.resolve(o)
        switch v {
        case .name(let n): return .state(n)
        case .string: return kind.isButton ? .state(v.textValue ?? "") : .text(v.textValue ?? "")
        case .array(let a): return .list(a.compactMap { f.resolve($0).textValue ?? f.resolve($0).nameValue })
        case .stream(_, let data): return .text(String(decoding: (try? f.streamData(v)) ?? data, as: UTF8.self))
        case .dict: return kind == .signature ? .state("Signed") : .none
        default: return .none
        }
    }

    static func look(_ f: PDFFile, _ wd: PDFDict) -> WidgetLook {
        var l = WidgetLook()
        let mk = f.dict(wd["MK"]) ?? PDFDict()
        func colour(_ k: String) -> [Double]? {
            let a = AnnotationReader.numbers(mk[k], f)
            return a.isEmpty ? nil : a
        }
        l.borderColor = colour("BC"); l.backgroundColor = colour("BG")
        l.caption = f.resolve(mk["CA"]).textValue
        l.rolloverCaption = f.resolve(mk["RC"]).textValue
        l.downCaption = f.resolve(mk["AC"]).textValue
        l.rotation = f.resolve(mk["R"]).intValue ?? 0
        l.layout = f.resolve(mk["TP"]).intValue ?? 0
        l.checkStyle = CheckStyle(glyph: l.caption)
        l.highlight = f.resolve(wd["H"]).nameValue ?? "I"
        if let bs = f.dict(wd["BS"]) {
            l.borderWidth = f.resolve(bs["W"]).numberValue ?? 1
            l.borderStyle = f.resolve(bs["S"]).nameValue.flatMap(FieldBorderStyle.init(rawValue:)) ?? .solid
            let dash = AnnotationReader.numbers(bs["D"], f)
            if !dash.isEmpty { l.dash = dash }
        } else if let b = f.array(wd["Border"]), b.count >= 3 {
            l.borderWidth = f.resolve(b[2]).numberValue ?? 1
        }
        if l.borderColor == nil { l.borderWidth = l.borderStyle == .solid && wd["BS"] == nil ? 0 : l.borderWidth }
        return l
    }

    static func action(_ f: PDFFile, _ o: PDFObject) -> FieldAction {
        guard let d = f.dict(o) else { return .other(PDFDict()) }
        func names(_ k: String) -> [String] {
            (f.array(d[k]) ?? []).compactMap { item in
                if let s = f.resolve(item).textValue { return s }
                if let fd = f.dict(item) { return fullName(f, fd) }
                return nil
            }
        }
        switch d.name("S") {
        case "JavaScript":
            let js = f.resolve(d["JS"])
            if case .stream = js { return .javaScript(String(decoding: (try? f.streamData(js)) ?? Data(), as: UTF8.self)) }
            return .javaScript(js.textValue ?? "")
        case "ResetForm": return .resetForm(fields: names("Fields"), exclude: (f.resolve(d["Flags"]).intValue ?? 0) & 1 != 0)
        case "SubmitForm":
            let fs = f.dict(d["F"])
            let url = fs.flatMap { f.resolve($0["F"]).textValue ?? f.resolve($0["UF"]).textValue } ?? f.resolve(d["F"]).textValue ?? ""
            let flags = f.resolve(d["Flags"]).intValue ?? 0
            return .submitForm(url: url, fields: names("Fields"), exclude: flags & 1 != 0, flags: flags)
        case "Hide":
            let t = d["T"]
            let list: [String]
            if let s = f.resolve(t).textValue { list = [s] }
            else if let a = f.array(t) { list = a.compactMap { f.resolve($0).textValue ?? f.dict($0).map { fullName(f, $0) } } }
            else if let fd = f.dict(t) { list = [fullName(f, fd)] }
            else { list = [] }
            return .hide(fields: list, hide: f.resolve(d["H"]).boolValue ?? true)
        case "Named": return .named(d.name("N") ?? "")
        case "URI": return .uri(f.resolve(d["URI"]).textValue ?? (f.resolve(d["URI"]).stringData.map { String(decoding: $0, as: UTF8.self) } ?? ""))
        case "GoTo":
            if case .page(let p, _) = f.resolveDestination(d["D"]) { return .goToPage(p) }
            return .other(d)
        case "Launch":
            return .launch(f.resolve(d["F"]).textValue ?? f.dict(d["F"]).flatMap { f.resolve($0["F"]).textValue } ?? "")
        default: return .other(d)
        }
    }

    /// The fully qualified name of a field dictionary (walks /Parent).
    static func fullName(_ f: PDFFile, _ d: PDFDict) -> String {
        var parts: [String] = []
        var cur: PDFDict? = d
        var n = 0
        while let c = cur, n < 32 {
            if let t = f.resolve(c["T"]).textValue { parts.insert(t, at: 0) }
            cur = f.dict(c["Parent"]); n += 1
        }
        return parts.joined(separator: ".")
    }
}
