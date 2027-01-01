import Foundation
import PDFKit

/// Where a batch writes its results and what happens to the originals (T-A14.36, T-A14.54).
public struct BatchOutput: Codable, Equatable, Sendable {
    public enum Folder: String, Codable, CaseIterable, Sendable {
        /// Next to each original.
        case beside
        /// A folder chosen once.
        case chosen
        /// A subfolder next to each original ("Processed").
        case subfolder
        /// Over the original (asked first in the window).
        case replaceOriginal
    }
    /// What happens when a result's name is taken. `ask` asks for each clash, with "the same for the rest"
    public enum Conflict: String, Codable, CaseIterable, Sendable { case keepBoth, overwrite, skip, ask }
    public enum SourceAfter: String, Codable, CaseIterable, Sendable { case keep, trash, move }

    public var folder = Folder.beside
    public var chosenPath = ""
    public var subfolderName = "Processed"
    public var name = NameTemplate("{name}-{tool}")
    public var conflict = Conflict.keepBoth
    /// A time-stamped subfolder for each run ("Run 2026-12-31 14-05").
    public var folderPerRun = false
    public var sourceAfter = SourceAfter.keep
    public var movePath = ""
    /// The first file that fails stops the run; the rest are left unprocessed (carrying on
    /// is the default).
    public var stopOnFailure = false
    /// A text log of each run is saved with the results ("<title> log <date time>.txt").
    public var saveLog = false
    public init() {}

    /// Where the log of a run goes: the chosen folder, or the results' folder of the first file.
    public func logFolder(firstInput: URL?) -> URL? {
        switch folder {
        case .chosen where !chosenPath.isEmpty: return URL(fileURLWithPath: chosenPath, isDirectory: true)
        case .subfolder: return firstInput?.deletingLastPathComponent().appendingPathComponent(NameTemplate.safe(subfolderName.isEmpty ? "Processed" : subfolderName), isDirectory: true)
        default: return firstInput?.deletingLastPathComponent()
        }
    }

    private enum K: String, CodingKey { case folder, chosenPath, subfolderName, name, conflict, folderPerRun, sourceAfter, movePath, stopOnFailure, saveLog }
    /// Settings saved by an earlier version lack the newer keys: those get their defaults.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: K.self)
        func v<T: Decodable>(_ k: K, _ d: T) -> T { ((try? c.decodeIfPresent(T.self, forKey: k)) ?? nil) ?? d }
        folder = v(.folder, folder); chosenPath = v(.chosenPath, chosenPath); subfolderName = v(.subfolderName, subfolderName)
        name = v(.name, name); conflict = v(.conflict, conflict); folderPerRun = v(.folderPerRun, folderPerRun)
        sourceAfter = v(.sourceAfter, sourceAfter); movePath = v(.movePath, movePath); stopOnFailure = v(.stopOnFailure, stopOnFailure)
        saveLog = v(.saveLog, saveLog)
    }
}

/// The answer to a name clash when the run asks (`Conflict.ask`).
public enum ConflictAnswer: Sendable { case replace, keepBoth, skip, stop }

/// What a run needs from its surroundings: the app or the command line.
public struct BatchContext {
    public var producer: String
    public var ocrEngine: OCREngine?
    /// The password for a protected input (asked or given on the command line); nil skips the file.
    public var password: (URL) -> String? = { _ in nil }
    /// For the Protect step: never stored with the steps.
    public var newPasswords: (user: String, owner: String?)?
    /// Makes a PDF from another kind of file (pictures, text, Office through the installed apps); nil skips them.
    public var convert: ((URL) throws -> Data)?
    /// Signed files are skipped (their signatures would break) unless this is true.
    public var changeSignedFiles = false
    /// A failed file is tried once more after repairing it (T-A14.4).
    public var lenientRetry = true
    /// Files processed at the same time (T-A14.42).
    public var parallel = 1
    /// Moves a file to the Trash (the gateway's, so tests never touch the real Trash).
    public var trash: (URL) throws -> Void = { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) }
    /// Asked when a result's name is taken and the output says `ask`: (existing file) → answer and "for the rest".
    /// Nil (no one to ask, e.g. a watch folder) keeps both.
    public var askConflict: ((URL) -> (ConflictAnswer, forAll: Bool))?
    /// A Pause step reached for a file: (message, file name, step index) → true to go on, false to stop the run.
    /// Nil (no one to ask) goes on without stopping.
    public var pause: ((String, String, Int) -> Bool)?
    public init(producer: String) { self.producer = producer }
}

