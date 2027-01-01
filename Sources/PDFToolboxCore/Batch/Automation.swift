import Foundation

/// A saved sequence of steps with its output settings (T-A14.6–T-A14.9, T-A14.45, T-A14.46).
public struct Automation: Codable, Equatable, Identifiable, Sendable {
    public struct Step: Codable, Equatable, Sendable {
        public var step: BatchStep
        /// Ask for this step's settings each time the automation runs (Prompt User) instead of using the stored ones.
        public var askWhenRun = false
        /// Off = skipped when it runs, kept in the list.
        public var enabled = true
        public init(_ step: BatchStep, askWhenRun: Bool = false) { self.step = step; self.askWhenRun = askWhenRun }
        private enum K: String, CodingKey { case step, askWhenRun, enabled }
        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: K.self)
            step = try c.decode(BatchStep.self, forKey: .step)
            askWhenRun = (try? c.decodeIfPresent(Bool.self, forKey: .askWhenRun)) ?? false
            enabled = (try? c.decodeIfPresent(Bool.self, forKey: .enabled)) ?? true
        }
    }
    public enum Inputs: String, Codable, CaseIterable, Sendable {
        /// Files chosen when it runs.
        case choose
        /// The documents open in the app.
        case openDocuments
        /// The files and folders saved with it.
        case saved
    }

    public var id = UUID()
    public var name: String
    public var summary = ""
    /// An SF Symbols name.
    public var symbol = "gearshape.2"
    public var steps: [Step] = []
    public var inputs = Inputs.choose
    public var savedPaths: [String] = []
    public var includeSubfolders = false
    public var output = BatchOutput()
    /// Instructions shown before it runs (empty = none).
    public var instructions = ""
    public var created = Date()
    public var lastRun: Date?
    public var runCount = 0
    public init(name: String, steps: [BatchStep] = []) { self.name = name; self.steps = steps.map { Step($0) } }

    /// Problems that stop it from running, in the order they matter.
    public var problems: [String] {
        var p: [String] = []
        if steps.isEmpty { p.append(L("It has no steps.")) }
        else if !steps.contains(where: \.enabled) { p.append(L("All its steps are turned off.")) }
        if let i = steps.firstIndex(where: { if case .export = $0.step { return true }; return false }), i != steps.count - 1 {
            p.append(L("Export must be the last step."))
        }
        if let i = steps.firstIndex(where: { if case .split = $0.step { return true }; return false }), i != steps.count - 1 {
            p.append(L("Split must be the last step."))
        }
        if inputs == .saved && savedPaths.isEmpty { p.append(L("It runs on saved files, but none are saved with it.")) }
        if output.folder == .chosen && output.chosenPath.isEmpty { p.append(L("Choose the output folder.")) }
        return p
    }

    // MARK: files

    /// Several automations as a file others can import (T-A14.9).
    public static func export(_ list: [Automation]) throws -> Data {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        e.dateEncodingStrategy = .iso8601
        return try e.encode(FileFormat(automations: list.map(\.forSharing)))
    }

    /// Reads an exported file (or one automation on its own). Steps this version doesn't know are left out and
    /// counted, so the import can say "imported with N unmapped steps".
    public static func `import`(_ data: Data) throws -> (automations: [Automation], unmapped: Int) {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        let raw: [LenientAutomation]
        if let file = try? d.decode(LenientFile.self, from: data) { raw = file.automations }
        else { raw = [try d.decode(LenientAutomation.self, from: data)] }
        var unmapped = 0
        let list: [Automation] = raw.map { r in
            var a = r.automation
            a.id = UUID()
            a.steps = r.steps.compactMap { s in if s.step == nil { unmapped += 1 }; return s.step.map { var x = Step($0, askWhenRun: s.askWhenRun); x.enabled = s.enabled; return x } }
            return a
        }
        return (list, unmapped)
    }

    /// Without run history and saved file paths from this Mac.
    var forSharing: Automation {
        var a = self
        a.lastRun = nil; a.runCount = 0; a.savedPaths = []
        if a.inputs == .saved { a.inputs = .choose }
        a.output.chosenPath = ""; a.output.movePath = ""
        if a.output.folder == .chosen { a.output.folder = .subfolder }
        if a.output.sourceAfter == .move { a.output.sourceAfter = .keep }
        return a
    }

    struct FileFormat: Codable { var format = "automations"; var version = 1; var automations: [Automation] }
    struct LenientFile: Decodable { var automations: [LenientAutomation] }
    struct LenientStep: Decodable {
        var step: BatchStep?
        var askWhenRun = false
        var enabled = true
        enum K: String, CodingKey { case step, askWhenRun, enabled }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: K.self)
            step = try? c.decode(BatchStep.self, forKey: .step)
            askWhenRun = (try? c.decode(Bool.self, forKey: .askWhenRun)) ?? false
            enabled = (try? c.decode(Bool.self, forKey: .enabled)) ?? true
        }
    }
    struct LenientAutomation: Decodable {
        var automation: Automation
        var steps: [LenientStep]
        enum K: String, CodingKey { case name, summary, symbol, steps, inputs, includeSubfolders, output, instructions }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: K.self)
            automation = Automation(name: try c.decode(String.self, forKey: .name))
            automation.summary = (try? c.decode(String.self, forKey: .summary)) ?? ""
            automation.symbol = (try? c.decode(String.self, forKey: .symbol)) ?? "gearshape.2"
            automation.inputs = (try? c.decode(Inputs.self, forKey: .inputs)) ?? .choose
            automation.includeSubfolders = (try? c.decode(Bool.self, forKey: .includeSubfolders)) ?? false
            automation.output = (try? c.decode(BatchOutput.self, forKey: .output)) ?? BatchOutput()
            automation.instructions = (try? c.decode(String.self, forKey: .instructions)) ?? ""
            steps = (try? c.decode([LenientStep].self, forKey: .steps)) ?? []
        }
    }

    // MARK: suggestions

    /// Ready-made automations offered in the library (T-A14.8).
    public static var suggested: [Automation] {
        var mail = Automation(name: L("Prepare for E-mail"), steps: [.compress(PDFOptimizer.Options(preset: .medium))])
        mail.summary = L("Makes each file small enough to send: pictures at 150 ppi, compressed.")
        mail.symbol = "envelope"
        var o = BatchOutput(); o.name = NameTemplate("{name}-email"); mail.output = o

        var publish = Automation(name: L("Publish Safely"), steps: [
            .removeHidden([.metadata, .scripts, .attachments, .hiddenText, .hiddenLayers, .croppedContent, .privateData, .thumbnails]),
            .compress(PDFOptimizer.Options(preset: .high)),
        ])
        publish.summary = L("Removes hidden information (metadata, scripts, attachments, hidden text and layers), then compresses.")
        publish.symbol = "checkmark.shield"
        o.name = NameTemplate("{name}-public"); publish.output = o

        var archive = Automation(name: L("Archive as PDF/A"), steps: [.standard(StandardsConvert.Options())])
        archive.summary = L("Converts each file to the PDF/A level that fits it, for long-term keeping.")
        archive.symbol = "archivebox"
        o.name = NameTemplate("{name}-archive"); archive.output = o

        var ocr = OCRProcessor.Options(); ocr.mode = .skipText
        var searchable = Automation(name: L("Make Scans Searchable"), steps: [.makeSearchable(ocr), .compress(PDFOptimizer.Options(preset: .high))])
        searchable.summary = L("Recognises the text of scanned pages (pages with text are left alone), then compresses.")
        searchable.symbol = "doc.text.magnifyingglass"
        o.name = NameTemplate("{name}-searchable"); searchable.output = o

        var numbered = Automation(name: L("Number Pages"), steps: [.pageMark(.headerFooter(HeaderFooter.pageNumbers(L("Page {page} of {pages}"))))])
        numbered.summary = L("Adds “Page n of N” at the foot of every page.")
        numbered.symbol = "number"
        o.name = NameTemplate("{name}-numbered"); numbered.output = o

        var text = Automation(name: L("Export Text"), steps: [.export(BatchExport(.txt))])
        text.summary = L("Saves the text of each file as a plain text file.")
        text.symbol = "doc.plaintext"
        o.name = NameTemplate("{name}"); text.output = o
        return [mail, publish, archive, searchable, numbered, text]
    }
}

/// The user's automations, kept as one JSON file in the app's data folder.
public struct AutomationLibrary: Sendable {
    public var automations: [Automation] = []
    public let url: URL
    public init(url: URL) {
        self.url = url
        guard let d = try? Data(contentsOf: url) else { return }
        // The stored ids and history are kept when the file reads cleanly; otherwise the lenient reader saves what it can.
        let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601
        automations = (try? dec.decode(Automation.FileFormat.self, from: d).automations) ?? (try? Automation.import(d).automations) ?? []
    }
    public func save() throws {
        let e = JSONEncoder(); e.outputFormatting = [.prettyPrinted, .sortedKeys]; e.dateEncodingStrategy = .iso8601
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try e.encode(Automation.FileFormat(automations: automations)).write(to: url, options: .atomic)
    }
    /// A name not used yet: "Name", "Name 2"…
    public func freeName(_ base: String) -> String {
        let names = Set(automations.map(\.name))
        if !names.contains(base) { return base }
        var n = 2
        while names.contains("\(base) \(n)") { n += 1 }
        return "\(base) \(n)"
    }
    /// Most run first (T-A14.6 "frequent").
    public var frequent: [Automation] { automations.filter { $0.runCount > 0 }.sorted { $0.runCount > $1.runCount } }
}
