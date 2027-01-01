import AppKit
import PDFKit
import PDFToolboxCore

/// View › Text View (T-A1.113) with reflowed reading (T-A1.112): the whole document as plain text in a window of its
/// own, page by page. Reflow joins the lines of each paragraph so the text wraps to the window's width; the font,
/// its size, and dark or light paper can be changed; the text can be selected, copied or saved.
final class TextViewWindow: NSWindowController, NSWindowDelegate {
    weak var pdf: PDFDocument?
    let textView = NSTextView()
    let reflowBox = NSButton(checkboxWithTitle: L("Reflow paragraphs"), target: nil, action: nil)
    let darkBox = NSButton(checkboxWithTitle: L("Dark paper"), target: nil, action: nil)
    let sizeStepper = NSStepper()
    let sizeLabel = NSTextField(labelWithString: "")
    var fontSize: CGFloat = 15 { didSet { sizeLabel.stringValue = String(format: L("%d pt"), Int(fontSize)); render() } }

    init(document: PDFDocument, title: String) {
        self.pdf = document
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 640, height: 720), styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: false)
        w.title = String(format: L("%@ — Text"), title)
        w.minSize = NSSize(width: 420, height: 300)
        w.isReleasedWhenClosed = false
        super.init(window: w)
        w.delegate = self
        reflowBox.state = .on
        reflowBox.target = self; reflowBox.action = #selector(changed)
        darkBox.target = self; darkBox.action = #selector(changed)
        sizeStepper.minValue = 9; sizeStepper.maxValue = 40; sizeStepper.increment = 1; sizeStepper.doubleValue = 15
        sizeStepper.target = self; sizeStepper.action = #selector(sizeChanged)
        let save = NSButton(title: L("Save as Text…"), target: self, action: #selector(saveText))
        let refresh = NSButton(title: L("Refresh"), target: self, action: #selector(changed))
        let bar = NSStackView(views: [reflowBox, darkBox, sizeLabel, sizeStepper, NSView(), refresh, save])
        bar.edgeInsets = NSEdgeInsets(top: 8, left: 12, bottom: 8, right: 12)
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.documentView = textView
        textView.isEditable = false; textView.isSelectable = true
        textView.usesFontPanel = true
        textView.textContainerInset = NSSize(width: 24, height: 20)
        textView.autoresizingMask = [.width]
        textView.isVerticallyResizable = true
        textView.textContainer?.widthTracksTextView = true
        textView.setAccessibilityLabel(L("Document text"))
        let stack = NSStackView(views: [bar, scroll])
        stack.orientation = .vertical; stack.spacing = 0
        stack.setHuggingPriority(.defaultHigh, for: .vertical)
        w.contentView = stack
        fontSize = 15
        w.center()
    }
    required init?(coder: NSCoder) { fatalError() }

    @objc func changed() { render() }
    @objc func sizeChanged() { fontSize = CGFloat(sizeStepper.doubleValue) }

    /// The text shown: one heading per page, then the page's text (reflowed or with its own line breaks).
    var plainText: String {
        guard let d = pdf else { return "" }
        var parts: [String] = []
        for i in 0..<d.pageCount {
            let raw = d.page(at: i)?.string ?? ""
            let body = reflowBox.state == .on ? TextReflow.reflow(raw) : raw
            parts.append(String(format: L("— Page %@ —"), d.page(at: i)?.label ?? "\(i + 1)") + "\n\n" + (body.isEmpty ? L("(no text on this page)") : body))
        }
        return parts.joined(separator: "\n\n")
    }

    func render() {
        let dark = darkBox.state == .on
        let fg = dark ? NSColor(white: 0.9, alpha: 1) : NSColor(white: 0.1, alpha: 1)
        textView.backgroundColor = dark ? NSColor(white: 0.12, alpha: 1) : NSColor(white: 0.99, alpha: 1)
        let p = NSMutableParagraphStyle(); p.lineSpacing = fontSize * 0.3
        let font = NSFont(name: "Georgia", size: fontSize) ?? .systemFont(ofSize: fontSize)
        textView.textStorage?.setAttributedString(NSAttributedString(string: plainText, attributes: [.font: font, .foregroundColor: fg, .paragraphStyle: p]))
    }

    @objc func saveText() {
        guard let u = AppModel.shared.gateway.saveLocation(suggestedName: L("Text.txt"), types: [.plainText]) else { return }
        try? plainText.write(to: u, atomically: true, encoding: .utf8)
    }
}
