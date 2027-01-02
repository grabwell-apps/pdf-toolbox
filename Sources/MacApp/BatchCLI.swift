import Foundation
import PDFKit
import PDFToolboxCore

/// `--batch`, `--list-automations`, `--batch-help`: unattended work from Terminal or scripts (T-A14.14, T-A14.19).
/// Progress goes to standard error, the log to standard output.
enum BatchCLI {
    static func run(_ args: [String]) -> Int32 {
        let err = FileHandle.standardError
        func say(_ s: String) { err.write(Data((s + "\n").utf8)) }
        let request: BatchCommandLine.Request
        do { request = try BatchCommandLine.parse(Array(args.dropFirst())) } catch { say(String(describing: error)); return 2 }
        var library: AutomationLibrary { AutomationLibrary(url: AppModel.shared.dataFolder.appendingPathComponent("Automations.json")) }
        switch request {
        case .help:
            print(BatchCommandLine.help); return 0
        case .listAutomations:
            for a in library.automations { print(a.name + "\t" + a.steps.map(\.step.title).joined(separator: " → ")) }
            for a in Automation.suggested { print(a.name + "\t" + L("(suggested)") + " " + a.steps.map(\.step.title).joined(separator: " → ")) }
            return 0
        case .run(let c):
            var steps = c.steps
            var output = c.output
            var title = L("Batch run")
            if let name = c.automation {
                let all = library.automations + Automation.suggested
                var found = all.first { $0.name.caseInsensitiveCompare(name) == .orderedSame }
                if found == nil, name.lowercased().hasSuffix(".json"), let d = FileManager.default.contents(atPath: name) {
                    guard let r = try? Automation.import(d), let a = r.automations.first else { say(L("This file isn’t an automation file.")); return 2 }
                    if r.unmapped > 0 { say(String(format: L("%d steps this version doesn’t know were left out."), r.unmapped)) }
                    found = a
                }
                guard let a = found else { say(String(format: L("No automation is called “%@”. Use --list-automations."), name)); return 2 }
                if let p = a.problems.first(where: { $0 != L("It runs on saved files, but none are saved with it.") }) { say(p); return 2 }
                steps = a.steps.filter(\.enabled).map(\.step)
                title = a.name
                // The command line's own output settings win over the automation's.
                if c.output.folder == .chosen || c.output.name != NameTemplate("{name}-{tool}") || c.output.conflict != .keepBoth {
                    if c.output.folder == .chosen { output.folder = .chosen; output.chosenPath = c.output.chosenPath } else { output = a.output }
                    if c.output.name != NameTemplate("{name}-{tool}") { output.name = c.output.name }
                    if c.output.conflict != .keepBoth { output.conflict = c.output.conflict }
                } else { output = a.output }
            }
            if steps.contains(where: { if case .protect = $0 { return true }; return false }) {
                say(L("Protect can’t run from the command line (passwords are never given there).")); return 2
            }
            if output.folder == .chosen, !output.chosenPath.isEmpty {
                try? FileManager.default.createDirectory(atPath: output.chosenPath, withIntermediateDirectories: true)
            }
            var o = BatchInputs.Options(); o.includeSubfolders = c.includeSubfolders; o.extensions = c.extensions
            let inputs = BatchInputs.gather(c.inputs.map { URL(fileURLWithPath: $0) }, options: o)
            guard !inputs.isEmpty else { say(L("There are no files to process.")); return 2 }
            if c.stopOnFailure { output.stopOnFailure = true }
            if c.output.saveLog { output.saveLog = true }
            // No one can answer a name clash here: asking becomes keeping both.
            if output.conflict == .ask { output.conflict = .keepBoth }
            if let p = BatchRunner.preflight(inputs, steps: steps, output: output).first { say(p); return 2 }
            var ctx = BatchContext(producer: AppInfo.producer)
            ctx.parallel = c.parallel
            if let v = c.passwordVariable { let pw = ProcessInfo.processInfo.environment[v]; ctx.password = { _ in pw } }
            ctx.convert = { u in
                guard let first = try PDFCreate.convert(name: u.lastPathComponent, data: try Data(contentsOf: u)).first else { throw BatchError.skipped(L("Not a PDF.")) }
                return first.data
            }
            if let ocr = steps.compactMap({ if case .makeSearchable(let o) = $0 { return o }; return nil }).first {
                let ids = ocr.languages.isEmpty ? ["en-US"] : ocr.languages
                guard let engine = AppModel.shared.ocrLanguages.engine(ids, ppi: Int(ocr.dpi))?.0 else { say(L("Text recognition isn’t available for these languages.")); return 2 }
                ctx.ocrEngine = engine
                ctx.parallel = 1
            }
            var started = Set<String>()
            let lock = NSLock()
            let r = BatchRunner.run(inputs, steps: steps, output: output, context: ctx, title: title, progress: { _, total, name in
                lock.lock(); defer { lock.unlock() }
                if started.insert(name).inserted { say("[\(started.count)/\(total)] \(name)") }
            })
            print(r.text)
            return r.count(.done) == r.entries.count ? 0 : 1
        }
    }
}

/// `--compare`: batch compare from Terminal (T-A13.50). Progress goes to standard error, the summary to standard
/// output.
enum CompareCLI {
    static func run(_ args: [String]) -> Int32 {
        let err = FileHandle.standardError
        func say(_ s: String) { err.write(Data((s + "\n").utf8)) }
        let request: CompareCommandLine.Request
        do { request = try CompareCommandLine.parse(Array(args.dropFirst())) } catch { say(String(describing: error)); return 2 }
        switch request {
        case .help:
            print(CompareCommandLine.help); return 0
        case .run(let setup, let variable):
            let old = BatchCompare.files(setup.oldItems, subfolders: setup.includeSubfolders)
            let new = BatchCompare.files(setup.newItems, subfolders: setup.includeSubfolders)
            guard !old.isEmpty, !new.isEmpty else { say(L("There are no PDFs to compare.")); return 2 }
            let pw = variable.flatMap { ProcessInfo.processInfo.environment[$0] }
            var m = BatchCompare.match(old: old, new: new, setup: setup) { path in
                guard let d = PDFDocument(url: URL(fileURLWithPath: path)) else { return nil }
                if d.isLocked { guard let pw, d.unlock(withPassword: pw) else { return nil } }
                return (0..<d.pageCount).map { i in d.page(at: i).flatMap { BatchCompare.pageKey($0, matching: setup.matching, region: setup.region) } }
            }
            if let fixed = setup.pairs { m.pairs = fixed }
            for p in m.problems { say(p) }
            guard !m.pairs.isEmpty else { say(L("No old and new versions could be paired.")); return 2 }
            var ctx = BatchCompare.Context(producer: AppInfo.producer, author: NSFullUserName())
            ctx.password = { _ in pw }
            if setup.compare.scanText != .fileOnly {
                let langs = AppModel.shared.settings.settings.ocr.options.languages
                ctx.engine = AppModel.shared.ocrLanguages.engine(langs.isEmpty ? ["eng"] : langs, ppi: 300)?.0
                ctx.ocrOptions = AppModel.shared.settings.settings.ocr.options
            }
            var shown = -1
            let r = BatchCompare.run(m.pairs, matched: m, setup: setup, context: ctx) { done, total, name in
                if done != shown { shown = done; say("[\(done + 1)/\(total)] \(name)") }
                return true
            }
            for x in r.results {
                print(x.pair.label + "\t" + (x.error.map { L("not compared: ") + $0 } ?? String(format: L("%d differences"), x.differences)))
            }
            for w in r.written { print(w) }
            return r.failed == 0 ? 0 : 1
        }
    }
}
