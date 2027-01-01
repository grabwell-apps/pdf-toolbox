import Foundation

/// AI help for other tools: words to redact from a description, where to split by meaning, bookmarks, and requests
/// typed in plain words turned into the app's commands. Every result is a suggestion the user reviews; nothing here
/// changes a file.
public enum AITools {

    // MARK: described redaction (T-A7.63)

    /// Exact pieces of text matching a description ("vehicle plate numbers"). Only text that really occurs in the
    /// document is returned, so the model can't make up something to mark.
    public static func redactionTerms(_ description: String, in doc: AIDocument, engine: AIEngine,
                                      progress: (@Sendable (Int, Int) -> Void)? = nil) async throws -> [String] {
        let d = description.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !d.isEmpty else { throw AIError.failed(L("Describe what to redact first.")) }
        guard doc.hasText else { throw AIError.noText }
        let ins = "You find information in a document for redaction. List every exact piece of text in the document that is: \(d). Copy each piece exactly as it appears, one per line, nothing else. If there is none, reply 'None'."
        let chunks = doc.chunks(budget: AITasks.textBudget(engine, ins, ""))
        var out: [String] = [], seen = Set<String>()
        let full = doc.fullText
        for (i, c) in chunks.enumerated() {
            try Task.checkCancellation()
            progress?(i, chunks.count)
            let a = try await engine.respond(instructions: ins, prompt: c.text)
            for l in AITasks.lines(a) {
                let t = l.trimmingCharacters(in: CharacterSet(charactersIn: "\"'“”‘’ ")).trimmingCharacters(in: .whitespaces)
                guard t.count >= 2, !t.lowercased().hasPrefix("none"), full.range(of: t) != nil, seen.insert(t).inserted else { continue }
                out.append(t)
            }
        }
        progress?(chunks.count, chunks.count)
        return out
    }

    // MARK: split by meaning (T-A2.92)

    /// The pages where a new part starts ("one file per invoice"), page 1 always first. The model sees the start of
    /// every page.
    public static func splitPoints(_ description: String, in doc: AIDocument, engine: AIEngine) async throws -> [Int] {
        guard doc.hasText else { throw AIError.noText }
        let d = description.trimmingCharacters(in: .whitespacesAndNewlines)
        let ins = "You divide a long PDF into separate documents. Below is the beginning of each page. "
            + "Reply with the page numbers where a new document starts" + (d.isEmpty ? "" : " (\(d))") + ", separated by commas, nothing else."
        let room = AITasks.textBudget(engine, ins, "")
        let per = max(20, room / max(1, doc.pages.count))
        var text = ""
        for p in doc.pages {
            let start = String(p.text.prefix(per * 3)).replacingOccurrences(of: "\n", with: " ")
            text += "[Page \(p.number)] " + (start.isEmpty ? "(no text)" : start) + "\n"
        }
        let a = try await engine.respond(instructions: ins, prompt: text)
        let valid = Set(doc.pages.map(\.number))
        var pts = Set(a.split(whereSeparator: { !$0.isNumber }).compactMap { Int($0) }.filter { valid.contains($0) })
        if let first = doc.pages.first?.number { pts.insert(first) }
        return pts.sorted()
    }

    // MARK: bookmarks (T-A15.114)

    public struct Heading: Equatable, Sendable { public var page: Int; public var title: String }

    /// Bookmarks for the main parts of a document: a title and the page each starts on.
    public static func bookmarks(for doc: AIDocument, engine: AIEngine, language: String? = nil) async throws -> [Heading] {
        guard doc.hasText else { throw AIError.noText }
        var ins = "You make bookmarks for a PDF. Below is the beginning of each page. List the main sections and the page each starts on, one per line as 'page number: section title'. Use short titles taken from the text."
        if let l = language, !l.isEmpty { ins += " Write titles in \(l)." }
        let room = AITasks.textBudget(engine, ins, "")
        let per = max(15, room / max(1, doc.pages.count))
        let text = doc.pages.map { "[Page \($0.number)] " + String($0.text.prefix(per * 3)).replacingOccurrences(of: "\n", with: " ") }.joined(separator: "\n")
        let a = try await engine.respond(instructions: ins, prompt: text)
        let valid = Set(doc.pages.map(\.number))
        var out: [Heading] = []
        for l in AITasks.lines(a) {
            let m = l.split(separator: ":", maxSplits: 1)
            guard m.count == 2, let n = Int(m[0].filter(\.isNumber)), valid.contains(n) else { continue }
            let t = m[1].trimmingCharacters(in: .whitespaces)
            if !t.isEmpty, !out.contains(where: { $0.page == n && $0.title == t }) { out.append(Heading(page: n, title: t)) }
        }
        return out.sorted { $0.page < $1.page }
    }

