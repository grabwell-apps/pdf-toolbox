import Foundation

/// What happens when a link in a document is clicked (T-A1.66). Page links just go; web and mail links ask first
/// unless the user trusts the host; anything else (files, scripts, apps) is refused with an explanation.
public enum LinkPolicy {
    public enum Decision: Equatable, Sendable { case open, ask(host: String), refuse(reason: String) }

    public static func decide(_ url: URL, confirmWebLinks: Bool, trustedHosts: [String]) -> Decision {
        let scheme = url.scheme?.lowercased() ?? ""
        switch scheme {
        case "http", "https":
            let host = url.host?.lowercased() ?? ""
            if !confirmWebLinks || trustedHosts.contains(host) { return .open }
            return .ask(host: host)
        case "mailto":
            return confirmWebLinks ? .ask(host: url.absoluteString.replacingOccurrences(of: "mailto:", with: "")) : .open
        case "file":
            return .refuse(reason: L("This link points to a file on this Mac. For safety, {app} doesn’t open files from links in documents."))
        case "javascript":
            return .refuse(reason: L("This link runs a script. {app} doesn’t run scripts from documents."))
        default:
            return .refuse(reason: String(format: L("This link would open another app (“%@:”). {app} only opens web and e-mail links."), scheme))
        }
    }
}
