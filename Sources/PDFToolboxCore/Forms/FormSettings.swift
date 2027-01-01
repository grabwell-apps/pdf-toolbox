import Foundation

/// Everything the form tools remember (Settings > Forms, T-A5.38, T-A5.39, T-A5.59, T-A5.79). Defaults follow what
/// most PDF editors ship with: calculation, highlighting, focus rectangle, overflow marker
/// and automatic tab order on; Keep Tool Selected and Auto-Complete off.
public struct FormSettings: Codable, Equatable, Sendable {
    /// Recalculate calculated fields whenever a value changes.
    public var autoCalculate = true
    /// Tint fields while filling, so blanks are easy to find (T-A5.2).
    public var highlightFields = true
    /// Tint only required fields.
    public var highlightRequiredOnly = false
    /// Light blue, laid over the field so its border and text still show.
    public var highlightColor: [Double] = [166.0 / 255, 202.0 / 255, 240.0 / 255]
    /// Outline of required fields while filling.
    public var requiredColor: [Double] = [1, 0, 0]
    /// A border around the field under the pointer.
    public var hoverBorder = true
    public var showFocusRectangle = true
    /// A "+" mark when text doesn't fit its field.
    public var showOverflowMarker = true
    /// Show the forms bar ("N of T filled") above forms.
    public var showFormBar = true
    /// Run the scripts forms carry (T-A5.79). Off: built-in formats and calculations still work.
    public var enableJavaScript = true
    /// Ask once per document before running its scripts.
    public var askBeforeRunningScripts = false
    /// Documents whose scripts the user trusted for good (file names).
    public var trustedScriptDocuments: [String] = []
    /// Seconds a script may run before it is stopped.
    public var scriptTimeLimit: Double = 5
    /// Keep a field tool armed after placing a field (T-A5.16).
    public var keepToolSelected = false
    /// Order fields for Tab automatically (rows, then columns) when none is stored.
    public var automaticTabOrder = true
    /// After placing a field: open all its properties instead of the small name box (T-A5.66).
    public var openPropertiesAfterPlacing = false
    /// Auto-Complete while filling (T-A5.59).
    public enum AutoComplete: String, Codable, CaseIterable, Sendable { case off, basic, advanced }
    public var autoComplete: AutoComplete = .off
    public var rememberNumbers = false
    /// Entries remembered for Auto-Complete, newest first.
    public var autoCompleteEntries: [String] = []
    /// Show hidden fields while designing (dimmed).
    public var showHiddenFieldsWhileDesigning = true
    /// Offer fill-in places on forms without fields, found by recognising the page (T-A5.7).
    public var recognizeFields = true
    /// While a field tool is armed, outline places that look like fields; a click makes a field that fits (T-A5.89).
    public var designerAssistant = true
    /// Fill & Sign: text size of the next item (the last size chosen), date format ("" = this Mac's short date),
    /// and the user's own predefined lines (T-A5.6, T-A5.61, T-A5.62).
    public var fillItemSize: Double = 12
    public var fillDateFormat = ""
    public var predefinedText: [String] = []
    /// Barcode parameter sets the user made (T-A5.76).
    public var barcodePresets: [CustomBarcodePreset] = []

    public init() {}

    public init(from decoder: Decoder) throws {
        self.init()
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func get<T: Decodable>(_ k: CodingKeys, _ into: inout T) { if let v = try? c.decode(T.self, forKey: k) { into = v } }
        get(.autoCalculate, &autoCalculate); get(.highlightFields, &highlightFields); get(.highlightRequiredOnly, &highlightRequiredOnly)
        get(.highlightColor, &highlightColor); get(.requiredColor, &requiredColor); get(.hoverBorder, &hoverBorder)
        get(.showFocusRectangle, &showFocusRectangle); get(.showOverflowMarker, &showOverflowMarker); get(.showFormBar, &showFormBar)
        get(.enableJavaScript, &enableJavaScript); get(.askBeforeRunningScripts, &askBeforeRunningScripts)
        get(.trustedScriptDocuments, &trustedScriptDocuments); get(.scriptTimeLimit, &scriptTimeLimit)
        get(.keepToolSelected, &keepToolSelected); get(.automaticTabOrder, &automaticTabOrder)
        get(.openPropertiesAfterPlacing, &openPropertiesAfterPlacing); get(.autoComplete, &autoComplete)
        get(.rememberNumbers, &rememberNumbers); get(.autoCompleteEntries, &autoCompleteEntries)
        get(.showHiddenFieldsWhileDesigning, &showHiddenFieldsWhileDesigning); get(.barcodePresets, &barcodePresets)
        get(.recognizeFields, &recognizeFields); get(.designerAssistant, &designerAssistant)
        get(.fillItemSize, &fillItemSize); get(.fillDateFormat, &fillDateFormat); get(.predefinedText, &predefinedText)
    }

    /// Remembers an entry for Auto-Complete (numbers only when allowed); keeps the newest 500.
    public mutating func remember(_ entry: String) {
        let e = entry.trimmingCharacters(in: .whitespacesAndNewlines)
        guard autoComplete != .off, e.count >= 2 else { return }
        if !rememberNumbers, FieldScript.number(from: e) != nil { return }
        autoCompleteEntries.removeAll { $0 == e }
        autoCompleteEntries.insert(e, at: 0)
        if autoCompleteEntries.count > 500 { autoCompleteEntries.removeLast(autoCompleteEntries.count - 500) }
    }

    /// Suggestions for what has been typed: Basic = entries starting with it; Advanced = also entries containing it.
    public func suggestions(for typed: String) -> [String] {
        let t = typed.lowercased()
        guard autoComplete != .off, !t.isEmpty else { return [] }
        let starts = autoCompleteEntries.filter { $0.lowercased().hasPrefix(t) && $0.count > t.count }
        if autoComplete == .basic { return Array(starts.prefix(1)) }
        let contains = autoCompleteEntries.filter { !$0.lowercased().hasPrefix(t) && $0.lowercased().contains(t) }
        return Array((starts + contains).prefix(8))
    }
}

/// A barcode parameter set the user made (Manage Barcode Parameters, T-A5.76).
public struct CustomBarcodePreset: Codable, Equatable, Sendable, Identifiable {
    public var id = UUID()
    public var name: String
    public var description: String = ""
    public var symbology: BarcodeSymbology
    public var moduleSize: Double
    public var yxRatio: Double = 3
    public var errorCorrection: Int
    public init(name: String, symbology: BarcodeSymbology, moduleSize: Double, errorCorrection: Int) {
        self.name = name; self.symbology = symbology; self.moduleSize = moduleSize; self.errorCorrection = errorCorrection
    }
}
