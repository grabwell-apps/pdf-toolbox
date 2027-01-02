import AppKit
import PDFKit
import PDFToolboxCore

/// One open PDF. Viewing in M1; edits arrive with later milestones (then undo, autosave and versions switch on).
final class PDFFileDocument: NSDocument {
    /// The document as shown. Each new copy (after any change) reports search results to the window again, or a
    /// search after a change never finished.
    private(set) var pdf: PDFDocument? {
        didSet { if pdf !== oldValue, let wc = windowControllers.first as? PDFDocumentDelegate { pdf?.delegate = wc } }
    }
    /// The file's bytes as read. Saving a document with no content edits writes these back unchanged: PDFKit's own
    /// writer drops the outline, signatures and incremental updates, and writes an unlocked file without its
    /// password, so it is used only once a later milestone has changed the content (then our own writer keeps them).
    private(set) var originalData: Data?
    /// Set by later milestones when the content changes. View rotation and reading themes never count.
    var hasContentEdits = false
    /// The bytes as they are now: page tools (M2) rewrite them with our own writer, which keeps the outline, labels,
    /// form fields and protection. Saving writes these.
    private(set) var currentData: Data?
    /// The password the document was opened with (kept in memory only, to reopen it after a page change).
    private(set) var password: String?
    /// The user has agreed to change this signed document (asked once per window).
    var signedChangeAccepted = false
    /// True when the file was damaged and is shown from a repaired copy.
    private(set) var wasRepaired = false
    /// Goes up by one every time the bytes change (comments, pages, properties), so caches know when to re-read.
    private(set) var dataVersion = 0
    private var marksCache: (version: Int, found: [FoundMark])?

    /// The page marks in the current bytes (kept until the bytes change; menus ask often).
    func foundMarks() -> [FoundMark] {
        if let c = marksCache, c.version == dataVersion { return c.found }
        let found = (try? pdfFile()).map(PageMarks.find) ?? []
        marksCache = (dataVersion, found)
        return found
    }
    /// The words of the last Make Searchable run (page → lines), kept for the review of doubtful words (memory only).
    var ocrLines: [Int: [OCRLine]] = [:]
    /// Called after the pages change, so the window can refresh its grid and sidebar.
    var onPagesChanged: (() -> Void)?
    var viewer: ViewerController? { (windowControllers.first as? DocumentWindowController)?.viewer }

    override class var autosavesInPlace: Bool { false }
    /// FDF and XFDF open the PDF they name and fill it in (ToolboxDocumentController.openFormData).
    override class var readableTypes: [String] { ["com.adobe.pdf", "com.adobe.fdf", "com.adobe.xfdf"] }
    override class var writableTypes: [String] { ["com.adobe.pdf"] }
    override class func isNativeType(_ type: String) -> Bool { true }

    override func read(from data: Data, ofType typeName: String) throws {
        if AppModel.shared.settings.settings.fipsMode, let lvl = (try? PDFFile(data: data))?.security?.level, !lvl.isFIPSApproved {
            throw NSError(domain: "app.grabwell.pdf", code: 2, userInfo: [
                NSLocalizedDescriptionKey: L("This file uses RC4 encryption, which FIPS mode doesn’t allow"),
                NSLocalizedRecoverySuggestionErrorKey: L("Turn off FIPS mode in Settings › Advanced to open it.")])
        }
        switch OpenCheck.check(data: data) {
        case .ok, .needsPassword:
            originalData = data
            currentData = data
            hasContentEdits = false
            wasRepaired = false
            if let doc = PDFDocument(data: data) {
                pdf = doc
            } else if let fixed = Repair.repaired(data, producer: AppInfo.producer), let doc = PDFDocument(data: fixed) {
                // Damaged: opened from a clean copy our reader made; saving writes that copy (T-A1.7).
                pdf = doc
                currentData = fixed
                hasContentEdits = true
                wasRepaired = true
            } else {
                throw Self.error(.damaged, name: displayName)
            }
        case let other:
            throw Self.error(other, name: fileURL?.lastPathComponent ?? displayName)
        }
    }

    /// Reads straight from a file (the self-test and tools use this without the document controller).
    func load(_ url: URL) throws {
        fileURL = url
        try read(from: url, ofType: "com.adobe.pdf")
    }

    /// Protected View (T-A12.39): a file from the internet opens with editing off until the user enables it.
    var protectedView = false
    /// PDF/A view mode (T-A1.87): a file claiming PDF/A opens read-only until editing is enabled.
    var pdfaView = false
    /// Redaction was applied since the file was opened or last saved under a new name: Save makes a new copy (T-A7.52).
    var appliedRedaction = false

