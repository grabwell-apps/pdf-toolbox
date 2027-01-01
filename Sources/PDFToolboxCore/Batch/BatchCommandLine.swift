import Foundation

/// The app's command line for unattended work (T-A14.14, T-A14.19, T-A14.32):
///
///     <app> --batch [--automation NAME|FILE.json] [--step SPEC]… [--output DIR] [--name TEMPLATE]
///           [--subfolders] [--overwrite|--skip-existing] [--stop-on-failure] [--ext pdf,png] [--log] [--password-env VAR] [--parallel N] FILE|FOLDER…
///     <app> --list-automations
///     <app> --batch-help
///
/// Passwords are never typed on the command line (other programs can see it): `--password-env` names an
/// environment variable that holds the password for protected inputs.
public enum BatchCommandLine {
    public struct Command: Equatable {
        public var automation: String?
        public var steps: [BatchStep] = []
        public var output = BatchOutput()
        public var inputs: [String] = []
        public var includeSubfolders = false
        public var passwordVariable: String?
        public var stopOnFailure = false
        /// Only files with these extensions are taken from folders (empty = every kind the steps can use).
        public var extensions: [String] = []
        public var parallel = 1
    }
    public enum Request: Equatable {
        case run(Command)
        case listAutomations
        case help
    }
    public struct Problem: Error, Equatable, CustomStringConvertible {
        public let description: String
        init(_ s: String) { description = s }
    }

    /// True when the arguments ask for command-line work rather than the window.
    public static func wanted(_ args: [String]) -> Bool {
        args.contains("--batch") || args.contains("--list-automations") || args.contains("--batch-help")
    }

    public static func parse(_ args: [String]) throws -> Request {
        if args.contains("--batch-help") { return .help }
        if args.contains("--list-automations") { return .listAutomations }
        var c = Command()
        var i = 0
        func value(_ flag: String) throws -> String {
            i += 1
            guard i < args.count, !args[i].hasPrefix("--") else { throw Problem(String(format: L("%@ needs a value."), flag)) }
            return args[i]
        }
        while i < args.count {
            let a = args[i]
            switch a {
            case "--batch": break
            case "--automation": c.automation = try value(a)
            case "--step": c.steps.append(try step(try value(a)))
            case "--output": c.output.folder = .chosen; c.output.chosenPath = try value(a)
            case "--name": c.output.name = NameTemplate(try value(a))
            case "--subfolders": c.includeSubfolders = true
            case "--overwrite": c.output.conflict = .overwrite
            case "--skip-existing": c.output.conflict = .skip
            case "--stop-on-failure": c.stopOnFailure = true
            case "--ext": c.extensions = try value(a).lowercased().split(separator: ",").map { $0.trimmingCharacters(in: CharacterSet(charactersIn: ". ")) }.filter { !$0.isEmpty }
            case "--log": c.output.saveLog = true
            case "--password-env": c.passwordVariable = try value(a)
            case "--parallel":
                guard let n = Int(try value(a)), n >= 1, n <= 16 else { throw Problem(L("--parallel takes a number from 1 to 16.")) }
                c.parallel = n
            default:
                if a.hasPrefix("--") || a.hasPrefix("-NS") || a.hasPrefix("-Apple") {
                    if a.hasPrefix("-NS") || a.hasPrefix("-Apple") { i += 1 }   // system defaults passed by launchers
                    else { throw Problem(String(format: L("Unknown option %@. Use --batch-help."), a)) }
                } else { c.inputs.append(a) }
            }
            i += 1
        }
        if c.automation == nil && c.steps.isEmpty { throw Problem(L("Give an automation (--automation) or steps (--step).")) }
        if c.automation != nil && !c.steps.isEmpty { throw Problem(L("Use either --automation or --step, not both.")) }
        if c.inputs.isEmpty { throw Problem(L("Give the files or folders to process.")) }
        return .run(c)
    }

