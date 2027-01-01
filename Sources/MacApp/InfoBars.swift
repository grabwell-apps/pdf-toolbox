import AppKit
import PDFToolboxCore

/// One bar above the page area: an icon, a message, an optional button and a close button (T-A15.28).
final class InfoBarView: NSView {
    let kind: DocumentNotice.Kind
    private var onButton: (() -> Void)?

    init(_ notice: DocumentNotice, button: (String, () -> Void)?, onClose: @escaping (InfoBarView) -> Void) {
        kind = notice.kind
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        layer?.backgroundColor = NSColor.controlBackgroundColor.withAlphaComponent(0.96).cgColor
        layer?.cornerRadius = 8
        layer?.borderWidth = 1
        layer?.borderColor = NSColor.separatorColor.cgColor
        let icon = NSImageView(image: NSImage(systemSymbolName: Self.symbol(notice.kind), accessibilityDescription: nil) ?? NSImage())
        icon.contentTintColor = notice.kind == .restricted || notice.kind == .repaired ? .systemOrange : .secondaryLabelColor
        let label = NSTextField(wrappingLabelWithString: notice.text)
        label.font = .systemFont(ofSize: 12)
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let close = NSButton(image: NSImage(systemSymbolName: "xmark", accessibilityDescription: L("Close"))!, target: nil, action: nil)
        close.isBordered = false
        close.toolTip = L("Hide this message")
        var views: [NSView] = [icon, label]
        if let (title, act) = button {
            onButton = act
            let b = NSButton(title: title, target: self, action: #selector(buttonPressed))
            b.controlSize = .small; b.bezelStyle = .rounded
            views.append(b)
        }
        views.append(close)
        let stack = NSStackView(views: views)
        stack.orientation = .horizontal; stack.alignment = .centerY; stack.spacing = 8
        stack.edgeInsets = NSEdgeInsets(top: 6, left: 10, bottom: 6, right: 8)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([stack.topAnchor.constraint(equalTo: topAnchor), stack.bottomAnchor.constraint(equalTo: bottomAnchor),
                                     stack.leadingAnchor.constraint(equalTo: leadingAnchor), stack.trailingAnchor.constraint(equalTo: trailingAnchor)])
        closeAction = { [weak self] in if let s = self { onClose(s) } }
        close.target = self; close.action = #selector(closePressed)
        setAccessibilityElement(true); setAccessibilityRole(.group); setAccessibilityLabel(notice.text)
    }
    required init?(coder: NSCoder) { fatalError() }
    private var closeAction: (() -> Void)?
    @objc private func closePressed() { closeAction?() }
    @objc private func buttonPressed() { onButton?() }

    static func symbol(_ k: DocumentNotice.Kind) -> String {
        switch k {
        case .repaired: return "bandage"
        case .scanned: return "text.viewfinder"
        case .signed: return "signature"
        case .pdfa: return "archivebox"
        case .form, .xfa, .flatForm: return "list.bullet.rectangle"
        case .restricted: return "lock"
        case .scripts: return "curlybraces"
        case .redactions: return "rectangle.fill.badge.xmark"
        case .protectedView: return "shield.lefthalf.filled"
        }
    }
}

extension ViewerController {
    static let infoStackID = NSUserInterfaceItemIdentifier("infoBars")

    /// The stack that holds the bars, floating at the top of the page area (made when first needed).
    var infoStack: NSStackView {
        if let s = view.subviews.first(where: { $0.identifier == Self.infoStackID }) as? NSStackView { return s }
        let s = NSStackView()
        s.identifier = Self.infoStackID
        s.orientation = .vertical; s.alignment = .leading; s.spacing = 6
        s.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(s)
        NSLayoutConstraint.activate([
            s.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 8),
            s.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 12),
            s.trailingAnchor.constraint(lessThanOrEqualTo: view.trailingAnchor, constant: -12),
        ])
        return s
    }

    func setInfoBars(_ bars: [InfoBarView]) {
        let s = infoStack
        s.arrangedSubviews.forEach { $0.removeFromSuperview() }
        for b in bars {
            s.addArrangedSubview(b)
            b.widthAnchor.constraint(lessThanOrEqualToConstant: 640).isActive = true
        }
    }
    var infoBarKinds: [DocumentNotice.Kind] { infoStack.arrangedSubviews.compactMap { ($0 as? InfoBarView)?.kind } }
}

extension DocumentWindowController {
    /// Bars the user closed for this window, so a refresh doesn't bring them back.
    private static var dismissed: [ObjectIdentifier: Set<String>] = [:]