/// The outcome of a run (T-A14.38): one entry per input, with what was written and why a file was skipped.
public struct BatchReport: Sendable {
    public enum Status: String, Sendable { case done, skipped, failed, stopped }
    public struct Entry: Sendable {
        public var input: URL
        public var status: Status
        public var outputs: [URL] = []
        public var message = ""
        public var seconds = 0.0
        public var sizeBefore = 0
        public var sizeAfter = 0
        public var pages = 0
        public var retried = false
    }
    public var title = ""
    public var steps: [String] = []
    public var entries: [Entry] = []
    public var started = Date()
    public var finished = Date()
    public var stopped = false
    /// The log file saved with the results (BatchOutput.saveLog), or why it couldn't be saved.
    public var logFile: URL?
    public var logProblem = ""

    public func count(_ s: Status) -> Int { entries.filter { $0.status == s }.count }
    public var outputs: [URL] { entries.flatMap(\.outputs) }

    /// "3 done, 1 skipped, 0 failed".
    public var summary: String {
        String(format: L("%d done, %d skipped, %d failed"), count(.done), count(.skipped), count(.failed)) + (stopped ? " " + L("(stopped)") : "")
    }

    /// The log as text: the run's steps and settings, then a line per file (T-A14.38).
    public var text: String {
        let df = DateFormatter(); df.dateStyle = .medium; df.timeStyle = .medium
        var s = (title.isEmpty ? L("Batch run") : title) + "\n"
        s += String(format: L("Started %@, finished %@"), df.string(from: started), df.string(from: finished)) + "\n"
        s += L("Steps:") + " " + steps.joined(separator: " → ") + "\n"
        s += summary + "\n\n"
        for e in entries {
            var line = "[\(e.status.rawValue)] \(e.input.path)"
            if !e.outputs.isEmpty { line += " → " + e.outputs.map(\.lastPathComponent).joined(separator: ", ") }
            if !e.message.isEmpty { line += " — " + e.message }
            if e.status == .done { line += String(format: " (%d %@, %@ → %@, %.1f s)", e.pages, L("pages"), Self.size(e.sizeBefore), Self.size(e.sizeAfter), e.seconds) }
            if e.retried { line += " " + L("(repaired first)") }
            s += line + "\n"
        }
        return s
    }
    /// The same as a table (status, input, outputs, message, pages, sizes, seconds).
    public var csv: String {
        func q(_ s: String) -> String { "\"" + s.replacingOccurrences(of: "\"", with: "\"\"") + "\"" }
        var s = "status,input,outputs,message,pages,size_before,size_after,seconds\n"
        for e in entries {
            s += [e.status.rawValue, q(e.input.path), q(e.outputs.map(\.path).joined(separator: "; ")), q(e.message),
                  String(e.pages), String(e.sizeBefore), String(e.sizeAfter), String(format: "%.2f", e.seconds)].joined(separator: ",") + "\n"
        }
        return s
    }
    static func size(_ n: Int) -> String { ByteCountFormatter.string(fromByteCount: Int64(n), countStyle: .file) }
}

public enum BatchError: Error, CustomStringConvertible {
    case skipped(String)
    case failed(String)
    /// The user stopped the run at a prompt (a name clash or a Pause step).
    case stopped(String)
    public var description: String { switch self { case .skipped(let s), .failed(let s), .stopped(let s): s } }
}

