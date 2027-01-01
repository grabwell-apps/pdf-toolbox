import AppKit
import PDFKit
import UniformTypeIdentifiers
import UserNotifications
import PDFToolboxCore

/// Everything the app hands to the system goes through here: opening links and files in other apps, showing files in
/// Finder, alerts and questions. The self-test swaps in a recorder, so a test never opens a browser or Finder, never
/// shows a modal alert and never waits for a person.
class SystemGateway: OfficeHost {
    // MARK: Office apps: AppleScript to installed apps, LibreOffice as a program. Never used by the self-test.
    func installedApp(_ bundleID: String) -> URL? { NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) }
    func runAppleScript(_ source: String) -> (errorNumber: Int, message: String) {
        var info: NSDictionary?
        guard let script = NSAppleScript(source: source) else { return (-2740, L("The script couldn't be prepared.")) }
        _ = script.executeAndReturnError(&info)
        guard let info else { return (0, "") }
        return ((info[NSAppleScript.errorNumber] as? Int) ?? -1, (info[NSAppleScript.errorMessage] as? String) ?? "")
    }
    func runProcess(_ program: URL, _ arguments: [String], timeout: TimeInterval) -> (status: Int32, output: String) {
        let p = Process()
        p.executableURL = program
        p.arguments = arguments
        let pipe = Pipe()
        p.standardOutput = pipe; p.standardError = pipe
        do { try p.run() } catch { return (-1, error.localizedDescription) }
        let deadline = Date().addingTimeInterval(timeout)
        while p.isRunning, Date() < deadline { Thread.sleep(forTimeInterval: 0.2) }
        if p.isRunning { p.terminate(); p.waitUntilExit(); return (-15, L("Timed out.")) }
        let out = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        return (p.terminationStatus, out)
    }
    /// System Settings at Privacy & Security > Automation.
    func openAutomationSettings() { open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation")!) }

    func open(_ url: URL) { NSWorkspace.shared.open(url) }
    /// Moves a file to the Trash (batch runs that clear originals away).
    func trash(_ url: URL) throws { try FileManager.default.trashItem(at: url, resultingItemURL: nil) }
    /// A notice in Notification Centre when unattended work finishes (T-A14.57); asks for permission the first time.
    func notify(_ title: String, _ body: String) {
        guard Bundle.main.bundleIdentifier != nil else { return }
        let c = UNUserNotificationCenter.current()
        c.requestAuthorization(options: [.alert, .sound]) { ok, _ in
            guard ok else { return }
            let n = UNMutableNotificationContent(); n.title = title; n.body = body
            c.add(UNNotificationRequest(identifier: UUID().uuidString, content: n, trigger: nil))
        }
    }
    func reveal(_ urls: [URL]) { NSWorkspace.shared.activateFileViewerSelecting(urls) }
    func openWithDefaultApp(_ url: URL) { NSWorkspace.shared.open(url) }
    /// Opens a file in a chosen app (File > Open With).
    func open(_ file: URL, withApp app: URL) {
        NSWorkspace.shared.open([file], withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration())
    }
    /// The app macOS uses for PDFs, and making this app that default (macOS asks the user to confirm).
    func defaultPDFApp() -> URL? { NSWorkspace.shared.urlForApplication(toOpen: .pdf) }
    func makeDefaultPDFApp(_ done: @escaping (Bool) -> Void) {
        NSWorkspace.shared.setDefaultApplication(at: Bundle.main.bundleURL, toOpen: .pdf) { err in DispatchQueue.main.async { done(err == nil) } }
    }
    /// Puts text or a picture on the clipboard.
    func copy(string: String) { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(string, forType: .string) }
    func copy(image: NSImage) { NSPasteboard.general.clearContents(); NSPasteboard.general.writeObjects([image]) }
    /// Copied pages: a PDF on the clipboard (other apps paste it too).
    func copy(pdf: Data) { NSPasteboard.general.clearContents(); NSPasteboard.general.setData(pdf, forType: .pdf) }
    /// What the clipboard holds that can become pages: a PDF, a picture, or text.
    func clipboardContents() -> (pdf: Data?, image: NSImage?, text: String?) {
        let pb = NSPasteboard.general
        let pdf = pb.data(forType: .pdf)
        let image = pdf == nil ? NSImage(pasteboard: pb) : nil
        return (pdf, image, pdf == nil && image == nil ? pb.string(forType: .string) : nil)
    }
    /// Shows files in Finder or opens them after a tool has written them, as Settings say.
    func afterSaving(_ urls: [URL], open: Bool) {
        guard !urls.isEmpty else { return }
        if open, urls.count == 1 { NSDocumentController.shared.openDocument(withContentsOf: urls[0], display: true) { _, _, _ in } }
        else { reveal(urls) }
    }
    /// Asks where to save a file; nil when cancelled.
    func saveLocation(suggestedName: String, types: [UTType]) -> URL? {
        let p = NSSavePanel(); p.nameFieldStringValue = suggestedName; p.allowedContentTypes = types
        return p.runModal() == .OK ? p.url : nil
    }
    /// Asks for a folder or files to open; nil when cancelled.
    func chooseItems(folders: Bool, types: [UTType], multiple: Bool) -> [URL]? {
        let p = NSOpenPanel(); p.canChooseDirectories = folders; p.canChooseFiles = !folders; p.allowsMultipleSelection = multiple
        if !folders { p.allowedContentTypes = types }
        return p.runModal() == .OK ? p.urls : nil
    }

    /// A message with buttons; returns the index of the button chosen (0 = first).
    @discardableResult
    func alert(_ title: String, _ detail: String, buttons: [String] = [L("OK")], style: NSAlert.Style = .informational,
               suppressionID: String? = nil, window: NSWindow? = nil) -> Int {
        if let id = suppressionID, AppModel.shared.settings.settings.silencedPrompts.contains(id) { return 0 }
        let a = NSAlert()
        a.messageText = title; a.informativeText = detail; a.alertStyle = style
        for b in buttons { a.addButton(withTitle: b) }
        if suppressionID != nil { a.showsSuppressionButton = true; a.suppressionButton?.title = L("Don’t ask again") }
        let r = a.runModal()
        if let id = suppressionID, a.suppressionButton?.state == .on {
            AppModel.shared.settings.update { if !$0.silencedPrompts.contains(id) { $0.silencedPrompts.append(id) } }
        }
        return r.rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue
    }

    /// A message with buttons and a checkbox that holds for this answer only ("Do the same for the rest"); returns the
    /// button index and whether the box was ticked. Nothing is saved.
    func alert(_ title: String, _ detail: String, buttons: [String], checkbox: String, style: NSAlert.Style = .informational) -> (Int, Bool) {
        let a = NSAlert()
        a.messageText = title; a.informativeText = detail; a.alertStyle = style
        for b in buttons { a.addButton(withTitle: b) }
        a.showsSuppressionButton = true; a.suppressionButton?.title = checkbox
        let r = a.runModal()
        return (r.rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue, a.suppressionButton?.state == .on)
    }

    /// Signing identities in the Mac's keychains (T-A6.18), with their certificates.
    func keychainIdentities() -> [(Certificate, SecIdentity)] {
        keychainIdentitiesRaw().compactMap { any in
            let ident = any as! SecIdentity
            var cert: SecCertificate?
            guard SecIdentityCopyCertificate(ident, &cert) == errSecSuccess, let c = cert,
                  let parsed = Certificate(der: SecCertificateCopyData(c) as Data) else { return nil }
            return (parsed, ident)
        }
    }
    /// Sends a request to a server and hands back the answer (timestamps, revocation checks). Never called by the
    /// self-test's gateway, which answers from its script.
    func post(_ url: URL, body: Data, contentType: String, user: String? = nil, password: String? = nil, done: @escaping (Result<Data, Error>) -> Void) {
        var req = URLRequest(url: url, timeoutInterval: 30)
        req.httpMethod = body.isEmpty ? "GET" : "POST"
        if !body.isEmpty { req.httpBody = body; req.setValue(contentType, forHTTPHeaderField: "Content-Type") }
        if let u = user, !u.isEmpty, let p = password {
            req.setValue("Basic " + Data("\(u):\(p)".utf8).base64EncodedString(), forHTTPHeaderField: "Authorization")
        }
        URLSession.shared.dataTask(with: req) { data, resp, err in
            let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
            DispatchQueue.main.async {
                if let err { done(.failure(err)) }
                else if let data, (200..<300).contains(status) { done(.success(data)) }
                else { done(.failure(SigningError.timestampFailed(String(format: L("The server answered %d."), status)))) }
            }
        }.resume()
    }

    /// Asks for a line of text (or a password); nil when cancelled.
    func ask(_ title: String, _ detail: String, placeholder: String = "", secure: Bool = false, initial: String = "",
             okTitle: String = L("OK")) -> String? {
        let a = NSAlert()
        a.messageText = title; a.informativeText = detail
        a.addButton(withTitle: okTitle); a.addButton(withTitle: L("Cancel"))
        let f: NSTextField = secure ? NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 280, height: 24))
                                    : NSTextField(frame: NSRect(x: 0, y: 0, width: 280, height: 24))
        f.placeholderString = placeholder; f.stringValue = initial
        if secure {
            // Show / hide the password (T-A1.69): a plain field in the same place, kept in step.
            let box = NSView(frame: NSRect(x: 0, y: 0, width: 280, height: 50))
            let plain = NSTextField(frame: f.frame); plain.isHidden = true; plain.placeholderString = placeholder
            f.frame.origin.y = 26; plain.frame.origin.y = 26
            let toggle = ShowPasswordToggle(secure: f, plain: plain)
            toggle.frame = NSRect(x: 0, y: 0, width: 280, height: 20)
            box.addSubview(f); box.addSubview(plain); box.addSubview(toggle)
            a.accessoryView = box
            a.window.initialFirstResponder = f
            let ok = a.runModal() == .alertFirstButtonReturn
            return ok ? (plain.isHidden ? f.stringValue : plain.stringValue) : nil
        }
        a.accessoryView = f
        a.window.initialFirstResponder = f
        return a.runModal() == .alertFirstButtonReturn ? f.stringValue : nil
    }
}