    func refreshNotices() {
        guard AppModel.shared.settings.settings.showDocumentNotices, let d = pdfDoc, let f = try? d.pdfFile() else { viewer.setInfoBars([]); return }
        var notices = DocumentNotice.notices(f)
        // The forms bar (T-A5.3) shows progress and the highlight switch.
        if let k = notices.firstIndex(where: { $0.kind == .form }) {
            if forms.settings.showFormBar { notices[k] = DocumentNotice(kind: .form, text: formBarText) } else { notices.remove(at: k) }
        }
        // A flat PDF that looks like a form (T-A5.63).
        checkLooksLikeForm()
        if !forms.hasFields, forms.settings.recognizeFields, forms.looksLikeForm == true, !notices.contains(where: { $0.kind == .xfa }) {
            notices.append(DocumentNotice(kind: .flatForm, text: L("This looks like a form, but its fields can’t be filled in yet. Click a blank to type there, or detect its fields.")))
        }
        // The signatures bar (T-A6.64): the result of the last check, by priority, with the pane's button.
        if signatures.checkedVersion != d.dataVersion, AppModel.shared.settings.settings.signatures.verifyOnOpen { signatures.validate() }
        if let k = notices.firstIndex(where: { $0.kind == .signed }) {
            if let t = signatures.barText { notices[k] = DocumentNotice(kind: .signed, text: t) }
        } else if signatures.signed.isEmpty, !signatures.unsignedFields.isEmpty, !d.protectedView {
            // Empty signature fields: offer to sign (T-A6.71).
            notices.append(DocumentNotice(kind: .signed, text: signatures.unsignedFields.count == 1 ? L("This document has a signature field to sign.")
                                          : String(format: L("This document has %d signature fields to sign."), signatures.unsignedFields.count)))
        }
        // A scan without text: offer to make it searchable (T-A4.23), unless turned off in Settings.
        if AppModel.shared.settings.settings.ocr.offerOnScans, !d.protectedView, let pdf = d.pdf,
           DocumentNotice.looksScanned(f, texts: (0..<min(10, pdf.pageCount)).map { pdf.page(at: $0)?.string ?? "" }) {
            notices.append(DocumentNotice(kind: .scanned, text: L("This document looks scanned. Make it searchable to find, select and copy its text.")))
        }
        // Marks not applied yet (T-A7.5): their content is still in the file.
        let marks = RedactionMarks.count(f)
        if marks > 0 {
            notices.append(DocumentNotice(kind: .redactions, text: marks == 1 ? L("This document has 1 redaction mark that isn’t applied yet; what is under it is still in the file.")
                                          : String(format: L("This document has %d redaction marks that aren’t applied yet; what is under them is still in the file."), marks)))
        }
        if d.protectedView {
            notices.insert(DocumentNotice(kind: .protectedView, text: L("Protected View: this file came from the internet, so editing is turned off.")), at: 0)
        }
        if d.wasRepaired, !notices.contains(where: { $0.kind == .repaired }) {
            notices.insert(DocumentNotice(kind: .repaired, text: L("This file was damaged and has been repaired. Save it to keep the repaired copy.")), at: 0)
        }
        let gone = Self.dismissed[ObjectIdentifier(self)] ?? []
        func key(_ n: DocumentNotice) -> String { n.kind == .form ? "form" : n.kind.rawValue + n.text }
        let bars = notices.filter { !gone.contains(key($0)) }.map { n -> InfoBarView in
            var button: (String, () -> Void)?
            switch n.kind {
            case .restricted: button = (L("Enter Permissions Password…"), { [weak self] in self?.enterPermissionsPassword(nil) })
            case .repaired: button = (L("Save…"), { [weak self] in self?.pdfDoc?.save(nil) })
            case .scripts: button = (L("Show Scripts"), { [weak self] in self?.showProperties(nil, tab: .scripts) })
            case .flatForm: button = (L("Detect Fields…"), { [weak self] in self?.detectFormFields(nil) })
            case .protectedView: button = (L("Enable Editing"), { [weak self] in self?.pdfDoc?.enableEditing() })
            case .pdfa where d.pdfaView: button = (L("Enable Editing"), { [weak self] in self?.pdfDoc?.enableEditing() })
            case .pdfa: button = (L("Check…"), { [weak self] in self?.checkStandards(nil) })
            case .signed where signatures.signed.isEmpty: button = (L("Sign…"), { [weak self] in self?.signWithCertificate(nil) })
            case .signed: button = (L("Signature Panel"), { [weak self] in self?.showSignaturesPane(nil) })
            case .scanned: button = (L("Make Searchable…"), { [weak self] in self?.makeSearchable(nil) })
            case .redactions: button = (L("Apply…"), { [weak self] in self?.applyRedactions(nil) })
            case .form: button = (forms.settings.highlightFields ? L("Hide Highlight") : L("Highlight Fields"), { [weak self] in self?.toggleFormHighlight(nil) })
            default: button = nil
            }
            return InfoBarView(n, button: button) { [weak self] bar in
                guard let self else { return }
                Self.dismissed[ObjectIdentifier(self), default: []].insert(key(n))
                bar.removeFromSuperview()
            }
        }
        viewer.setInfoBars(bars)
    }
}
