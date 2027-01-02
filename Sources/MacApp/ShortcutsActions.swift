import AppIntents
import Foundation

// Shortcuts and Siri actions (M21; T-A1.81, T-A2.82, T-A8.6, T-A14.22, T-A14.23). This file stands alone
// (Foundation and AppIntents only): the build compiles it once more by itself to extract the actions' metadata,
// which SwiftPM doesn't do (scripts/build-app.sh). The app connects the actions to its jobs through ShortcutsBridge
// at launch (ShortcutsJobs.swift).

/// What an action gives back.
enum ShortcutsOutput {
    case files([URL])
    case text(String)
    case numbers([Int])
    case none
}

/// Set by the app at launch: runs one job (its name, the files, its options) and returns when it is done.
enum ShortcutsBridge {
    nonisolated(unsafe) static var run: ((_ job: String, _ files: [URL], _ options: [String: String]) async throws -> ShortcutsOutput)?
}

struct ShortcutsActionError: Error, CustomLocalizedStringResourceConvertible {
    var message: String
    var localizedStringResource: LocalizedStringResource { LocalizedStringResource(stringLiteral: message) }
}

enum ShortcutsTurn: String, AppEnum {
    case right = "90", upsideDown = "180", left = "270"
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Turn"
    static let caseDisplayRepresentations: [ShortcutsTurn: DisplayRepresentation] = [.right: "Right (90°)", .upsideDown: "Upside Down (180°)", .left: "Left (90°)"]
}

enum ShortcutsPictureFormat: String, AppEnum {
    case png, jpeg, tiff
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Picture Format"
    static let caseDisplayRepresentations: [ShortcutsPictureFormat: DisplayRepresentation] = [.png: "PNG", .jpeg: "JPEG", .tiff: "TIFF"]
}

