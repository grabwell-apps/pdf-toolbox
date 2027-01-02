import Foundation
import CoreGraphics

/// The commenting tools the toolbar offers (T-A8.1).
public enum CommentTool: String, CaseIterable, Codable, Sendable {
    case highlight, underline, squiggly, strikeOut, areaHighlight, freehandHighlight, insertText, replaceText, textCorrection
    case note, typewriter, textBox, callout
    case rectangle, oval, line, arrow, doubleArrow, polygon, polyline, cloud, star, triangle, heart
    case pen, sketch, eraser
    case stamp, attachment, sound
    case distance, perimeter, area, volume, count, angle, radius, diameter
    case redactText, redactArea, whiteout

    public var title: String {
        switch self {
        case .highlight: return "Highlight"
        case .underline: return "Underline"
        case .squiggly: return "Squiggly Underline"
        case .strikeOut: return "Strikethrough"
        case .areaHighlight: return "Area Highlight"
        case .freehandHighlight: return "Freehand Highlighter"
        case .insertText: return "Insert Text"
        case .replaceText: return "Replace Text"
        case .textCorrection: return "Text Correction"
        case .note: return "Note"
        case .typewriter: return "Typewriter"
        case .textBox: return "Text Box"
        case .callout: return "Callout"
        case .rectangle: return "Rectangle"
        case .oval: return "Oval"
        case .line: return "Line"
        case .arrow: return "Arrow"
        case .doubleArrow: return "Double Arrow"
        case .polygon: return "Polygon"
        case .polyline: return "Polyline"
        case .cloud: return "Cloud"
        case .star: return "Star"
        case .triangle: return "Triangle"
        case .heart: return "Heart"
        case .pen: return "Pen"
        case .sketch: return "Sketch"
        case .eraser: return "Eraser"
        case .stamp: return "Stamp"
        case .attachment: return "Attach File"
        case .sound: return "Record Sound"
        case .distance: return "Distance"
        case .perimeter: return "Perimeter"
        case .area: return "Area"
        case .volume: return "Volume"
        case .count: return "Count"
        case .angle: return "Angle"
        case .radius: return "Radius"
        case .diameter: return "Diameter"
        case .redactText: return "Mark Text for Redaction"
        case .redactArea: return "Mark Area for Redaction"
        case .whiteout: return "Whiteout"
        }
    }

    /// SF Symbol for the toolbar.
    public var symbol: String {
        switch self {
        case .highlight: return "highlighter"
        case .underline: return "underline"
        case .squiggly: return "scribble"
        case .strikeOut: return "strikethrough"
        case .areaHighlight: return "rectangle.inset.filled"
        case .freehandHighlight: return "paintbrush.pointed"
        case .insertText: return "character.cursor.ibeam"
        case .replaceText: return "arrow.left.arrow.right.square"
        case .textCorrection: return "text.badge.checkmark"
        case .note: return "note.text"
        case .typewriter: return "character.textbox"
        case .textBox: return "textbox"
        case .callout: return "text.bubble"
        case .rectangle: return "rectangle"
        case .oval: return "circle"
        case .line: return "line.diagonal"
        case .arrow: return "arrow.up.right"
        case .doubleArrow: return "arrow.up.left.and.arrow.down.right"
        case .polygon: return "pentagon"
        case .polyline: return "point.topleft.down.to.point.bottomright.curvepath"
        case .cloud: return "cloud"
        case .star: return "star"
        case .triangle: return "triangle"
        case .heart: return "heart"
        case .pen: return "pencil.tip"
        case .sketch: return "scribble.variable"
        case .eraser: return "eraser"
        case .stamp: return "seal"
        case .attachment: return "paperclip"
        case .sound: return "mic"
        case .distance: return "ruler"
        case .perimeter: return "point.3.connected.trianglepath.dotted"
        case .area: return "square.dashed"
        case .volume: return "cube"
        case .count: return "number.circle"
        case .angle: return "angle"
        case .radius: return "circle.circle"
        case .diameter: return "circle.and.line.horizontal"
        case .redactText: return "text.redaction"
        case .redactArea: return "rectangle.dashed.badge.record"
        case .whiteout: return "eraser.line.dashed"
        }
    }

