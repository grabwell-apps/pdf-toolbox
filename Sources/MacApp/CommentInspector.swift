import AppKit
import SwiftUI
import PDFToolboxCore

/// The properties inspector (T-A8.35–T-A8.47): the look and identity of the selected comments, or, with none
/// selected, the defaults of the armed tool. Changes to comments are saved a moment after the last edit, as one
/// undo step.
final class InspectorModel: ObservableObject {
    unowned let controller: CommentController
    init(controller: CommentController) { self.controller = controller }

    struct Props: Equatable {
        var color: AnnotColor? = .red
        var interior: AnnotColor?
        var opacity: Double = 1
        var width: Double = 1
        var dash: [Double] = []
        var cloudy: Double = 0
        var startEnding: LineEnding = .none
        var endEnding: LineEnding = .none
        var endScale: Double = 1
        var fontName = "Helvetica"
        var fontSize: Double = 12
        var textColor: AnnotColor = .black
        var borderColor: AnnotColor?
        var alignment = 0
        var bold = false, italic = false, underline = false
        var icon: String?
        var blendMode = "Normal"
        var rotation: Double = 0
        var cornerRadius: Double = 0
        var subject = ""
        var author = ""
        var contents = ""
        var locked = false, readOnly = false, printable = true, hidden = false, lockedContents = false
        var leaderLength: Double = 0, leaderExtension: Double = 0, leaderOffset: Double = 0
        var caption = false, captionTop = false
        var pressure = false
    }

    enum Mode: Equatable { case none, tool(CommentTool), selection([String]) }
    @Published private(set) var mode: Mode = .none
    @Published var props = Props() { didSet { if !loading, props != oldValue { schedule() } } }
    @Published private(set) var kinds: Set<AnnotKind> = []
    @Published private(set) var info = ""
    private var loaded = Props()
    private var loading = false
    private var timer: Timer?

    func reload() {
        timer?.invalidate(); timer = nil
        loading = true; defer { loading = false }
        let sel = controller.selected.filter(controller.editable)
        if let a = sel.first {
            mode = .selection(sel.map(\.id))
            kinds = Set(sel.compactMap(\.kind))
            var p = Props()
            p.color = a.kind == .freeText ? a.color : a.color; p.interior = a.interior; p.opacity = a.opacity; p.width = a.borderWidth
            p.dash = a.dash; p.cloudy = a.cloudy; p.startEnding = a.startEnding; p.endEnding = a.endEnding
            p.endScale = a.raw["GPDFEndScale"]?.numberValue ?? 1
            p.fontName = a.fontName; p.fontSize = a.fontSize; p.textColor = a.textColor; p.borderColor = a.borderColor
            p.alignment = a.alignment; p.bold = a.bold; p.italic = a.italic; p.underline = a.underlineText
            p.icon = a.icon; p.blendMode = a.blendMode ?? "Normal"; p.rotation = a.rotation; p.cornerRadius = a.raw["GPDFRadius"]?.numberValue ?? 0
            p.subject = a.subject; p.author = a.author; p.contents = a.contents
            p.locked = a.isLocked; p.readOnly = a.isReadOnly; p.printable = a.isPrintable; p.hidden = a.isHidden; p.lockedContents = a.isLockedContents
            p.leaderLength = a.leaderLength; p.leaderExtension = a.leaderExtension; p.leaderOffset = a.leaderOffset
            p.caption = a.showCaption; p.captionTop = a.captionTop
            props = p; loaded = p
            let df = DateFormatter(); df.dateStyle = .medium; df.timeStyle = .short
            var lines = [sel.count == 1 ? L(a.kindName) : String(format: L("%d comments"), sel.count)]
            if sel.count == 1 {
                if let c = a.created { lines.append(String(format: L("Created %@"), df.string(from: c))) }
                if let m = a.modified { lines.append(String(format: L("Modified %@"), df.string(from: m))) }
                lines.append(String(format: L("Name: %@"), a.id))
                if a.raw["OC"] != nil { lines.append(L("On a layer (optional content)")) }
                if let m = a.measure { lines.append(String(format: L("Scale: %@"), m.ratio)) }
            }
            info = lines.joined(separator: "\n")
        } else if let t = controller.tool {
            mode = .tool(t)
            kinds = Self.kinds(for: t)
            let s = controller.settings.style(t)
            var p = Props()
            p.color = s.color; p.interior = s.interior; p.opacity = s.opacity; p.width = s.width; p.dash = s.dash; p.cloudy = s.cloudy
            p.startEnding = s.startEnding; p.endEnding = s.endEnding; p.fontName = s.fontName; p.fontSize = s.fontSize; p.textColor = s.textColor
            p.borderColor = s.borderColor; p.icon = s.icon; p.blendMode = s.blendMode ?? "Normal"; p.cornerRadius = s.cornerRadius
            p.subject = s.subject ?? t.title; p.pressure = s.pressure
            props = p; loaded = p
            info = String(format: L("Defaults for new %@ comments"), L(t.title))
        } else {
            mode = .none; kinds = []; info = L("Select a comment or a commenting tool.")
        }
    }