    // MARK: requests in plain words (T-A15.79, T-A2.115, T-A9.158, T-A14.51)

    /// A command of the app a request can ask for, with what it needs.
    public struct Command: Equatable, Sendable {
        public enum ID: String, CaseIterable, Sendable {
            case goToPage, zoom, rotatePages, deletePages, extractPages, insertBlankPage, compress, makeSearchable,
                 protect, export, find, summarise, print, slideshow, addPageNumbers, addWatermark, merge, split
        }
        public var id: ID
        /// Page numbers as typed ("2-4, 7"), empty = not given.
        public var pages = ""
        /// A number or word the command needs: zoom percent, rotation degrees, export format, text to find…
        public var value = ""
        public init(_ id: ID, pages: String = "", value: String = "") { self.id = id; self.pages = pages; self.value = value }

        /// Changes the document (asks before it runs).
        public var changesDocument: Bool { [.rotatePages, .deletePages, .insertBlankPage, .compress, .makeSearchable, .protect, .addPageNumbers, .addWatermark].contains(id) }
        public var summary: String {
            let p = pages.isEmpty ? L("all pages") : pages == "current" ? L("the current page") : String(format: L("pages %@"), pages)
            switch id {
            case .goToPage: return pages == "current" ? L("Stay on this page") : String(format: L("Go to page %@"), pages)
            case .zoom: return String(format: L("Zoom to %@%%"), value)
            case .rotatePages: return String(format: L("Rotate %@ by %@°"), p, value.isEmpty ? "90" : value)
            case .deletePages: return String(format: L("Delete %@"), p)
            case .extractPages: return String(format: L("Extract %@ into a new document"), p)
            case .insertBlankPage: return pages.isEmpty ? L("Insert a blank page at the end") : pages == "current" ? L("Insert a blank page after the current page") : String(format: L("Insert a blank page after page %@"), pages)
            case .compress: return L("Reduce the file size")
            case .makeSearchable: return L("Make the document searchable (OCR)")
            case .protect: return L("Protect the document with a password")
            case .export: return String(format: L("Export as %@"), value.isEmpty ? "Word" : value)
            case .find: return String(format: L("Find “%@”"), value)
            case .summarise: return L("Summarise the document")
            case .print: return L("Print")
            case .slideshow: return L("Start the slideshow")
            case .addPageNumbers: return L("Add page numbers")
            case .addWatermark: return String(format: L("Add the watermark “%@”"), value)
            case .merge: return L("Merge PDFs")
            case .split: return L("Split the document")
            }
        }
    }

    /// Reads a request with our own rules first (fast, predictable); asks the model only when they find nothing.
    /// Nil when the request isn't a command (it is then treated as a question about the document).
    public static func command(for request: String, engine: AIEngine?) async throws -> Command? {
        if let c = parseCommand(request) { return c }
        guard let engine, engine.availability == .available else { return nil }
        let names = Command.ID.allCases.map(\.rawValue).joined(separator: ", ")
        let ins = "You turn a request about a PDF into one command of an app. Commands: \(names). "
            + "Reply with exactly one line: 'command: NAME; pages: PAGES; value: VALUE' (pages as digits like 2-4,7, 'current' for this page, or empty for all; the second page is 2; value is a number, format or text, or empty). "
            + "If the request is a question about the document's content rather than a command, reply 'command: none'."
        let a = try await engine.respond(instructions: ins, prompt: request)
        return parseModelLine(a)
    }