    /// Toolbar groups (T-A8.1).
    public static let groups: [(title: String, tools: [CommentTool])] = [
        ("Text Markup", [.highlight, .underline, .squiggly, .strikeOut, .areaHighlight, .freehandHighlight, .insertText, .replaceText, .textCorrection]),
        ("Text", [.note, .typewriter, .textBox, .callout]),
        ("Shapes", [.rectangle, .oval, .line, .arrow, .doubleArrow, .polygon, .polyline, .cloud, .star, .triangle, .heart]),
        ("Drawing", [.pen, .sketch, .eraser]),
        ("Stamps and Files", [.stamp, .attachment, .sound]),
        ("Measure", [.distance, .perimeter, .area, .volume, .count, .angle, .radius, .diameter]),
        ("Redact", [.redactText, .redactArea, .whiteout]),
    ]

    /// Tools that work on selected text rather than by drawing.
    public var usesTextSelection: Bool { [.redactText, .highlight, .underline, .squiggly, .strikeOut, .insertText, .replaceText, .textCorrection].contains(self) }
    /// Tools placed by clicking points (double-click to finish).
    public var usesClicks: Bool { [.polygon, .polyline, .cloud, .perimeter, .area, .volume, .angle].contains(self) }
    /// The measuring tools (M4 and M15).
    public var isMeasure: Bool { [.distance, .perimeter, .area, .volume, .count, .angle, .radius, .diameter].contains(self) }
    /// What a measuring tool measures.
    public var takeoffKind: TakeoffProps.Kind? {
        switch self {
        case .distance: return .length
        case .perimeter: return .polylength
        case .area: return .area
        case .volume: return .volume
        case .count: return .count
        case .angle: return .angle
        case .radius: return .radius
        case .diameter: return .diameter
        default: return nil
        }
    }
}

/// A saved measuring tool (M15 tool sets): a tool with its look and its measurement settings.
public struct TakeoffPreset: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var name: String
    public var set: String
    public var tool: CommentTool
    public var style: ToolStyle
    public var props: TakeoffProps
    public init(id: String = UUID().uuidString, name: String, set: String = "", tool: CommentTool, style: ToolStyle, props: TakeoffProps) {
        self.id = id; self.name = name; self.set = set; self.tool = tool; self.style = style; self.props = props
    }
}

/// The look a tool gives new comments (T-A8.35, T-A8.37).
public struct ToolStyle: Codable, Equatable, Sendable {
    public var color: AnnotColor?
    public var interior: AnnotColor?
    public var width: Double
    public var opacity: Double
    public var dash: [Double] = []
    public var cloudy: Double = 0
    public var fontName = "Helvetica"
    public var fontSize: Double = 12
    public var textColor: AnnotColor = .black
    public var borderColor: AnnotColor?
    public var startEnding: LineEnding = .none
    public var endEnding: LineEnding = .none
    public var icon: String?
    public var blendMode: String?
    /// Variable (pressure) width for pens.
    public var pressure = false
    public var cornerRadius: Double = 0
    public var subject: String?

    public init(color: AnnotColor?, interior: AnnotColor? = nil, width: Double = 1, opacity: Double = 1) {
        self.color = color; self.interior = interior; self.width = width; self.opacity = opacity
    }