/// "Show password" checkbox that swaps a secure field for a plain one with the same text.
final class ShowPasswordToggle: NSButton {
    weak var secureField: NSTextField?
    weak var plainField: NSTextField?
    convenience init(secure: NSTextField, plain: NSTextField) {
        self.init(checkboxWithTitle: L("Show password"), target: nil, action: nil)
        secureField = secure; plainField = plain
        target = self; action = #selector(flip)
    }
    @objc func flip() {
        guard let s = secureField, let p = plainField else { return }
        if state == .on { p.stringValue = s.stringValue; s.isHidden = true; p.isHidden = false; window?.makeFirstResponder(p) }
        else { s.stringValue = p.stringValue; p.isHidden = true; s.isHidden = false; window?.makeFirstResponder(s) }
    }
}

/// The self-test's gateway: records what would have happened and answers questions from a script.
final class RecordingGateway: SystemGateway {
    var log: [String] = []
    /// Office apps the script pretends are installed, and its answers to their scripts (error number per bundle id).
    var officeApps: Set<String> = []
    var officeErrors: [String: Int] = [:]
    var officePDF: Data?
    override func installedApp(_ bundleID: String) -> URL? { officeApps.contains(bundleID) ? URL(fileURLWithPath: "/Applications/\(bundleID).app") : nil }
    override func runAppleScript(_ source: String) -> (errorNumber: Int, message: String) {
        let id = officeApps.first { source.contains("\"\($0)\"") } ?? "?"
        log.append("applescript \(id)")
        if let n = officeErrors[id] { return (n, "refused") }
        let paths = source.components(separatedBy: "\"").enumerated().filter { $0.offset % 2 == 1 && $0.element.hasPrefix("/") }.map(\.element)
        if let out = paths.last, let pdf = officePDF { try? pdf.write(to: URL(fileURLWithPath: out)) }
        return (0, "")
    }
    override func runProcess(_ program: URL, _ arguments: [String], timeout: TimeInterval) -> (status: Int32, output: String) {
        log.append("process \(program.lastPathComponent)")
        return (1, "not run in the self-test")
    }
    override func openAutomationSettings() { log.append("automation-settings") }
    var trashed: [URL] = []
    override func trash(_ url: URL) throws { trashed.append(url); try FileManager.default.removeItem(at: url); log.append("trash \(url.lastPathComponent)") }
    override func notify(_ title: String, _ body: String) { log.append("notify \(title)") }
    var answers: [String?] = []
    var buttonAnswers: [Int] = []
    override func open(_ url: URL) { log.append("open \(url.absoluteString)") }
    override func reveal(_ urls: [URL]) { log.append("reveal \(urls.map(\.lastPathComponent).joined(separator: ","))") }
    override func openWithDefaultApp(_ url: URL) { log.append("default-app \(url.lastPathComponent)") }
    var clipboard: Any?
    var saveAnswers: [URL?] = []
    var chooseAnswers: [[URL]?] = []
    override func copy(string: String) { clipboard = string; log.append("copy text") }
    override func open(_ file: URL, withApp app: URL) { log.append("open-with \(app.deletingPathExtension().lastPathComponent) \(file.lastPathComponent)") }
    override func defaultPDFApp() -> URL? { URL(fileURLWithPath: "/System/Applications/Preview.app") }
    override func makeDefaultPDFApp(_ done: @escaping (Bool) -> Void) { log.append("make-default-pdf-app"); done(true) }
    override func copy(image: NSImage) { clipboard = image; log.append("copy image \(Int(image.size.width))x\(Int(image.size.height))") }
    override func copy(pdf: Data) { clipboard = pdf; log.append("copy pdf \(PDFDocument(data: pdf)?.pageCount ?? 0) pages") }
    override func clipboardContents() -> (pdf: Data?, image: NSImage?, text: String?) {
        (clipboard as? Data, clipboard as? NSImage, clipboard as? String)
    }
    override func afterSaving(_ urls: [URL], open: Bool) { log.append("after-saving \(open ? "open" : "reveal") \(urls.map(\.lastPathComponent).joined(separator: ","))") }
    override func saveLocation(suggestedName: String, types: [UTType]) -> URL? {
        log.append("save-panel \(suggestedName)"); return saveAnswers.isEmpty ? nil : saveAnswers.removeFirst()
    }
    override func chooseItems(folders: Bool, types: [UTType], multiple: Bool) -> [URL]? {
        log.append("open-panel"); return chooseAnswers.isEmpty ? nil : chooseAnswers.removeFirst()
    }
    override func alert(_ title: String, _ detail: String, buttons: [String], style: NSAlert.Style, suppressionID: String?,
                        window: NSWindow?) -> Int {
        log.append("alert \(title)")
        return buttonAnswers.isEmpty ? 0 : buttonAnswers.removeFirst()
    }
    var checkboxAnswers: [Bool] = []
    override func alert(_ title: String, _ detail: String, buttons: [String], checkbox: String, style: NSAlert.Style) -> (Int, Bool) {
        log.append("alert \(title)")
        return (buttonAnswers.isEmpty ? 0 : buttonAnswers.removeFirst(), checkboxAnswers.isEmpty ? false : checkboxAnswers.removeFirst())
    }
    /// Keychain identities and server answers come from the script: the real keychains and network are never used.
    var identities: [(Certificate, SecIdentity)] = []
    override func keychainIdentities() -> [(Certificate, SecIdentity)] { identities }
    var postAnswers: [Result<Data, Error>] = []
    /// A stand-in server that answers from the request (the self-test's timestamp authority).
    var postResponder: ((URL, Data) -> Result<Data, Error>)?
    override func post(_ url: URL, body: Data, contentType: String, user: String?, password: String?, done: @escaping (Result<Data, Error>) -> Void) {
        log.append("post \(url.host ?? "")")
        if let r = postResponder { done(r(url, body)); return }
        done(postAnswers.isEmpty ? .failure(SigningError.timestampFailed("offline")) : postAnswers.removeFirst())
    }
    override func ask(_ title: String, _ detail: String, placeholder: String, secure: Bool, initial: String, okTitle: String) -> String? {
        log.append("ask \(title)")
        return answers.isEmpty ? nil : answers.removeFirst()
    }
}

