import Foundation

/// Update checks against the GitHub releases feed named in Info.plist (T-A15.50, T-A16.14). Nothing is sent but
/// the request itself; no data about the user or their files.
public enum Updates {
    public struct Release: Equatable, Sendable {
        public let version: String
        public let name: String
        public let notes: String
        public let page: URL?
        public let dmg: URL?
    }

    /// The newest non-draft, non-prerelease release in a GitHub releases API response.
    public static func newest(in json: Data) -> Release? {
        guard let arr = try? JSONSerialization.jsonObject(with: json) as? [[String: Any]] else { return nil }
        let rels: [Release] = arr.compactMap { r in
            guard (r["draft"] as? Bool) != true, (r["prerelease"] as? Bool) != true, let tag = r["tag_name"] as? String else { return nil }
            let assets = (r["assets"] as? [[String: Any]]) ?? []
            let dmg = assets.compactMap { $0["browser_download_url"] as? String }.first { $0.hasSuffix(".dmg") }
            return Release(version: tag.hasPrefix("v") ? String(tag.dropFirst()) : tag, name: r["name"] as? String ?? tag,
                           notes: r["body"] as? String ?? "", page: (r["html_url"] as? String).flatMap(URL.init(string:)),
                           dmg: dmg.flatMap(URL.init(string:)))
        }
        return rels.max { compare($0.version, $1.version) < 0 }
    }

    /// Compares dotted versions numerically ("0.10.0" > "0.9.3"); missing parts count as 0.
    public static func compare(_ a: String, _ b: String) -> Int {
        let pa = a.split(separator: ".").map { Int($0.prefix(while: \.isNumber)) ?? 0 }
        let pb = b.split(separator: ".").map { Int($0.prefix(while: \.isNumber)) ?? 0 }
        for i in 0..<max(pa.count, pb.count) {
            let x = i < pa.count ? pa[i] : 0, y = i < pb.count ? pb[i] : 0
            if x != y { return x < y ? -1 : 1 }
        }
        return 0
    }

    /// Whether an automatic check is due.
    public static func isDue(_ f: AppSettings.UpdateFrequency, last: Date?, now: Date = Date()) -> Bool {
        guard let last else { return f != .never }
        let days: Double
        switch f { case .daily: days = 1; case .weekly: days = 7; case .monthly: days = 30; case .never: return false }
        return now.timeIntervalSince(last) >= days * 86400
    }

    public enum Outcome: Equatable, Sendable { case upToDate, available(Release), skipped(Release) }
    public static func outcome(current: String, newest: Release?, skipped: String?) -> Outcome {
        guard let n = newest, compare(n.version, current) > 0 else { return .upToDate }
        return n.version == skipped ? .skipped(n) : .available(n)
    }
}
