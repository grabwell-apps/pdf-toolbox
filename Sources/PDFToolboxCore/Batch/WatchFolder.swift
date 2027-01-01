import Foundation

/// A folder whose new files are processed on their own (T-A14.13, T-A4.26, T-A14.52, T-A14.58): each file that
/// arrives is left until it stops growing, then run through an automation; results go to the output folder and the
/// original is moved aside, so nothing is processed twice.
public struct WatchFolder: Codable, Equatable, Identifiable, Sendable {
    public var id = UUID()
    public var folderPath: String
    /// The automation it runs (by id) — its steps and naming are used, its output folder is replaced by ours.
    public var automationID: UUID?
    public var enabled = true
    /// Seconds a file must stay the same size before it is taken (T-A14.58 "waits a few seconds for more").
    public var settleSeconds = 3.0
    /// Results go here; empty = an "Output" subfolder of the watched folder.
    public var outputPath = ""
    /// Originals are moved here after processing; empty = an "Originals" subfolder. Failed files go to "Failed".
    public var originalsPath = ""
    public var extensions: [String] = ["pdf"]
    public var notify = true
    public init(folderPath: String) { self.folderPath = folderPath }

    public var folder: URL { URL(fileURLWithPath: folderPath, isDirectory: true) }
    public var outputFolder: URL { outputPath.isEmpty ? folder.appendingPathComponent(L("Output"), isDirectory: true) : URL(fileURLWithPath: outputPath, isDirectory: true) }
    public var originalsFolder: URL { originalsPath.isEmpty ? folder.appendingPathComponent(L("Originals"), isDirectory: true) : URL(fileURLWithPath: originalsPath, isDirectory: true) }
    public var failedFolder: URL { folder.appendingPathComponent(L("Failed"), isDirectory: true) }

    /// Why it can't run, if it can't: missing folder, output inside a loop, no automation.
    public func problem(automationExists: Bool) -> String? {
        var isDir: ObjCBool = false
        if !FileManager.default.fileExists(atPath: folderPath, isDirectory: &isDir) || !isDir.boolValue { return L("The watched folder doesn’t exist.") }
        if !automationExists { return L("Choose what to do with the files.") }
        if outputFolder.standardizedFileURL == folder.standardizedFileURL { return L("The output folder can’t be the watched folder itself.") }
        return nil
    }
}

/// Decides which files in a watched folder are ready: present at two looks at least `settle` seconds apart with
/// the same size and date, not hidden or half-downloaded, not seen before.
public struct WatchScanner: Sendable {
    public struct Seen: Equatable, Sendable { var size: Int; var modified: Date; var since: Date }
    public var pending: [String: Seen] = [:]
    public var taken = Set<String>()
    public init() {}

    /// One look at the folder (top level only). Returns the files to process now.
    public mutating func scan(_ w: WatchFolder, now: Date = Date()) -> [URL] {
        let fm = FileManager.default
        let files = ((try? fm.contentsOfDirectory(at: w.folder, includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey, .isRegularFileKey],
                                                   options: [.skipsHiddenFiles])) ?? [])
        var ready: [URL] = []
        var present = Set<String>()
        for u in files {
            guard let v = try? u.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey, .isRegularFileKey]), v.isRegularFile == true else { continue }
            let ext = u.pathExtension.lowercased()
            guard !BatchInputs.partialExtensions.contains(ext), w.extensions.isEmpty || w.extensions.contains(ext) else { continue }
            let key = u.standardizedFileURL.path
            present.insert(key)
            guard !taken.contains(key) else { continue }
            let size = v.fileSize ?? 0, mod = v.contentModificationDate ?? .distantPast
            if let p = pending[key], p.size == size, p.modified == mod {
                if size > 0, now.timeIntervalSince(p.since) >= w.settleSeconds { ready.append(u); taken.insert(key); pending[key] = nil }
            } else {
                pending[key] = Seen(size: size, modified: mod, since: now)
            }
        }
        // Forget files that went away (moved by us or by the user), so a new file of the same name is taken again.
        pending = pending.filter { present.contains($0.key) }
        taken = taken.filter { present.contains($0) }
        return ready.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
    }

    /// The output settings a watch folder uses with its automation's naming.
    public static func output(_ w: WatchFolder, automation: Automation) -> BatchOutput {
        var o = automation.output
        o.folder = .chosen
        o.chosenPath = w.outputFolder.path
        o.folderPerRun = false
        o.sourceAfter = .move
        o.movePath = w.originalsFolder.path
        if o.conflict == .overwrite { o.conflict = .keepBoth }
        return o
    }
}