    static func kinds(for t: CommentTool) -> Set<AnnotKind> {
        switch t {
        case .highlight: return [.highlight]
        case .underline: return [.underline]
        case .squiggly: return [.squiggly]
        case .strikeOut: return [.strikeOut]
        case .areaHighlight, .rectangle: return [.square]
        case .oval, .count, .radius, .diameter: return [.circle]
        case .insertText, .replaceText, .textCorrection: return [.caret]
        case .note: return [.note]
        case .typewriter, .textBox, .callout: return [.freeText]
        case .line, .arrow, .doubleArrow, .distance: return [.line]
        case .polygon, .cloud, .star, .triangle, .heart, .area, .volume: return [.polygon]
        case .polyline, .perimeter, .angle: return [.polyLine]
        case .pen, .sketch, .freehandHighlight, .eraser: return [.ink]
        case .stamp: return [.stamp]
        case .attachment: return [.fileAttachment]
        case .sound: return [.sound]
        case .redactText, .redactArea, .whiteout: return [.redact]
        }
    }

    func schedule() {
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 0.45, repeats: false) { [weak self] _ in self?.apply() }
    }

    /// Writes what changed since the last load: to the selected comments, or to the tool's defaults.
    func apply() {
        timer?.invalidate(); timer = nil
        let n = props, o = loaded
        guard n != o else { return }
        switch mode {
        case .none: return
        case .tool(let t):
            var s = controller.settings.style(t)
            s.color = n.color; s.interior = n.interior; s.opacity = n.opacity; s.width = n.width; s.dash = n.dash; s.cloudy = n.cloudy
            s.startEnding = n.startEnding; s.endEnding = n.endEnding; s.fontName = n.fontName; s.fontSize = n.fontSize; s.textColor = n.textColor
            s.borderColor = n.borderColor; s.icon = n.icon; s.blendMode = n.blendMode == "Normal" ? nil : n.blendMode; s.cornerRadius = n.cornerRadius
            s.subject = n.subject; s.pressure = n.pressure
            controller.updateSettings { $0.styles[t.rawValue] = s }
            loaded = n
        case .selection:
            let unlockOnly = o.locked && !n.locked
            controller.changeSelected(L("Change Properties"), allowLocked: unlockOnly || (n.locked != o.locked)) { a in
                if n.color != o.color { a.color = n.color }
                if n.interior != o.interior { a.interior = n.interior }
                if n.opacity != o.opacity { a.opacity = n.opacity }
                if n.width != o.width { a.borderWidth = n.width }
                if n.dash != o.dash { a.dash = n.dash }
                if n.cloudy != o.cloudy { a.cloudy = n.cloudy }
                if n.startEnding != o.startEnding { a.startEnding = n.startEnding }
                if n.endEnding != o.endEnding { a.endEnding = n.endEnding }
                if n.endScale != o.endScale { a.raw["GPDFEndScale"] = n.endScale == 1 ? nil : .real(n.endScale) }
                if n.fontName != o.fontName { a.fontName = n.fontName }
                if n.fontSize != o.fontSize { a.fontSize = n.fontSize }
                if n.textColor != o.textColor { a.textColor = n.textColor }
                if n.borderColor != o.borderColor { a.borderColor = n.borderColor }
                if n.alignment != o.alignment { a.alignment = n.alignment }
                if n.bold != o.bold { a.bold = n.bold }
                if n.italic != o.italic { a.italic = n.italic }
                if n.underline != o.underline { a.underlineText = n.underline }
                if n.icon != o.icon { a.icon = n.icon }
                if n.blendMode != o.blendMode { a.blendMode = n.blendMode == "Normal" ? nil : n.blendMode }
                if n.rotation != o.rotation, a.kind?.isBoxed == true { a.rotation = n.rotation }
                if n.cornerRadius != o.cornerRadius { a.raw["GPDFRadius"] = n.cornerRadius > 0 ? .real(n.cornerRadius) : nil }
                if n.subject != o.subject { a.subject = n.subject }
                if n.author != o.author { a.author = n.author }
                if n.contents != o.contents { a.contents = n.contents }
                if n.locked != o.locked { a.isLocked = n.locked }
                if n.readOnly != o.readOnly { a.isReadOnly = n.readOnly }
                if n.printable != o.printable { a.isPrintable = n.printable }
                if n.hidden != o.hidden { a.isHidden = n.hidden }
                if n.lockedContents != o.lockedContents { a.isLockedContents = n.lockedContents }
                if n.leaderLength != o.leaderLength { a.leaderLength = n.leaderLength }
                if n.leaderExtension != o.leaderExtension { a.leaderExtension = n.leaderExtension }
                if n.leaderOffset != o.leaderOffset { a.leaderOffset = n.leaderOffset }
                if n.caption != o.caption { a.showCaption = n.caption }
                if n.captionTop != o.captionTop { a.captionTop = n.captionTop }
            }
            loaded = n
        }
    }

    /// Dash patterns offered (T-A8.40).
    static let dashes: [(String, [Double])] = [("Solid", []), ("Dashed 2-2", [2, 2]), ("Dashed 3-3", [3, 3]), ("Dashed 4-4", [4, 4]),
                                                ("Dashed 4-3-2-3", [4, 3, 2, 3]), ("Dashed 4-3-16-3", [4, 3, 16, 3]), ("Dashed 8-4-4-4", [8, 4, 4, 4]),
                                                ("Dotted", [1, 2]), ("Dash Dot", [6, 3, 1, 3]), ("Long Dash", [12, 4])]
    static let fonts = ["Helvetica", "Arial", "Times New Roman", "Courier", "Georgia", "Verdana", "Avenir Next", "Menlo", "Noto Nastaliq Urdu", "Geeza Pro"]
}

