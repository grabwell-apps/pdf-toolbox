import Foundation
import CoreGraphics

/// Kinds of interactive form field (ISO 32000-2 §12.7.4).
public enum FieldKind: String, CaseIterable, Sendable, Codable {
    case text, checkBox, radio, pushButton, comboBox, listBox, signature
    public var isButton: Bool { self == .checkBox || self == .radio || self == .pushButton }
    public var isChoice: Bool { self == .comboBox || self == .listBox }
    /// The /FT name.
    public var fieldType: String {
        switch self {
        case .text: return "Tx"
        case .checkBox, .radio, .pushButton: return "Btn"
        case .comboBox, .listBox: return "Ch"
        case .signature: return "Sig"
        }
    }
}

/// Field flags (/Ff, ISO 32000-2 Tables 226, 228, 229, 231). Bit numbers are 1-based as in the standard.
public struct FieldFlags: OptionSet, Hashable, Sendable, Codable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }
    static func bit(_ n: Int) -> FieldFlags { FieldFlags(rawValue: 1 << (n - 1)) }
    public static let readOnly = bit(1), required = bit(2), noExport = bit(3)
    // Text
    public static let multiline = bit(13), password = bit(14), fileSelect = bit(21), doNotSpellCheck = bit(23)
    public static let doNotScroll = bit(24), comb = bit(25), richText = bit(26)
    // Buttons
    public static let noToggleToOff = bit(15), radio = bit(16), pushButton = bit(17), radiosInUnison = bit(26)
    // Choices
    public static let combo = bit(18), edit = bit(19), sort = bit(20), multiSelect = bit(22), commitOnSelChange = bit(27)
}

/// Text alignment (/Q).
public enum FieldAlignment: Int, Sendable, Codable { case left = 0, center = 1, right = 2 }

/// Check box and radio button glyph styles (ZapfDingbats characters, as in Acrobat's style list).
public enum CheckStyle: String, CaseIterable, Sendable, Codable {
    case check, circle, cross, diamond, square, star
    /// The ZapfDingbats character code used for the style.
    public var glyph: String {
        switch self {
        case .check: return "4"
        case .circle: return "l"
        case .cross: return "8"
        case .diamond: return "u"
        case .square: return "n"
        case .star: return "H"
        }
    }
    public init(glyph: String?) {
        self = CheckStyle.allCases.first { $0.glyph == glyph } ?? .check
    }
}

/// Border styles of a widget (/BS /S).
public enum FieldBorderStyle: String, CaseIterable, Sendable, Codable {
    case solid = "S", dashed = "D", beveled = "B", inset = "I", underline = "U"
}

/// The text style a field draws with (/DA): font resource name, size (0 = auto) and colour.
public struct FieldTextStyle: Equatable, Sendable, Codable {
    public var font: String = "Helv"
    public var size: Double = 0
    public var color: [Double] = [0]
    public init(font: String = "Helv", size: Double = 0, color: [Double] = [0]) { self.font = font; self.size = size; self.color = color }

    /// Parses a /DA string such as "/Helv 12 Tf 0 0 1 rg".
    public init(da: String?) {
        guard let da else { return }
        let t = da.split(whereSeparator: { $0 == " " || $0 == "\n" || $0 == "\r" }).map(String.init)
        for (i, tok) in t.enumerated() {
            if tok == "Tf", i >= 2 { font = String(t[i - 2].dropFirst()); size = Double(t[i - 1]) ?? 0 }
            if tok == "g", i >= 1 { color = [Double(t[i - 1]) ?? 0] }
            if tok == "rg", i >= 3 { color = t[(i - 3)..<i].map { Double($0) ?? 0 } }
            if tok == "k", i >= 4 { color = t[(i - 4)..<i].map { Double($0) ?? 0 } }
        }
    }

    public var da: String {
        let op = color.count == 1 ? "g" : color.count == 4 ? "k" : "rg"
        return "/\(font) \(PDFSerializer.number(size)) Tf " + color.map(PDFSerializer.number).joined(separator: " ") + " \(op)"
    }
}

/// The look of one widget (/MK, /BS, /F): colours, border, captions, rotation.
public struct WidgetLook: Equatable, Sendable, Codable {
    public var borderColor: [Double]? = nil
    public var backgroundColor: [Double]? = nil
    public var borderWidth: Double = 1
    public var borderStyle: FieldBorderStyle = .solid
    public var dash: [Double] = [3]
    public var caption: String? = nil
    public var rolloverCaption: String? = nil
    public var downCaption: String? = nil
    /// Rotation of the content inside the widget (/MK /R): 0, 90, 180 or 270.
    public var rotation: Int = 0
    public var checkStyle: CheckStyle = .check
    /// Push-button highlight (/H): N none, I invert, O outline, P push.
    public var highlight: String = "I"
    /// Push-button layout (/MK /TP): 0 label only … 6 label over icon.
    public var layout: Int = 0
    public init() {}
}

/// One widget annotation of a field: where it sits and how it looks.
public struct FormWidget: Equatable, Sendable {
    public var ref: PDFRef?
    public var page: Int
    public var rect: CGRect
    /// The "on" appearance state name of a check box or radio button.
    public var onState: String?
    /// The current appearance state (/AS).
    public var state: String?
    public var look = WidgetLook()
    /// Annotation flags (/F): 4 = print (on by default), 2 = hidden, 32 = no view.
    public var flags: Int = 4
    /// A push button that shows a picture (/MK /I).
    public var hasIcon = false
    public init(ref: PDFRef? = nil, page: Int, rect: CGRect, onState: String? = nil, state: String? = nil, look: WidgetLook = WidgetLook(), flags: Int = 4) {
        self.ref = ref; self.page = page; self.rect = rect; self.onState = onState; self.state = state; self.look = look; self.flags = flags
    }
    public var isHidden: Bool { flags & 2 != 0 }
    public var isPrintable: Bool { flags & 4 != 0 }
}

