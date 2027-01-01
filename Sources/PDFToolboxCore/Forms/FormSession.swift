import Foundation

/// Runs custom (non-standard) field scripts. The app supplies one backed by JavaScriptCore; without one, custom
/// scripts are skipped.
public protocol FormScriptHost: AnyObject {
    /// Runs one event script for `field` and returns the outcome.
    func run(_ script: String, event: FormEvent, session: FormSession) -> FormEventResult
}

/// The event a script runs for (the order while filling: keystroke → validate → calculate → format).
public struct FormEvent: Sendable {
    public enum Name: String, Sendable { case keystroke = "Keystroke", validate = "Validate", calculate = "Calculate", format = "Format",
                                         focus = "Focus", blur = "Blur", mouseUp = "Mouse Up", mouseDown = "Mouse Down",
                                         mouseEnter = "Mouse Enter", mouseExit = "Mouse Exit", open = "Open", pageOpen = "Page Open", pageClose = "Page Close" }
    public var name: Name
    public var target: String
    public var value: String
    public var change: String = ""
    public var willCommit = false
    public init(name: Name, target: String, value: String, change: String = "", willCommit: Bool = false) {
        self.name = name; self.target = target; self.value = value; self.change = change; self.willCommit = willCommit
    }
}

public struct FormEventResult: Sendable {
    /// False when the script set event.rc = false (the value is refused).
    public var accepted = true
    /// event.value after the script (nil = unchanged).
    public var value: String? = nil
    /// Messages the script showed (app.alert), in order.
    public var alerts: [String] = []
    /// Text colour set by the script (format events), as PDF colour components.
    public var textColor: [Double]? = nil
    public init(accepted: Bool = true, value: String? = nil, alerts: [String] = [], textColor: [Double]? = nil) {
        self.accepted = accepted; self.value = value; self.alerts = alerts; self.textColor = textColor
    }
}

/// The filling state of one form: current values, the event order, calculations and display text.
public final class FormSession {
    public private(set) var form: PDFForm
    /// Current values by field name (start: the saved values).
    public private(set) var values: [String: FieldValue]
    /// Names whose values changed since the session began.
    public private(set) var changed: Set<String> = []
    public weak var host: FormScriptHost?
    /// "Automatically calculate field values" (Forms settings).
    public var autoCalculate = true

    public init(form: PDFForm) {
        self.form = form
        values = Dictionary(form.fields.map { ($0.name, $0.value) }, uniquingKeysWith: { a, _ in a })
    }

    public func field(_ name: String) -> FormField? { form.field(named: name) }
    public func value(_ name: String) -> FieldValue { values[name] ?? .none }

    /// The outcome of committing a value.
    public enum Commit: Equatable {
        /// Saved; `updated` lists every field whose value changed (the field itself and calculated ones).
        case accepted(updated: [String])
        /// Refused, with the message to show; the field keeps its old value.
        case rejected(String)
    }

    /// Whether one typed change is allowed (keystroke event, not committing).
    public func allowsKeystroke(_ name: String, current: String, change: String) -> Bool {
        guard let fl = field(name), let js = fl.script(.keystroke) else { return true }
        if let s = FieldScript.parse(js), case .custom = s {} else if let s = FieldScript.parse(js) { return s.accepts(change: change, in: current) }
        guard let host else { return true }
        return host.run(js, event: FormEvent(name: .keystroke, target: name, value: current, change: change), session: self).accepted
    }

    /// Commits a value the user entered: committing keystroke check, validation, then calculations.
    public func commit(_ name: String, _ newValue: FieldValue) -> Commit {
        guard let fl = field(name) else { return .rejected(L("There is no such field.")) }
        var v = newValue
        if fl.kind == .text || fl.kind == .comboBox {
            let text = v.text
            if let js = fl.script(.keystroke) {
                if let s = FieldScript.parse(js), s != .custom(js) {
                    if let msg = s.commitError(text, fieldName: name) { return .rejected(msg) }
                    // Number and percent fields store a plain number with a full stop, whatever the display style.
                    switch s {
                    case .number, .percent: if !text.isEmpty, let n = FieldScript.number(from: text) { v = .text(FormSession.numberText(n)) }
                    default: break
                    }
                } else if let host {
                    let r = host.run(js, event: FormEvent(name: .keystroke, target: name, value: text, willCommit: true), session: self)
                    if !r.accepted { return .rejected(r.alerts.last ?? String(format: L("The value isn’t accepted by the field “%@”."), name)) }
                    if let nv = r.value { v = .text(nv) }
                }
            }
            if let js = fl.script(.validate) {
                if let s = FieldScript.parse(js), s != .custom(js) {
                    if let msg = s.validationError(v.text) { return .rejected(msg) }
                } else if let host {
                    let r = host.run(js, event: FormEvent(name: .validate, target: name, value: v.text, willCommit: true), session: self)
                    if !r.accepted { return .rejected(r.alerts.last ?? String(format: L("The value isn’t accepted by the field “%@”."), name)) }
                    if let nv = r.value { v = .text(nv) }
                }
            }
            if let max = fl.maxLength, max > 0, v.text.count > max { v = .text(String(v.text.prefix(max))) }
        }
        var updated: [String] = []
        // Linked copies share one field, so one value covers every widget.
        if values[name] != v { values[name] = v; changed.insert(name); updated.append(name) }
        if fl.kind == .radio || fl.kind == .checkBox { /* state names only */ }
        if autoCalculate { for n in recalculate() where !updated.contains(n) { updated.append(n) } }
        return .accepted(updated: updated)
    }