    override func read(from url: URL, ofType typeName: String) throws {
        try read(from: Data(contentsOf: url), ofType: typeName)
        protectedView = AppModel.shared.settings.settings.protectedView && Self.isFromInternet(url)
        pdfaView = AppModel.shared.settings.settings.pdfaReadOnly
            && ((try? pdfFile()).map { DocumentNotice.notices($0).contains { $0.kind == .pdfa } } ?? false)
    }

    /// Downloaded files carry macOS's quarantine mark.
    static func isFromInternet(_ url: URL) -> Bool { getxattr(url.path, "com.apple.quarantine", nil, 0, 0, 0) >= 0 }

    /// Every change asks here first: in Protected View the user can enable editing, or nothing changes.
    func editingAllowed() -> Bool {
        if pdfaView && !protectedView {
            let r = AppModel.shared.gateway.alert(String(format: L("“%@” is a PDF/A document"), displayName),
                L("It is open read-only because it claims to conform to PDF/A (archive format). Changes may make it no longer conform."),
                buttons: [L("Enable Editing"), L("Cancel")], window: windowForSheet)
            guard r == 0 else { return false }
            enableEditing()
            return true
        }
        guard protectedView else { return true }
        let r = AppModel.shared.gateway.alert(String(format: L("“%@” is in Protected View"), displayName),
            L("It came from the internet, so editing is turned off. Enable editing only if you trust where it came from."),
            buttons: [L("Enable Editing"), L("Cancel")], window: windowForSheet)
        guard r == 0 else { return false }
        enableEditing()
        return true
    }

    func enableEditing() {
        protectedView = false
        pdfaView = false
        (windowControllers.first as? DocumentWindowController)?.refreshNotices()
    }

    static func error(_ r: OpenCheck.Result, name: String) -> NSError {
        let m = OpenCheck.message(r, name: name) ?? (L("The file can’t be opened"), "")
        return NSError(domain: "app.grabwell.pdf", code: 1, userInfo: [NSLocalizedDescriptionKey: m.title,
                                                                       NSLocalizedRecoverySuggestionErrorKey: m.detail])
    }

    override func data(ofType typeName: String) throws -> Data {
        if !hasContentEdits, let original = originalData { return reducedForSaving(original) }
        if let d = currentData, d != originalData { return reducedForSaving(d) }
        var out: Data?
        // View rotation (View > Rotate) is never written to the file.
        if let v = viewer { v.undoViewRotationForSaving { out = pdf?.dataRepresentation() } } else { out = pdf?.dataRepresentation() }
        guard let d = out else { throw Self.error(.damaged, name: displayName) }
        return reducedForSaving(d)
    }

    /// With "always reduce large files" turned on (T-A3.59), a large file is saved reduced, with the last Reduce File
    /// Size settings. Signed files, files whose permissions forbid changes, and results that aren't smaller are saved
    /// as they are.
    func reducedForSaving(_ d: Data) -> Data {
        let s = AppModel.shared.settings.settings.compress
        guard let mb = s.reduceOnSaveAboveMB, Double(d.count) > mb * 1_000_000, let f = try? PDFFile(data: d) else { return d }
        if f.needsPassword, let pw = password { f.authenticate(password: pw) }
        guard !PDFOptimizer.isSigned(f), let r = try? PDFOptimizer.optimize(f, data: d, options: s.effectiveOptions, producer: AppInfo.producer, name: displayName),
              r.data.count < d.count else { return d }
        lastSaveReduction = (d.count, r.data.count)
        return r.data
    }

    /// Sizes before and after the last save that reduced the file (for the self-test and the status line).
    var lastSaveReduction: (Int, Int)?

    override func makeWindowControllers() {
        let wc = DocumentWindowController(document: self)
        addWindowController(wc)
    }

    var needsPassword: Bool { pdf?.isLocked ?? false }

    /// Unlocks with the password the user typed. There is no other way in: a PDF that needs a password is never
    /// opened without it.
    func unlock(_ password: String) -> Bool {
        guard pdf?.unlock(withPassword: password) == true else { return false }
        self.password = password
        AppModel.shared.rememberPassword(password)
        return true
    }