    /// The defaults per tool (what the products mapped start with).
    public static func standard(_ t: CommentTool) -> ToolStyle {
        switch t {
        case .highlight: return ToolStyle(color: .yellow)
        case .underline, .squiggly: return ToolStyle(color: AnnotColor(0.1, 0.6, 0.15))
        case .strikeOut: return ToolStyle(color: .red)
        case .areaHighlight:
            var s = ToolStyle(color: nil, interior: .yellow, width: 0); s.blendMode = "Multiply"; return s
        case .freehandHighlight:
            var s = ToolStyle(color: .yellow, width: 12, opacity: 0.5); s.blendMode = "Multiply"; return s
        case .insertText, .replaceText, .textCorrection: return ToolStyle(color: .blue)
        case .note: var s = ToolStyle(color: .yellow); s.icon = "Comment"; return s
        case .typewriter: var s = ToolStyle(color: nil, width: 0); s.fontName = "Helvetica"; s.fontSize = 12; return s
        case .textBox: var s = ToolStyle(color: .white, width: 1); s.borderColor = .red; s.textColor = .red; return s
        case .callout: var s = ToolStyle(color: .white, width: 1); s.borderColor = .red; s.textColor = .red; s.startEnding = .openArrow; return s
        case .rectangle, .oval, .polygon, .star, .triangle, .heart: return ToolStyle(color: .red, width: 2)
        case .cloud: var s = ToolStyle(color: .red, width: 2); s.cloudy = 1; return s
        case .line, .polyline: return ToolStyle(color: .red, width: 2)
        case .arrow: var s = ToolStyle(color: .red, width: 2); s.endEnding = .openArrow; return s
        case .doubleArrow: var s = ToolStyle(color: .red, width: 2); s.startEnding = .openArrow; s.endEnding = .openArrow; return s
        case .pen, .sketch: return ToolStyle(color: .blue, width: 2)
        case .eraser: return ToolStyle(color: nil, width: 10)
        case .stamp: return ToolStyle(color: nil)
        case .attachment: var s = ToolStyle(color: .blue); s.icon = "PushPin"; return s
        case .sound: var s = ToolStyle(color: .blue); s.icon = "Speaker"; return s
        case .distance, .perimeter: var s = ToolStyle(color: .red, width: 1); s.startEnding = .closedArrow; s.endEnding = .closedArrow; s.interior = .red
            if t == .perimeter { s.startEnding = .none; s.endEnding = .none; s.interior = nil }
            return s
        case .area: return ToolStyle(color: .red, interior: nil, width: 1)
        case .volume: return ToolStyle(color: AnnotColor(0.1, 0.45, 0.9), interior: nil, width: 1)
        case .count: return ToolStyle(color: .red, interior: .red, width: 1)
        case .angle: return ToolStyle(color: .red, width: 1)
        case .radius, .diameter: return ToolStyle(color: .red, width: 1)
        case .redactText, .redactArea, .whiteout: return ToolStyle(color: .red, interior: .black, width: 1)
        }
    }
}

/// A saved look for a comment type (T-A8.49 comment styles, T-A8.48 favourites).
public struct CommentStyle: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var name: String
    public var tool: CommentTool
    public var style: ToolStyle
    public init(id: String = UUID().uuidString, name: String, tool: CommentTool, style: ToolStyle) {
        self.id = id; self.name = name; self.tool = tool; self.style = style
    }
}

/// Everything the commenting tools remember (Settings > Commenting).
public struct CommentSettings: Codable, Equatable, Sendable {
    /// Keep the tool armed for several comments in a row (T-A8.2).
    public var keepToolSelected = false
    /// The armed tool ignores links, fields and other comments under the pointer (T-A8.3).
    public var exclusiveMode = false
    /// Always use the login name as author instead of the name in General settings (T-A8.4).
    public var alwaysUseLoginName = false
    public var autoSelectNewComment = true
    /// Copy the marked text into new markup notes; copy encircled text into new shape notes (T-A8.98).
    public var copyMarkedText = false
    public var copyEncircledText = false
    /// Open the note window of a new note at once.
    public var openPopupOnCreate = true
    // Display (T-A8.97).
    public var showTooltips = true
    public var popupShowsMeta = true
    public var thinLines = false
    public var popupFontSize: Double = 12
    /// Pasted comments land at the pointer when it's over the page (T-A8.53).
    public var pasteAtPointer = true
    /// Per-tool looks (current properties); missing = the standard look.
    public var styles: [String: ToolStyle] = [:]
    /// Four preset colours per tool (T-A8.47).
    public var colourPresets: [String: [AnnotColor]] = [:]
    public var commentStyles: [CommentStyle] = []
    public var favourites: [CommentStyle] = []
    // Grid, guides, snapping, rulers (T-A8.61–T-A8.65).
    public var showGrid = false
    public var gridSpacing: Double = 36
    public var gridSubdivisions = 4
    public var gridColour: AnnotColor = AnnotColor(0.45, 0.65, 0.95)
    public var gridOffset = CGPoint.zero
    public var showRulers = false
    public var snapToGrid = false
    public var snapToGuides = true
    public var snapToObjects = false
    /// Snap distance in screen points: Low 3, Medium 6, High 12.
    public var snapThreshold: Double = 6
    public var units = "pt"
    public var nudge: Double = 1
    public var nudgeSuper: Double = 10
    public var nudgeMicro: Double = 0.1
    /// Measuring (T-A8.79): the active scale and saved ones.
    public var scale = MeasureScale()
    public var savedScales: [MeasureScale] = []
    /// Takeoff (M15): depth new areas and lengths get, the series the count tool numbers in,
    /// the list's own columns, and saved measuring tools.
    public var defaultDepth: Double?
    public var countSeries = "A"
    public var takeoffColumns: [TakeoffColumn] = []
    public var takeoffPresets: [TakeoffPreset] = []
    /// Measurements become comments saved in the file; off, they are shown on screen until the next action (T-A8.224).
    public var measurementsAsComments = true
    // Stamps (T-A8.72).
    public var identityEmail = ""
    public var identityOrganisation = ""
    public var stampCounterFormat = "%03d"
    /// Switch to the pen when a stylus touches the page with the Hand tool on (T-A8.34).
    public var stylusSwitchesToPen = true
    // Comment list (T-A8.87).
    public var listGrouping: CommentList.Grouping = .page
    public var listLines = 3

