import AppKit
import SwiftUI
import PDFToolboxCore

/// What the Content Properties panel shows for the selection (T-A8.124, T-A8.126, T-A8.127, T-A8.57).
final class ContentPropertiesModel: ObservableObject {
    weak var controller: ContentEditController?
    @Published var summary = ""
    @Published var count = 0
    @Published var kinds: Set<PageObject.Kind> = []
    @Published var font = ""
    @Published var size = 0.0
    @Published var fill = Color.black
    @Published var stroke = Color.black
    @Published var opacity = 1.0
    @Published var lineWidth = 1.0
    @Published var x = 0.0
    @Published var y = 0.0
    @Published var width = 0.0
    @Published var height = 0.0
    @Published var angle = 0.0
    @Published var keepRatio = true
    @Published var pixels = ""
    @Published var filter = ContentEditController.Filter.all
    @Published var active = false

    func reload() {
        guard let c = controller else { return }
        active = c.active
        filter = c.filter
        let objs = c.selectedObjects
        count = objs.count
        kinds = Set(objs.map(\.kind))
        guard let first = objs.first, let b = c.selectionBounds else {
            summary = c.active ? L("Click an item on the page, or drag around several.") : L("Edit Page Content is off.")
            return
        }
        let names: [PageObject.Kind: String] = [.text: L("text"), .image: L("picture"), .path: L("shape"), .form: L("group"), .shading: L("shading")]
        summary = objs.count == 1 ? String(format: L("One %@ selected"), names[first.kind] ?? "")
                                  : String(format: L("%d items selected"), objs.count)
        if first.kind == .text {
            font = first.fontName; size = (first.fontSize * 10).rounded() / 10
        }
        if let h = first.fill { fill = Color(hex: h) }
        if let h = first.stroke { stroke = Color(hex: h) }
        lineWidth = first.lineWidth
        x = Double(b.minX); y = Double(b.minY); width = Double(b.width); height = Double(b.height); angle = 0
        pixels = first.pixels.map { String(format: L("%d × %d pixels"), Int($0.width), Int($0.height)) } ?? ""
    }

    func hex(_ c: Color) -> String { c.hexString }

    /// Moves and resizes to the typed position and size, then turns by the angle (T-A8.57).
    func applyPosition() {
        guard let c = controller, let b = c.selectionBounds, b.width > 0, b.height > 0, width > 0, height > 0 else { return }
        let sx = width / Double(b.width), sy = height / Double(b.height)
        var t = CGAffineTransform(translationX: x, y: y).scaledBy(x: sx, y: sy).translatedBy(x: -b.minX, y: -b.minY)
        if angle != 0 {
            let cx = x + width / 2, cy = y + height / 2
            t = t.concatenating(CGAffineTransform(translationX: cx, y: cy).rotated(by: angle * .pi / 180).translatedBy(x: -cx, y: -cy))
        }
        guard !t.isIdentity else { return }
        c.transform(t, name: L("Transform"))
    }
}

