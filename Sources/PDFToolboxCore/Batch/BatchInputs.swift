import Foundation

/// The files a batch works on (T-A14.35): files as given, folders opened (with their subfolders when asked), hidden
/// and half-downloaded files left out, each file once, folder contents in Finder order.
public enum BatchInputs {
    public struct Options: Codable, Equatable, Sendable {
        public var includeSubfolders = false
        /// Only these extensions (lower case, no dot); empty = every file.
        public var extensions: [String] = ["pdf"]
        public init() {}
    }

    /// Partial downloads and temporary files no tool should pick up.
    public static let partialExtensions: Set<String> = ["download", "crdownload", "part", "partial", "tmp", "sb-", "icloud"]

    public static func gather(_ urls: [URL], options: Options = Options()) -> [URL] {
        var out: [URL] = []
        var seen = Set<String>()
        let fm = FileManager.default
        func accept(_ u: URL) {
            let name = u.lastPathComponent
            guard !name.hasPrefix("."), !partialExtensions.contains(u.pathExtension.lowercased()) else { return }
            guard options.extensions.isEmpty || options.extensions.contains(u.pathExtension.lowercased()) else { return }
            let key = u.standardizedFileURL.path
            if seen.insert(key).inserted { out.append(u.standardizedFileURL) }
        }
        for u in urls {
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: u.path, isDirectory: &isDir) else { continue }
            if !isDir.boolValue { accept(u); continue }
            var found: [URL] = []
            if options.includeSubfolders {
                let e = fm.enumerator(at: u, includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles, .skipsPackageDescendants])
                while let f = e?.nextObject() as? URL {
                    if (try? f.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true { found.append(f) }
                }
            } else {
                found = ((try? fm.contentsOfDirectory(at: u, includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles])) ?? [])
                    .filter { (try? $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true }
            }
            found.sort { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
            found.forEach(accept)
        }
        return out
    }
}
