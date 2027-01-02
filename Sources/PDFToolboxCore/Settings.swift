import Foundation

/// Every setting of the app, stored as one JSON value. Missing keys take their defaults (older settings keep working
/// when new options arrive); a value that can't be read falls back to defaults and is reported once.
public struct AppSettings: Codable, Equatable, Sendable {
    // Opening (T-A1.5, T-A1.16, T-A15.8)
    public enum OpenIn: String, Codable, CaseIterable, Sendable { case tab, window }
    public var openIn: OpenIn = .tab
    public var defaultLayout: PageLayout = .continuous
    public var defaultZoom: ZoomMode = .fitWidth
    /// Use the layout and zoom the PDF asks for when it has them.
    public var respectDocumentView = true
    /// Reopen each document at the page where it was closed.
    public var restoreLastPage = true
    /// Show the Tools start window when the app starts without documents.
    public var showStartWindowAtLaunch = true
    /// A PDF opened every time the app starts (T-A1.86); empty = none.
    public var startupFile = ""
    /// Only FIPS-approved encryption (AES) when protecting, and RC4 files refused (T-A12.38).
    public var fipsMode = false
    /// Files downloaded from the internet open in Protected View, with editing off until enabled (T-A12.39).
    public var protectedView = false
    /// What prints with the pages (T-A8.270): "all" comments, "none" (document only) or "stamps" only.
    public var printComments = "all"
    /// Single letters pick tools when no text is being typed (T-A15.109): V select, H hand, Z zoom, G snapshot,
    /// S note, U highlight, T typewriter, R rectangle, P pen. Off by default.
    public var singleKeyTools = false
    /// Files that claim PDF/A open read-only until editing is enabled (T-A1.87).
    public var pdfaReadOnly = true

    // Viewing (T-A1.30, T-A1.59, T-A1.66)
    public var pageIndicator: PageIndicator = .automatic
    public var readingTheme: ReadingTheme = .normal
    public var customText: RGB = .black
    public var customPaper: RGB = RGB(r: 1, g: 0.98, b: 0.92)
    /// Ask before a link in a document opens a web address.
    public var confirmWebLinks = true
    /// Hosts the user said "always allow" for.
    public var trustedLinkHosts: [String] = []
    public var showStatusBar = true
    /// Seconds per page in slideshows that advance by themselves (0 = only by key or click).
    public var slideshowSeconds: Double = 0
    public var slideshowLoop = false
    /// Transition between slideshow pages (T-A1.65): none, fade, push, move in, reveal.
    public var slideshowTransition = "fade"
    /// "Actual Size" shows the page at its size on paper instead of 1 point = 1 screen point (T-A1.25).
    public var actualSizeIsPhysical = false
    /// Briefly mark where a clicked link, outline entry or bookmark lands (T-A1.32).
    public var highlightLinkTargets = true
    /// Outline the crop, trim, bleed and art boxes of pages (T-A1.22).
    public var showPageBoxes = false
    /// Automatic scrolling speed in points per second (T-A1.34).
    public var autoscrollSpeed: Double = 60
    /// Loupe magnification (T-A1.20).
    public var loupeMagnification: Double = 2.5
    /// Snapshot resolution in pixels per inch (T-A1.74).
    public var snapshotDPI: Double = 144
    /// How much View › Dimmer fades page content, 0…1 (T-A1.114).
    public var dimmerAmount: Double = 0.6

    // Copying text (T-A1.72) and searching the web for it (T-A1.75)
    public var copyJoinLines = false
    public var copySplitLigatures = true
    public var copySingleSpaces = false
    public var webSearchProviders: [WebSearchProvider] = WebSearchProvider.defaults

    // Identity (T-A15.26): used for comments, stamps and signatures in later milestones.
    public var authorName = NSFullUserName()

    // Output of tools (T-A15.19)
    public var output = OutputNaming()

