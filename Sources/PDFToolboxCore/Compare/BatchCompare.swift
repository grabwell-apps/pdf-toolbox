import Foundation
import PDFKit
import CoreText

/// Batch compare (T-A13.37, T-A13.45–T-A13.50): two lists of files, old versions and new versions, matched file to
/// file or page to page, each pair compared, marked copies, overlays and reports written to a folder, and a summary.
public enum BatchCompare {
    public struct Problem: Error, CustomStringConvertible, Equatable {
        public var description: String
        public init(_ s: String) { description = s }
    }

    /// How old and new are matched (T-A13.46).
    public enum Matching: String, Codable, CaseIterable, Sendable {
        /// Files with the same name, once the parts to ignore are taken out.
        case fileName
        /// The first old file with the first new file, and so on.
        case listOrder
        /// Pages with the same page label, in any file of each list.
        case pageLabel
        /// Pages with the same text in an area of the page (a sheet number in a title block, for example).
        case regionText
        public var title: String {
            switch self {
            case .fileName: L("Files with the same name")
            case .listOrder: L("Files in list order")
            case .pageLabel: L("Pages with the same page label")
            case .regionText: L("Pages with the same text in an area")
            }
        }
        public var byPage: Bool { self == .pageLabel || self == .regionText }
    }

    public enum SummaryFormat: String, Codable, CaseIterable, Sendable {
        case pdf, csv, none
        public var title: String { switch self { case .pdf: L("PDF"); case .csv: L("CSV (spreadsheet)"); case .none: L("None") } }
    }

    public enum Paper: String, Codable, CaseIterable, Sendable {
        case a4Portrait, a4Landscape, letterPortrait, letterLandscape
        public var title: String {
            switch self {
            case .a4Portrait: L("A4, portrait"); case .a4Landscape: L("A4, landscape")
            case .letterPortrait: L("US Letter, portrait"); case .letterLandscape: L("US Letter, landscape")
            }
        }
        public var size: CGSize {
            switch self {
            case .a4Portrait: CGSize(width: 595, height: 842); case .a4Landscape: CGSize(width: 842, height: 595)
            case .letterPortrait: CGSize(width: 612, height: 792); case .letterLandscape: CGSize(width: 792, height: 612)
            }
        }
    }

    /// What is made for each pair.
    public struct Outputs: Codable, Equatable, Sendable {
        /// The new version with the differences marked as comments.
        public var markedNew = true
        /// The old version with what went marked.
        public var markedOld = false
        /// One page per page pair, old in red and new in blue.
        public var overlay = false
        /// A summary page, then both versions side by side.
        public var sideBySide = false
        /// The new version marked, with a summary note on the first page (T-A13.44, combined report).
        public var consolidated = false
        public init() {}
        public var any: Bool { markedNew || markedOld || overlay || sideBySide || consolidated }
    }

    /// One pair to compare: whole files, or chosen pages of each (0-based).
    public struct Pair: Codable, Equatable, Hashable, Sendable {
        public var oldFile: String
        public var newFile: String
        public var oldPages: [Int]?
        public var newPages: [Int]?
        public init(oldFile: String, newFile: String, oldPages: [Int]? = nil, newPages: [Int]? = nil) {
            self.oldFile = oldFile; self.newFile = newFile; self.oldPages = oldPages; self.newPages = newPages
        }
        public var label: String {
            func side(_ f: String, _ p: [Int]?) -> String {
                let n = (f as NSString).lastPathComponent
                guard let p, !p.isEmpty else { return n }
                return n + " · " + String(format: L("page %@"), p.map { String($0 + 1) }.joined(separator: ", "))
            }
            return side(oldFile, oldPages) + " → " + side(newFile, newPages)
        }
    }

    /// Everything a batch needs; saved as a setup file that can be opened again (T-A13.48).
    public struct Setup: Codable, Equatable, Sendable {
        public var oldItems: [String] = []
        public var newItems: [String] = []
        /// Folders in the lists take the PDFs in their subfolders too.
        public var includeSubfolders = false
        public var matching = Matching.fileName
        /// Parts of names to ignore when matching by name (see `NameFilter`).
        public var ignoreInNames = ""
        /// Matching by text in an area: the area in page coordinates.
        public var regionX = 0.0, regionY = 0.0, regionWidth = 0.0, regionHeight = 0.0
        /// Pairs fixed by hand on the pairing screen; when set, they are used instead of matching (T-A13.47).
        public var pairs: [Pair]?
        public var compare = CompareSettings()
        public var outputs = Outputs()
        public var summary = SummaryFormat.pdf
        public var paper = Paper.a4Landscape
        public var outputFolder = ""
        /// Replace files of the same name in the output folder; otherwise new names are numbered.
        public var overwrite = false
        public var openSummary = true
        public init() {}