struct InspectorView: View {
    @ObservedObject var model: InspectorModel

    var showsText: Bool { model.kinds.contains(.freeText) || model.kinds.contains(.line) }
    var showsFill: Bool { !model.kinds.isDisjoint(with: [.square, .circle, .polygon, .line, .polyLine, .freeText]) }
    var showsBorder: Bool { !model.kinds.isDisjoint(with: [.square, .circle, .polygon, .polyLine, .line, .ink, .freeText]) }
    var showsEndings: Bool { !model.kinds.isDisjoint(with: [.line, .polyLine]) || model.kinds.contains(.freeText) }
    var showsIcon: Bool { !model.kinds.isDisjoint(with: [.note, .fileAttachment, .sound]) }
    var showsRotation: Bool { !model.kinds.isDisjoint(with: [.freeText, .square, .circle, .stamp]) && model.mode != .none }
    var isSelection: Bool { if case .selection = model.mode { return true }; return false }

    var body: some View {
        Form {
            Section { Text(model.info).font(.caption).foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true) }
            if model.mode != .none {
                Section(L("Appearance")) {
                    OptionalColor(title: model.kinds.contains(.freeText) ? L("Background") : L("Color"), value: $model.props.color)
                    ColorPresets(tool: currentTool, value: $model.props.color)
                    if showsFill && !model.kinds.contains(.freeText) { OptionalColor(title: L("Fill"), value: $model.props.interior) }
                    if model.kinds.contains(.freeText) { OptionalColor(title: L("Border"), value: $model.props.borderColor) }
                    HStack { Text(L("Opacity")); Slider(value: $model.props.opacity, in: 0.05...1); Text("\(Int(model.props.opacity * 100))%").monospacedDigit().frame(width: 40) }
                    if showsBorder {
                        HStack { Text(L("Line width")); Slider(value: $model.props.width, in: 0...24, step: 0.5); Text(String(format: "%.1f pt", model.props.width)).monospacedDigit().frame(width: 52) }
                        Picker(L("Line style"), selection: $model.props.dash) {
                            ForEach(InspectorModel.dashes, id: \.0) { Text(L($0.0)).tag($0.1) }
                        }
                        if !model.kinds.isDisjoint(with: [.square, .circle, .polygon, .freeText]) {
                            HStack { Text(L("Cloudy")); Slider(value: $model.props.cloudy, in: 0...2, step: 1); Text(model.props.cloudy == 0 ? L("Off") : String(format: "%.0f", model.props.cloudy)).frame(width: 32) }
                        }
                        if model.kinds.contains(.square) { HStack { Text(L("Corner radius")); Slider(value: $model.props.cornerRadius, in: 0...40) } }
                    }
                    if model.kinds.contains(.ink), case .tool = model.mode { Toggle(L("Variable width (pressure)"), isOn: $model.props.pressure) }
                    Picker(L("Blend mode"), selection: $model.props.blendMode) {
                        ForEach(AppearanceBuilder.blendModes, id: \.self) { Text(L($0)).tag($0) }
                    }
                    if showsRotation, isSelection {
                        HStack { Text(L("Rotation")); Slider(value: $model.props.rotation, in: 0...359, step: 1); Text("\(Int(model.props.rotation))°").frame(width: 40) }
                    }
                }
                if showsEndings {
                    Section(L("Line Endings")) {
                        Picker(L("Start"), selection: $model.props.startEnding) { ForEach(LineEnding.allCases, id: \.self) { Text(L($0.rawValue)).tag($0) } }
                        Picker(L("End"), selection: $model.props.endEnding) { ForEach(LineEnding.allCases, id: \.self) { Text(L($0.rawValue)).tag($0) } }
                        HStack { Text(L("Size")); Slider(value: $model.props.endScale, in: 0.5...4) }
                    }
                }
                if model.kinds.contains(.line), isSelection {
                    Section(L("Leader Lines and Caption")) {
                        HStack { Text(L("Leader length")); TextField("", value: $model.props.leaderLength, format: .number).frame(width: 60) }
                        HStack { Text(L("Extension")); TextField("", value: $model.props.leaderExtension, format: .number).frame(width: 60) }
                        HStack { Text(L("Offset")); TextField("", value: $model.props.leaderOffset, format: .number).frame(width: 60) }
                        Toggle(L("Show text on the line"), isOn: $model.props.caption)
                        Toggle(L("Text above the line"), isOn: $model.props.captionTop).disabled(!model.props.caption)
                    }
                }
                if showsText {
                    Section(L("Text")) {
                        Picker(L("Font"), selection: $model.props.fontName) {
                            ForEach(Array(Set(InspectorModel.fonts + [model.props.fontName])).sorted(), id: \.self) { Text($0).tag($0) }
                        }
                        HStack {
                            Text(L("Size"))
                            TextField("", value: $model.props.fontSize, format: .number).frame(width: 50)
                            Stepper("", value: $model.props.fontSize, in: 4...144).labelsHidden()
                        }
                        ColorPicker(L("Text color"), selection: Binding(get: { Color(cgColor: model.props.textColor.cg) },
                                                                          set: { model.props.textColor = AnnotColor(color: $0) }), supportsOpacity: false)
                        Picker(L("Alignment"), selection: $model.props.alignment) {
                            Image(systemName: "text.alignleft").tag(0); Image(systemName: "text.aligncenter").tag(1); Image(systemName: "text.alignright").tag(2)
                        }.pickerStyle(.segmented)
                        HStack {
                            Toggle(L("Bold"), isOn: $model.props.bold)
                            Toggle(L("Italic"), isOn: $model.props.italic)
                            Toggle(L("Underline"), isOn: $model.props.underline)
                        }
                    }
                }
                if showsIcon {
                    Section(L("Icon")) {
                        Picker(L("Icon"), selection: Binding(get: { model.props.icon ?? "" }, set: { model.props.icon = $0.isEmpty ? nil : $0 })) {
                            ForEach(iconChoices, id: \.self) { Text(L(NoteIcons.title($0))).tag($0) }
                        }
                    }
                }
                Section(L("Identity")) {
                    TextField(L("Subject"), text: $model.props.subject)
                    if isSelection {
                        TextField(L("Author"), text: $model.props.author)
                        TextField(L("Note text"), text: $model.props.contents, axis: .vertical).lineLimit(2...6)
                    }
                }
                if isSelection {
                    Section(L("Behaviour")) {
                        Toggle(L("Locked (can’t be moved, resized or deleted)"), isOn: $model.props.locked)
                        Toggle(L("Text locked"), isOn: $model.props.lockedContents)
                        Toggle(L("Read only"), isOn: $model.props.readOnly)
                        Toggle(L("Prints with the page"), isOn: $model.props.printable)
                        Toggle(L("Hidden"), isOn: $model.props.hidden)
                    }
                }
            }
        }
        .formStyle(.grouped)
        .frame(minWidth: 300, minHeight: 360)
    }

    var currentTool: CommentTool? {
        switch model.mode {
        case .tool(let t): return t
        case .selection(let ids): return ids.first.flatMap { model.controller.annotation($0) }.flatMap(CommentController.tool(for:))
        case .none: return nil
        }
    }

    var iconChoices: [String] {
        if model.kinds.contains(.fileAttachment) { return NoteIcons.attachmentIcons }
        if model.kinds.contains(.sound) { return NoteIcons.soundIcons }
        return NoteIcons.noteIcons
    }
}