    // Read aloud (T-A1.61)
    public var speechVoice = ""       // empty = system voice for the document's language
    public var speechRate: Double = 0.5

    // Updates (T-A15.50, T-A16.14)
    public enum UpdateFrequency: String, Codable, CaseIterable, Sendable { case daily, weekly, monthly, never }
    public var updateFrequency: UpdateFrequency = .weekly
    public var lastUpdateCheck: Date? = nil
    public var skippedVersion: String? = nil

    // Prompts with "Don't ask again" (T-A15.24): ids of the prompts the user silenced.
    public var silencedPrompts: [String] = []

    // Saving and passwords (M3).
    /// Minutes between automatic saves of a recovery copy; 0 = off (T-A16.13, T-A15.34).
    public var autosaveMinutes: Int = 5
    /// Try passwords typed earlier in this session on the next protected file (kept in memory only).
    public var trySessionPasswords = true
    /// Show the bar above a document that says it is signed, protected, has forms… (T-A15.28).
    public var showDocumentNotices = true

    // Commenting (M4): tools, looks, list, grid and snapping, measuring.
    public var comments = CommentSettings()

    // Forms (M5).
    public var forms = FormSettings()

    // Signatures (M6).
    public var signatures = SignatureSettings()

    // OCR and compression (M7).
    public var ocr = OCRSettings()
    public var compress = CompressSettings()
    public var scanOptimize = ScanOptimizeSettings()
    public var cameraEnhance = CameraEnhance.Options()

    // Page marks (M8).
    public var pageMarks = PageMarkSettings()

    // Redaction (M10).
    public var redaction = RedactionSettings()

    // Compare (M11).
    public var compare = CompareSettings()

    // AI on the Mac (M14).
    public var ai = AISettings()

    // Batch compare (M17): the last setup.
    public var batchCompare = BatchCompare.Setup()
    /// Printing to our app (M19).
    public var printing = PrintSettings()
    /// Editing page text (M20).
    public var contentText = ContentTextSettings()

    public init() {}

    public init(from decoder: Decoder) throws {
        // Field by field, so one unreadable or missing field never throws away the rest.
        self.init()
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func get<T: Decodable>(_ k: CodingKeys, _ into: inout T) { if let v = try? c.decode(T.self, forKey: k) { into = v } }
        get(.openIn, &openIn); get(.defaultLayout, &defaultLayout); get(.defaultZoom, &defaultZoom)
        get(.respectDocumentView, &respectDocumentView); get(.restoreLastPage, &restoreLastPage)
        get(.showStartWindowAtLaunch, &showStartWindowAtLaunch); get(.pageIndicator, &pageIndicator)
        get(.readingTheme, &readingTheme); get(.customText, &customText); get(.customPaper, &customPaper)
        get(.confirmWebLinks, &confirmWebLinks); get(.trustedLinkHosts, &trustedLinkHosts); get(.showStatusBar, &showStatusBar)
        get(.slideshowSeconds, &slideshowSeconds); get(.slideshowLoop, &slideshowLoop); get(.authorName, &authorName)
        get(.output, &output); get(.speechVoice, &speechVoice); get(.speechRate, &speechRate)
        get(.updateFrequency, &updateFrequency); get(.lastUpdateCheck, &lastUpdateCheck); get(.skippedVersion, &skippedVersion)
        get(.silencedPrompts, &silencedPrompts)
        get(.slideshowTransition, &slideshowTransition); get(.actualSizeIsPhysical, &actualSizeIsPhysical)
        get(.highlightLinkTargets, &highlightLinkTargets); get(.showPageBoxes, &showPageBoxes); get(.autoscrollSpeed, &autoscrollSpeed)
        get(.loupeMagnification, &loupeMagnification); get(.snapshotDPI, &snapshotDPI); get(.copyJoinLines, &copyJoinLines)
        get(.copySplitLigatures, &copySplitLigatures); get(.copySingleSpaces, &copySingleSpaces); get(.webSearchProviders, &webSearchProviders)
        get(.autosaveMinutes, &autosaveMinutes); get(.trySessionPasswords, &trySessionPasswords); get(.showDocumentNotices, &showDocumentNotices)
        get(.comments, &comments); get(.forms, &forms); get(.signatures, &signatures)
        get(.ocr, &ocr); get(.compress, &compress); get(.scanOptimize, &scanOptimize); get(.cameraEnhance, &cameraEnhance)
        get(.pageMarks, &pageMarks); get(.redaction, &redaction); get(.compare, &compare); get(.ai, &ai); get(.batchCompare, &batchCompare); get(.printing, &printing); get(.contentText, &contentText)
        get(.startupFile, &startupFile); get(.dimmerAmount, &dimmerAmount)
        get(.fipsMode, &fipsMode); get(.protectedView, &protectedView); get(.printComments, &printComments)
        get(.singleKeyTools, &singleKeyTools); get(.pdfaReadOnly, &pdfaReadOnly)
    }
}