/// Shared state of the running app.
final class AppModel {
    static var shared = AppModel()
    var settings: SettingsStore
    var library: FileLibrary
    var sessions: SessionStore
    var presets: PresetStore
    /// What the last Apply Redactions removed (for the self-test).
    var lastRedactionReport: RedactionReport?
    var gateway: SystemGateway
    let isSelfTest: Bool

    init(settingsDomain: String? = nil, gateway: SystemGateway = SystemGateway(), selfTest: Bool = false) {
        settings = SettingsStore(domain: settingsDomain)
        library = FileLibrary(defaults: settings.defaults)
        sessions = SessionStore(defaults: settings.defaults)
        presets = PresetStore(defaults: settings.defaults)
        self.gateway = gateway
        isSelfTest = selfTest
        ToolCatalog.builtMilestone = 15
    }

    /// Passwords typed in this session, newest first: tried on the next protected file (memory only, never saved).
    private(set) var sessionPasswords: [String] = []
    func rememberPassword(_ pw: String) {
        guard !pw.isEmpty else { return }
        sessionPasswords.removeAll { $0 == pw }
        sessionPasswords.insert(pw, at: 0)
        if sessionPasswords.count > 10 { sessionPasswords.removeLast() }
    }

    /// The language model of the AI tools: the Mac's own (nothing is uploaded). The self-test uses a scripted
    /// stand-in, so no model runs and the answers are known.
    lazy var aiEngine: AIEngine? = isSelfTest ? ScriptedAIEngine() : AIEngines.onDevice()
    /// Whether the AI tools can be used now, with the reason when not.
    var aiAvailability: AIAvailability {
        guard settings.settings.ai.enabled else { return .turnedOff }
        return aiEngine?.availability ?? .unsupportedSystem
    }

