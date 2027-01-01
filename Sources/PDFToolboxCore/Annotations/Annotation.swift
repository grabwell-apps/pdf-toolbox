import Foundation
import CoreGraphics

/// A colour with opacity, as comments store it.
public struct AnnotColor: Codable, Equatable, Hashable, Sendable {
    public var r: Double, g: Double, b: Double
    public init(_ r: Double, _ g: Double, _ b: Double) { self.r = r; self.g = g; self.b = b }
    public static let yellow = AnnotColor(1, 0.92, 0.23)
    public static let red = AnnotColor(0.9, 0.1, 0.1)
    public static let blue = AnnotColor(0.1, 0.35, 0.9)
    public static let green = AnnotColor(0.1, 0.65, 0.2)
    public static let black = AnnotColor(0, 0, 0)
    public static let white = AnnotColor(1, 1, 1)
    public var cg: CGColor { CGColor(red: r, green: g, blue: b, alpha: 1) }
    /// "#RRGGBB", as XFDF and the comment lists write it.
    public var hex: String {
        func c(_ v: Double) -> String { String(format: "%02X", Int((max(0, min(1, v)) * 255).rounded())) }
        return "#" + c(r) + c(g) + c(b)
    }
    public init?(hex: String) {
        var s = hex.trimmingCharacters(in: .whitespaces)
        if s.hasPrefix("#") { s.removeFirst() }
        guard s.count == 6, let v = Int(s, radix: 16) else { return nil }
        self.init(Double((v >> 16) & 255) / 255, Double((v >> 8) & 255) / 255, Double(v & 255) / 255)
    }
    /// From a PDF colour array (gray, RGB or CMYK); nil for an empty array (transparent).
    public init?(pdf a: [Double]) {
        switch a.count {
        case 1: self.init(a[0], a[0], a[0])
        case 3: self.init(a[0], a[1], a[2])
        case 4: self.init((1 - a[0]) * (1 - a[3]), (1 - a[1]) * (1 - a[3]), (1 - a[2]) * (1 - a[3]))
        default: return nil
        }
    }
    public var pdf: PDFObject { .array([.real(r), .real(g), .real(b)]) }
    /// A plain name for lists and summaries ("yellow", "red"… or the hex code).
    public var name: String {
        let named: [(String, AnnotColor)] = [("yellow", .yellow), ("red", .red), ("blue", .blue), ("green", .green),
                                             ("black", .black), ("white", .white)]
        for (n, c) in named where abs(c.r - r) + abs(c.g - g) + abs(c.b - b) < 0.12 { return n }
        return hex
    }
}

/// The kinds of comment the app creates and edits. Anything else (links, form fields, 3D…) is kept as it is.
public enum AnnotKind: String, CaseIterable, Codable, Sendable {
    case note = "Text", freeText = "FreeText", line = "Line", square = "Square", circle = "Circle", polygon = "Polygon",
         polyLine = "PolyLine", highlight = "Highlight", underline = "Underline", squiggly = "Squiggly",
         strikeOut = "StrikeOut", caret = "Caret", ink = "Ink", stamp = "Stamp", fileAttachment = "FileAttachment",
         sound = "Sound", redact = "Redact"

    public var isTextMarkup: Bool { [.highlight, .underline, .squiggly, .strikeOut].contains(self) }
    /// Kinds whose shape is a box that can be rotated freely (the rest rotate by moving their points).
    public var isBoxed: Bool { [.freeText, .square, .circle, .stamp].contains(self) }
    public var hasPoints: Bool { [.line, .polygon, .polyLine].contains(self) }
    /// Icon-sized kinds that keep their size at every zoom.
    public var isIcon: Bool { [.note, .fileAttachment, .sound].contains(self) }
}