struct ContentPropertiesView: View {
    @ObservedObject var model: ContentPropertiesModel
    var c: ContentEditController? { model.controller }
    var body: some View {
        Form {
            Section {
                Picker(L("Show"), selection: Binding(get: { model.filter }, set: { c?.filter = $0 })) {
                    ForEach(ContentEditController.Filter.allCases, id: \.self) { Text($0.label).tag($0) }
                }.pickerStyle(.segmented)
                HStack {
                    Button(L("Add Text")) { c?.tool = .addText; c?.tip(L("Click where the text should start.")) }
                    Button(L("Add Image…")) { c?.tool = .addImage; c?.tip(L("Click where the picture should go.")) }
                    Button(L("Erase")) { c?.tool = .erase; c?.tip(L("Click items to delete them; Esc stops.")) }
                }.disabled(!model.active)
                Text(model.summary).font(.callout).foregroundStyle(.secondary)
            }
            if model.count > 0 {
                if model.kinds == [.text] {
                    Section(L("Text")) {
                        LabeledContent(L("Font"), value: model.font)
                        LabeledContent(L("Size"), value: String(format: "%.1f pt", model.size))
                        Button(L("Edit Text…")) {
                            if let s = c?.selection, let o = c?.selectedObjects.first { c?.editTextAsk(page: s.page, object: o) }
                        }.disabled(model.count != 1)
                    }
                }
                if model.kinds.contains(.image) {
                    Section(L("Picture")) {
                        if !model.pixels.isEmpty { Text(model.pixels).foregroundStyle(.secondary) }
                        HStack { Button(L("Replace…")) { c?.replaceImageAsk() }; Button(L("Save As…")) { c?.saveImageAsk() } }
                    }
                }
                Section(L("Look")) {
                    HStack {
                        ColorPicker(L("Fill"), selection: $model.fill)
                        Button(L("Apply")) { c?.setFill(model.hex(model.fill)) }
                    }
                    if model.kinds.contains(.path) {
                        HStack { ColorPicker(L("Line"), selection: $model.stroke); Button(L("Apply")) { c?.setStroke(model.hex(model.stroke)) } }
                        HStack {
                            TextField(L("Line width"), value: $model.lineWidth, format: .number).frame(width: 140)
                            Button(L("Apply")) { c?.setLineWidth(model.lineWidth) }
                        }
                    }
                    HStack {
                        Slider(value: $model.opacity, in: 0...1) { Text(L("Opacity")) }
                        Text(String(format: "%d %%", Int(model.opacity * 100))).monospacedDigit().frame(width: 44)
                        Button(L("Apply")) { c?.setOpacity(model.opacity) }
                    }
                }
                Section(L("Position and size (points)")) {
                    HStack { TextField("X", value: $model.x, format: .number); TextField("Y", value: $model.y, format: .number) }
                    HStack {
                        TextField(L("Width"), value: Binding(get: { model.width }, set: { v in
                            if model.keepRatio, model.width > 0 { model.height *= v / model.width }; model.width = v }), format: .number)
                        TextField(L("Height"), value: Binding(get: { model.height }, set: { v in
                            if model.keepRatio, model.height > 0 { model.width *= v / model.height }; model.height = v }), format: .number)
                    }
                    Toggle(L("Keep proportions"), isOn: $model.keepRatio)
                    HStack { TextField(L("Rotate by (degrees)"), value: $model.angle, format: .number); Button(L("Apply")) { model.applyPosition() } }
                }
                Section(L("Arrange")) {
                    HStack {
                        Button { c?.rotate(90) } label: { Image(systemName: "rotate.left") }.help(L("Rotate Left"))
                        Button { c?.rotate(-90) } label: { Image(systemName: "rotate.right") }.help(L("Rotate Right"))
                        Button { c?.flip(horizontal: true) } label: { Image(systemName: "arrow.left.and.right.righttriangle.left.righttriangle.right") }.help(L("Flip Horizontally"))
                        Button { c?.flip(horizontal: false) } label: { Image(systemName: "arrow.up.and.down.righttriangle.up.righttriangle.down") }.help(L("Flip Vertically"))
                        Button { c?.arrange(front: true) } label: { Image(systemName: "square.3.layers.3d.top.filled") }.help(L("Bring to Front"))
                        Button { c?.arrange(front: false) } label: { Image(systemName: "square.3.layers.3d.bottom.filled") }.help(L("Send to Back"))
                    }
                    if model.count >= 2 {
                        HStack {
                            Button { c?.align(.left) } label: { Image(systemName: "align.horizontal.left") }.help(L("Align Left"))
                            Button { c?.align(.centre) } label: { Image(systemName: "align.horizontal.center") }.help(L("Align Centres"))
                            Button { c?.align(.right) } label: { Image(systemName: "align.horizontal.right") }.help(L("Align Right"))
                            Button { c?.align(.top) } label: { Image(systemName: "align.vertical.top") }.help(L("Align Tops"))
                            Button { c?.align(.middle) } label: { Image(systemName: "align.vertical.center") }.help(L("Align Middles"))
                            Button { c?.align(.bottom) } label: { Image(systemName: "align.vertical.bottom") }.help(L("Align Bottoms"))
                        }
                    }
                    if model.count >= 3 {
                        HStack {
                            Button(L("Distribute Across")) { c?.distribute(horizontal: true) }
                            Button(L("Distribute Down")) { c?.distribute(horizontal: false) }
                        }
                    }
                }
                Section {
                    HStack {
                        Button(L("Duplicate to Pages…")) { c?.wc?.duplicateContentToPages(nil) }
                        Button(L("New Document")) { c?.newDocumentFromSelection() }
                    }
                    HStack {
                        Button(L("Move to Layer…")) { c?.wc?.moveContentToLayer(nil) }
                        Button(L("Lock")) { c?.lockSelection(true) }
                        Button(L("Unlock")) { c?.lockSelection(false) }
                    }
                    Button(L("Delete"), role: .destructive) { c?.deleteSelection() }
                }
            }
        }.formStyle(.grouped).frame(minWidth: 320)
    }
}