    /// Tries the passwords typed for other files in this session (kept in memory only, T-A12.11).
    func unlockWithSessionPasswords() -> Bool {
        guard AppModel.shared.settings.settings.trySessionPasswords else { return false }
        for pw in AppModel.shared.sessionPasswords where unlock(pw) { return true }
        return false
    }

    // MARK: page changes (M2)

    /// The current bytes read with our PDF reader, opened with the document's password.
    func pdfFile() throws -> PDFFile {
        guard let d = currentData else { throw PageToolError.noPages }
        let f = try PDFFile(data: d)
        if f.needsPassword, let pw = password { f.authenticate(password: pw) }
        return f
    }

    /// Runs a page change on the current bytes. When the file's permissions don't allow it, asks for the owner
    /// password (and only goes ahead when it is right). Errors are shown to the user; returns false then.
    @discardableResult
    func changePages(_ actionName: String, goTo page: Int? = nil, needs: ((PDFSecurity) -> Bool)? = nil, why: String? = nil,
                     _ change: (PDFFile) throws -> Data) -> Bool {
        guard editingAllowed() else { return false }
        do {
            let f = try pdfFile()
            if let sec = f.security, !sec.canAssemble || !(needs?(sec) ?? true) {
                let reason = !sec.canAssemble ? L("doesn’t allow changing its pages") : (why ?? L("doesn’t allow changing the document"))
                guard askOwnerPassword(f, reason: reason) else { return false }
            }
            guard signedChangeAllowed(f) else { return false }
            let data = try change(f)
            replaceData(data, actionName: actionName, goTo: page)
            return true
        } catch {
            AppModel.shared.gateway.alert(String(format: L("“%@” couldn’t be changed"), displayName), "\(error)",
                                          buttons: [L("OK")], style: .warning, suppressionID: nil, window: windowForSheet)
            return false
        }
    }

    /// A signed file changed and saved again no longer matches its signatures (T-A10.43): say so once per window,
    /// before the first change, and only go ahead when the user agrees.
    func signedChangeAllowed(_ f: PDFFile) -> Bool {
        guard !signedChangeAccepted, !SignatureValidator.signatureValues(f).isEmpty else { return true }
        let r = AppModel.shared.gateway.alert(String(format: L("“%@” is signed"), displayName),
                                              L("Changing a signed document makes its signatures invalid: they will show that the document was changed after signing. To keep the signed original, save the changed document as a copy."),
                                              buttons: [L("Change Anyway"), L("Cancel")], style: .warning, suppressionID: nil, window: windowForSheet)
        guard r == 0 else { return false }
        signedChangeAccepted = true
        return true
    }

    // MARK: redaction and saving (T-A7.5, T-A7.52)

    var windowController: DocumentWindowController? { windowControllers.first as? DocumentWindowController }

    override func save(_ sender: Any?) {
        guard confirmUnappliedRedactions() else { return }
        if fileURL != nil, windowController?.redactedSaveName != nil { super.saveAs(sender); return }
        super.save(sender)
    }

    override func saveAs(_ sender: Any?) {
        guard confirmUnappliedRedactions() else { return }
        super.saveAs(sender)
    }

    override func prepareSavePanel(_ savePanel: NSSavePanel) -> Bool {
        if let name = windowController?.redactedSaveName { savePanel.nameFieldStringValue = name }
        return super.prepareSavePanel(savePanel)
    }

    override func save(to url: URL, ofType typeName: String, for saveOperation: NSDocument.SaveOperationType,
                       completionHandler: @escaping (Error?) -> Void) {
        let redacted = appliedRedaction
        super.save(to: url, ofType: typeName, for: saveOperation) { [weak self] error in
            if error == nil, redacted, saveOperation == .saveAsOperation { self?.appliedRedaction = false }
            completionHandler(error)
        }
    }

    /// Marks not applied yet keep their content in the file: offer to apply them first.
    func confirmUnappliedRedactions() -> Bool {
        guard AppModel.shared.settings.settings.redaction.warnUnapplied, let f = try? pdfFile() else { return true }
        let n = RedactionMarks.count(f)
        guard n > 0 else { return true }
        let r = AppModel.shared.gateway.alert(
            n == 1 ? L("This document has a redaction mark that isn’t applied") : String(format: L("This document has %d redaction marks that aren’t applied"), n),
            L("What is under the marks is still in the file. Apply them before saving to remove it for good."),
            buttons: [L("Apply & Save"), L("Save"), L("Cancel")], style: .warning, suppressionID: nil, window: windowForSheet)
        switch r {
        case 0: return windowController?.applyMarks(nil, ask: false, sanitize: false) ?? false
        case 1: return true
        default: return false
        }
    }