/// Line ending styles (ISO 32000-2 table 179).
public enum LineEnding: String, CaseIterable, Codable, Sendable {
    case none = "None", square = "Square", circle = "Circle", diamond = "Diamond", openArrow = "OpenArrow",
         closedArrow = "ClosedArrow", butt = "Butt", rOpenArrow = "ROpenArrow", rClosedArrow = "RClosedArrow", slash = "Slash"
}

/// The scale of a measurement: how many real units one PDF point stands for, the unit name and how to show numbers.
public struct MeasureScale: Codable, Equatable, Sendable {
    /// Text like "1 in = 10 ft", shown in lists and stored in the file.
    public var ratio: String
    /// Real units per PDF point.
    public var factor: Double
    public var unit: String
    /// Digits after the decimal point.
    public var precision: Int
    public init(ratio: String = "1 in = 1 in", factor: Double = 1.0 / 72.0, unit: String = "in", precision: Int = 2) {
        self.ratio = ratio; self.factor = factor; self.unit = unit; self.precision = precision
    }
}

/// One comment on a page. Coordinates are in the page's own space (points, origin at the lower left of the media box).
public struct Annotation: Identifiable, Equatable, Sendable {
    /// The unique name (/NM). Comments read from a file without one get "ref:<number>" here, and a real name when saved.
    public var id: String
    /// The object in the file; nil for a comment not saved yet.
    public var ref: PDFRef?
    public var page: Int
    /// /Subtype; `kind` is nil for subtypes the app doesn't edit.
    public var subtype: String
    public var kind: AnnotKind? { AnnotKind(rawValue: subtype) }
    /// /IT: FreeTextCallout, FreeTextTypeWriter, LineArrow, LineDimension, PolygonCloud, PolyLineDimension, PolygonDimension.
    public var intent: String?

    /// /Rect (for a rotated box, the box around the rotated shape).
    public var rect: CGRect
    /// The unrotated box of a boxed comment; the same as `rect` when not rotated.
    public var frame: CGRect
    /// Degrees counter-clockwise (boxed kinds; stored as /Rotate like other editors do).
    public var rotation: Double = 0

    public var contents = ""
    public var author = ""
    public var subject = ""
    public var created: Date?
    public var modified: Date?
    /// /F bits: 1 invisible, 2 hidden, 3 print, 4 no zoom, 5 no rotate, 6 no view, 7 read only, 8 locked,
    /// 9 toggle no view, 10 locked contents.
    public var flags = 4

    /// /C: stroke or markup colour (FreeText: background); nil = none.
    public var color: AnnotColor?
    /// /IC: fill of boxes and shapes, and of closed line endings; nil = none.
    public var interior: AnnotColor?
    /// /CA.
    public var opacity: Double = 1
    public var borderWidth: Double = 1
    /// Dash pattern; empty = solid.
    public var dash: [Double] = []
    /// Cloudy border intensity (/BE /S /C /I), 0 = straight.
    public var cloudy: Double = 0
    /// /BM (blend mode name), nil = Normal.
    public var blendMode: String?

    public var startEnding: LineEnding = .none
    public var endEnding: LineEnding = .none
    /// Line end points (/L, two points) or polygon and polyline vertices (/Vertices).
    public var points: [CGPoint] = []
    /// Freehand strokes (/InkList).
    public var ink: [[CGPoint]] = []
    /// Pressure per point of each stroke (0…1), when drawn with variable width; empty = constant.
    public var pressure: [[Double]] = []
    /// Text markup areas (/QuadPoints), four points each, in the order upper left, upper right, lower left, lower right.
    public var quads: [[CGPoint]] = []

    /// Lines: leader length, extension, offset (/LL /LLE /LLO); caption shown (/Cap) and where (/CP Inline or Top).
    public var leaderLength: Double = 0
    public var leaderExtension: Double = 0
    public var leaderOffset: Double = 0
    public var showCaption = false
    public var captionTop = false
    /// Callout arm points (/CL): two or three points, starting at the arrow.
    public var callout: [CGPoint] = []

