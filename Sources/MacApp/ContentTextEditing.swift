import AppKit
import PDFKit
import PDFToolboxCore

/// Editing page text right on the page (M20; T-A8.104, T-A8.105, T-A8.109): a text box over the paragraph or line,
/// with spelling and grammar checked as you type; ⌘Return or a click elsewhere keeps the change, Esc drops it.
final class InlineTextView: NSTextView {
    var onCommit: (() -> Void)?
    var onCancel: (() -> Void)?
    /// One line: Return keeps the change instead of starting a new line.
    var singleLine = false
    override func keyDown(with e: NSEvent) {
        if e.keyCode == 36 || e.keyCode == 76, e.modifierFlags.contains(.command) || singleLine { onCommit?(); return }
        if e.keyCode == 53 { onCancel?(); return }
        super.keyDown(with: e)
    }
}

extension ContentEditController {
    struct InlineEdit {
        let page: Int
        let object: PageObject
        let line: Int?
        let view: InlineTextView
        let original: String
        let token: NSObjectProtocol?
    }

    var settings: ContentTextSettings { AppModel.shared.settings.settings.contentText }

    /// A double-click on text: a paragraph or one line, as the setting says (⌥ picks the other), in place or in the
    /// dialog.
    func editTextOnDoubleClick(page: Int, object o: PageObject, at p: CGPoint, option: Bool) {
        let wantsLine = settings.lines != option
        let line = wantsLine ? o.lines.firstIndex { l in l.contains { o.runs[$0].bounds.insetBy(dx: -1, dy: -1).contains(p) } } : nil
        if settings.inPlace { startInlineEdit(page: page, object: o, line: line); return }
        if let line { editLineAsk(page: page, object: o, line: line) } else { editTextAsk(page: page, object: o) }
    }

    /// Puts an editing box over the text (T-A8.104).
    @discardableResult
    func startInlineEdit(page: Int, object o: PageObject, line: Int?) -> InlineTextView? {
        commitInline()
        guard !isLocked(page, o) else { tip(L("Locked. Choose Unlock to change it.")); return nil }
        guard let pv = pdfView, let pdfPage = pv.document?.page(at: page), let docView = pv.documentView else { return nil }
        let text = line.map { o.lineText(o.lines[$0]) } ?? o.text
        let area = line.map { l in o.lines[l].map { o.runs[$0].bounds }.reduce(CGRect.null) { $0.union($1) } } ?? o.bounds
        let inView = pv.convert(area.insetBy(dx: -3, dy: -3), from: pdfPage)
        // Inside the page's overlay when there is one, so the box sits above the page and its selection handles
        // (in the document view the page's text showed through and the handles were drawn over the box).
        let host: NSView = wc?.comments.overlays[ObjectIdentifier(pdfPage)]?.view ?? docView
        var frame = host.convert(inView, from: pv)
        // Host units per page point: the document view is already zoomed, so the zoom must not be applied twice.
        let perPoint = inView.width > 0 ? frame.width / inView.width * pv.scaleFactor : 1
        frame.size.width = max(frame.width + 40 * perPoint, 80)
        let tv = InlineTextView(frame: frame)
        let size = max(4, CGFloat(o.fontSize) * perPoint)
        tv.font = NSFont(name: o.fontName, size: size) ?? EditFont.available().first { $0.name == o.fontName }.flatMap { NSFont(name: $0.name, size: size) } ?? .systemFont(ofSize: size)
        tv.textColor = NSColor(hex: o.fill ?? "000000") ?? .black
        tv.string = text
        if line == nil, o.lines.count >= 2 {
            // The page's own line spacing, so the lines in the box sit where they are on the page.
            let para = NSMutableParagraphStyle()
            para.minimumLineHeight = CGFloat(style(of: o).lineHeight) * size
            para.maximumLineHeight = para.minimumLineHeight
            tv.defaultParagraphStyle = para
            tv.textStorage?.addAttribute(.paragraphStyle, value: para, range: NSRange(location: 0, length: (text as NSString).length))
            tv.typingAttributes[.paragraphStyle] = para
        }
        tv.isRichText = false
        tv.allowsUndo = true
        tv.isContinuousSpellCheckingEnabled = true
        tv.isGrammarCheckingEnabled = true
        tv.isAutomaticSpellingCorrectionEnabled = false
        tv.drawsBackground = true
        tv.backgroundColor = .textBackgroundColor
        tv.wantsLayer = true
        tv.layer?.borderColor = NSColor.controlAccentColor.cgColor
        tv.layer?.borderWidth = 1.5
        tv.textContainerInset = NSSize(width: 1, height: 1)
        tv.isVerticallyResizable = true
        tv.isHorizontallyResizable = false
        tv.textContainer?.widthTracksTextView = true
        tv.minSize = frame.size
        tv.maxSize = NSSize(width: frame.width, height: 10_000)
        tv.singleLine = line != nil
        tv.setAccessibilityLabel(L("Page text"))
        tv.onCommit = { [weak self] in self?.commitInline() }
        tv.onCancel = { [weak self] in self?.cancelInline() }
        host.addSubview(tv)
        tv.window?.makeFirstResponder(tv)
        tv.selectAll(nil)
        // Zooming moves the page under the box: what was typed is kept first.
        let token = NotificationCenter.default.addObserver(forName: .PDFViewScaleChanged, object: pv, queue: .main) { [weak self] _ in self?.commitInline() }
        inline = InlineEdit(page: page, object: o, line: line, view: tv, original: text, token: token)
        selection = (page, [o.id])
        tip(line == nil ? L("Type the new text. ⌘Return or a click elsewhere keeps it; Esc drops it. Spelling is checked as you type.")
                        : L("Type the new line. Return keeps it; Esc drops it."))
        return tv
    }