        public var region: CGRect? {
            get { regionWidth > 0 && regionHeight > 0 ? CGRect(x: regionX, y: regionY, width: regionWidth, height: regionHeight) : nil }
            set { regionX = Double(newValue?.minX ?? 0); regionY = Double(newValue?.minY ?? 0); regionWidth = Double(newValue?.width ?? 0); regionHeight = Double(newValue?.height ?? 0) }
        }

        public init(from decoder: Decoder) throws {
            self.init()
            let c = try decoder.container(keyedBy: CodingKeys.self)
            func get<T: Decodable>(_ k: CodingKeys, _ into: inout T) { if let v = try? c.decode(T.self, forKey: k) { into = v } }
            get(.oldItems, &oldItems); get(.newItems, &newItems); get(.includeSubfolders, &includeSubfolders); get(.matching, &matching)
            get(.ignoreInNames, &ignoreInNames); get(.regionX, &regionX); get(.regionY, &regionY); get(.regionWidth, &regionWidth)
            get(.regionHeight, &regionHeight); get(.compare, &compare); get(.outputs, &outputs); get(.summary, &summary)
            get(.paper, &paper); get(.outputFolder, &outputFolder); get(.overwrite, &overwrite); get(.openSummary, &openSummary)
            pairs = try? c.decodeIfPresent([Pair].self, forKey: .pairs)
        }

        /// The setup file: JSON with a marker, so other files are told apart.
        public func fileData() throws -> Data {
            var s = self
            s.compare.recentPairs = []; s.compare.lastOld = ""; s.compare.lastNew = ""; s.compare.hiddenFilters = []
            let e = JSONEncoder(); e.outputFormatting = [.prettyPrinted, .sortedKeys]
            var d = try JSONSerialization.jsonObject(with: e.encode(s)) as? [String: Any] ?? [:]
            d["kind"] = Setup.fileKind
            return try JSONSerialization.data(withJSONObject: d, options: [.prettyPrinted, .sortedKeys])
        }
        public static let fileKind = "batch-compare-setup"
        public static let fileExtension = "gpdfcompare"
        public static func read(_ data: Data) throws -> Setup {
            guard let d = try JSONSerialization.jsonObject(with: data) as? [String: Any], d["kind"] as? String == fileKind else {
                throw Problem(L("This isn’t a batch compare setup file."))
            }
            return try JSONDecoder().decode(Setup.self, from: data)
        }
    }

    // MARK: files in the lists