    /// Text comments: font, size, colours, alignment (0 left, 1 centre, 2 right), styles.
    public var fontName = "Helvetica"
    public var fontSize: Double = 12
    public var textColor: AnnotColor = .black
    public var alignment = 0
    public var bold = false
    public var italic = false
    public var underlineText = false
    /// FreeText border colour (nil = no border).
    public var borderColor: AnnotColor?
    /// Rich text (/RC) as read; rebuilt from the plain text when the text changes.
    public var richText: String?

    /// Icon (/Name) of notes, stamps, attachments and sounds.
    public var icon: String?
    /// Pop-up open (/Popup /Open), and the pop-up's box.
    public var popupOpen = false
    public var popupRect: CGRect?

    /// Review status (a reply with /StateModel and /State), the reply it answers (/IRT, by id) and /RT (R or Group).
    public var state: String?
    public var stateModel: String?
    public var inReplyTo: String?
    public var replyType: String?

    /// Measurements (/Measure): the scale used; nil = not a measurement.
    public var measure: MeasureScale?

    /// File attachment and sound: the file's name and bytes (new comments only; ones read from a file keep theirs).
    public var fileName: String?
    public var fileData: Data?
    /// Stamps: an image or a PDF page to draw instead of the text stamp (custom stamps).
    public var stampPDF: Data?
    /// Stamps: the second line ("By … at …") of dynamic stamps.
    public var stampDetail: String?

    /// The original dictionary, so keys the app doesn't know are written back unchanged.
    public var raw = PDFDict()
    /// The appearance must be drawn again when saving (new or changed).
    public var needsAppearance = true

    public init(kind: AnnotKind, page: Int, rect: CGRect, id: String = Annotation.newID()) {
        self.id = id; self.page = page; self.subtype = kind.rawValue; self.rect = rect; self.frame = rect
        if kind == .note || kind == .fileAttachment || kind == .sound { flags = 4 | 8 | 16 }
    }

    public init(subtype: String, page: Int, rect: CGRect, id: String) {
        self.id = id; self.page = page; self.subtype = subtype; self.rect = rect; self.frame = rect
    }

    public static func newID() -> String { "gpdf-" + UUID().uuidString.lowercased() }

    // MARK: flags

    public func flag(_ bit: Int) -> Bool { flags & (1 << (bit - 1)) != 0 }
    public mutating func setFlag(_ bit: Int, _ on: Bool) { if on { flags |= 1 << (bit - 1) } else { flags &= ~(1 << (bit - 1)) } }
    public var isHidden: Bool { get { flag(2) } set { setFlag(2, newValue) } }
    public var isPrintable: Bool { get { flag(3) } set { setFlag(3, newValue) } }
    public var noView: Bool { get { flag(6) } set { setFlag(6, newValue) } }
    public var isReadOnly: Bool { get { flag(7) } set { setFlag(7, newValue) } }
    public var isLocked: Bool { get { flag(8) } set { setFlag(8, newValue) } }
    public var isLockedContents: Bool { get { flag(10) } set { setFlag(10, newValue) } }

    /// A reply carrying only a review status (hidden in the list, shown as the parent's status).
    public var isStatusReply: Bool { stateModel != nil && inReplyTo != nil }
    /// Replies are shown inside their parent's thread.
    public var isReply: Bool { inReplyTo != nil && replyType != "Group" }
    /// Comments the user sees in the comment list (not links, form fields or pop-ups).
    public var isComment: Bool { !["Link", "Widget", "Popup", "PrinterMark", "TrapNet", "Watermark"].contains(subtype) }