    /// Writes the box's text into the page (one undo step) and closes it.
    func commitInline() {
        guard let e = inline else { return }
        inline = nil
        e.token.map(NotificationCenter.default.removeObserver)
        closeBox(e.view)
        let text = e.view.string
        guard text != e.original else { return }
        if let l = e.line { replaceLine(page: e.page, object: e.object, line: l, text: text) }
        else { replaceText(page: e.page, object: e.object, text: text, style: nil) }
    }

    func cancelInline() {
        guard let e = inline else { return }
        inline = nil
        e.token.map(NotificationCenter.default.removeObserver)
        closeBox(e.view)
        tip(L("Nothing was changed."))
    }

    /// Takes the box away and redraws what was under it, so no picture of it stays on the page.
    private func closeBox(_ v: NSView) {
        let host = v.superview, area = v.frame
        v.removeFromSuperview()
        host?.setNeedsDisplay(area.insetBy(dx: -4, dy: -4))
        pdfView?.documentView?.needsDisplay = true
    }

    // MARK: text styles (T-A8.109)

    /// The look of a text object as a style.
    func style(of o: PageObject) -> PageTextStyle {
        var s = PageTextStyle(font: o.fontName, size: o.fontSize, colour: o.fill ?? "000000")
        if o.lines.count >= 2 {
            let a = o.runs[o.lines[0][0]].origin.y, b = o.runs[o.lines[1][0]].origin.y
            s.lineHeight = max(0.8, Double(a - b) / max(1, o.fontSize))
        }
        return s
    }

    func copyStyle() {
        guard let o = selectedObjects.first(where: { $0.kind == .text }) else { tip(L("Select some text first.")); return }
        copiedStyle = style(of: o)
        tip(String(format: L("Copied: %@ %g pt."), o.fontName, o.fontSize))
    }

    /// The copied (or default) letters on every selected text block; its paragraphs keep their own layout.
    func applyStyle(_ s: PageTextStyle, name: String) {
        guard let sel = selection else { return }
        let texts = selectedObjects.filter { $0.kind == .text }
        guard !texts.isEmpty else { tip(L("Select some text first.")); return }
        let edits: [PageEdit] = texts.map { .text(object: $0.id, $0.text, s.lettersOnly(keeping: style(of: $0))) }
        apply(name, page: sel.page, edits, reselect: texts.map { (.text, $0.bounds) })
    }

    func applyCopiedStyle() {
        guard let s = copiedStyle else { tip(L("Copy a text style first.")); return }
        applyStyle(s, name: L("Apply Text Style"))
    }

    func applyDefaultStyle() { applyStyle(textStyle, name: L("Apply Default Style")) }

    /// New text starts with the selected text's look (or the copied one).
    func makeDefaultStyle() {
        let s = selectedObjects.first(where: { $0.kind == .text }).map(style(of:)) ?? copiedStyle ?? textStyle
        textStyle = s
        AppModel.shared.settings.update { $0.contentText.defaultStyle = s }
        tip(String(format: L("New text will be %@ %g pt."), s.font, s.size))
    }

    func clearDefaultStyle() {
        textStyle = PageTextStyle()
        AppModel.shared.settings.update { $0.contentText.defaultStyle = PageTextStyle() }
        tip(L("New text is back to the standard look."))
    }
}

extension DocumentWindowController {
    @objc func editSelectedTextInDialog(_ s: Any?) {
        guard content.active, let sel = content.selection, let o = content.selectedObjects.first(where: { $0.kind == .text }) else { return }
        content.commitInline()
        content.editTextAsk(page: sel.page, object: o)
    }
    @objc func copyTextStyle(_ s: Any?) { content.copyStyle() }
    @objc func applyTextStyle(_ s: Any?) { content.applyCopiedStyle() }
    @objc func applyDefaultTextStyle(_ s: Any?) { content.applyDefaultStyle() }
    @objc func makeDefaultTextStyle(_ s: Any?) { content.makeDefaultStyle() }
    @objc func clearDefaultTextStyle(_ s: Any?) { content.clearDefaultStyle() }
    @objc func toggleEditTextInPlace(_ s: Any?) { AppModel.shared.settings.update { $0.contentText.inPlace.toggle() } }
    @objc func toggleEditLines(_ s: Any?) { AppModel.shared.settings.update { $0.contentText.lines.toggle() } }
}