/// A colour that can also be "none".
struct OptionalColor: View {
    let title: String
    @Binding var value: AnnotColor?
    var body: some View {
        HStack {
            Toggle(title, isOn: Binding(get: { value != nil }, set: { value = $0 ? (value ?? .red) : nil }))
            Spacer()
            ColorPicker("", selection: Binding(get: { Color(cgColor: (value ?? .white).cg) }, set: { value = AnnotColor(color: $0) }), supportsOpacity: false)
                .labelsHidden().disabled(value == nil)
        }
    }
}

/// Four preset colours per tool (T-A8.47): click to use one; ⌥-click saves the current colour there.
struct ColorPresets: View {
    let tool: CommentTool?
    @Binding var value: AnnotColor?
    var body: some View {
        if let t = tool {
            let presets = AppModel.shared.settings.settings.comments.presets(t)
            HStack(spacing: 6) {
                Text(L("Presets")).font(.caption).foregroundColor(.secondary)
                ForEach(Array(presets.enumerated()), id: \.offset) { i, c in
                    Button {
                        if NSEvent.modifierFlags.contains(.option), let v = value {
                            AppModel.shared.settings.update { var p = $0.comments.presets(t); p[i] = v; $0.comments.colourPresets[t.rawValue] = p }
                        } else { value = c }
                    } label: { Circle().fill(Color(cgColor: c.cg)).frame(width: 16, height: 16).overlay(Circle().stroke(Color.secondary, lineWidth: 0.5)) }
                        .buttonStyle(.plain).help(L("Click to use; Option-click to save the current colour here"))
                }
                Spacer()
                Button(L("Restore")) { AppModel.shared.settings.update { $0.comments.colourPresets[t.rawValue] = nil } }.controlSize(.small)
            }
        }
    }
}