    /// A name for the kind, as lists show it.
    public var kindName: String {
        switch kind {
        case .note: return "Note"
        case .freeText: return intent == "FreeTextCallout" ? "Callout" : intent == "FreeTextTypeWriter" ? "Typewriter" : "Text Box"
        case .line: return intent == "LineDimension" ? "Distance" : intent == "LineArrow" || endEnding != .none ? "Arrow" : "Line"
        case .square: return blendMode == "Multiply" && (color == nil) ? "Area Highlight" : "Rectangle"
        case .circle: return "Oval"
        case .polygon: return intent == "PolygonDimension" ? "Area" : intent == "PolygonCloud" || cloudy > 0 ? "Cloud" : "Polygon"
        case .polyLine: return intent == "PolyLineDimension" ? "Perimeter" : "Polyline"
        case .highlight: return "Highlight"
        case .underline: return "Underline"
        case .squiggly: return "Squiggly Underline"
        case .strikeOut: return "Strikethrough"
        case .caret: return "Insert Text"
        case .ink: return "Drawing"
        case .stamp: return "Stamp"
        case .fileAttachment: return "Attachment"
        case .sound: return "Sound"
        case .redact: return "Redaction Mark"
        case nil: return subtype
        }
    }

    // MARK: geometry

    /// Moves the comment by dx, dy (points and boxes together).
    public mutating func move(dx: Double, dy: Double) {
        rect = rect.offsetBy(dx: dx, dy: dy)
        frame = frame.offsetBy(dx: dx, dy: dy)
        points = points.map { CGPoint(x: $0.x + dx, y: $0.y + dy) }
        ink = ink.map { $0.map { CGPoint(x: $0.x + dx, y: $0.y + dy) } }
        quads = quads.map { $0.map { CGPoint(x: $0.x + dx, y: $0.y + dy) } }
        callout = callout.map { CGPoint(x: $0.x + dx, y: $0.y + dy) }
        popupRect = popupRect?.offsetBy(dx: dx, dy: dy)
        needsAppearance = true
    }

    /// Maps every coordinate through `t` (resize and flip). Boxed kinds keep their rotation and get a new frame.
    public mutating func transform(_ t: CGAffineTransform) {
        frame = frame.applying(t).standardized
        points = points.map { $0.applying(t) }
        ink = ink.map { $0.map { $0.applying(t) } }
        quads = quads.map { $0.map { $0.applying(t) } }
        callout = callout.map { $0.applying(t) }
        updateRect()
        needsAppearance = true
    }

    /// Recomputes /Rect from the shape (frame and rotation, points, strokes, quads), with room for the border.
    public mutating func updateRect() {
        let pad = max(borderWidth, 1) / 2 + 1
        var all: [CGPoint] = []
        if kind?.isBoxed == true || kind?.isIcon == true || kind == nil || kind == .caret || kind == .redact {
            all += Self.corners(frame, rotation: rotation)
        }
        all += points + ink.flatMap { $0 } + quads.flatMap { $0 } + callout
        guard let first = all.first else { return }
        var r = CGRect(origin: first, size: .zero)
        for p in all.dropFirst() { r = r.union(CGRect(origin: p, size: .zero)) }
        var extra = pad
        if startEnding != .none || endEnding != .none { extra += max(6, borderWidth * 3) }
        if kind == .line, leaderLength != 0 || leaderExtension != 0 { extra += abs(leaderLength) + abs(leaderExtension) }
        if kind == .line, showCaption { extra += fontSize * 1.6 }
        if cloudy > 0 { extra += 4 * cloudy + borderWidth }
        if kind == .ink, !pressure.isEmpty { extra += borderWidth }
        if kind?.isBoxed == true || kind?.isIcon == true || kind?.isTextMarkup == true { extra = kind?.isTextMarkup == true ? 1 : (cloudy > 0 ? extra : 0) }
        rect = r.insetBy(dx: -extra, dy: -extra)
    }