/// Runs steps over files, skipping what can't be changed and carrying on (T-A14.1, T-A14.37).
public enum BatchRunner {
    /// `progress(done, total, current file)`; `cancelled()` is asked between files.
    public static func run(_ inputs: [URL], steps: [BatchStep], output: BatchOutput, context: BatchContext, title: String = "",
                           progress: @escaping (Int, Int, String) -> Void = { _, _, _ in },
                           cancelled: @escaping () -> Bool = { false }) -> BatchReport {
        var report = BatchReport()
        report.title = title
        report.steps = steps.map(\.title)
        report.started = Date()
        let lock = NSLock()
        var entries = [BatchReport.Entry?](repeating: nil, count: inputs.count)
        var reserved = Set<String>()
        var done = 0
        var halt = false          // set by Stop at a prompt or by the first failure with stopOnFailure
        var conflictForAll: ConflictAnswer?
        let resolve: (URL) -> ConflictAnswer = { existing in
            if let a = conflictForAll { return a }
            guard let ask = context.askConflict else { return .keepBoth }
            let (a, all) = ask(existing)
            if all { conflictForAll = a }
            return a
        }
        let runFolder: String? = output.folderPerRun ? {
            let df = DateFormatter(); df.locale = Locale(identifier: "en_US_POSIX"); df.dateFormat = "yyyy-MM-dd HH-mm-ss"
            return L("Run") + " " + df.string(from: report.started)
        }() : nil
        let toolName = steps.count == 1 ? steps[0].suffix : L("processed")

        func one(_ i: Int) {
            let url = inputs[i]
            lock.lock(); let halted = halt; lock.unlock()
            if halted || cancelled() {
                lock.lock(); entries[i] = .init(input: url, status: .stopped, message: L("Not processed: the run was stopped.")); lock.unlock()
                return
            }
            progress(done, inputs.count, url.lastPathComponent)
            let t0 = Date()
            var e = BatchReport.Entry(input: url, status: .done)
            do {
                let original = try Data(contentsOf: url)
                e.sizeBefore = original.count
                var produced: [(name: String, ext: String, data: Data)] = []
                var pages = 0
                do {
                    (produced, pages) = try process(url, data: original, steps: steps, context: context)
                } catch BatchError.failed(let why) where context.lenientRetry && url.pathExtension.lowercased() == "pdf" {
                    // Lenient retry: repair the file, then try once more (T-A14.4).
                    guard let fixed = Repair.repaired(original, password: context.password(url), producer: context.producer) else { throw BatchError.failed(why) }
                    (produced, pages) = try process(url, data: fixed, steps: steps, context: context)
                    e.retried = true
                }
                e.pages = pages
                for (k, p) in produced.enumerated() {
                    lock.lock()
                    let target = destination(for: url, part: produced.count > 1 ? k + 1 : nil, partName: p.name, ext: p.ext, output: output,
                                             runFolder: runFolder, tool: toolName, index: i, pages: pages, reserved: &reserved, resolve: resolve)
                    lock.unlock()
                    guard let t = target.url else {
                        if target.stop { throw BatchError.stopped(L("Stopped at a name clash; nothing was saved for this file.")) }
                        throw BatchError.skipped(L("A file with the output name exists already."))
                    }
                    try FileManager.default.createDirectory(at: t.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try p.data.write(to: t, options: .atomic)
                    e.outputs.append(t)
                    e.sizeAfter += p.data.count
                }
                if output.folder != .replaceOriginal {
                    switch output.sourceAfter {
                    case .keep: break
                    case .trash: try context.trash(url)
                    case .move:
                        let dir = URL(fileURLWithPath: output.movePath, isDirectory: true)
                        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                        try FileManager.default.moveItem(at: url, to: OutputNaming.freeURL(directory: dir, base: url.deletingPathExtension().lastPathComponent,
                                                                                             suffix: nil, ext: url.pathExtension))
                    }
                }
            } catch BatchError.skipped(let why) {
                e.status = .skipped; e.message = why
            } catch BatchError.stopped(let why) {
                e.status = .stopped; e.message = why
                lock.lock(); halt = true; lock.unlock()
            } catch {
                e.status = .failed; e.message = (error as? BatchError)?.description ?? String(describing: error)
                if output.stopOnFailure { lock.lock(); halt = true; lock.unlock() }
            }
            e.seconds = Date().timeIntervalSince(t0)
            lock.lock(); entries[i] = e; done += 1; lock.unlock()
            progress(done, inputs.count, url.lastPathComponent)
        }

        if context.parallel > 1 && inputs.count > 1 {
            let q = OperationQueue()
            q.maxConcurrentOperationCount = context.parallel
            for i in inputs.indices { q.addOperation { one(i) } }
            q.waitUntilAllOperationsAreFinished()
        } else {
            for i in inputs.indices { one(i) }
        }
        report.entries = entries.compactMap { $0 }
        report.stopped = report.entries.contains { $0.status == .stopped }
        report.finished = Date()
        if output.saveLog, let dir = output.logFolder(firstInput: inputs.first) {
            let df = DateFormatter(); df.locale = Locale(identifier: "en_US_POSIX"); df.dateFormat = "yyyy-MM-dd HH-mm-ss"
            let base = NameTemplate.safe((title.isEmpty ? L("Batch run") : title) + " " + L("log") + " " + df.string(from: report.started))
            do {
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                let u = OutputNaming.freeURL(directory: dir, base: base, suffix: nil, ext: "txt")
                try report.text.write(to: u, atomically: true, encoding: .utf8)
                report.logFile = u
            } catch {
                report.logProblem = String(format: L("The log couldn’t be saved in “%@”: %@"), dir.path, error.localizedDescription)
            }
        }
        return report
    }

    /// Reasons a run can't start, in the order they matter; empty = it can start: missing files or
    /// folders, and settings that would have to overwrite existing files.
    public static func preflight(_ inputs: [URL], steps: [BatchStep], output o: BatchOutput) -> [String] {
        let fm = FileManager.default
        var p: [String] = []
        if inputs.isEmpty { p.append(L("Add the files to process.")) }
        if steps.isEmpty { p.append(L("Add at least one step.")) }
        let missing = inputs.filter { !fm.fileExists(atPath: $0.path) }
        if !missing.isEmpty {
            let names = missing.prefix(3).map { "“\($0.lastPathComponent)”" }.joined(separator: ", ")
            p.append(missing.count > 3 ? String(format: L("%@ and %d more files can’t be found."), names, missing.count - 3)
                                       : String(format: L("Can’t be found: %@."), names))
        }
        if o.folder == .chosen {
            var isDir: ObjCBool = false
            if o.chosenPath.isEmpty { p.append(L("Choose the output folder.")) }
            else if !fm.fileExists(atPath: o.chosenPath, isDirectory: &isDir) || !isDir.boolValue {
                p.append(String(format: L("The output folder “%@” doesn’t exist."), o.chosenPath))
            } else if !fm.isWritableFile(atPath: o.chosenPath) {
                p.append(String(format: L("The output folder “%@” can’t be written to."), o.chosenPath))
            }
        }
        if o.sourceAfter == .move && o.folder != .replaceOriginal && o.movePath.isEmpty { p.append(L("Choose the folder the originals are moved to.")) }
        if o.folder != .replaceOriginal && o.name.pattern.trimmingCharacters(in: .whitespaces).isEmpty { p.append(L("The file name pattern is empty.")) }
        // Results that would be saved under their own original's name.
        let keepsKind: Bool = { switch steps.last { case .export?, .split?: false; default: true } }()
        if o.folder != .replaceOriginal, !o.folderPerRun, o.conflict != .keepBoth, keepsKind {
            var plain = o; plain.conflict = .overwrite; plain.name.continueNumbering = false
            let onOriginal = inputs.enumerated().contains { i, u in
                guard u.pathExtension.lowercased() == "pdf" else { return false }
                var reserved = Set<String>()
                let d = destination(for: u, part: nil, partName: "", ext: "pdf", output: plain, runFolder: nil, tool: steps.count == 1 ? steps[0].suffix : L("processed"),
                                    index: i, pages: 0, reserved: &reserved)
                return d.url?.standardizedFileURL.path == u.standardizedFileURL.path
            }
            if onOriginal {
                p.append(o.conflict == .skip
                    ? L("Each result would get its original’s name, so nothing would be saved. Change the name pattern or the folder.")
                    : L("These settings would save results over their originals. Choose “Replace the originals” to do that on purpose, or change the name pattern or the folder."))
            }
        }
        return p
    }

    /// Opens one input and applies the steps. Returns the files to write (name part, extension, bytes) and the page count.
    static func process(_ url: URL, data input: Data, steps: [BatchStep], context: BatchContext) throws -> ([(name: String, ext: String, data: Data)], Int) {
        var data = input
        let name = url.lastPathComponent
        if url.pathExtension.lowercased() != "pdf" || !data.starts(with: Data("%PDF".utf8)) && data.range(of: Data("%PDF".utf8), in: 0..<min(1024, data.count)) == nil {
            guard let convert = context.convert else { throw BatchError.skipped(L("Not a PDF.")) }
            do { data = try convert(url) } catch { throw BatchError.skipped(String(format: L("Couldn’t be made into a PDF: %@"), String(describing: error))) }
        }
        var password: String?
        func open(_ d: Data) throws -> PDFFile {
            let f: PDFFile
            do { f = try PDFFile(data: d) } catch { throw BatchError.failed(L("The file is damaged or isn’t a PDF.")) }
            if f.needsPassword {
                if password == nil { password = context.password(url) }
                guard let pw = password, f.authenticate(password: pw) else {
                    throw BatchError.skipped(password == nil ? L("Protected with a password, and none was given.") : L("The password given doesn’t open it."))
                }
            }
            return f
        }
        var f = try open(data)
        if steps.contains(where: \.modifies) {
            if !SignatureValidator.signatureValues(f).isEmpty && !context.changeSignedFiles {
                throw BatchError.skipped(L("Signed: changing it would break the signature."))
            }
            if AttachmentTools.isPortfolio(f) { throw BatchError.skipped(L("A portfolio: flatten it first to work on its files.")) }
        }
        var outputs: [(name: String, ext: String, data: Data)] = []
        for (k, step) in steps.enumerated() {
            do {
                switch step {
                case .export(let e):
                    guard k == steps.count - 1 else { throw BatchError.failed(L("Export must be the last step.")) }
                    outputs = try export(data, password: password, as: e)
                    return (outputs, f.pageCount)
                case .pause(let message):
                    if let ask = context.pause, !ask(message, name, k) { throw BatchError.stopped(L("Stopped at a pause.")) }
                case .split(let n):
                    guard n > 0 else { throw BatchError.failed(L("Split needs a number of pages.")) }
                    let parts = stride(from: 0, to: f.pageCount, by: n).map { Array($0..<min($0 + n, f.pageCount)) }
                    let made = try PageTools.split(PageInput(file: f, name: name, pages: nil), parts: parts, producer: context.producer)
                    if k == steps.count - 1 { return (made.enumerated().map { (String($0.offset + 1), "pdf", $0.element.data) }, f.pageCount) }
                    // Later steps work on the first part only when split isn't last; refuse that to stay predictable.
                    throw BatchError.failed(L("Split must be the last step (or followed only by nothing)."))
                default:
                    data = try apply(step, f, data: data, password: password, name: name, context: context)
                    // A file protected by this run opens with the password just set.
                    if case .protect = step, let pw = context.newPasswords { password = (pw.owner ?? "").isEmpty ? pw.user : pw.owner }
                    f = try open(data)
                }
            } catch let e as BatchError { throw e } catch {
                throw BatchError.failed("\(step.title): \(String(describing: error))")
            }
        }
        return ([("", "pdf", data)], f.pageCount)
    }

    static func apply(_ step: BatchStep, _ f: PDFFile, data: Data, password: String?, name: String, context: BatchContext) throws -> Data {
        let producer = context.producer
        func pages(_ text: String) throws -> [Int] {
            if text.trimmingCharacters(in: .whitespaces).isEmpty { return Array(0..<f.pageCount) }
            do { return try PageRange.parse(text, pageCount: f.pageCount).pages } catch { throw BatchError.skipped(String(describing: error)) }
        }
        switch step {
        case .compress(let o):
            return try PDFOptimizer.optimize(f, data: data, options: o, producer: producer, name: name).data
        case .makeSearchable(let o):
            guard let engine = context.ocrEngine else { throw BatchError.failed(L("Text recognition isn’t available.")) }
            return try OCRProcessor.makeSearchable(f, data: data, password: password, options: o, engine: engine, producer: producer, name: name).data
        case .rotate(let d, let p):
            let chosen = Set(try pages(p))
            let out = (0..<f.pageCount).map { chosen.contains($0) ? OutPage(f, $0).rotated(by: d) : OutPage(f, $0) }
            return try PageTools.rewrite(f, name: name, pages: out, producer: producer)
        case .deletePages(let p):
            let gone = Set(try pages(p))
            guard gone.count < f.pageCount else { throw BatchError.skipped(L("Every page would be deleted.")) }
            return try PageTools.rewrite(f, name: name, pages: (0..<f.pageCount).filter { !gone.contains($0) }.map { OutPage(f, $0) }, producer: producer)
        case .keepPages(let p):
            let keep = try pages(p)
            return try PageTools.rewrite(f, name: name, pages: keep.map { OutPage(f, $0) }, producer: producer)
        case .reversePages:
            return try PageTools.rewrite(f, name: name, pages: (0..<f.pageCount).reversed().map { OutPage(f, $0) }, producer: producer)
        case .pageMark(let m):
            let job = PageJob(producer: producer)
            let r = try PageMarks.apply([m], to: (0..<f.pageCount).map { OutPage(f, $0) }, file: f, fileName: name, job: job)
            return try PageTools.rewrite(f, name: name, pages: r.pages, producer: producer, job: job)
        case .removePageMarks:
            let r = PageMarks.remove(Set(MarkKind.allCases), from: (0..<f.pageCount).map { OutPage(f, $0) }, file: f)
            return r.changed == 0 ? data : try PageTools.rewrite(f, name: name, pages: r.pages, producer: producer)
        case .metadata(let m):
            var ch = DocumentChanges()
            if m.clearAll { ch.deleteAllMetadata = true } else {
                var md = DocumentMetadata.read(f)
                var v = NameTemplate.Values(name: (name as NSString).deletingPathExtension)
                v.title = md.title; v.author = md.author; v.pages = f.pageCount
                func x(_ s: String) -> String { NameTemplate(s).expandText(v) }
                if let t = m.title { md.title = x(t) }
                if let a = m.author { md.author = x(a) }
                if let s = m.subject { md.subject = x(s) }
                if let k = m.keywords { md.keywords = DocumentMetadata.splitKeywords(x(k)) }
                ch.metadata = md
            }
            return try DocumentEditor.apply(ch, to: f, name: name, producer: producer)
        case .removeHidden(let kinds):
            return try DocumentSanitizer.apply(f, kinds: kinds, producer: producer).data
        case .flattenComments:
            return try AnnotationWriter.flatten(f, name: name, producer: producer) ?? data
        case .removeComments:
            return try AnnotationWriter.removeAll(from: f, name: name, producer: producer) ?? data
        case .standard(let o):
            return try StandardsConvert.convert(f, data: data, options: o, producer: producer).data
        case .protect(let s):
            guard let pw = context.newPasswords, !pw.user.isEmpty || !(pw.owner ?? "").isEmpty else { throw BatchError.failed(L("No password was given for Protect.")) }
            return try Protection.protect(f, name: name, settings: s, userPassword: pw.user, ownerPassword: pw.owner, producer: producer)
        case .removeProtection:
            guard f.security != nil else { return data }
            return try Protection.remove(f, name: name, producer: producer)
        case .repair:
            return Repair.repaired(data, password: password, producer: producer) ?? data
        case .split, .export, .pause:
            return data
        }
    }

    static func export(_ data: Data, password: String?, as e: BatchExport) throws -> [(name: String, ext: String, data: Data)] {
        let ext = e.format.fileExtension
        switch e.format {
        case .docx: return [("", ext, try PDFExport.word(data, password: password))]
        case .xlsx: return [("", ext, try PDFExport.excel(data, password: password))]
        case .pptx: return [("", ext, try PDFExport.powerPoint(data, password: password))]
        case .txt: return [("", ext, try PDFExport.text(data, password: password))]
        case .rtf: return [("", ext, try PDFExport.rtf(data, password: password))]
        case .epub: return [("", ext, try PDFExport.epub(data, password: password))]
        case .xml: return [("", ext, Data(try PDFExport.xml(data, password: password).utf8))]
        case .png, .jpeg, .tiff:
            var o = ImageExport.Options()
            o.format = e.format == .png ? .png : e.format == .jpeg ? .jpeg : .tiff
            o.dpi = e.dpi
            let r = try ImageExport.export(data, password: password, options: o)
            return r.files.map { (($0.page.map { String($0 + 1) }) ?? "", ext, $0.data) }
        }
    }

    /// The output file for one result, or nil when it exists and the run skips existing files.
    static func destination(for input: URL, part: Int?, partName: String, ext: String, output o: BatchOutput, runFolder: String?, tool: String,
                            index: Int, pages: Int, reserved: inout Set<String>,
                            resolve: (URL) -> ConflictAnswer = { _ in .keepBoth }) -> (url: URL?, stop: Bool) {
        let fm = FileManager.default
        var dir: URL
        switch o.folder {
        case .beside, .replaceOriginal: dir = input.deletingLastPathComponent()
        case .chosen: dir = o.chosenPath.isEmpty ? input.deletingLastPathComponent() : URL(fileURLWithPath: o.chosenPath, isDirectory: true)
        case .subfolder: dir = input.deletingLastPathComponent().appendingPathComponent(NameTemplate.safe(o.subfolderName.isEmpty ? "Processed" : o.subfolderName), isDirectory: true)
        }
        if let r = runFolder { dir.appendPathComponent(r, isDirectory: true) }
        if o.folder == .replaceOriginal && part == nil && ext.lowercased() == input.pathExtension.lowercased() { return (input, false) }
        var v = NameTemplate.Values(name: input.deletingPathExtension().lastPathComponent)
        v.tool = tool; v.pages = pages; v.folder = input.deletingLastPathComponent().lastPathComponent
        func taken(_ u: URL) -> Bool { fm.fileExists(atPath: u.path) || reserved.contains(u.standardizedFileURL.path) }
        var counter = o.name.start + index * o.name.step
        func make(_ c: Int) -> URL {
            var base = o.name.expand(v, counter: c)
            if let p = part { base += "-" + (partName.isEmpty ? String(p) : partName) }
            return dir.appendingPathComponent(base).appendingPathExtension(ext)
        }
        var url = make(counter)
        if o.name.usesCounter && o.name.continueNumbering {
            var guardCount = 0
            while taken(url) && guardCount < 100_000 { counter += max(1, o.name.step); url = make(counter); guardCount += 1 }
        }
        if taken(url) {
            // A name this run already used is never replaced: two results of one run always keep both.
            var choice: ConflictAnswer = reserved.contains(url.standardizedFileURL.path) ? .keepBoth : {
                switch o.conflict { case .overwrite: .replace; case .keepBoth: .keepBoth; case .skip: .skip; case .ask: .stop }
            }()
            if o.conflict == .ask && choice == .stop { choice = resolve(url) }
            switch choice {
            case .replace: break
            case .keepBoth: url = OutputNaming.freeURL(directory: dir, base: url.deletingPathExtension().lastPathComponent, suffix: nil, ext: ext, exists: taken)
            case .skip: return (nil, false)
            case .stop: return (nil, true)
            }
        }
        reserved.insert(url.standardizedFileURL.path)
        return (url, false)
    }
}