    static func parseModelLine(_ a: String) -> Command? {
        var fields: [String: String] = [:]
        for part in a.replacingOccurrences(of: "\n", with: ";").split(separator: ";") {
            let kv = part.split(separator: ":", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            if kv.count == 2 { fields[kv[0].lowercased()] = kv[1] }
        }
        guard let name = fields["command"], let id = Command.ID.allCases.first(where: { $0.rawValue.lowercased() == name.lowercased() }) else { return nil }
        let raw = (fields["pages"] ?? "").lowercased()
        let pages = raw.contains("current") || raw.contains("this") ? "current" : raw.filter { $0.isNumber || $0 == "-" || $0 == "," }
        return Command(id, pages: pages, value: fields["value"].map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "\"' ")) } ?? "")
    }

    /// Our own rules for the common ways of asking (English).
    public static func parseCommand(_ request: String) -> Command? {
        let r = " " + request.lowercased().trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: ".!?"))) + " "
        func contains(_ w: String) -> Bool { r.contains(w) }
        // Page lists: "page 3", "pages 2-4", "pages 2 to 4 and 7", "first page", "last page".
        var pages = ""
        if let m = r.range(of: #"pages?\s+(\d+(?:\s*(?:-|–|to|through)\s*\d+)?(?:\s*(?:,|and)\s*\d+(?:\s*(?:-|–|to)\s*\d+)?)*)"#, options: .regularExpression) {
            pages = String(r[m]).replacingOccurrences(of: #"pages?\s+"#, with: "", options: .regularExpression)
                .replacingOccurrences(of: #"\s*(to|through|–)\s*"#, with: "-", options: .regularExpression)
                .replacingOccurrences(of: #"\s*(and|,)\s*"#, with: ",", options: .regularExpression)
                .replacingOccurrences(of: " ", with: "")
        } else if contains("last page") { pages = "^1" }
        else if let o = ["first", "second", "third", "fourth", "fifth", "sixth", "seventh", "eighth", "ninth", "tenth"].firstIndex(where: { contains(" \($0) page") }) { pages = String(o + 1) }
        else if r.range(of: #"\b(this|current|the|that) page\b"#, options: .regularExpression) != nil { pages = "current" }
        let number = r.range(of: #"\d+"#, options: .regularExpression).map { String(r[$0]) } ?? ""
        let quoted = r.range(of: #"[\"“'‘]([^\"”'’]+)[\"”'’]"#, options: .regularExpression).map { String(r[$0]).trimmingCharacters(in: CharacterSet(charactersIn: "\"“”'‘’")) }

        if contains("go to page") || contains("jump to page") || contains("show page") || contains("open page") { return Command(.goToPage, pages: pages.isEmpty ? number : pages) }
        if contains("zoom") { return Command(.zoom, value: number.isEmpty ? (contains("in") ? "150" : "100") : number) }
        if contains("rotate") || contains("turn ") {
            let deg = contains("180") || contains("upside down") ? "180" : (contains("left") || contains("counter") || contains("anticlockwise") ? "270" : "90")
            return Command(.rotatePages, pages: pages, value: deg)
        }
        if contains("delete") || contains("remove page") { if contains("page") { return Command(.deletePages, pages: pages.isEmpty ? "current" : pages) } }
        if contains("extract") && contains("page") { return Command(.extractPages, pages: pages) }
        if contains("blank page") || contains("empty page") { return Command(.insertBlankPage, pages: pages) }
        if contains("compress") || contains("smaller") || contains("reduce") && contains("size") { return Command(.compress) }
        if contains("ocr") || contains("searchable") || contains("recognise text") || contains("recognize text") { return Command(.makeSearchable) }
        if contains("password") || contains("protect") || contains("encrypt") { return Command(.protect) }
        if contains("watermark") { return Command(.addWatermark, value: quoted ?? "") }
        if contains("page number") { return Command(.addPageNumbers) }
        if contains("print") { return Command(.print) }
        if contains("slideshow") || contains("slide show") || contains("present") { return Command(.slideshow) }
        if contains("merge") || contains("combine") { return Command(.merge) }
        if contains("split") { return Command(.split) }
        if contains("summar") { return Command(.summarise) }
        for (word, fmt) in [("word", "Word"), ("docx", "Word"), ("excel", "Excel"), ("spreadsheet", "Excel"), ("powerpoint", "PowerPoint"),
                            ("text file", "Text"), ("plain text", "Text"), ("image", "Images"), ("png", "Images"), ("jpeg", "Images"), ("html", "HTML"), ("web page", "HTML")]
        where (contains("convert") || contains("export") || contains("save as") || contains(" to ")) && contains(word) {
            return Command(.export, value: fmt)
        }
        if (contains("find") || contains("search for")) , let q = quoted { return Command(.find, value: q) }
        return nil
    }
}