    public init() {}

    public func style(_ t: CommentTool) -> ToolStyle { styles[t.rawValue] ?? ToolStyle.standard(t) }

    public func presets(_ t: CommentTool) -> [AnnotColor] {
        colourPresets[t.rawValue] ?? (t == .highlight || t == .areaHighlight || t == .freehandHighlight
            ? [.yellow, AnnotColor(0.55, 0.95, 0.45), AnnotColor(0.45, 0.8, 1), AnnotColor(1, 0.55, 0.75)]
            : [.red, .blue, .green, .black])
    }

    public init(from decoder: Decoder) throws {
        self.init()
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func get<T: Decodable>(_ k: CodingKeys, _ into: inout T) { if let v = try? c.decode(T.self, forKey: k) { into = v } }
        get(.keepToolSelected, &keepToolSelected); get(.exclusiveMode, &exclusiveMode); get(.alwaysUseLoginName, &alwaysUseLoginName)
        get(.autoSelectNewComment, &autoSelectNewComment); get(.copyMarkedText, &copyMarkedText); get(.copyEncircledText, &copyEncircledText)
        get(.openPopupOnCreate, &openPopupOnCreate); get(.showTooltips, &showTooltips); get(.popupShowsMeta, &popupShowsMeta)
        get(.thinLines, &thinLines); get(.popupFontSize, &popupFontSize); get(.pasteAtPointer, &pasteAtPointer)
        get(.styles, &styles); get(.colourPresets, &colourPresets); get(.commentStyles, &commentStyles); get(.favourites, &favourites)
        get(.showGrid, &showGrid); get(.gridSpacing, &gridSpacing); get(.gridSubdivisions, &gridSubdivisions); get(.gridColour, &gridColour)
        get(.gridOffset, &gridOffset); get(.showRulers, &showRulers); get(.snapToGrid, &snapToGrid); get(.snapToGuides, &snapToGuides)
        get(.snapToObjects, &snapToObjects); get(.snapThreshold, &snapThreshold); get(.units, &units); get(.nudge, &nudge)
        get(.nudgeSuper, &nudgeSuper); get(.nudgeMicro, &nudgeMicro); get(.scale, &scale); get(.savedScales, &savedScales)
        get(.defaultDepth, &defaultDepth); get(.countSeries, &countSeries); get(.takeoffColumns, &takeoffColumns); get(.takeoffPresets, &takeoffPresets)
        get(.measurementsAsComments, &measurementsAsComments)
        get(.identityEmail, &identityEmail); get(.identityOrganisation, &identityOrganisation); get(.stampCounterFormat, &stampCounterFormat)
        get(.stylusSwitchesToPen, &stylusSwitchesToPen); get(.listGrouping, &listGrouping); get(.listLines, &listLines)
    }
}