    /// The PDFs of a list: files as they are, folders searched (with subfolders when asked), each file once, in
    /// name order within a folder.
    public static func files(_ items: [String], subfolders: Bool) -> [String] {
        var out: [String] = [], seen = Set<String>()
        let fm = FileManager.default
        for item in items {
            var dir: ObjCBool = false
            guard fm.fileExists(atPath: item, isDirectory: &dir) else { continue }
            if dir.boolValue {
                let url = URL(fileURLWithPath: item)
                var found: [String] = []
                if subfolders, let e = fm.enumerator(at: url, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles, .skipsPackageDescendants]) {
                    for case let u as URL in e where u.pathExtension.lowercased() == "pdf" { found.append(u.path) }
                } else if let list = try? fm.contentsOfDirectory(at: url, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) {
                    found = list.filter { $0.pathExtension.lowercased() == "pdf" }.map(\.path)
                }
                for f in found.sorted(by: { $0.localizedStandardCompare($1) == .orderedAscending }) where seen.insert(f).inserted { out.append(f) }
            } else if seen.insert(item).inserted { out.append(item) }
        }
        return out
    }

    // MARK: matching (T-A13.46)

    /// Parts of file names to ignore when matching by name. Patterns are separated by ";". In a pattern, # stands
    /// for a number, ? for letters, * for anything but digits, and \ makes the next character stand for itself;
    /// other characters stand for themselves (case doesn't matter). "_v#" pairs plan_v1.pdf with plan_v2.pdf.
    public enum NameFilter {
        public static func regex(_ filter: String) -> NSRegularExpression? {
            let parts = filter.split(separator: ";").map { String($0).trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            guard !parts.isEmpty else { return nil }
            var alternatives: [String] = []
            for p in parts {
                var r = "", escape = false
                for ch in p {
                    if escape { r += NSRegularExpression.escapedPattern(for: String(ch)); escape = false; continue }
                    switch ch {
                    case "\\": escape = true
                    case "#": r += "[0-9]+"
                    case "?": r += "\\p{L}+"
                    case "*": r += "[^0-9]*?"
                    default: r += NSRegularExpression.escapedPattern(for: String(ch))
                    }
                }
                alternatives.append(r)
            }
            return try? NSRegularExpression(pattern: "(?:" + alternatives.joined(separator: "|") + ")", options: [.caseInsensitive])
        }

        /// The name a file is matched by: without folder and extension, the ignored parts taken out, in lower case.
        public static func key(_ path: String, filter: NSRegularExpression?) -> String {
            var n = ((path as NSString).lastPathComponent as NSString).deletingPathExtension
            if let filter { n = filter.stringByReplacingMatches(in: n, range: NSRange(location: 0, length: (n as NSString).length), withTemplate: "") }
            return n.trimmingCharacters(in: .whitespaces).lowercased()
        }
    }

    public struct Matched: Equatable, Sendable {
        public var pairs: [Pair] = []
        /// Files, or "file · page n", left without a partner.
        public var unmatchedOld: [String] = []
        public var unmatchedNew: [String] = []
        /// Why some were left out (duplicate names or keys, pages without the key).
        public var problems: [String] = []
        public init() {}
    }

    /// A page's key for matching by page: its label, or the text in the area, with spaces tidied.
    public static func pageKey(_ page: PDFPage, matching: Matching, region: CGRect?) -> String? {
        var s: String?
        switch matching {
        case .pageLabel: s = page.label
        case .regionText:
            guard let region else { return nil }
            s = page.selection(for: region)?.string
        default: return nil
        }
        let t = (s ?? "").components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }.joined(separator: " ")
        return t.isEmpty ? nil : t
    }

    /// Pairs from the two lists. `keys` gives the page keys of a file (for the page matchings); files it can't read
    /// give nil.
    public static func match(old: [String], new: [String], setup: Setup, keys: (String) -> [String?]?) -> Matched {
        var m = Matched()
        switch setup.matching {
        case .listOrder:
            for (a, b) in zip(old, new) { m.pairs.append(Pair(oldFile: a, newFile: b)) }
            m.unmatchedOld = Array(old.dropFirst(new.count)); m.unmatchedNew = Array(new.dropFirst(old.count))
        case .fileName:
            let filter = NameFilter.regex(setup.ignoreInNames)
            func index(_ list: [String], _ side: String) -> [String: String] {
                var d: [String: String] = [:], dup = Set<String>()
                for f in list {
                    let k = NameFilter.key(f, filter: filter)
                    if let other = d[k] {
                        m.problems.append(String(format: L("In the %@ list, “%@” and “%@” have the same name once the ignored parts are taken out; neither is compared."),
                                                 side, (other as NSString).lastPathComponent, (f as NSString).lastPathComponent))
                        dup.insert(k)
                    } else { d[k] = f }
                }
                for k in dup { if let f = d.removeValue(forKey: k) { side == L("old") ? m.unmatchedOld.append(f) : m.unmatchedNew.append(f) } }
                return d
            }
            let a = index(old, L("old")), b = index(new, L("new"))
            for f in old { let k = NameFilter.key(f, filter: filter); if a[k] == f, let g = b[k] { m.pairs.append(Pair(oldFile: f, newFile: g)) } }
            let paired = Set(m.pairs.map(\.oldFile)), pairedNew = Set(m.pairs.map(\.newFile))
            m.unmatchedOld += old.filter { !paired.contains($0) && !m.unmatchedOld.contains($0) }
            m.unmatchedNew += new.filter { !pairedNew.contains($0) && !m.unmatchedNew.contains($0) }
        case .pageLabel, .regionText:
            func index(_ list: [String], _ side: String) -> (map: [String: (String, Int)], order: [String], left: [String]) {
                var d: [String: (String, Int)] = [:], order: [String] = [], dup = Set<String>(), left: [String] = []
                for f in list {
                    guard let ks = keys(f) else { m.problems.append(String(format: L("“%@” couldn’t be read."), (f as NSString).lastPathComponent)); left.append(f); continue }
                    for (i, k) in ks.enumerated() {
                        let name = (f as NSString).lastPathComponent + " · " + String(format: L("page %d"), i + 1)
                        guard let k else { left.append(name); continue }
                        if let other = d[k] {
                            m.problems.append(String(format: L("In the %@ list, “%@” is on two pages (%@ and %@); neither is compared."), side, k,
                                                     (other.0 as NSString).lastPathComponent + " · " + String(format: L("page %d"), other.1 + 1), name))
                            dup.insert(k)
                        } else { d[k] = (f, i); order.append(k) }
                    }
                }
                for k in dup { if let e = d.removeValue(forKey: k) { left.append((e.0 as NSString).lastPathComponent + " · " + String(format: L("page %d"), e.1 + 1)) } }
                return (d, order.filter { d[$0] != nil }, left)
            }
            let a = index(old, L("old")), b = index(new, L("new"))
            for k in b.order {
                guard let n = b.map[k] else { continue }
                if let o = a.map[k] { m.pairs.append(Pair(oldFile: o.0, newFile: n.0, oldPages: [o.1], newPages: [n.1])) }
                else { m.unmatchedNew.append((n.0 as NSString).lastPathComponent + " · " + String(format: L("page %d"), n.1 + 1)) }
            }
            for k in a.order where b.map[k] == nil { if let o = a.map[k] { m.unmatchedOld.append((o.0 as NSString).lastPathComponent + " · " + String(format: L("page %d"), o.1 + 1)) } }
            m.unmatchedOld = a.left + m.unmatchedOld
            m.unmatchedNew = b.left + m.unmatchedNew
        }
        return m
    }

    // MARK: running

    public struct PairResult: Equatable, Sendable {
        public var pair: Pair
        public var differences = 0
        /// Differences by kind (kind title → count).
        public var counts: [String: Int] = [:]
        public var oldPagesCompared = 0, newPagesCompared = 0
        public var note: String?
        public var error: String?
        /// The files made for this pair (a marked copy made for several pairs is listed with each).
        public var outputs: [String] = []
        public init(pair: Pair) { self.pair = pair }
    }

    public struct Report: Equatable, Sendable {
        public var results: [PairResult] = []
        /// Files written, in order.
        public var written: [String] = []
        public var summaryFile: String?
        public var stopped = false
        public var unmatchedOld: [String] = [], unmatchedNew: [String] = [], problems: [String] = []
        public var started = Date(), finished = Date()
        public var failed: Int { results.filter { $0.error != nil }.count }
        public init() {}
    }

    public struct Context {
        public var engine: OCREngine?
        public var ocrOptions = OCRProcessor.Options()
        public var producer: String
        public var author: String
        /// The password of a protected file, or nil to leave it out of the run (never bypassed).
        public var password: (String) -> String? = { _ in nil }
        public init(producer: String, author: String) { self.producer = producer; self.author = author }
    }

    /// Compares every pair and writes what the setup asks for. `progress` gets (pairs done, pairs in all, what is
    /// being done) and returns false to stop.
    public static func run(_ pairs: [Pair], matched: Matched, setup: Setup, context ctx: Context,
                           progress: (Int, Int, String) -> Bool = { _, _, _ in true }) -> Report {
        var report = Report()
        report.unmatchedOld = matched.unmatchedOld; report.unmatchedNew = matched.unmatchedNew; report.problems = matched.problems
        let folder = URL(fileURLWithPath: setup.outputFolder)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var taken = Set<String>()
        func destination(_ name: String) -> URL {
            var u = folder.appendingPathComponent(name)
            if !setup.overwrite || taken.contains(u.path) {
                let base = (name as NSString).deletingPathExtension, ext = (name as NSString).pathExtension
                var n = 2
                while FileManager.default.fileExists(atPath: u.path) || taken.contains(u.path) {
                    u = folder.appendingPathComponent("\(base) \(n).\(ext)"); n += 1
                }
            }
            taken.insert(u.path)
            return u
        }
        func write(_ d: Data, _ name: String) throws -> String {
            let u = destination(name)
            try d.write(to: u, options: .atomic)
            report.written.append(u.path)
            return u.path
        }
        // Files are read once; a protected file without its password stays out.
        var cache: [String: (Data, String?)?] = [:]
        func load(_ path: String) -> Result<(Data, String?), Problem> {
            if let c = cache[path] { return c.map { .success($0) } ?? .failure(Problem(L("It couldn’t be opened."))) }
            guard let d = FileManager.default.contents(atPath: path), let f = try? PDFFile(data: d) else {
                cache[path] = .some(nil); return .failure(Problem(L("It couldn’t be opened.")))
            }
            var pw: String?
            if f.needsPassword {
                pw = ctx.password(path)
                guard let p = pw, f.authenticate(password: p) else {
                    cache[path] = .some(nil)
                    return .failure(Problem(String(format: L("“%@” needs its password; it was left out."), (path as NSString).lastPathComponent)))
                }
            }
            if let sec = f.security, !sec.isOwner, !sec.canCopy {
                cache[path] = .some(nil)
                return .failure(Problem(String(format: L("The security settings of “%@” don’t allow it to be compared."), (path as NSString).lastPathComponent)))
            }
            cache[path] = .some((d, pw))
            return .success((d, pw))
        }
        func base(_ p: String) -> String { ((p as NSString).lastPathComponent as NSString).deletingPathExtension }

        // Results by file, for the marked copies (one copy per file, whatever number of pairs it is in).
        var byNew: [String: [DocumentCompare.Change]] = [:], byOld: [String: [DocumentCompare.Change]] = [:]
        var newOrder: [String] = [], oldOrder: [String] = []
        var summaries: [String: [String]] = [:]
        // New files that appear in more than one pair get the old file's name in per-pair outputs.
        var newUses: [String: Int] = [:]
        for p in pairs { newUses[p.newFile, default: 0] += 1 }
        let subject = setup.compare.markupSubject.isEmpty ? "" : setup.compare.markupSubject + " " + DateFormatter.localizedString(from: Date(), dateStyle: .short, timeStyle: .none)

        for (k, p) in pairs.enumerated() {
            guard progress(k, pairs.count, p.label) else { report.stopped = true; break }
            var r = PairResult(pair: p)
            switch (load(p.oldFile), load(p.newFile)) {
            case (.failure(let e), _), (_, .failure(let e)):
                r.error = e.description
            case (.success(let a), .success(let b)):
                var s = setup.compare
                s.options.oldPages = p.oldPages; s.options.newPages = p.newPages
                var job = CompareJob(old: a.0, new: b.0, oldPassword: a.1, newPassword: b.1, settings: s, engine: s.scanText == .fileOnly ? nil : ctx.engine)
                job.ocrOptions = ctx.ocrOptions; job.producer = ctx.producer
                switch job.run(stopped: { !progress(k, pairs.count, p.label) }) {
                case .stopped: report.stopped = true
                case .failed(let why): r.error = why
                case .done(let da, let db, let res, let note):
                    r.note = note
                    r.differences = res.changes.count + res.documentDifferences.count
                    for kind in DocumentCompare.Kind.allCases where res.count(kind) > 0 { r.counts[kind.title] = res.count(kind) }
                    if !res.documentDifferences.isEmpty { r.counts[L("Document details")] = res.documentDifferences.count }
                    r.oldPagesCompared = p.oldPages?.count ?? res.oldPageCount
                    r.newPagesCompared = p.newPages?.count ?? res.newPageCount
                    if byNew[p.newFile] == nil { newOrder.append(p.newFile) }
                    if byOld[p.oldFile] == nil { oldOrder.append(p.oldFile) }
                    byNew[p.newFile, default: []] += res.changes
                    byOld[p.oldFile, default: []] += res.changes
                    summaries[p.newFile, default: []] += CompareReport.summaryLines(res, oldName: (p.oldFile as NSString).lastPathComponent, newName: (p.newFile as NSString).lastPathComponent)
                    let stem = (newUses[p.newFile] ?? 0) > 1 ? base(p.newFile) + " – " + base(p.oldFile) : base(p.newFile)
                    do {
                        if setup.outputs.overlay, let d = CompareJob.overlay(old: da, new: db, oldPassword: a.1, newPassword: b.1, pairs: res.pagePairs) {
                            r.outputs.append(try write(d, String(format: L("%@ (overlay)"), stem) + ".pdf"))
                        }
                        if setup.outputs.sideBySide, let oa = PDFDocument(data: da), let ob = PDFDocument(data: db) {
                            if let pw = a.1 { oa.unlock(withPassword: pw) }
                            if let pw = b.1 { ob.unlock(withPassword: pw) }
                            let d = CompareReport.sideBySide(old: oa, new: ob, result: res, oldName: (p.oldFile as NSString).lastPathComponent,
                                                             newName: (p.newFile as NSString).lastPathComponent, colours: s.colours)
                            r.outputs.append(try write(d, String(format: L("Compare result %@"), stem) + ".pdf"))
                        }
                    } catch { r.error = error.localizedDescription }
                }
            }
            report.results.append(r)
            if report.stopped { break }
        }
        // Marked copies: one per file, with the marks of all its pairs.
        func marked(_ path: String, changes: [DocumentCompare.Change], newSide: Bool, consolidated: Bool) {
            guard case .success(let x) = load(path), let f = try? PDFFile(data: x.0) else { return }
            if let pw = x.1, f.needsPassword { f.authenticate(password: pw) }
            var res = DocumentCompare.Result(); res.changes = changes
            var marks = CompareReport.annotations(result: res, newSide: newSide, file: f, colours: setup.compare.colours, author: ctx.author,
                                                  subject: subject, pageNotes: !consolidated)
            if consolidated { marks.append(CompareReport.summaryNote(summaries[path] ?? [], file: f, author: ctx.author, subject: subject, colours: setup.compare.colours)) }
            do {
                let d = marks.isEmpty ? x.0 : try AnnotationWriter.apply(.init(upserts: marks), to: f, producer: ctx.producer)
                let out = try write(d, String(format: consolidated ? L("%@ (consolidated)") : L("%@ (compared)"), base(path)) + ".pdf")
                for i in report.results.indices where (newSide ? report.results[i].pair.newFile : report.results[i].pair.oldFile) == path && report.results[i].error == nil {
                    report.results[i].outputs.append(out)
                }
            } catch {
                if let i = report.results.firstIndex(where: { (newSide ? $0.pair.newFile : $0.pair.oldFile) == path && $0.error == nil }) {
                    report.results[i].error = error.localizedDescription
                }
            }
        }
        if setup.outputs.markedNew { for p in newOrder { marked(p, changes: byNew[p] ?? [], newSide: true, consolidated: false) } }
        if setup.outputs.consolidated { for p in newOrder { marked(p, changes: byNew[p] ?? [], newSide: true, consolidated: true) } }
        if setup.outputs.markedOld { for p in oldOrder { marked(p, changes: byOld[p] ?? [], newSide: false, consolidated: false) } }
        report.finished = Date()
        // The summary (T-A13.49).
        switch setup.summary {
        case .none: break
        case .csv:
            if let path = try? write(Data(csv(report).utf8), String(format: L("Batch compare summary %@"), stamp(report.started)) + ".csv") { report.summaryFile = path }
        case .pdf:
            if let d = summaryPDF(report, setup: setup, producer: ctx.producer),
               let path = try? write(d, String(format: L("Batch compare summary %@"), stamp(report.started)) + ".pdf") { report.summaryFile = path }
        }
        return report
    }

    static func stamp(_ d: Date) -> String {
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd HH.mm"
        return f.string(from: d)
    }

    /// The summary as CSV: one row per pair, then the files left without a partner.
    public static func csv(_ report: Report) -> String {
        let kinds = Array(Set(report.results.flatMap(\.counts.keys))).sorted()
        var rows = [[L("Old file"), L("Old pages"), L("New file"), L("New pages"), L("Differences")] + kinds + [L("Result files"), L("Problem")]]
        for r in report.results {
            rows.append([r.pair.oldFile, r.pair.oldPages.map { $0.map { String($0 + 1) }.joined(separator: " ") } ?? String(r.oldPagesCompared),
                         r.pair.newFile, r.pair.newPages.map { $0.map { String($0 + 1) }.joined(separator: " ") } ?? String(r.newPagesCompared),
                         r.error == nil ? String(r.differences) : ""] + kinds.map { String(r.counts[$0] ?? 0) }
                        + [r.outputs.joined(separator: "; "), r.error ?? r.note ?? ""])
        }
        for u in report.unmatchedOld { rows.append([u, "", "", "", ""] + kinds.map { _ in "" } + ["", L("No new version")]) }
        for u in report.unmatchedNew { rows.append(["", "", u, "", ""] + kinds.map { _ in "" } + ["", L("No old version")]) }
        return rows.map { $0.map(CommentExport.csvField).joined(separator: ",") }.joined(separator: "\r\n") + "\r\n"
    }

    /// The summary as a PDF: date and time, the counts, a row per pair with links to the compared files and the
    /// results, then what was left without a partner.
    public static func summaryPDF(_ report: Report, setup: Setup, producer: String) -> Data? {
        let size = setup.paper.size
        var media = CGRect(origin: .zero, size: size)
        let data = NSMutableData()
        guard let consumer = CGDataConsumer(data: data as CFMutableData),
              let ctx = CGContext(consumer: consumer, mediaBox: &media, [kCGPDFContextTitle: L("Batch compare summary"), kCGPDFContextKeywords: CompareReport.reportKeywords] as CFDictionary) else { return nil }
        var links: [(page: Int, rect: CGRect, file: String)] = []
        var page = -1
        var y = 0.0
        let margin = 36.0, width = size.width - margin * 2
        func newPage() {
            if page >= 0 { ctx.endPDFPage() }
            ctx.beginPDFPage([kCGPDFContextMediaBox: media] as CFDictionary)
            page += 1; y = size.height - margin
        }
        @discardableResult
        func text(_ s: String, size fs: CGFloat, bold: Bool = false, colour: CGColor = CGColor(gray: 0, alpha: 1), x: Double = margin, w: Double? = nil) -> Double {
            let font = CTFontCreateWithName((bold ? "Helvetica-Bold" : "Helvetica") as CFString, fs, nil)
            let a = NSAttributedString(string: s, attributes: [.font: font, .foregroundColor: colour])
            let fsr = CTFramesetterCreateWithAttributedString(a)
            let cw = w ?? width
            let need = CTFramesetterSuggestFrameSizeWithConstraints(fsr, CFRange(location: 0, length: 0), nil, CGSize(width: cw, height: 10_000), nil).height
            let frame = CTFramesetterCreateFrame(fsr, CFRange(location: 0, length: 0), CGPath(rect: CGRect(x: x, y: y - need, width: cw, height: need + 1), transform: nil), nil)
            CTFrameDraw(frame, ctx)
            return need
        }
        func line(_ s: String, size fs: CGFloat = 10, bold: Bool = false, gap: Double = 4) {
            if y < margin + 30 { newPage() }
            y -= text(s, size: fs, bold: bold) + gap
        }
        newPage()
        line(L("Batch compare summary"), size: 20, bold: true, gap: 8)
        let df = DateFormatter(); df.dateStyle = .long; df.timeStyle = .short
        line(String(format: L("Made %@"), df.string(from: report.finished)), gap: 2)
        line(String(format: L("Compared: %@ · matched by: %@"), setup.compare.mode.title, setup.matching.title), gap: 2)
        let total = report.results.reduce(0) { $0 + $1.differences }
        line(String(format: L("%d pairs compared, %d differences found, %d pairs couldn’t be compared."), report.results.count - report.failed, total, report.failed), gap: 2)
        if report.stopped { line(L("The run was stopped before every pair was compared."), gap: 2) }
        y -= 10
        // Table: old | new | differences | results.
        let cols = [0.0, 0.33, 0.66, 0.76].map { margin + $0 * width }
        let colW = [0.32, 0.32, 0.09, 0.24].map { $0 * width }
        func row(_ cells: [String], bold: Bool = false, linkFiles: [String?] = []) {
            let font = bold ? "Helvetica-Bold" : "Helvetica"
            let heights = cells.enumerated().map { i, c -> Double in
                let a = NSAttributedString(string: c, attributes: [.font: CTFontCreateWithName(font as CFString, 9, nil)])
                return CTFramesetterSuggestFrameSizeWithConstraints(CTFramesetterCreateWithAttributedString(a), CFRange(location: 0, length: 0), nil, CGSize(width: colW[i], height: 10_000), nil).height
            }
            let h = (heights.max() ?? 10) + 4
            if y - h < margin { newPage() }
            for (i, c) in cells.enumerated() {
                let link = i < linkFiles.count ? linkFiles[i] : nil
                text(c, size: 9, bold: bold, colour: link == nil ? CGColor(gray: 0, alpha: 1) : CGColor(srgbRed: 0.1, green: 0.3, blue: 0.8, alpha: 1), x: cols[i], w: colW[i])
                if let link { links.append((page, CGRect(x: cols[i], y: y - heights[i], width: colW[i], height: heights[i]), link)) }
            }
            y -= h
            ctx.setStrokeColor(CGColor(gray: 0.85, alpha: 1)); ctx.setLineWidth(0.5)
            ctx.stroke(CGRect(x: margin, y: y + 1, width: width, height: 0))
        }
        let folder = setup.outputFolder
        func relative(_ p: String) -> String {
            p.hasPrefix(folder + "/") ? String(p.dropFirst(folder.count + 1)) : p
        }
        row([L("Old version"), L("New version"), L("Differences"), L("Results")], bold: true)
        for r in report.results {
            let outs = r.outputs
            func side(_ f: String, _ p: [Int]?) -> String {
                (f as NSString).lastPathComponent + (p.map { " · " + String(format: L("page %@"), $0.map { String($0 + 1) }.joined(separator: ", ")) } ?? "")
            }
            let diff = r.error.map { L("Not compared: ") + $0 } ?? (r.differences == 0 ? L("none") : String(r.differences))
            row([side(r.pair.oldFile, r.pair.oldPages), side(r.pair.newFile, r.pair.newPages), diff,
                 outs.map { ($0 as NSString).lastPathComponent }.joined(separator: "\n")],
                linkFiles: [relative(r.pair.oldFile), relative(r.pair.newFile), nil, outs.first.map(relative)])
        }
        if !report.unmatchedOld.isEmpty || !report.unmatchedNew.isEmpty || !report.problems.isEmpty { y -= 12 }
        if !report.unmatchedOld.isEmpty { line(L("Old versions without a new one:"), bold: true, gap: 2); for u in report.unmatchedOld { line("• " + (u as NSString).lastPathComponent, gap: 1) } }
        if !report.unmatchedNew.isEmpty { line(L("New versions without an old one:"), bold: true, gap: 2); for u in report.unmatchedNew { line("• " + (u as NSString).lastPathComponent, gap: 1) } }
        if !report.problems.isEmpty { line(L("Notes:"), bold: true, gap: 2); for p in report.problems { line("• " + p, gap: 1) } }
        ctx.endPDFPage()
        ctx.closePDF()
        // Links to the files, as links to other PDF files (they open in the PDF app, never run anything).
        guard !links.isEmpty, let f = try? PDFFile(data: data as Data) else { return data as Data }
        let add = links.map { LinkTools.NewLink(page: $0.page, rect: $0.rect, action: .file($0.file, newWindow: true), look: { var l = LinkTools.Look(); l.visible = false; return l }()) }
        return (try? LinkTools.apply(f, add: add, producer: producer)) ?? data as Data
    }
}