    /// One step from its short form, e.g. `compress:medium`, `rotate:90:1-3`, `watermark:DRAFT`, `export:docx`.
    public static func step(_ spec: String) throws -> BatchStep {
        let parts = spec.split(separator: ":", maxSplits: 2, omittingEmptySubsequences: false).map(String.init)
        let arg = parts.count > 1 ? parts[1] : ""
        switch parts[0].lowercased() {
        case "compress":
            guard let p = PDFOptimizer.Preset(rawValue: arg.isEmpty ? "medium" : arg.lowercased()) else {
                throw Problem(String(format: L("compress takes one of: %@."), PDFOptimizer.Preset.allCases.map(\.rawValue).joined(separator: ", ")))
            }
            return .compress(PDFOptimizer.Options(preset: p))
        case "ocr":
            var o = OCRProcessor.Options()
            o.languages = arg.split(separator: ",").map(String.init)
            return .makeSearchable(o)
        case "rotate":
            guard let d = Int(arg), [90, 180, 270, -90].contains(d) else { throw Problem(L("rotate takes 90, 180 or 270, then the pages (rotate:90:1-3).")) }
            return .rotate(degrees: (d + 360) % 360, pages: parts.count > 2 ? parts[2] : "")
        case "delete": guard !arg.isEmpty else { throw Problem(L("delete needs pages (delete:1,3).")) }; return .deletePages(arg)
        case "keep": guard !arg.isEmpty else { throw Problem(L("keep needs pages (keep:1-5).")) }; return .keepPages(arg)
        case "reverse": return .reversePages
        case "number": return .pageMark(.headerFooter(HeaderFooter.pageNumbers(arg.isEmpty ? "{page}" : arg)))
        case "watermark":
            guard !arg.isEmpty else { throw Problem(L("watermark needs its text (watermark:DRAFT).")) }
            var w = Watermark(); w.source = .text(parts.count > 2 ? arg + ":" + parts[2] : arg)
            return .pageMark(.watermark(w))
        case "unmark": return .removePageMarks
        case "title":
            var m = BatchStep.MetadataEdit(); m.title = parts.count > 2 ? arg + ":" + parts[2] : arg
            return .metadata(m)
        case "clear-metadata": var m = BatchStep.MetadataEdit(); m.clearAll = true; return .metadata(m)
        case "sanitize", "sanitise": return .removeHidden(Set(DocumentSanitizer.Kind.allCases))
        case "flatten": return .flattenComments
        case "remove-comments": return .removeComments
        case "pdfa":
            var o = StandardsConvert.Options()
            if !arg.isEmpty {
                guard let s = PDFStandard(rawValue: arg.lowercased()) else { throw Problem(String(format: L("Unknown standard %@."), arg)) }
                o.standard = s
            }
            return .standard(o)
        case "unlock": return .removeProtection
        case "split":
            guard let n = Int(arg), n > 0 else { throw Problem(L("split needs a number of pages (split:2).")) }
            return .split(everyPages: n)
        case "export":
            guard let f = BatchExport.Format(rawValue: arg.lowercased() == "jpg" ? "jpeg" : arg.lowercased()) else {
                throw Problem(String(format: L("export takes one of: %@."), BatchExport.Format.allCases.map(\.rawValue).joined(separator: ", ")))
            }
            var e = BatchExport(f)
            if parts.count > 2, let dpi = Double(parts[2]) { e.dpi = dpi }
            return .export(e)
        case "repair": return .repair
        default: throw Problem(String(format: L("Unknown step %@. Use --batch-help."), parts[0]))
        }
    }

    public static var help: String {
        """
        \(L("Process PDF files without opening the window."))

          --batch FILE|FOLDER…        \(L("files and folders to process"))
          --automation NAME|FILE      \(L("a saved automation, or an exported automation file"))
          --step SPEC                 \(L("a step (repeat for several, run in order)"))
          --output DIR                \(L("where results go (default: next to each file)"))
          --name TEMPLATE             \(L("output names: {name} {tool} {n} {n:3} {date} {time} {title} {pages} {folder}"))
          --subfolders                \(L("include files in subfolders"))
          --overwrite | --skip-existing   \(L("when an output exists (default: keep both)"))
          --stop-on-failure           \(L("stop at the first file that fails (default: carry on)"))
          --ext pdf,png               \(L("only take files with these extensions from folders"))
          --log                       \(L("save a log file with the results"))
          --password-env VAR          \(L("environment variable holding the password of protected files"))
          --parallel N                \(L("files processed at the same time (1–16)"))
          --list-automations          \(L("list saved automations"))

        \(L("Steps:")) compress[:low|medium|high|lossless]  ocr[:LANG,LANG]  rotate:DEG[:PAGES]  delete:PAGES
          keep:PAGES  reverse  number[:PATTERN]  watermark:TEXT  unmark  title:TEXT  clear-metadata  sanitize
          flatten  remove-comments  pdfa[:STANDARD]  unlock  split:N  export:FORMAT[:DPI]  repair

        \(L("Exit status: 0 all done, 1 some files skipped or failed, 2 the command couldn’t run."))
        """
    }
}
