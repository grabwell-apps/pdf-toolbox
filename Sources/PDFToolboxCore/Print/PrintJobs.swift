import Foundation
import PDFKit

/// Printing to our app (M19; T-A9.75–T-A9.80, T-A14.30, T-A10.25): an entry in the print dialog's PDF menu hands
/// the printed PDF to an inbox folder; the app then shows it in the Print Assistant, opens it, or saves it on its
/// own with a name made from a template.
public struct PrintSettings: Codable, Equatable, Sendable {
    public enum After: String, Codable, CaseIterable, Sendable {
        case assistant, openInApp, saveAutomatically
        public var title: String {
            switch self {
            case .assistant: return L("Show it in the Print Assistant")
            case .openInApp: return L("Open it as a new document")
            case .saveAutomatically: return L("Save it automatically")
            }
        }
    }
    /// What happens when the target file already exists (T-A9.76).
    public enum Clash: String, Codable, CaseIterable, Sendable {
        case ask, number, overwrite, append, prepend
        public var title: String {
            switch self {
            case .ask: return L("Ask for another name")
            case .number: return L("Add a number")
            case .overwrite: return L("Replace it")
            case .append: return L("Add the pages at its end")
            case .prepend: return L("Add the pages at its start")
            }
        }
    }
    public var after = After.assistant
    /// The folder automatic saving and the assistant's Save use (empty: Documents).
    public var folder = ""
    public var nameTemplate = "{title}"
    public var clash = Clash.number
    public var openAfterSaving = false
    public var revealAfterSaving = false
    /// The assistant closes once everything in it is saved.
    public var closeAssistantAfterSaving = false
    /// Joined jobs take the first job's name (otherwise the template's name with "combined").
    public var joinedTakesFirstName = true
    /// A saved automation run on every printed PDF before it is saved (watermark, page numbers, compress… T-A10.25).
    public var automation = ""
    /// A command the user typed, run after each automatic save with the saved file as its argument (T-A14.30).
    public var commandAfterSaving = ""
    /// Reads @@key:value@@ codes in printed documents (T-A9.78).
    public var controlCodes = false
    /// A last page that holds only control codes is left out.
    public var removeControlPage = true
    public init() {}
    public init(from decoder: Decoder) throws {
        self.init()
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func get<T: Decodable>(_ k: CodingKeys, _ v: inout T) { if let x = try? c.decode(T.self, forKey: k) { v = x } }
        get(.after, &after); get(.folder, &folder); get(.nameTemplate, &nameTemplate); get(.clash, &clash)
        get(.openAfterSaving, &openAfterSaving); get(.revealAfterSaving, &revealAfterSaving)
        get(.closeAssistantAfterSaving, &closeAssistantAfterSaving); get(.joinedTakesFirstName, &joinedTakesFirstName)
        get(.automation, &automation); get(.commandAfterSaving, &commandAfterSaving)
        get(.controlCodes, &controlCodes); get(.removeControlPage, &removeControlPage)
    }
}

/// One printed document waiting in the inbox or the assistant.
public struct PrintJob: Equatable, Identifiable, Sendable {
    public var id = UUID()
    /// The PDF in the inbox.
    public var file: URL
    /// The title the printing app gave the job.
    public var title: String
    /// The app that printed it, when known.
    public var app: String
    public var date: Date
    public var pages: Int
    /// The name it will be saved under (without extension); starts from the template.
    public var name: String
    /// Settings set by control codes in the document.
    public var codes: [String: String] = [:]
    public init(file: URL, title: String, app: String, date: Date, pages: Int, name: String) {
        self.file = file; self.title = title; self.app = app; self.date = date; self.pages = pages; self.name = name
    }
}

public enum PrintJobs {
    // MARK: the inbox

    /// The inbox folder the print menu entry writes to.
    public static func inbox(dataFolder: URL) -> URL { dataFolder.appendingPathComponent("Print Inbox", isDirectory: true) }

    /// Where the print menu entry leaves printed PDFs. macOS runs PDF menu entries in a sandbox that may only
    /// write to a few places (the temporary folders, Documents and Desktop), not to the app's data folder, so the
    /// entry hands jobs over through a folder of this user's own in /tmp, and the app moves them into its inbox.
    public static func staging(bundleID: String, user: uid_t = getuid()) -> URL {
        URL(fileURLWithPath: "/private/tmp/\(bundleID).print.\(user)", isDirectory: true)
    }