/// Triggers of a field's additional actions (/AA) and the action kinds we understand.
public enum FieldTrigger: String, CaseIterable, Sendable, Codable {
    case mouseUp = "U", mouseDown = "D", mouseEnter = "E", mouseExit = "X", focus = "Fo", blur = "Bl"
    case keystroke = "K", format = "F", validate = "V", calculate = "C"
    case pageOpen = "PO", pageClose = "PC", pageVisible = "PV", pageInvisible = "PI"
}

/// An action attached to a field, in the terms the app edits (other kinds are kept as they are).
public enum FieldAction: Equatable, Sendable {
    case javaScript(String)
    case resetForm(fields: [String], exclude: Bool)
    case submitForm(url: String, fields: [String], exclude: Bool, flags: Int)
    case hide(fields: [String], hide: Bool)
    case named(String)
    case uri(String)
    case goToPage(Int)
    case launch(String)
    /// Anything else, kept as the raw dictionary.
    case other(PDFDict)
}

/// A value of a field: text, one or more chosen items, or a button state.
public enum FieldValue: Equatable, Sendable {
    case none
    case text(String)
    /// Choice fields with several selected items.
    case list([String])
    /// A button state name ("Off", "Yes", an export value…).
    case state(String)

    public var text: String {
        switch self {
        case .none: return ""
        case .text(let s), .state(let s): return s
        case .list(let l): return l.joined(separator: ", ")
        }
    }
    public var isEmpty: Bool {
        switch self {
        case .none: return true
        case .text(let s): return s.isEmpty
        case .state(let s): return s.isEmpty || s == "Off"
        case .list(let l): return l.isEmpty
        }
    }
}

/// One form field with everything the app shows or edits about it.
public struct FormField: Equatable, Sendable {
    /// The terminal field dictionary (the one carrying /V), nil for a field not saved yet.
    public var ref: PDFRef?
    /// Fully qualified name ("address.city").
    public var name: String
    public var kind: FieldKind
    public var flags: FieldFlags = []
    public var value: FieldValue = .none
    public var defaultValue: FieldValue = .none
    /// Items of a choice field (export value, display text); export values of check boxes / radios (/Opt).
    public var options: [(export: String, display: String)] = []
    public var maxLength: Int? = nil
    public var alignment: FieldAlignment = .left
    public var textStyle = FieldTextStyle()
    public var tooltip: String? = nil
    public var mappingName: String? = nil
    public var richValue: String? = nil
    public var widgets: [FormWidget] = []
    public var actions: [FieldTrigger: FieldAction] = [:]
    public var topIndex: Int = 0
    /// Set for barcode fields (a text field whose appearance is a 2D code of its value).
    public var barcode: BarcodeSettings? = nil

    public init(ref: PDFRef? = nil, name: String, kind: FieldKind) { self.ref = ref; self.name = name; self.kind = kind }

    public static func == (a: FormField, b: FormField) -> Bool {
        a.ref == b.ref && a.name == b.name && a.kind == b.kind && a.flags == b.flags && a.value == b.value && a.defaultValue == b.defaultValue
            && a.options.map(\.export) == b.options.map(\.export) && a.options.map(\.display) == b.options.map(\.display)
            && a.maxLength == b.maxLength && a.alignment == b.alignment && a.textStyle == b.textStyle && a.tooltip == b.tooltip
            && a.mappingName == b.mappingName && a.richValue == b.richValue && a.widgets == b.widgets && a.actions == b.actions && a.topIndex == b.topIndex && a.barcode == b.barcode
    }

    public var isReadOnly: Bool { flags.contains(.readOnly) }
    public var isRequired: Bool { flags.contains(.required) }
    public var partialName: String { name.split(separator: ".").last.map(String.init) ?? name }

    /// The scripts of the four value events, when they are JavaScript.
    public func script(_ t: FieldTrigger) -> String? { if case .javaScript(let s)? = actions[t] { return s }; return nil }

    /// The "on" state names of a check box or radio group's widgets.
    public var onStates: [String] { widgets.compactMap(\.onState) }

    /// Whether the field counts as filled in (for the "N of T filled" counter).
    public var isFilled: Bool {
        switch kind {
        case .pushButton: return false
        case .signature: return value != .none
        default: return !value.isEmpty
        }
    }
}

/// The whole interactive form of a document.
public struct PDFForm: Sendable {
    public var fields: [FormField] = []
    /// Calculation order: names of fields with calculate scripts, in the order they run (/CO).
    public var calculationOrder: [String] = []
    public var needAppearances = false
    public var hasXFA = false
    /// True when the XFA is dynamic (no usable AcroForm widgets).
    public var isDynamicXFA = false
    public var signatureFlags = 0
    /// Default text style for new fields (/DA of /AcroForm).
    public var defaultStyle = FieldTextStyle(font: "Helv", size: 0, color: [0])
    /// Each page's tab order setting (/Tabs: R rows, C columns, S structure); missing = not set.
    public var pageTabs: [Int: String] = [:]
    /// Each page's widget object numbers in /Annots order (the stored, "manual" order).
    public var annotOrder: [Int: [Int]] = [:]
    public init() {}

    public func field(named n: String) -> FormField? { fields.first { $0.name == n } }
    public var fillable: [FormField] { fields.filter { $0.kind != .pushButton } }
    public var isEmpty: Bool { fields.isEmpty }
}