/// `--compare` (T-A13.50): comparing from Terminal, a script or a shortcut's shell step.
///
///     <app> --compare OLD NEW [--output FOLDER] [options]
///     <app> --compare --setup FILE.gpdfcompare [OLD NEW]
///     <app> --compare-help
public enum CompareCommandLine {
    public static func wanted(_ args: [String]) -> Bool { args.contains("--compare") || args.contains("--compare-help") }

    public enum Request: Equatable { case help, run(BatchCompare.Setup, passwordVariable: String?) }

    public static let help = L("""
    Compare two PDFs, or two folders of PDFs, without opening a window.

      --compare OLD NEW        the old and new versions (files or folders)
      --output FOLDER          where results go (default: the folder of NEW)
      --setup FILE             a setup saved from Batch Compare (its lists, matching and results)
      --match name|order|label pair files by name (default), by list order, or pages by page label
      --ignore-names PATTERN   parts of names to leave out when matching (# a number, ? letters, * anything but digits)
      --subfolders             folders take the PDFs in their subfolders too
      --visual                 compare what the pages look like
      --both                   compare text and what the pages look like
      --ocr auto|always        recognise text in pages without any (auto) or in every page
      --no-headers             ignore headers and footers
      --ignore-punctuation     ignore differences in punctuation
      --make LIST              what to make, comma-separated: marked, marked-old, consolidated, side-by-side, overlay
                               (default: marked)
      --summary pdf|csv|none   the summary of the run (default: csv)
      --overwrite              replace files of the same name
      --password-env NAME      the password of protected files, read from this environment variable

    Exit status: 0 when every pair was compared, 1 when some couldn't be, 2 for a usage error.
    """)