/// Snapping (T-A8.64): to the grid, to guides and to other comments' edges and centres.
public enum Snapping {
    /// The nearest grid point within `threshold` (page points), else nil.
    public static func grid(_ p: CGPoint, spacing: Double, subdivisions: Int, offset: CGPoint = .zero, threshold: Double) -> CGPoint? {
        let step = spacing / Double(max(1, subdivisions))
        guard step > 0 else { return nil }
        let x = ((p.x - offset.x) / step).rounded() * step + offset.x
        let y = ((p.y - offset.y) / step).rounded() * step + offset.y
        let q = CGPoint(x: x, y: y)
        return hypot(q.x - p.x, q.y - p.y) <= threshold ? q : nil
    }

    /// Snaps each axis on its own to the nearest guide or object edge or centre within `threshold`.
    public static func axes(_ p: CGPoint, xs: [Double], ys: [Double], threshold: Double) -> CGPoint {
        var q = p
        if let x = xs.min(by: { abs($0 - p.x) < abs($1 - p.x) }), abs(x - p.x) <= threshold { q.x = x }
        if let y = ys.min(by: { abs($0 - p.y) < abs($1 - p.y) }), abs(y - p.y) <= threshold { q.y = y }
        return q
    }

    /// Edge and centre lines of boxes (for snapping to objects).
    public static func lines(of rects: [CGRect]) -> (xs: [Double], ys: [Double]) {
        (rects.flatMap { [$0.minX, $0.midX, $0.maxX] }, rects.flatMap { [$0.minY, $0.midY, $0.maxY] })
    }

    /// A point constrained to 15° steps from `origin` (Shift while drawing lines).
    public static func angleStep(_ p: CGPoint, from origin: CGPoint, step: Double = 15) -> CGPoint {
        let dx = p.x - origin.x, dy = p.y - origin.y
        let len = hypot(dx, dy)
        let ang = (atan2(dy, dx) * 180 / .pi / step).rounded() * step * .pi / 180
        return CGPoint(x: origin.x + len * cos(ang), y: origin.y + len * sin(ang))
    }
}

/// Arranging several comments (T-A8.54, T-A8.55).
public enum Arrange {
    public enum Align: String, CaseIterable, Sendable { case left, centre, right, top, middle, bottom }
    public enum Reference: String, CaseIterable, Sendable { case selection, keyObject, page }

    /// The move (dx, dy) for each box to align it.
    public static func align(_ rects: [CGRect], _ a: Align, to ref: CGRect) -> [CGVector] {
        rects.map { r in
            switch a {
            case .left: return CGVector(dx: ref.minX - r.minX, dy: 0)
            case .centre: return CGVector(dx: ref.midX - r.midX, dy: 0)
            case .right: return CGVector(dx: ref.maxX - r.maxX, dy: 0)
            case .top: return CGVector(dx: 0, dy: ref.maxY - r.maxY)
            case .middle: return CGVector(dx: 0, dy: ref.midY - r.midY)
            case .bottom: return CGVector(dx: 0, dy: ref.minY - r.minY)
            }
        }
    }

    /// Even spacing between boxes, horizontally or vertically (first and last stay).
    public static func distribute(_ rects: [CGRect], horizontally: Bool) -> [CGVector] {
        guard rects.count > 2 else { return rects.map { _ in .zero } }
        let order = rects.indices.sorted { horizontally ? rects[$0].midX < rects[$1].midX : rects[$0].midY < rects[$1].midY }
        let first = rects[order.first!], last = rects[order.last!]
        let total = horizontally ? last.midX - first.midX : last.midY - first.midY
        var out = [CGVector](repeating: .zero, count: rects.count)
        for (k, i) in order.enumerated() {
            let target = (horizontally ? first.midX : first.midY) + total * Double(k) / Double(order.count - 1)
            out[i] = horizontally ? CGVector(dx: target - rects[i].midX, dy: 0) : CGVector(dx: 0, dy: target - rects[i].midY)
        }
        return out
    }

    public static func union(_ rects: [CGRect]) -> CGRect { rects.dropFirst().reduce(rects.first ?? .zero) { $0.union($1) } }
}
