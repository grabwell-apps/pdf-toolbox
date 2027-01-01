import Foundation

/// What the app lets the Office route do on the Mac (the self-test supplies a recording stand-in).
public protocol OfficeHost: AnyObject {
    /// Where an app is installed, by bundle identifier.
    func installedApp(_ bundleID: String) -> URL?
    /// Runs an AppleScript; errorNumber is 0 on success.
    func runAppleScript(_ source: String) -> (errorNumber: Int, message: String)
    /// Runs a program and waits up to `timeout` seconds.
    func runProcess(_ program: URL, _ arguments: [String], timeout: TimeInterval) -> (status: Int32, output: String)
}

/// Office, iWork and other documents to PDF through apps already on the Mac: Microsoft Office first, then
/// Pages, Numbers or Keynote, then LibreOffice without a window. Nothing is bundled and nothing is uploaded.
public enum OfficeConvert {
    public enum Route: String, CaseIterable, Codable, Sendable {
        case word, excel, powerPoint, pages, numbers, keynote, libreOffice

        public var bundleID: String {
            switch self {
            case .word: "com.microsoft.Word"
            case .excel: "com.microsoft.Excel"
            case .powerPoint: "com.microsoft.Powerpoint"
            case .pages: "com.apple.iWork.Pages"
            case .numbers: "com.apple.iWork.Numbers"
            case .keynote: "com.apple.iWork.Keynote"
            case .libreOffice: "org.libreoffice.script"
            }
        }
        public var appName: String {
            switch self {
            case .word: "Microsoft Word"; case .excel: "Microsoft Excel"; case .powerPoint: "Microsoft PowerPoint"
            case .pages: "Pages"; case .numbers: "Numbers"; case .keynote: "Keynote"; case .libreOffice: "LibreOffice"
            }
        }
        /// File types the app opens (lower-case extensions).
        public var extensions: Set<String> {
            switch self {
            case .word: ["doc", "docx", "docm", "dot", "dotx", "dotm", "rtf", "odt", "wpd"]
            case .excel: ["xls", "xlsx", "xlsm", "xlsb", "xlt", "xltx", "ods"]
            case .powerPoint: ["ppt", "pptx", "pptm", "pps", "ppsx", "pot", "potx", "odp"]
            case .pages: ["pages", "doc", "docx", "rtf"]
            case .numbers: ["numbers", "xls", "xlsx"]
            case .keynote: ["key", "ppt", "pptx"]
            case .libreOffice: ["doc", "docx", "docm", "dot", "dotx", "rtf", "odt", "ott", "fodt", "wpd", "wps", "xls", "xlsx", "xlsm", "xlsb",
                                "ods", "ots", "fods", "ppt", "pptx", "pptm", "pps", "ppsx", "odp", "otp", "fodp", "odg", "vsd", "vsdx",
                                "pub", "pages", "numbers", "key"]
            }
        }
    }

    /// Every Office-type extension some route can open.
    public static var supportedExtensions: Set<String> { Route.allCases.reduce(into: Set<String>()) { $0.formUnion($1.extensions) } }

    /// The installed routes for a file type, in the order they are tried.
    public static func routes(forExtension ext: String, host: OfficeHost) -> [Route] {
        let e = ext.lowercased()
        return Route.allCases.filter { $0.extensions.contains(e) && program(for: $0, host: host) != nil }
    }

    static func program(for r: Route, host: OfficeHost) -> URL? {
        guard let app = host.installedApp(r.bundleID) ?? (r == .libreOffice ? host.installedApp("org.libreoffice.LibreOffice") : nil) else { return nil }
        return r == .libreOffice ? app.appendingPathComponent("Contents/MacOS/soffice") : app
    }

    public enum Failure: Error, Equatable, CustomStringConvertible {
        /// No installed app opens this type.
        case noApp(String)
        /// macOS hasn't let this app control the other one (Privacy & Security > Automation).
        case automationDenied(Route)
        case appFailed(Route, String)
        case noOutput(Route)
        case timedOut(Route)

        public var description: String {
            switch self {
            case .noApp(let ext):
                String(format: L("No app on this Mac converts .%@ files. Install Microsoft Office, Pages, Numbers, Keynote or LibreOffice, or save the file as PDF from the app that made it."), ext)
            case .automationDenied(let r):
                String(format: L("{app} isn't allowed to control %@. Turn it on in System Settings > Privacy & Security > Automation, then try again."), r.appName)
                    .replacingOccurrences(of: "{app}", with: AppInfo.name)
            case .appFailed(let r, let m): String(format: L("%@ couldn't convert the file: %@"), r.appName, m)
            case .noOutput(let r): String(format: L("%@ didn't write a PDF. If it asked for access to a folder, allow it and try again."), r.appName)
            case .timedOut(let r): String(format: L("%@ took too long to convert the file."), r.appName)
            }
        }
        public var isPermission: Bool { if case .automationDenied = self { return true }; return false }
    }