    /// The four corners of a box turned by `rotation` degrees about its centre.
    public static func corners(_ r: CGRect, rotation: Double) -> [CGPoint] {
        let c = CGPoint(x: r.midX, y: r.midY)
        let t = CGAffineTransform(translationX: c.x, y: c.y).rotated(by: rotation * .pi / 180).translatedBy(x: -c.x, y: -c.y)
        return [CGPoint(x: r.minX, y: r.minY), CGPoint(x: r.maxX, y: r.minY), CGPoint(x: r.maxX, y: r.maxY), CGPoint(x: r.minX, y: r.maxY)]
            .map { rotation == 0 ? $0 : $0.applying(t) }
    }

    /// True when `p` (page space) is on the comment, with `tolerance` points of slack for thin lines.
    public func hitTest(_ p: CGPoint, tolerance: Double = 4) -> Bool {
        guard rect.insetBy(dx: -tolerance, dy: -tolerance).contains(p) else { return false }
        switch kind {
        case .highlight?, .underline?, .squiggly?, .strikeOut?:
            return quads.contains { q in Self.quadBounds(q).insetBy(dx: -1, dy: -1).contains(p) } || quads.isEmpty
        case .line?, .polyLine?:
            return zip(points, points.dropFirst()).contains { Self.distance(p, $0, $1) <= tolerance + borderWidth / 2 }
        case .polygon?:
            if interior != nil, Self.contains(points, p) { return true }
            let closed = points + (points.first.map { [$0] } ?? [])
            return zip(closed, closed.dropFirst()).contains { Self.distance(p, $0, $1) <= tolerance + borderWidth / 2 }
        case .ink?:
            return ink.contains { s in s.count == 1 ? hypot(s[0].x - p.x, s[0].y - p.y) <= tolerance + borderWidth
                : zip(s, s.dropFirst()).contains { Self.distance(p, $0, $1) <= tolerance + borderWidth / 2 } }
        case .square?, .circle?:
            if rotation != 0 { return Self.contains(Self.corners(frame, rotation: rotation), p) }
            if interior != nil || blendMode == "Multiply" { return frame.contains(p) }
            let outer = frame.insetBy(dx: -tolerance, dy: -tolerance), inner = frame.insetBy(dx: tolerance + borderWidth, dy: tolerance + borderWidth)
            return outer.contains(p) && !(inner.width > 0 && inner.height > 0 && inner.contains(p))
        default:
            if rotation != 0 { return Self.contains(Self.corners(frame, rotation: rotation), p) }
            return true
        }
    }

    public static func distance(_ p: CGPoint, _ a: CGPoint, _ b: CGPoint) -> Double {
        let dx = b.x - a.x, dy = b.y - a.y
        let l2 = dx * dx + dy * dy
        guard l2 > 0 else { return hypot(p.x - a.x, p.y - a.y) }
        let t = max(0, min(1, ((p.x - a.x) * dx + (p.y - a.y) * dy) / l2))
        return hypot(p.x - (a.x + t * dx), p.y - (a.y + t * dy))
    }

    static func contains(_ poly: [CGPoint], _ p: CGPoint) -> Bool {
        var inside = false
        var j = poly.count - 1
        for i in 0..<poly.count {
            let a = poly[i], b = poly[j]
            if (a.y > p.y) != (b.y > p.y), p.x < (b.x - a.x) * (p.y - a.y) / (b.y - a.y) + a.x { inside.toggle() }
            j = i
        }
        return inside
    }

    public static func quadBounds(_ q: [CGPoint]) -> CGRect {
        guard let f = q.first else { return .zero }
        return q.dropFirst().reduce(CGRect(origin: f, size: .zero)) { $0.union(CGRect(origin: $1, size: .zero)) }
    }

    /// A quad (upper left, upper right, lower left, lower right) for a line box of text.
    public static func quad(_ r: CGRect) -> [CGPoint] {
        [CGPoint(x: r.minX, y: r.maxY), CGPoint(x: r.maxX, y: r.maxY), CGPoint(x: r.minX, y: r.minY), CGPoint(x: r.maxX, y: r.minY)]
    }
}
