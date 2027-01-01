import Foundation

/// Localised text with the app's name filled in where the message says "{app}". The name itself is never written in
/// code: it comes from Info.plist, which scripts/build-app.sh fills from the private name file.
public func L(_ s: String) -> String {
    let t = NSLocalizedString(s, bundle: .main, comment: "")
    return t.contains("{app}") ? t.replacingOccurrences(of: "{app}", with: AppInfo.name) : t
}

/// What the app knows about itself, read from Info.plist (written by the build script).
public enum AppInfo {
    static var info: [String: Any] { Bundle.main.infoDictionary ?? [:] }
    /// The name people see. A bare build from `swift build` has no Info.plist: then the executable's name is used.
    public static var name: String {
        (info["CFBundleDisplayName"] as? String) ?? (info["CFBundleName"] as? String) ?? ProcessInfo.processInfo.processName
    }
    public static var version: String { info["CFBundleShortVersionString"] as? String ?? "0.0.0" }
    public static var bundleID: String { Bundle.main.bundleIdentifier ?? Identifiers.fallbackBundleID }
    public static var homePage: URL? { url("AppHomePage") }
    public static var repository: URL? { url("AppRepository") }
    public static var updateFeed: URL? { url("UpdateFeedURL") }
    public static var urlScheme: String? { (info["AppURLScheme"] as? String).flatMap { $0.isEmpty ? nil : $0 } }
    static func url(_ key: String) -> URL? {
        guard let s = info[key] as? String, !s.isEmpty else { return nil }
        return URL(string: s)
    }
}

/// Identifiers that locate the user's data. They never change, whatever the app is called.
public enum Identifiers {
    /// Used only by bare development builds, which have no Info.plist.
    public static let fallbackBundleID = "app.grabwell.pdf"
    /// Settings keys (one JSON value per area).
    public static let settingsKey = "settings.app"
    public static let libraryKey = "library.files"
    /// Folder name under Application Support (sessions, presets, recovery data).
    public static let dataFolder = "app.grabwell.pdf"
}