    public static func parse(_ args: [String], cwd: String = FileManager.default.currentDirectoryPath) throws -> Request {
        if args.contains("--compare-help") { return .help }
        var s = BatchCompare.Setup()
        s.summary = .csv; s.openSummary = false
        var positional: [String] = []
        var passwordVariable: String?
        var setupFile: String?
        var overrides: [(inout BatchCompare.Setup) -> Void] = []
        var i = 0
        func value(_ name: String) throws -> String {
            i += 1
            guard i < args.count, !args[i].hasPrefix("--") else { throw BatchCompare.Problem(String(format: L("%@ needs a value."), name)) }
            return args[i]
        }
        func abs(_ p: String) -> String { (p as NSString).isAbsolutePath ? p : (cwd as NSString).appendingPathComponent(p) }
        while i < args.count {
            let a = args[i]
            switch a {
            case "--compare": break
            case "--output": let v = abs(try value(a)); overrides.append { $0.outputFolder = v }
            case "--setup": setupFile = abs(try value(a))
            case "--match":
                let v = try value(a)
                let m: BatchCompare.Matching
                switch v { case "name": m = .fileName; case "order": m = .listOrder; case "label": m = .pageLabel
                default: throw BatchCompare.Problem(String(format: L("Unknown matching %@ (name, order or label)."), v)) }
                overrides.append { $0.matching = m }
            case "--ignore-names": let v = try value(a); overrides.append { $0.ignoreInNames = v }
            case "--subfolders": overrides.append { $0.includeSubfolders = true }
            case "--visual": overrides.append { $0.compare.mode = .visual }
            case "--both": overrides.append { $0.compare.mode = .both }
            case "--ocr":
                let v = try value(a)
                guard v == "auto" || v == "always" else { throw BatchCompare.Problem(L("--ocr takes auto or always.")) }
                overrides.append { $0.compare.scanText = v == "auto" ? .automatic : .always }
            case "--no-headers": overrides.append { $0.compare.options.ignoreHeadersFooters = true }
            case "--ignore-punctuation": overrides.append { $0.compare.options.punctuation = false }
            case "--make":
                var o = BatchCompare.Outputs(); o.markedNew = false
                for part in try value(a).split(separator: ",").map({ $0.trimmingCharacters(in: .whitespaces) }) {
                    switch part {
                    case "marked": o.markedNew = true
                    case "marked-old": o.markedOld = true
                    case "consolidated": o.consolidated = true
                    case "side-by-side": o.sideBySide = true
                    case "overlay": o.overlay = true
                    default: throw BatchCompare.Problem(String(format: L("Unknown result %@."), part))
                    }
                }
                overrides.append { $0.outputs = o }
            case "--summary":
                guard let f = BatchCompare.SummaryFormat(rawValue: try value(a)) else { throw BatchCompare.Problem(L("--summary takes pdf, csv or none.")) }
                overrides.append { $0.summary = f }
            case "--overwrite": overrides.append { $0.overwrite = true }
            case "--password-env": passwordVariable = try value(a)
            default:
                if a.hasPrefix("--") { throw BatchCompare.Problem(String(format: L("Unknown option %@. Use --compare-help."), a)) }
                positional.append(abs(a))
            }
            i += 1
        }
        if let setupFile {
            guard let d = FileManager.default.contents(atPath: setupFile) else { throw BatchCompare.Problem(String(format: L("“%@” couldn’t be read."), setupFile)) }
            s = try BatchCompare.Setup.read(d)
            s.openSummary = false
        }
        if positional.count == 2 { s.oldItems = [positional[0]]; s.newItems = [positional[1]]; s.pairs = nil }
        else if !positional.isEmpty || setupFile == nil { throw BatchCompare.Problem(L("Give the old and the new version (or --setup). Use --compare-help.")) }
        for o in overrides { o(&s) }
        // Two single files always pair, whatever their names.
        if s.oldItems.count == 1, s.newItems.count == 1, !FileManager.default.isDir(s.oldItems[0]), !FileManager.default.isDir(s.newItems[0]), s.matching == .fileName {
            s.matching = .listOrder
        }
        if s.outputFolder.isEmpty, let n = s.newItems.first {
            s.outputFolder = FileManager.default.isDir(n) ? n : (n as NSString).deletingLastPathComponent
        }
        return .run(s, passwordVariable: passwordVariable)
    }
}

extension FileManager {
    func isDir(_ p: String) -> Bool { var d: ObjCBool = false; return fileExists(atPath: p, isDirectory: &d) && d.boolValue }
}