    /// True when `folder` is a real folder (not a link) that belongs to this user and no one else can open.
    public static func isPrivateFolder(_ folder: URL, user: uid_t = getuid()) -> Bool {
        guard let a = try? FileManager.default.attributesOfItem(atPath: folder.path),
              a[.type] as? FileAttributeType == .typeDirectory,
              (a[.ownerAccountID] as? NSNumber)?.uint32Value == user,
              let mode = (a[.posixPermissions] as? NSNumber)?.intValue else { return false }
        return mode & 0o077 == 0
    }

    /// Makes the hand-over folder (private to this user) when it isn't there; false when something else is.
    @discardableResult
    public static func prepareStaging(_ staging: URL) -> Bool {
        if !FileManager.default.fileExists(atPath: staging.path) {
            try? FileManager.default.createDirectory(at: staging, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        }
        return isPrivateFolder(staging)
    }

    /// Moves complete jobs (a PDF and its .info file) from the hand-over folder into the inbox; returns how many.
    /// Nothing is read from a folder that isn't this user's own.
    @discardableResult
    public static func collect(from staging: URL, into inbox: URL) -> Int {
        guard isPrivateFolder(staging) else { return 0 }
        let fm = FileManager.default
        let pdfs = ((try? fm.contentsOfDirectory(at: staging, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.pathExtension.lowercased() == "pdf" }
        guard !pdfs.isEmpty else { return 0 }
        try? fm.createDirectory(at: inbox, withIntermediateDirectories: true)
        var n = 0
        for pdf in pdfs {
            let id = pdf.deletingPathExtension().lastPathComponent
            var base = id, k = 1
            while fm.fileExists(atPath: inbox.appendingPathComponent(base + ".pdf").path) { k += 1; base = "\(id)-\(k)" }
            let info = pdf.deletingPathExtension().appendingPathExtension("info")
            // The .info file goes first, so the inbox never shows a job without its title.
            if fm.fileExists(atPath: info.path) { try? fm.moveItem(at: info, to: inbox.appendingPathComponent(base + ".info")) }
            if (try? fm.moveItem(at: pdf, to: inbox.appendingPathComponent(base + ".pdf"))) != nil { n += 1 }
        }
        return n
    }

    /// The print menu entry: a small shell script macOS runs with the job's title, options and PDF path. It copies
    /// the PDF and its title (and the name of the app in front, which is the one printing) into the hand-over
    /// folder and starts the app, which takes the job into its inbox.
    public static func serviceScript(staging: URL, bundleID: String, appName: String) -> String {
        """
        #!/bin/sh
        # Sends a printed document to \(appName). Added from its Print Assistant; remove it there or delete this file.
        staging='\(staging.path.replacingOccurrences(of: "'", with: "'\\''"))'
        umask 077
        [ -e "$staging" ] || mkdir -m 700 "$staging" || exit 1
        # Only a folder of our own: never a link, never someone else's.
        { [ -d "$staging" ] && [ ! -L "$staging" ] && [ -O "$staging" ]; } || exit 1
        id="$(date +%Y%m%d-%H%M%S)-$$"
        cp "$3" "$staging/$id.part" || exit 1
        # The app in front is the one printing. Newer systems print its name in quotes on the first line, older
        # ones as "LSDisplayName"="name".
        info="$(/usr/bin/lsappinfo info -only name "$(/usr/bin/lsappinfo front)" 2>/dev/null)"
        front="$(printf '%s\\n' "$info" | sed -n 's/.*="\\(.*\\)"$/\\1/p' | head -n 1)"
        [ -n "$front" ] || front="$(printf '%s\\n' "$info" | sed -n '1s/^[[:space:]]*"\\([^"]*\\)".*/\\1/p')"
        printf '%s\\n%s\\n' "$1" "$front" > "$staging/$id.info"
        mv "$staging/$id.part" "$staging/$id.pdf"
        /usr/bin/open -b '\(bundleID)'
        exit 0
        """
    }

    /// The name of the entry in the print dialog's PDF menu.
    public static func serviceName(appName: String) -> String { String(format: L("Send to %@"), appName) }

    /// Writes the entry into `folder` (~/Library/PDF Services for the real thing); returns its file.
    @discardableResult
    public static func installService(folder: URL, staging: URL, bundleID: String, appName: String) throws -> URL {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent(serviceName(appName: appName))
        try serviceScript(staging: staging, bundleID: bundleID, appName: appName).write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        return url
    }

    public static func removeService(folder: URL, appName: String) throws {
        let url = folder.appendingPathComponent(serviceName(appName: appName))
        if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
    }

    public static func serviceInstalled(folder: URL, appName: String) -> Bool {
        FileManager.default.fileExists(atPath: folder.appendingPathComponent(serviceName(appName: appName)).path)
    }

    /// The jobs waiting in the inbox, oldest first (half-copied files are left for the next look).
    public static func waiting(in inbox: URL, settings: PrintSettings, now: Date = Date()) -> [PrintJob] {
        let files = ((try? FileManager.default.contentsOfDirectory(at: inbox, includingPropertiesForKeys: [.creationDateKey])) ?? [])
            .filter { $0.pathExtension.lowercased() == "pdf" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        return files.compactMap { job(file: $0, settings: settings, now: now) }
    }

    /// Reads one PDF of the inbox (and its .info file) as a job.
    public static func job(file: URL, settings: PrintSettings, now: Date = Date()) -> PrintJob? {
        guard let doc = PDFDocument(url: file) else { return nil }
        let info = (try? String(contentsOf: file.deletingPathExtension().appendingPathExtension("info"), encoding: .utf8))?
            .components(separatedBy: "\n") ?? []
        let rawTitle = info.first.flatMap { $0.isEmpty ? nil : $0 } ?? file.deletingPathExtension().lastPathComponent
        let app = info.count > 1 ? info[1] : ""
        let date = ((try? file.resourceValues(forKeys: [.creationDateKey]))?.creationDate) ?? now
        var j = PrintJob(file: file, title: documentName(rawTitle, app: app), app: app, date: date, pages: doc.pageCount, name: "")
        if settings.controlCodes { j.codes = ControlCodes.find(in: doc) }
        j.name = j.codes["filename"].map { NameTemplate.safe(($0 as NSString).deletingPathExtension) }
            ?? PrintNaming.expand(settings.nameTemplate, job: j, counter: 1)
        return j
    }

    /// Removes a job's files from the inbox.
    public static func discard(_ j: PrintJob) {
        try? FileManager.default.removeItem(at: j.file)
        try? FileManager.default.removeItem(at: j.file.deletingPathExtension().appendingPathExtension("info"))
    }

    /// The document's name from the job title: app names around it and a file extension go ("Microsoft Word -
    /// Report.docx" → "Report").
    public static func documentName(_ title: String, app: String) -> String {
        var t = title.trimmingCharacters(in: .whitespaces)
        for sep in [" - ", " — ", " – "] {
            if !app.isEmpty, t.hasPrefix(app + sep) { t = String(t.dropFirst(app.count + sep.count)) }
            if !app.isEmpty, t.hasSuffix(sep + app) { t = String(t.dropLast(app.count + sep.count)) }
        }
        for prefix in ["Microsoft Word - ", "Microsoft Excel - ", "Microsoft PowerPoint - ", "Microsoft Outlook - "] where t.hasPrefix(prefix) {
            t = String(t.dropFirst(prefix.count))
        }
        let ext = (t as NSString).pathExtension.lowercased()
        if ["docx", "doc", "xlsx", "xls", "pptx", "ppt", "pages", "numbers", "key", "txt", "rtf", "html", "htm", "pdf", "md", "odt"].contains(ext) {
            t = (t as NSString).deletingPathExtension
        }
        return t.isEmpty ? L("Printed document") : t
    }

    // MARK: saving (T-A9.76, T-A9.80)

    public enum SaveProblem: Error, CustomStringConvertible {
        case exists(URL)
        case cantAdd(String)
        public var description: String {
            switch self {
            case .exists(let u): return String(format: L("“%@” already exists."), u.lastPathComponent)
            case .cantAdd(let why): return why
            }
        }
    }

    /// Why pages can't be added to an existing file, or nil when they can: protected, signed and PDF/A files stay
    /// as they are.
    public static func cantAddTo(_ existing: Data) -> String? {
        guard let f = try? PDFFile(data: existing) else { return L("The existing file isn’t a PDF that can be read.") }
        if f.security != nil { return L("The existing file has a password or permissions, so pages aren’t added to it.") }
        if PDFOptimizer.isSigned(f) { return L("The existing file is signed; adding pages would break its signatures.") }
        if existing.range(of: Data("pdfaid:part".utf8)) != nil { return L("The existing file is PDF/A; adding pages would break its conformance.") }
        return nil
    }

    /// Saves `data` at `url` as `clash` says; returns the file written. `.ask` throws `exists` when the name is
    /// taken, so the app can ask.
    @discardableResult
    public static func save(_ data: Data, to url: URL, clash: PrintSettings.Clash, producer: String) throws -> URL {
        let fm = FileManager.default
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard fm.fileExists(atPath: url.path) else { try data.write(to: url, options: .atomic); return url }
        switch clash {
        case .ask: throw SaveProblem.exists(url)
        case .overwrite: try data.write(to: url, options: .atomic); return url
        case .number:
            let u = OutputNaming.freeURL(directory: url.deletingLastPathComponent(), base: url.deletingPathExtension().lastPathComponent, suffix: nil, ext: url.pathExtension)
            try data.write(to: u, options: .atomic); return u
        case .append, .prepend:
            let old = try Data(contentsOf: url)
            if let why = cantAddTo(old) { throw SaveProblem.cantAdd(why) }
            let a = PageInput(file: try PDFFile(data: old), name: url.lastPathComponent), b = PageInput(file: try PDFFile(data: data), name: L("Printed"))
            var o = MergeOptions(); o.bookmarks = .none
            let out = try PageTools.merge(clash == .append ? [a, b] : [b, a], options: o, producer: producer)
            try out.write(to: url, options: .atomic)
            return url
        }
    }

    /// Several jobs joined into one PDF in the order given (T-A9.80).
    public static func combine(_ jobs: [PrintJob], producer: String) throws -> Data {
        let inputs = try jobs.map { PageInput(file: try PDFFile(data: Data(contentsOf: $0.file)), name: $0.name) }
        var o = MergeOptions(); o.bookmarks = .perFile
        return try PageTools.merge(inputs, options: o, producer: producer)
    }

    /// The printed PDF made ready to save: a control page left out, document properties from codes, then the
    /// automation's steps (T-A9.78, T-A10.25).
    public static func prepare(_ j: PrintJob, settings: PrintSettings, automation: Automation?, context: BatchContext) throws -> Data {
        var data = try Data(contentsOf: j.file)
        var steps: [BatchStep] = []
        if settings.controlCodes, settings.removeControlPage, j.pages > 1, let doc = PDFDocument(data: data),
           let last = doc.page(at: doc.pageCount - 1), ControlCodes.onlyCodes(last.string ?? "") {
            steps.append(.deletePages(String(doc.pageCount)))
        }
        var meta = BatchStep.MetadataEdit()
        meta.title = j.codes["title"]; meta.author = j.codes["author"]; meta.subject = j.codes["subject"]; meta.keywords = j.codes["keywords"]
        if meta.title != nil || meta.author != nil || meta.subject != nil || meta.keywords != nil { steps.append(.metadata(meta)) }
        steps += automation?.steps.filter(\.enabled).map(\.step) ?? []
        guard !steps.isEmpty else { return data }
        let (out, _) = try BatchRunner.process(URL(fileURLWithPath: "/printed.pdf"), data: data, steps: steps, context: context)
        if let pdf = out.first(where: { $0.ext.lowercased() == "pdf" }) { data = pdf.data }
        return data
    }

    /// Where a job is saved: the code's folder (when it exists), else the settings' folder, else Documents.
    public static func folder(for j: PrintJob, settings: PrintSettings) -> URL {
        var isDir: ObjCBool = false
        if let f = j.codes["folder"].map({ ($0 as NSString).expandingTildeInPath }), FileManager.default.fileExists(atPath: f, isDirectory: &isDir), isDir.boolValue {
            return URL(fileURLWithPath: f, isDirectory: true)
        }
        if !settings.folder.isEmpty { return URL(fileURLWithPath: settings.folder, isDirectory: true) }
        return FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    }
}

/// File-name macros for printed PDFs (T-A9.77). Fields in braces: {title} the document's name, {app} the app that
/// printed, {date} and {time} (with a format after a colon, e.g. {date:d MMM yyyy}), {computer}, {user},
/// {pages}, {n} a counter ({n:3} pads), {env:NAME} an environment variable.
public enum PrintNaming {
    public static let fields = ["{title}", "{app}", "{date}", "{time}", "{computer}", "{user}", "{pages}", "{n}", "{env:HOME}"]

    public static func expand(_ template: String, job: PrintJob, counter: Int, computer: String = Host.current().localizedName ?? "",
                              user: String = NSUserName(), environment: [String: String] = ProcessInfo.processInfo.environment) -> String {
        var out = ""
        var rest = Substring(template)
        while let open = rest.firstIndex(of: "{") {
            out += rest[..<open]
            guard let close = rest[open...].firstIndex(of: "}") else { out += rest[open...]; rest = ""; break }
            let field = String(rest[rest.index(after: open)..<close])
            let parts = field.split(separator: ":", maxSplits: 1).map(String.init)
            let df = DateFormatter(); df.locale = Locale(identifier: "en_US_POSIX")
            let value: String?
            switch parts.first?.lowercased() ?? "" {
            case "title": value = job.title
            case "app": value = job.app
            case "date": df.dateFormat = parts.count > 1 ? parts[1] : "yyyy-MM-dd"; value = df.string(from: job.date)
            case "time": df.dateFormat = parts.count > 1 ? parts[1] : "HH-mm-ss"; value = df.string(from: job.date)
            case "computer": value = computer
            case "user": value = user
            case "pages": value = String(job.pages)
            case "n":
                let digits = parts.count > 1 ? Int(parts[1]) ?? 1 : 1
                let s = String(counter)
                value = String(repeating: "0", count: max(0, digits - s.count)) + s
            case "env": value = parts.count > 1 ? environment[parts[1]] ?? "" : ""
            default: value = nil
            }
            out += value ?? "{\(field)}"
            rest = rest[rest.index(after: close)...]
        }
        out += rest
        let safe = NameTemplate.safe(out)
        return safe.isEmpty ? NameTemplate.safe(job.title) : safe
    }

    /// Characters in the template's fixed text that a file name can't hold (they become dashes).
    public static func badCharacters(_ template: String) -> String {
        var fixed = "", depth = 0
        for ch in template { if ch == "{" { depth += 1 } else if ch == "}" { depth = max(0, depth - 1) } else if depth == 0 { fixed.append(ch) } }
        let bad = Set("/:\\?%*|\"<>")
        return String(Set(fixed.filter { bad.contains($0) }).sorted())
    }
}

/// Control codes in printed documents (T-A9.78): text such as @@filename:Invoice 42@@ sets how the job is saved.
/// Known keys: filename, folder, title, author, subject, keywords, action (save, assistant, open), clash (number,
/// overwrite, append, prepend, ask), automation. Codes never run commands.
public enum ControlCodes {
    public static let keys: Set<String> = ["filename", "folder", "title", "author", "subject", "keywords", "action", "clash", "automation"]

    public static func find(_ text: String) -> [String: String] {
        var out: [String: String] = [:]
        var rest = Substring(text)
        while let open = rest.range(of: "@@") {
            let after = rest[open.upperBound...]
            guard let close = after.range(of: "@@") else { break }
            let body = after[..<close.lowerBound]
            if let colon = body.firstIndex(of: ":"), !body.contains("\n") {
                let k = body[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
                let v = body[body.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                if keys.contains(k), !v.isEmpty { out[k] = v }
                rest = after[close.upperBound...]
            } else {
                rest = after
            }
        }
        return out
    }

    public static func find(in doc: PDFDocument) -> [String: String] {
        var out: [String: String] = [:]
        for i in 0..<doc.pageCount { for (k, v) in find(doc.page(at: i)?.string ?? "") { out[k] = v } }
        return out
    }

    /// True when a page's text is nothing but codes.
    public static func onlyCodes(_ text: String) -> Bool {
        var t = text
        var found = false
        while let open = t.range(of: "@@"), let close = t[open.upperBound...].range(of: "@@") {
            t.removeSubrange(open.lowerBound..<close.upperBound); found = true
        }
        return found && t.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}
