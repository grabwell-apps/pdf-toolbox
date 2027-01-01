import Foundation

/// Where tools write their results: a new file next to the original by default ("report-merged.pdf"), never over
/// an existing file unless the user chose "Replace original".
public struct OutputNaming: Codable, Equatable, Sendable {
    public enum Folder: String, Codable, CaseIterable, Sendable { case besideOriginal, fixed, ask }
    public var folder: Folder = .besideOriginal
    /// Used when `folder` is `.fixed`.
    public var fixedFolderPath: String = ""
    /// Joins the original name and the tool's suffix: "report" + "-" + "merged".
    public var separator: String = "-"
    public init() {}

    /// A free file URL for `base` + suffix in `directory` with extension `ext`, adding " 2", " 3"… when taken.
    public static func freeURL(directory: URL, base: String, suffix: String?, separator: String = "-", ext: String = "pdf",
                               exists: (URL) -> Bool = { FileManager.default.fileExists(atPath: $0.path) }) -> URL {
        let stem = (suffix?.isEmpty ?? true) ? base : base + separator + suffix!
        var n = 1
        while true {
            let name = n == 1 ? stem : "\(stem) \(n)"
            let url = directory.appendingPathComponent(name).appendingPathExtension(ext)
            if !exists(url) { return url }
            n += 1
        }
    }

    /// The output for one input file of a tool.
    public func output(for input: URL, suffix: String, ext: String = "pdf",
                       exists: (URL) -> Bool = { FileManager.default.fileExists(atPath: $0.path) }) -> URL? {
        let dir: URL
        switch folder {
        case .besideOriginal: dir = input.deletingLastPathComponent()
        case .fixed:
            guard !fixedFolderPath.isEmpty else { return nil }
            dir = URL(fileURLWithPath: fixedFolderPath, isDirectory: true)
        case .ask: return nil
        }
        return Self.freeURL(directory: dir, base: input.deletingPathExtension().lastPathComponent, suffix: suffix,
                            separator: separator, ext: ext, exists: exists)
    }
}