extension AnnotColor {
    init(color: Color) {
        let ns = NSColor(color).usingColorSpace(.deviceRGB) ?? .black
        self.init(Double(ns.redComponent), Double(ns.greenComponent), Double(ns.blueComponent))
    }
}

/// The floating Properties panel, one per window.
enum InspectorPanel {
    static var panels: [ObjectIdentifier: NSPanel] = [:]
    static func show(_ c: CommentController) {
        let key = ObjectIdentifier(c)
        if let p = panels[key] { c.inspector.reload(); p.orderFront(nil); return }
        let p = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 320, height: 560), styleMask: [.titled, .closable, .resizable, .utilityWindow],
                        backing: .buffered, defer: true)
        p.title = L("Comment Properties")
        p.isFloatingPanel = true; p.hidesOnDeactivate = true; p.isReleasedWhenClosed = false
        p.contentMinSize = NSSize(width: 300, height: 320)
        p.contentView = NSHostingView(rootView: InspectorView(model: c.inspector))
        p.setFrameAutosaveName("CommentProperties")
        c.inspector.reload()
        if !AppModel.shared.isSelfTest { p.orderFront(nil) }
        panels[key] = p
    }
    static func close(_ c: CommentController) { panels.removeValue(forKey: ObjectIdentifier(c))?.close() }
}