    /// Sets values without checks (import, reset, scripts) and recalculates.
    @discardableResult public func set(_ new: [String: FieldValue], calculate: Bool = true) -> [String] {
        var updated: [String] = []
        for (n, v) in new where values[n] != v { values[n] = v; changed.insert(n); updated.append(n) }
        if calculate && autoCalculate { updated += recalculate() }
        return updated
    }

    /// The fields that calculate, in order: the form's calculation order, then any others in form order.
    public var calculationOrder: [String] {
        var order = form.calculationOrder.filter { field($0)?.script(.calculate) != nil }
        for fl in form.fields where fl.script(.calculate) != nil && !order.contains(fl.name) { order.append(fl.name) }
        return order
    }

    /// Numbers of a field, or of every field under a group name.
    /// Empty fields and text that isn't a number count as 0.
    func numbers(_ name: String) -> [Double] {
        if field(name) != nil { return [FieldScript.number(from: values[name]?.text ?? "") ?? 0] }
        return form.fields.filter { $0.name.hasPrefix(name + ".") }.map { FieldScript.number(from: values[$0.name]?.text ?? "") ?? 0 }
    }

    /// Runs every calculation once in order; returns the names whose values changed.
    @discardableResult public func recalculate() -> [String] {
        var updated: [String] = []
        for name in calculationOrder {
            guard let fl = field(name), let js = fl.script(.calculate) else { continue }
            var result: String? = nil
            if let s = FieldScript.parse(js), case .barcode(let names, let xml, let first) = s {
                result = BarcodeEncoder.value(fields: names, xml: xml, names: first) { n in self.field(n).map { self.displayValue(self.withValue($0)) } ?? "" }
            } else if let s = FieldScript.parse(js), s != .custom(js) {
                if let n = s.calculate(numbers) { result = FormSession.numberText(n) }
            } else if let host {
                let r = host.run(js, event: FormEvent(name: .calculate, target: name, value: values[name]?.text ?? ""), session: self)
                if r.accepted { result = r.value }
            }
            if let result, values[name]?.text != result {
                values[name] = .text(result); changed.insert(name); updated.append(name)
            }
        }
        return updated
    }

    /// A calculated number as stored text (no trailing ".0", rounding noise removed).
    public static func numberText(_ n: Double) -> String {
        if n.isNaN || n.isInfinite { return "" }
        let r = (n * 1e9).rounded() / 1e9
        if r == r.rounded(), abs(r) < 1e15 { return String(Int(r)) }
        var s = String(format: "%.9f", r)
        while s.hasSuffix("0") { s.removeLast() }
        if s.hasSuffix(".") { s.removeLast() }
        return s
    }

    /// The text a field shows (format event) and an optional colour the format asks for.
    public func display(_ name: String) -> (text: String, color: [Double]?) {
        guard let fl = field(name) else { return ("", nil) }
        let raw = fl.kind.isChoice ? FieldAppearance.display(withValue(fl)) : (values[name]?.text ?? "")
        guard let js = fl.script(.format) else { return (raw, nil) }
        if let s = FieldScript.parse(js), s != .custom(js) {
            let (t, red) = s.format(raw)
            return (t, red ? [1, 0, 0] : nil)
        }
        if let host {
            let r = host.run(js, event: FormEvent(name: .format, target: name, value: raw), session: self)
            return (r.value ?? raw, r.textColor)
        }
        return (raw, nil)
    }

    /// A field's value as text, for barcode contents: choices give their export value, check boxes their state.
    func displayValue(_ fl: FormField) -> String {
        switch fl.value {
        case .list(let l): return l.joined(separator: ",")
        default: return fl.value.text
        }
    }

    /// The field with its current session value.
    public func withValue(_ fl: FormField) -> FormField { var g = fl; g.value = values[fl.name] ?? fl.value; return g }

    /// Required fields that are still empty.
    public var missingRequired: [String] {
        form.fields.filter { $0.isRequired && (values[$0.name] ?? .none).isEmpty }.map(\.name)
    }

    /// "N of T filled" for the forms bar.
    public var progress: (filled: Int, total: Int) {
        let fillable = form.fields.filter { $0.kind != .pushButton && !$0.isReadOnly && !$0.widgets.allSatisfy(\.isHidden) }
        return (fillable.filter { withValue($0).isFilled }.count, fillable.count)
    }

    /// The changes to save: only fields whose value differs from the file's.
    public var pendingValues: [String: FieldValue] {
        var out: [String: FieldValue] = [:]
        for fl in form.fields { if let v = values[fl.name], v != fl.value { out[fl.name] = v } }
        return out
    }

    /// Text shown in each changed text field after formatting, so appearances match what the user saw.
    public var displayOverrides: [String: (String, [Double]?)] {
        var out: [String: (String, [Double]?)] = [:]
        for (n, _) in pendingValues { if let fl = field(n), fl.script(.format) != nil { out[n] = display(n) } }
        return out
    }

    /// Replaces the form after a save (fields now carry the saved values).
    public func reload(_ newForm: PDFForm) {
        form = newForm
        values = Dictionary(newForm.fields.map { ($0.name, $0.value) }, uniquingKeysWith: { a, _ in a })
        changed = []
    }
}