    /// Asks for the owner password of a protected file. Only the right owner password goes ahead.
    func askOwnerPassword(_ f: PDFFile, reason: String) -> Bool {
        var detail = String(format: L("“%@” %@. Type the owner password to go ahead."), displayName, reason)
        for _ in 0..<3 {
            guard let pw = AppModel.shared.gateway.ask(L("Owner Password Required"), detail, placeholder: L("Owner password"), secure: true,
                                                       initial: "", okTitle: L("Continue")) else { return false }
            if f.authenticate(password: pw), f.security?.isOwner == true {
                password = pw
                // PDFKit lifts its own restrictions (printing, copying) with the owner password too.
                pdf?.unlock(withPassword: pw)
                onPagesChanged?()
                return true
            }
            detail = L("That isn’t the owner password. Try again.")
        }
        return false
    }

    /// Takes a signed file as this document's saved state (T-A6.58): the bytes exactly as signed, no undo back past
    /// the signing, and the window showing the file at `url`.
    func adoptSigned(_ data: Data, at url: URL) {
        fileURL = url
        originalData = data
        currentData = data
        signedChangeAccepted = false
        hasContentEdits = false
        dataVersion += 1
        if let attrs = try? FileManager.default.attributesOfItem(atPath: url.path) { fileModificationDate = attrs[.modificationDate] as? Date }
        guard let doc = PDFDocument(data: data) else { return }
        if doc.isLocked, let pw = password { doc.unlock(withPassword: pw) }
        pdf = doc
        viewer?.replaceKeepingView(doc)
        undoManager?.removeAllActions()
        updateChangeCount(.changeCleared)
        onPagesChanged?()
    }

    /// Puts new bytes in place, with undo.
    func replaceData(_ data: Data, actionName: String, goTo page: Int? = nil, newPassword: String? = nil, keepView: Bool = false) {
        guard let old = currentData else { return }
        let oldPassword = password
        let keepPage = viewer?.currentPageIndex ?? 0
        // Each change is one undo step, also when no event loop closes the group (scripts, the self-test).
        let explicit = undoManager.map { !$0.groupsByEvent && !$0.isUndoing && !$0.isRedoing } ?? false
        if explicit { undoManager?.beginUndoGrouping() }
        undoManager?.registerUndo(withTarget: self) { doc in doc.replaceData(old, actionName: actionName, goTo: keepPage, newPassword: oldPassword ?? "", keepView: keepView) }
        undoManager?.setActionName(actionName)
        if explicit { undoManager?.endUndoGrouping() }
        currentData = data
        dataVersion += 1
        hasContentEdits = data != originalData
        if let p = newPassword { password = p.isEmpty ? nil : p }
        guard let doc = PDFDocument(data: data) else { return }
        if doc.isLocked, let pw = password { doc.unlock(withPassword: pw) }
        pdf = doc
        if keepView, page == nil { viewer?.replaceKeepingView(doc) } else { viewer?.replace(doc, page: page ?? keepPage) }
        onPagesChanged?()
    }

    // MARK: comments (M4)

    /// Saves comment changes into the bytes (an incremental update, one undo step). A file whose permissions don't
    /// allow commenting asks for the owner password first (T-A8.9). Returns false when refused or failed.
    @discardableResult
    func changeComments(_ actionName: String, _ ch: AnnotationWriter.Changes) -> Bool {
        guard !ch.isEmpty else { return true }
        return changeCommentData(actionName, needs: { $0.canAnnotate }, why: L("doesn’t allow adding or changing comments")) { f in
            try AnnotationWriter.apply(ch, to: f, name: self.displayName, producer: AppInfo.producer)
        }
    }

    /// Runs a comment change that makes new bytes (flatten, remove all, import). nil from `make` = nothing to do.
    @discardableResult
    func changeCommentData(_ actionName: String, needs: (PDFSecurity) -> Bool, why: String, _ make: (PDFFile) throws -> Data?) -> Bool {
        guard editingAllowed() else { return false }
        do {
            let f = try pdfFile()
            if let sec = f.security, !sec.isOwner, !needs(sec) {
                guard askOwnerPassword(f, reason: why) else { return false }
            }
            guard let data = try make(f) else { return false }
            replaceData(data, actionName: actionName, keepView: true)
            return true
        } catch {
            AppModel.shared.gateway.alert(String(format: L("“%@” couldn’t be changed"), displayName), errorText(error),
                                          buttons: [L("OK")], style: .warning, suppressionID: nil, window: windowForSheet)
            return false
        }
    }

