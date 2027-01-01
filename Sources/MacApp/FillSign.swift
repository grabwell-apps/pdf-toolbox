import AppKit
import PDFToolboxCore

/// Fill & Sign tools for forms without fields (T-A5.6, T-A5.60–62): text, comb text, check, cross, dot, line,
/// box, today's date and predefined lines, placed as ordinary comments (so they move, resize, recolour and undo
/// like any other), plus Larger / Smaller that also set the size of the next item.
enum FillTool: String, CaseIterable {
    case text, comb, check, cross, dot, line, box, date, predefined
    var title: String {
        switch self {
        case .text: return L("Text"); case .comb: return L("Comb Text"); case .check: return L("Check Mark")
        case .cross: return L("Cross"); case .dot: return L("Dot"); case .line: return L("Line"); case .box: return L("Box")
        case .date: return L("Date"); case .predefined: return L("Predefined Text")
        }
    }
    var symbol: String? { self == .check ? "✓" : self == .cross ? "✗" : self == .dot ? "●" : nil }
}

extension FormController {
    var fillDate: String {
        let fmt = settings.fillDateFormat
        if fmt.isEmpty { let f = DateFormatter(); f.dateStyle = .short; f.timeStyle = .none; return f.string(from: Date()) }
        return FieldScript.formatDate(Date(), fmt)
    }

    /// Lines offered as predefined text: today's date, the user's name, identity details, then their own lines.
    var predefinedEntries: [String] {
        let c = AppModel.shared.settings.settings
        var out = [fillDate]
        let name = c.comments.alwaysUseLoginName ? NSFullUserName() : c.authorName
        if !name.isEmpty { out.append(name) }
        for s in [c.comments.identityEmail, c.comments.identityOrganisation] where !s.isEmpty { out.append(s) }
        for s in settings.predefinedText where !out.contains(s) { out.append(s) }
        return out
    }

    func placeFillItem(_ t: FillTool, page: Int, at p: CGPoint) {
        guard let c = wc?.comments else { return }
        let size = settings.fillItemSize
        func text(_ s: String, width: Double? = nil) -> Annotation {
            let w = width ?? max(size, AppearanceBuilder.fittingSize(s.isEmpty ? "M" : s, Annotation.forSize(size), maxWidth: 400).width)
            var a = c.make(.freeText, page: page, rect: CGRect(x: p.x, y: p.y - size * 0.7, width: w, height: size * 1.4), tool: .typewriter)
            a.intent = "FreeTextTypeWriter"; a.color = nil; a.borderColor = nil
            a.fontSize = size; a.contents = s
            a.raw["GPDFFill"] = .bool(true)
            a.needsAppearance = true
            return a
        }
        var a: Annotation
        switch t {
        case .text:
            a = text("", width: 120); a.raw["GPDFFit"] = .bool(true); a.updateRect()
            c.beginTextEdit(a)
            return
        case .comb:
            guard let answer = gateway.ask(L("Comb Text"), L("How many boxes does the row have? Characters are spread evenly over them; drag the right edge to match the boxes."),
                                           placeholder: "10", secure: false, initial: "10", okTitle: L("Place")),
                  let n = Int(answer), (1...99).contains(n) else { return }
            a = text("", width: Double(n) * size * 1.2); a.raw["GPDFComb"] = .int(n); a.updateRect()
            c.beginTextEdit(a)
            return
        case .check, .cross, .dot:
            a = text(t.symbol!, width: size * 1.1)
            a.alignment = 1
        case .line:
            a = c.make(.line, page: page, rect: CGRect(x: p.x - 20, y: p.y - 1, width: 40, height: 2), tool: .line)
            a.points = [CGPoint(x: p.x - 20, y: p.y), CGPoint(x: p.x + 20, y: p.y)]
            a.raw["GPDFFill"] = .bool(true)
        case .box:
            a = c.make(.square, page: page, rect: CGRect(x: p.x - size * 0.6, y: p.y - size * 0.6, width: size * 1.2, height: size * 1.2), tool: .rectangle)
            a.color = nil
            a.raw["GPDFFill"] = .bool(true)
        case .date: a = text(fillDate)
        case .predefined:
            guard !fillText.isEmpty else { return }
            a = text(fillText)
        }
        a.updateRect()
        c.commit(L("Add ") + t.title, upserts: [a], select: [a.id])
    }

    /// Larger / Smaller on the selected fill items; the new size is used for the next item too (T-A5.61).
    func resizeFillItems(by factor: Double) {
        guard let c = wc?.comments else { return }
        var ups: [Annotation] = []
        for var a in c.selected where a.raw["GPDFFill"] != nil && a.kind == .freeText {
            let old = a.frame
            a.fontSize = max(5, min(72, a.fontSize * factor))
            a.frame = CGRect(x: old.minX, y: old.maxY - old.height * factor, width: old.width * factor, height: old.height * factor)
            a.updateRect(); a.needsAppearance = true
            ups.append(a)
        }
        guard let last = ups.last else { return }
        updateSettings { $0.fillItemSize = last.fontSize }
        c.commit(factor > 1 ? L("Make Larger") : L("Make Smaller"), upserts: ups, select: ups.map(\.id))
    }