    /// Digital IDs and trusted certificates (M6).
    lazy var digitalIDs = DigitalIDStore()
    /// Saved hand signatures and initials (T-A6.1–T-A6.8).
    lazy var handSignatures = HandSignatureLibrary(folder: dataFolder.appendingPathComponent("Hand Signatures", isDirectory: true))

    /// OCR language data downloaded for Tesseract (M7), kept in the app's data folder.
    lazy var ocrLanguages = OCRLanguageManager(folder: dataFolder.appendingPathComponent("OCR Languages", isDirectory: true))
    /// The last Make Searchable report (for the suspects review and the self-test).
    /// The self-test's engine for Read Text in Area.
    var readTextEngineOverride: OCREngine?
    var lastOCRReport: OCRProcessor.Report?

    /// The user's custom stamps (T-A8.66–T-A8.72), kept in the app's data folder.
    lazy var stampLibrary = StampLibrary(folder: dataFolder.appendingPathComponent("Stamps", isDirectory: true))

    /// Folder for the app's own files (downloads from web addresses, later: presets, recovery data).
    var dataFolder: URL {
        let base = isSelfTest ? FileManager.default.temporaryDirectory.appendingPathComponent("gpdf-selftest-data")
            : FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent(Identifiers.dataFolder)
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        return base
    }
}