    // MARK: forms (M5)

    /// Saves form changes (values, fields, tab and calculation order) as an incremental update, one undo step.
    /// Filling needs the "fill in forms" permission; changing fields needs "change" and "comment"; without them the
    /// owner password is asked for (T-A5.8). Returns false when refused or failed.
    @discardableResult
    func changeForm(_ actionName: String, _ ch: FormWriter.Changes) -> Bool {
        guard !ch.isEmpty else { return true }
        let design = !ch.upserts.isEmpty || !ch.deletions.isEmpty || ch.calculationOrder != nil || !ch.tabOrder.isEmpty
        return changeCommentData(actionName, needs: { design ? ($0.canAnnotate && $0.canModify) : $0.canFillForms },
                                 why: design ? L("doesn’t allow changing form fields") : L("doesn’t allow filling in forms")) { f in
            try FormWriter.apply(ch, to: f, name: self.displayName, producer: AppInfo.producer)
        }
    }

    // MARK: document-level changes (M3)

    /// Runs a change to the document's properties, protection or scripts. `owner` = needs the permissions
    /// password; otherwise "change the document" permission is enough. Returns false when refused or failed.
    @discardableResult
    func changeDocument(_ actionName: String, owner: Bool = false, newPassword: String? = nil, _ change: (PDFFile) throws -> Data) -> Bool {
        guard editingAllowed() else { return false }
        do {
            let f = try pdfFile()
            if let sec = f.security, !sec.isOwner, owner || !sec.canModify {
                let why = owner ? L("is protected: changing its protection needs the permissions password")
                                : L("doesn’t allow changing the document")
                guard askOwnerPassword(f, reason: why) else { return false }
            }
            let data = try change(f)
            replaceData(data, actionName: actionName, newPassword: newPassword)
            return true
        } catch {
            AppModel.shared.gateway.alert(String(format: L("“%@” couldn’t be changed"), displayName), errorText(error),
                                          buttons: [L("OK")], style: .warning, suppressionID: nil, window: windowForSheet)
            return false
        }
    }

    /// Checks a permission before an action (printing, copying…); asks for the permissions password when it is
    /// missing. Only the right password lifts it (T-A1.70, T-A12.14).
    func allow(_ what: String, _ allowed: (PDFSecurity) -> Bool) -> Bool {
        guard let f = try? pdfFile(), let sec = f.security, !allowed(sec), !sec.isOwner else { return true }
        return askOwnerPassword(f, reason: String(format: L("doesn’t allow %@"), what))
    }

    // MARK: printing (permission-checked)

    override func printDocument(_ sender: Any?) {
        guard allow(L("printing"), { $0.canPrint }) else { return }
        super.printDocument(sender)
    }

    override func printOperation(withSettings printSettings: [NSPrintInfo.AttributeKey: Any]) throws -> NSPrintOperation {
        guard let doc = printableDocument(), let op = doc.printOperation(for: printInfo, scalingMode: .pageScaleToFit, autoRotate: true) else {
            throw Self.error(.damaged, name: displayName)
        }
        op.printInfo.dictionary().addEntries(from: printSettings)
        // The job's name (print queues, Save as PDF, our own Print Assistant) is the document's, not "unnamed document".
        op.jobTitle = displayName
        return op
    }

    /// The document as it prints: with every comment, with none, or with stamps only (Settings › Commenting,
    /// T-A8.270). Form fields and links always stay.
    func printableDocument() -> PDFDocument? {
        let mode = AppModel.shared.settings.settings.printComments
        guard mode != "all", let data = currentData, let copy = PDFDocument(data: data) else { return pdf }
        if copy.isLocked, let pw = password { copy.unlock(withPassword: pw) }
        let keep: Set<String> = mode == "stamps" ? ["Widget", "Link", "Stamp"] : ["Widget", "Link"]
        for i in 0..<copy.pageCount {
            guard let p = copy.page(at: i) else { continue }
            for a in p.annotations where !keep.contains(a.type ?? "") { p.removeAnnotation(a) }
        }
        return copy
    }

    override func close() {
        if let url = fileURL, let v = viewer {
            AppModel.shared.library.closed(url, page: v.currentPageIndex, zoom: v.zoomMode.rawValue, scale: Double(v.pdfView.scaleFactor), layout: v.layout.rawValue)
        }
        super.close()
    }
}