/// Reads and writes settings in one preferences domain. Tests and the self-test pass a scratch domain, so the
/// user's own settings are never touched.
public final class SettingsStore {
    public let defaults: UserDefaults
    public let domain: String?
    public private(set) var settings: AppSettings
    /// True when stored settings couldn't be read (they were replaced by defaults; a copy was kept).
    public private(set) var hadProblem = false
    public var onChange: ((AppSettings) -> Void)?

    /// `domain` nil = the app's own domain.
    public init(domain: String? = nil) {
        self.domain = domain
        defaults = domain.flatMap { UserDefaults(suiteName: $0) } ?? .standard
        settings = AppSettings()
        if let data = defaults.data(forKey: Identifiers.settingsKey) {
            if let s = try? JSONDecoder().decode(AppSettings.self, from: data) { settings = s }
            else {
                hadProblem = true
                defaults.set(data, forKey: Identifiers.settingsKey + ".unreadable-copy")
            }
        }
    }

    public func update(_ change: (inout AppSettings) -> Void) {
        var s = settings
        change(&s)
        guard s != settings else { return }
        settings = s
        save()
        onChange?(s)
    }

    public func save() {
        if let data = try? JSONEncoder().encode(settings) { defaults.set(data, forKey: Identifiers.settingsKey) }
    }

    /// Restores every default (T-A15.23 "reset"), keeping the file library.
    public func resetAll() { update { $0 = AppSettings() } }

    /// Settings as a file for export (T-A15.23), and import back with field-by-field reading.
    public func exportData() throws -> Data {
        let e = JSONEncoder(); e.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try e.encode(settings)
    }
    public func importData(_ data: Data) throws {
        let s = try JSONDecoder().decode(AppSettings.self, from: data)
        update { $0 = s }
    }

    /// Removes a scratch domain completely (tests and the self-test).
    public func removeScratchDomain() {
        guard let d = domain else { return }
        defaults.removePersistentDomain(forName: d)
    }
}

/// Editing page text (M20; T-A8.104, T-A8.105, T-A8.109).
public struct ContentTextSettings: Codable, Equatable, Sendable {
    /// Text is changed right on the page (with spelling checked); off uses the text dialog.
    public var inPlace = true
    /// A double-click edits one line instead of the whole paragraph (⌥ picks the other).
    public var lines = false
    /// The look new text starts with (Make Default / Clear Style).
    public var defaultStyle = PageTextStyle()
    public init() {}
    public init(from decoder: Decoder) throws {
        self.init()
        let c = try decoder.container(keyedBy: CodingKeys.self)
        if let v = try? c.decode(Bool.self, forKey: .inPlace) { inPlace = v }
        if let v = try? c.decode(Bool.self, forKey: .lines) { lines = v }
        if let v = try? c.decode(PageTextStyle.self, forKey: .defaultStyle) { defaultStyle = v }
    }
}