/// File URLs for what Shortcuts passes; data without a file (from another app) is written to a temporary folder.
func shortcutsURLs(_ files: [IntentFile]) throws -> [URL] {
    try files.map { f in
        if let u = f.fileURL { return u }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("shortcuts-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let u = dir.appendingPathComponent(f.filename.isEmpty ? "document.pdf" : f.filename)
        try f.data.write(to: u)
        return u
    }
}

func shortcutsRun(_ job: String, _ files: [IntentFile], _ options: [String: String?] = [:]) async throws -> ShortcutsOutput {
    guard let run = ShortcutsBridge.run else { throw ShortcutsActionError(message: "The app isn't ready yet. Try again in a moment.") }
    guard !files.isEmpty else { throw ShortcutsActionError(message: "No PDF was given.") }
    return try await run(job, try shortcutsURLs(files), options.compactMapValues { $0 })
}

func shortcutsFiles(_ o: ShortcutsOutput) -> [IntentFile] { if case .files(let u) = o { return u.map { IntentFile(fileURL: $0) } }; return [] }
func shortcutsFile(_ o: ShortcutsOutput) throws -> IntentFile {
    guard let f = shortcutsFiles(o).first else { throw ShortcutsActionError(message: "Nothing was made.") }
    return f
}

struct CombinePDFsAction: AppIntent {
    static let title: LocalizedStringResource = "Combine PDFs"
    static let description = IntentDescription("Joins PDFs and pictures into one PDF, in the order given.")
    @Parameter(title: "Files") var files: [IntentFile]
    @Parameter(title: "Name") var name: String?
    static var parameterSummary: some ParameterSummary { Summary("Combine \(\.$files)") { \.$name } }
    func perform() async throws -> some IntentResult & ReturnsValue<IntentFile> {
        .result(value: try shortcutsFile(try await shortcutsRun("combine", files, ["name": name])))
    }
}

struct SplitPDFAction: AppIntent {
    static let title: LocalizedStringResource = "Split PDF"
    static let description = IntentDescription("Splits a PDF into parts of a number of pages each (one page each by default).")
    @Parameter(title: "PDF") var file: IntentFile
    @Parameter(title: "Pages per Part", default: 1) var every: Int
    @Parameter(title: "Password") var password: String?
    static var parameterSummary: some ParameterSummary { Summary("Split \(\.$file) every \(\.$every) pages") { \.$password } }
    func perform() async throws -> some IntentResult & ReturnsValue<[IntentFile]> {
        .result(value: shortcutsFiles(try await shortcutsRun("split", [file], ["every": String(every), "password": password])))
    }
}

struct InsertPagesAction: AppIntent {
    static let title: LocalizedStringResource = "Insert Pages into PDF"
    static let description = IntentDescription("Puts the pages of other PDFs into a PDF after a page (0 puts them at the start).")
    @Parameter(title: "PDF") var file: IntentFile
    @Parameter(title: "Pages From") var from: [IntentFile]
    @Parameter(title: "After Page", default: 0) var after: Int
    @Parameter(title: "Password") var password: String?
    static var parameterSummary: some ParameterSummary { Summary("Insert \(\.$from) into \(\.$file) after page \(\.$after)") { \.$password } }
    func perform() async throws -> some IntentResult & ReturnsValue<IntentFile> {
        let all = [file] + from
        return .result(value: try shortcutsFile(try await shortcutsRun("insert", all, ["after": String(after), "password": password])))
    }
}

struct DeletePagesAction: AppIntent {
    static let title: LocalizedStringResource = "Delete Pages from PDF"
    static let description = IntentDescription("Removes pages such as 2-5, 8 and gives back the rest.")
    @Parameter(title: "PDF") var file: IntentFile
    @Parameter(title: "Pages") var pages: String
    @Parameter(title: "Password") var password: String?
    static var parameterSummary: some ParameterSummary { Summary("Delete pages \(\.$pages) from \(\.$file)") { \.$password } }
    func perform() async throws -> some IntentResult & ReturnsValue<IntentFile> {
        .result(value: try shortcutsFile(try await shortcutsRun("delete", [file], ["pages": pages, "password": password])))
    }
}

struct ExtractPagesAction: AppIntent {
    static let title: LocalizedStringResource = "Extract Pages from PDF"
    static let description = IntentDescription("Gives back only the pages asked for, such as 1, 3-4.")
    @Parameter(title: "PDF") var file: IntentFile
    @Parameter(title: "Pages") var pages: String
    @Parameter(title: "Password") var password: String?
    static var parameterSummary: some ParameterSummary { Summary("Extract pages \(\.$pages) from \(\.$file)") { \.$password } }
    func perform() async throws -> some IntentResult & ReturnsValue<IntentFile> {
        .result(value: try shortcutsFile(try await shortcutsRun("extract", [file], ["pages": pages, "password": password])))
    }
}

struct RotatePagesAction: AppIntent {
    static let title: LocalizedStringResource = "Rotate PDF Pages"
    static let description = IntentDescription("Turns pages of a PDF (all of them when no pages are given).")
    @Parameter(title: "PDF") var file: IntentFile
    @Parameter(title: "Turn", default: .right) var turn: ShortcutsTurn
    @Parameter(title: "Pages") var pages: String?
    @Parameter(title: "Password") var password: String?
    static var parameterSummary: some ParameterSummary { Summary("Turn \(\.$file) \(\.$turn)") { \.$pages; \.$password } }
    func perform() async throws -> some IntentResult & ReturnsValue<IntentFile> {
        .result(value: try shortcutsFile(try await shortcutsRun("rotate", [file], ["degrees": turn.rawValue, "pages": pages, "password": password])))
    }
}

struct GetPDFTextAction: AppIntent {
    static let title: LocalizedStringResource = "Get Text from PDF"
    static let description = IntentDescription("Gives back the text of a PDF's pages. Scanned pages have no text until they are made searchable.")
    @Parameter(title: "PDF") var file: IntentFile
    @Parameter(title: "Pages") var pages: String?
    @Parameter(title: "Password") var password: String?
    static var parameterSummary: some ParameterSummary { Summary("Get the text of \(\.$file)") { \.$pages; \.$password } }
    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        if case .text(let t) = try await shortcutsRun("text", [file], ["pages": pages, "password": password]) { return .result(value: t) }
        return .result(value: "")
    }
}

struct FindTextInPDFAction: AppIntent {
    static let title: LocalizedStringResource = "Find Text in PDF"
    static let description = IntentDescription("Gives back the numbers of the pages where the text is found.")
    @Parameter(title: "PDF") var file: IntentFile
    @Parameter(title: "Text") var text: String
    @Parameter(title: "Password") var password: String?
    static var parameterSummary: some ParameterSummary { Summary("Find \(\.$text) in \(\.$file)") { \.$password } }
    func perform() async throws -> some IntentResult & ReturnsValue<[Int]> {
        if case .numbers(let n) = try await shortcutsRun("find", [file], ["text": text, "password": password]) { return .result(value: n) }
        return .result(value: [])
    }
}

struct MakeImagesFromPDFAction: AppIntent {
    static let title: LocalizedStringResource = "Make Images from PDF Pages"
    static let description = IntentDescription("Makes a picture of every page.")
    @Parameter(title: "PDF") var file: IntentFile
    @Parameter(title: "Format", default: .png) var format: ShortcutsPictureFormat
    @Parameter(title: "Resolution (ppi)", default: 150) var ppi: Int
    @Parameter(title: "Password") var password: String?
    static var parameterSummary: some ParameterSummary { Summary("Make \(\.$format) images of \(\.$file)") { \.$ppi; \.$password } }
    func perform() async throws -> some IntentResult & ReturnsValue<[IntentFile]> {
        .result(value: shortcutsFiles(try await shortcutsRun("images", [file], ["format": format.rawValue, "ppi": String(ppi), "password": password])))
    }
}