    // MARK: Scripts

    static func quoted(_ s: String) -> String {
        "\"" + s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }

    /// The AppleScript that converts `input` to `output` with an app (nil for LibreOffice, which runs as a program).
    /// The app is quit again afterwards when it wasn't running before.
    public static func script(_ r: Route, input: String, output: String) -> String? {
        let i = quoted(input), o = quoted(output), id = quoted(r.bundleID)
        let body: String
        switch r {
        case .word:
            body = """
                open (POSIX file \(i))
                set theDoc to active document
                save as theDoc file name \(o) file format format PDF
                close theDoc saving no
            """
        case .excel:
            body = """
                open (POSIX file \(i))
                set theBook to active workbook
                save workbook as theBook filename \(o) file format PDF file format
                close theBook saving no
            """
        case .powerPoint:
            body = """
                open (POSIX file \(i))
                set thePres to active presentation
                save thePres in (POSIX file \(o)) as save as PDF
                close thePres
            """
        case .pages, .numbers, .keynote:
            body = """
                set theDoc to open (POSIX file \(i))
                export theDoc to (POSIX file \(o)) as PDF
                close theDoc saving no
            """
        case .libreOffice: return nil
        }
        return """
        set wasRunning to application id \(id) is running
        with timeout of 600 seconds
            tell application id \(id)
        \(body)
            end tell
        end timeout
        if not wasRunning then tell application id \(id) to quit
        """
    }

    /// LibreOffice without a window, with its own settings folder so a running copy isn't disturbed.
    public static func libreOfficeArguments(input: String, outputFolder: String, profile: String) -> [String] {
        ["-env:UserInstallation=" + URL(fileURLWithPath: profile).absoluteString, "--headless", "--norestore", "--nologo",
         "--convert-to", "pdf", "--outdir", outputFolder, input]
    }

    /// AppleScript errors: -1743 = not permitted to send Apple events, -1744 = would need consent, -600 / -609 = app
    /// not running or quit, -1712 = timed out.
    static func failure(errorNumber n: Int, message: String, route r: Route) -> Failure {
        switch n {
        case -1743, -1744: return .automationDenied(r)
        case -1712: return .timedOut(r)
        default: return .appFailed(r, message.isEmpty ? String(format: L("error %d"), n) : message)
        }
    }

    // MARK: Converting

    public struct Outcome {
        public var data: Data
        public var route: Route
        /// Routes tried before the one that worked, with why they failed.
        public var skipped: [(Route, Failure)]
    }

    /// Converts a file with the first installed app that manages it. A missing Automation permission stops at once
    /// (the user can allow it and retry); other failures move on to the next app. `only` limits the routes.
    public static func convert(_ input: URL, host: OfficeHost, only: Route? = nil, workFolder: URL,
                               timeout: TimeInterval = 600) -> Result<Outcome, Failure> {
        let ext = input.pathExtension.lowercased()
        var list = routes(forExtension: ext, host: host)
        if let only { list = list.filter { $0 == only } }
        guard !list.isEmpty else { return .failure(.noApp(ext)) }
        var skipped: [(Route, Failure)] = []
        let fm = FileManager.default
        for r in list {
            let folder = workFolder.appendingPathComponent(UUID().uuidString, isDirectory: true)
            try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
            defer { try? fm.removeItem(at: folder) }
            let out = folder.appendingPathComponent(input.deletingPathExtension().lastPathComponent + ".pdf")
            if r == .libreOffice {
                guard let soffice = program(for: r, host: host) else { continue }
                let profile = folder.appendingPathComponent("profile", isDirectory: true).path
                let res = host.runProcess(soffice, libreOfficeArguments(input: input.path, outputFolder: folder.path, profile: profile), timeout: timeout)
                if res.status == -15 || res.status == 9 { skipped.append((r, .timedOut(r))); continue }
                if res.status != 0 { skipped.append((r, .appFailed(r, res.output.split(separator: "\n").last.map(String.init) ?? "status \(res.status)"))); continue }
            } else {
                guard let s = script(r, input: input.path, output: out.path) else { continue }
                let res = host.runAppleScript(s)
                if res.errorNumber != 0 {
                    let f = failure(errorNumber: res.errorNumber, message: res.message, route: r)
                    if f.isPermission { return .failure(f) }
                    skipped.append((r, f)); continue
                }
            }
            guard let data = fm.contents(atPath: out.path), data.starts(with: Data("%PDF".utf8)) else { skipped.append((r, .noOutput(r))); continue }
            return .success(Outcome(data: data, route: r, skipped: skipped))
        }
        return .failure(skipped.last?.1 ?? .noApp(ext))
    }
}