    /// Turns selected fill text into comb text or back (T-A5.60).
    func toggleComb() {
        guard let c = wc?.comments, var a = c.selected.first(where: { $0.raw["GPDFFill"] != nil && $0.kind == .freeText }) else { return }
        if a.raw["GPDFComb"] != nil { a.raw["GPDFComb"] = nil }
        else {
            guard let answer = gateway.ask(L("Comb Text"), L("Spread the characters over how many boxes?"), placeholder: "", secure: false,
                                           initial: "\(max(1, a.contents.count))", okTitle: L("Spread")), let n = Int(answer), (1...99).contains(n) else { return }
            a.raw["GPDFComb"] = .int(n)
        }
        a.needsAppearance = true
        c.commit(L("Comb Text"), upserts: [a], select: [a.id])
    }
}

extension Annotation {
    /// A throwaway typewriter annotation of a given text size, for measuring.
    static func forSize(_ s: Double) -> Annotation { var a = Annotation(kind: .freeText, page: 0, rect: .zero); a.fontSize = s; return a }
}

extension DocumentWindowController {
    @objc func chooseFillTool(_ i: NSMenuItem) {
        let f = forms
        guard let t = (i.representedObject as? String).flatMap(FillTool.init) else { f.fillTool = nil; return }
        if t == .predefined, let s = i.toolTip { f.fillText = s }
        f.fillTool = (f.fillTool == t && t != .predefined) ? nil : t
        if f.fillTool != nil { comments.setTool(nil); f.setMode(.fill) }
        viewer.showTip(f.fillTool.map { String(format: L("%@: click where it goes. Esc puts the tool away."), $0.title) } ?? "")
    }
    @objc func fillItemsLarger(_ s: Any?) { forms.resizeFillItems(by: 1.2) }
    @objc func fillItemsSmaller(_ s: Any?) { forms.resizeFillItems(by: 1 / 1.2) }
    @objc func toggleCombText(_ s: Any?) { forms.toggleComb() }
    @objc func setFillDateFormat(_ s: Any?) {
        let f = forms
        guard let v = AppModel.shared.gateway.ask(L("Date Format"), String(format: L("How the Date tool writes today’s date, e.g. dd/mm/yyyy or d mmmm yyyy. Leave empty for this Mac’s style (%@)."), f.fillDate),
                                                  placeholder: "dd/mm/yyyy", secure: false, initial: f.settings.fillDateFormat, okTitle: L("OK")) else { return }
        f.updateSettings { $0.fillDateFormat = v.trimmingCharacters(in: .whitespaces) }
    }
    @objc func editPredefinedText(_ s: Any?) {
        let f = forms
        guard let v = AppModel.shared.gateway.ask(L("Predefined Text"), L("Your own lines, one per line, separated by “|” (e.g. Ada Lovelace|12 High Street|London)."),
                                                  placeholder: "", secure: false, initial: f.settings.predefinedText.joined(separator: "|"), okTitle: L("Save")) else { return }
        f.updateSettings { $0.predefinedText = v.split(separator: "|").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty } }
    }

    /// The Fill & Sign submenu, rebuilt when opened (predefined lines change).
    func fillSignMenu() -> NSMenu {
        let m = NSMenu(title: L("Fill & Sign"))
        for t in FillTool.allCases where t != .predefined {
            let i = NSMenuItem(title: t.title, action: #selector(chooseFillTool(_:)), keyEquivalent: "")
            i.representedObject = t.rawValue; i.state = forms.fillTool == t ? .on : .off
            m.addItem(i)
        }
        let pre = NSMenuItem(title: L("Predefined Text"), action: nil, keyEquivalent: "")
        let sub = NSMenu()
        for s in forms.predefinedEntries {
            let i = NSMenuItem(title: s, action: #selector(chooseFillTool(_:)), keyEquivalent: "")
            i.representedObject = FillTool.predefined.rawValue; i.toolTip = s
            sub.addItem(i)
        }
        sub.addItem(.separator())
        sub.addItem(NSMenuItem(title: L("Set Predefined Text…"), action: #selector(editPredefinedText(_:)), keyEquivalent: ""))
        pre.submenu = sub
        m.addItem(pre)
        m.addItem(.separator())
        m.addItem(NSMenuItem(title: L("Make Larger"), action: #selector(fillItemsLarger(_:)), keyEquivalent: ""))
        m.addItem(NSMenuItem(title: L("Make Smaller"), action: #selector(fillItemsSmaller(_:)), keyEquivalent: ""))
        m.addItem(NSMenuItem(title: L("Comb Text On or Off…"), action: #selector(toggleCombText(_:)), keyEquivalent: ""))
        m.addItem(NSMenuItem(title: L("Date Format…"), action: #selector(setFillDateFormat(_:)), keyEquivalent: ""))
        return m
    }
}

/// Rebuilds Forms > Fill & Sign from the front document each time it opens.
final class FillSignMenuDelegate: NSObject, NSMenuDelegate {
    static let shared = FillSignMenuDelegate()
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        guard let wc = NSApp.mainWindow?.windowController as? DocumentWindowController else {
            menu.addItem(NSMenuItem(title: L("Open a PDF first"), action: nil, keyEquivalent: ""))
            return
        }
        for i in wc.fillSignMenu().items { i.menu?.removeItem(i); menu.addItem(i) }
    }
}