struct MakePDFSearchableAction: AppIntent {
    static let title: LocalizedStringResource = "Make PDF Searchable"
    static let description = IntentDescription("Reads the text of scanned pages and lays it invisibly over them, in the languages last chosen in the app.")
    @Parameter(title: "PDF") var file: IntentFile
    @Parameter(title: "Password") var password: String?
    static var parameterSummary: some ParameterSummary { Summary("Make \(\.$file) searchable") { \.$password } }
    func perform() async throws -> some IntentResult & ReturnsValue<IntentFile> {
        .result(value: try shortcutsFile(try await shortcutsRun("ocr", [file], ["password": password])))
    }
}

struct CompressPDFAction: AppIntent {
    static let title: LocalizedStringResource = "Reduce PDF File Size"
    static let description = IntentDescription("Makes a PDF smaller with the app's standard compression.")
    @Parameter(title: "PDF") var file: IntentFile
    @Parameter(title: "Password") var password: String?
    static var parameterSummary: some ParameterSummary { Summary("Reduce the size of \(\.$file)") { \.$password } }
    func perform() async throws -> some IntentResult & ReturnsValue<IntentFile> {
        .result(value: try shortcutsFile(try await shortcutsRun("compress", [file], ["password": password])))
    }
}

struct RunAutomationAction: AppIntent {
    static let title: LocalizedStringResource = "Run Automation on PDFs"
    static let description = IntentDescription("Runs a saved automation from Batch Actions on the files and gives back what it made.")
    @Parameter(title: "Files") var files: [IntentFile]
    @Parameter(title: "Automation") var automation: String
    static var parameterSummary: some ParameterSummary { Summary("Run \(\.$automation) on \(\.$files)") }
    func perform() async throws -> some IntentResult & ReturnsValue<[IntentFile]> {
        .result(value: shortcutsFiles(try await shortcutsRun("automation", files, ["automation": automation])))
    }
}

struct SummarisePDFAction: AppIntent {
    static let title: LocalizedStringResource = "Summarise PDF"
    static let description = IntentDescription("Gives back a short summary of a PDF, written on this Mac by Apple Intelligence.")
    @Parameter(title: "PDF") var file: IntentFile
    @Parameter(title: "Password") var password: String?
    static var parameterSummary: some ParameterSummary { Summary("Summarise \(\.$file)") { \.$password } }
    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        if case .text(let t) = try await shortcutsRun("summarise", [file], ["password": password]) { return .result(value: t) }
        return .result(value: "")
    }
}

struct OpenPDFAction: AppIntent {
    static let title: LocalizedStringResource = "Open PDF"
    static let description = IntentDescription("Opens a PDF in the app, at a page or at the first place a text is found.")
    static let openAppWhenRun = true
    @Parameter(title: "PDF") var file: IntentFile
    @Parameter(title: "Page") var page: Int?
    @Parameter(title: "Find") var find: String?
    static var parameterSummary: some ParameterSummary { Summary("Open \(\.$file)") { \.$page; \.$find } }
    @MainActor
    func perform() async throws -> some IntentResult {
        _ = try await shortcutsRun("open", [file], ["page": page.map(String.init), "find": find])
        return .result()
    }
}

struct MarkUpPDFAction: AppIntent {
    static let title: LocalizedStringResource = "Mark Up PDF"
    static let description = IntentDescription("Opens a copy of the PDF with the comment tools; when you close it, the marked-up copy goes on in the shortcut.")
    static let openAppWhenRun = true
    @Parameter(title: "PDF") var file: IntentFile
    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<IntentFile> {
        .result(value: try shortcutsFile(try await shortcutsRun("markup", [file])))
    }
}

/// Phrases Siri knows (T-A1.81, T-A14.23).
struct PDFToolboxShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: OpenPDFAction(), phrases: ["Open a PDF in \(.applicationName)", "Open a document in \(.applicationName)"],
                    shortTitle: "Open PDF", systemImageName: "doc.richtext")
        AppShortcut(intent: FindTextInPDFAction(), phrases: ["Find text in a PDF with \(.applicationName)", "Search a PDF with \(.applicationName)"],
                    shortTitle: "Find in PDF", systemImageName: "magnifyingglass")
        AppShortcut(intent: SummarisePDFAction(), phrases: ["Summarise a PDF with \(.applicationName)", "Summarize a PDF with \(.applicationName)"],
                    shortTitle: "Summarise PDF", systemImageName: "text.append")
        AppShortcut(intent: CombinePDFsAction(), phrases: ["Combine PDFs with \(.applicationName)"], shortTitle: "Combine PDFs", systemImageName: "square.stack")
    }
}