enum ContentPropertiesPanel {
    static var panels: [ObjectIdentifier: NSPanel] = [:]
    static func show(_ c: ContentEditController) {
        c.properties.reload()
        let key = ObjectIdentifier(c)
        if let p = panels[key] { if !AppModel.shared.isSelfTest { p.orderFront(nil) }; return }
        let p = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 340, height: 600), styleMask: [.titled, .closable, .resizable, .utilityWindow], backing: .buffered, defer: true)
        p.title = L("Content Properties")
        p.isFloatingPanel = true; p.hidesOnDeactivate = true; p.isReleasedWhenClosed = false
        p.contentMinSize = NSSize(width: 320, height: 300)
        p.contentView = NSHostingView(rootView: ContentPropertiesView(model: c.properties))
        p.setFrameAutosaveName("ContentProperties")
        if !AppModel.shared.isSelfTest { p.orderFront(nil) }
        panels[key] = p
    }
    static func close(_ c: ContentEditController) { panels.removeValue(forKey: ObjectIdentifier(c))?.close() }
}

/// Text for page content with its look: font, size, colours, letters, paragraphs, lists and, for new text, its
/// width (T-A8.106–T-A8.108).
struct TextEditDialogView: View {
    let title: String
    let fonts: [String]
    let allowWidth: Bool
    let close: () -> Void
    let done: (String, PageTextStyle, Bool, Double) -> Void
    @State var text: String
    @State var style: PageTextStyle
    let original: PageTextStyle
    @State private var colour = Color.black
    @State private var strokeColour = Color.black
    @State private var wrap = false
    @State private var width = 300.0
    @State private var error = ""
    @State private var more = false
    init(title: String, text: String, style: PageTextStyle, fonts: [String], allowWidth: Bool, close: @escaping () -> Void, done: @escaping (String, PageTextStyle, Bool, Double) -> Void) {
        self.title = title; self.fonts = fonts; self.allowWidth = allowWidth; self.close = close; self.done = done
        _text = State(initialValue: text); _style = State(initialValue: style); original = style
        _colour = State(initialValue: Color(hex: style.colour)); _strokeColour = State(initialValue: Color(hex: style.strokeColour))
    }
    var body: some View {
        DialogFrame(title: title, action: L("OK"), error: $error, close: close, run: run) {
            TextEditor(text: $text).font(.body).frame(minHeight: 110)
            Picker(L("Font"), selection: $style.font) { ForEach(fonts, id: \.self) { Text($0).tag($0) } }
            HStack {
                TextField(L("Size"), value: $style.size, format: .number).frame(width: 120)
                Text("pt")
                ColorPicker(L("Colour"), selection: $colour)
            }
            Picker(L("Alignment"), selection: $style.alignment) {
                Text(L("Left")).tag(PageTextStyle.Alignment.left); Text(L("Centre")).tag(PageTextStyle.Alignment.center)
                Text(L("Right")).tag(PageTextStyle.Alignment.right); Text(L("Justify")).tag(PageTextStyle.Alignment.justify)
            }.pickerStyle(.segmented)
            Stepper(String(format: L("Line spacing: %.2f"), style.lineHeight), value: $style.lineHeight, in: 0.8...3, step: 0.05)
            if allowWidth {
                HStack {
                    Picker(L("Width"), selection: $wrap) { Text(L("Grows with the text")).tag(false); Text(L("Wraps at")).tag(true) }.fixedSize()
                    if wrap { TextField("", value: $width, format: .number).frame(width: 70); Text("pt") }
                }
            }
            DisclosureGroup(L("More text options"), isExpanded: $more) {
                VStack(alignment: .leading, spacing: 6) {
                    Picker(L("Letters"), selection: $style.paint) {
                        Text(L("Filled")).tag(PageTextStyle.Paint.fill); Text(L("Outlined")).tag(PageTextStyle.Paint.stroke)
                        Text(L("Filled and outlined")).tag(PageTextStyle.Paint.fillAndStroke); Text(L("Invisible (searchable only)")).tag(PageTextStyle.Paint.invisible)
                    }
                    if style.paint == .stroke || style.paint == .fillAndStroke {
                        HStack {
                            ColorPicker(L("Outline"), selection: $strokeColour)
                            TextField(L("Width"), value: $style.strokeWidth, format: .number).frame(width: 60); Text("pt")
                        }
                    }
                    HStack {
                        Toggle(L("Underline"), isOn: $style.underline)
                        Toggle(L("Strikethrough"), isOn: $style.strikethrough)
                    }
                    HStack {
                        Text(L("Spacing")); TextField("", value: $style.characterSpacing, format: .number).frame(width: 55); Text("pt")
                        Text(L("Width")); TextField("", value: $style.horizontalScale, format: .number).frame(width: 55); Text("%")
                        Text(L("Raise")); TextField("", value: $style.rise, format: .number).frame(width: 55); Text("pt")
                    }
                    Slider(value: $style.opacity, in: 0.1...1) { Text(String(format: L("Opacity %d%%"), Int(style.opacity * 100))) }
                    Divider()
                    HStack {
                        Text(L("Indent left")); TextField("", value: $style.indentLeft, format: .number).frame(width: 50)
                        Text(L("right")); TextField("", value: $style.indentRight, format: .number).frame(width: 50)
                        Text(L("first line")); TextField("", value: $style.indentFirst, format: .number).frame(width: 50)
                    }
                    HStack {
                        Text(L("Space after paragraphs")); TextField("", value: $style.spaceAfter, format: .number).frame(width: 50); Text("pt")
                    }
                    Picker(L("List"), selection: $style.list) {
                        Text(L("None")).tag(PageTextStyle.List.none); Text("•").tag(PageTextStyle.List.bullet); Text("1. 2. 3.").tag(PageTextStyle.List.numbers)
                        Text("a) b) c)").tag(PageTextStyle.List.letters); Text("i. ii. iii.").tag(PageTextStyle.List.roman)
                    }
                    Toggle(L("Break long words with hyphens"), isOn: $style.hyphenate)
                }.padding(.top, 4)
            }
            Text(L("An empty text deletes it. Characters the font doesn’t have are drawn in another font, and you are told which.")).font(.caption).foregroundStyle(.secondary)
        }
    }
    func run() -> Bool {
        guard style.size > 0, style.size <= 1296 else { error = L("The size must be between 0 and 1296 points."); return false }
        guard style.horizontalScale >= 10, style.horizontalScale <= 1000 else { error = L("The width must be between 10 and 1000 %."); return false }
        style.colour = colour.hexString
        style.strokeColour = strokeColour.hexString
        done(text, style, style != original, allowWidth && wrap ? max(20, width) : 0)
        return true
    }
}

enum TextEditDialog {
    /// The self-test answers the dialog itself.
    static var lastTitle = ""
    static var selfTestAnswer: ((String, PageTextStyle) -> (String, PageTextStyle)?)?
    static var selfTestWidth = 0.0
    static func present(on window: NSWindow?, title: String, text: String, style: PageTextStyle, fonts: [String], allowWidth: Bool = false,
                        done: @escaping (String, PageTextStyle, Bool, Double) -> Void) {
        lastTitle = title
        if AppModel.shared.isSelfTest {
            if let (t, s) = selfTestAnswer?(text, style) { done(t, s, s != style, allowWidth ? selfTestWidth : 0) }
            return
        }
        DialogPresenter.present(on: window) { close in
            TextEditDialogView(title: title, text: text, style: style, fonts: fonts, allowWidth: allowWidth, close: close, done: done)
        }
    }
}
