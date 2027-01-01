import Foundation

/// Output file names from a template (T-A10.37, T-A14.36). Fields in braces:
/// `{name}` the original name without extension, `{tool}` what the run did ("compressed"), `{n}` a counter (`{n:3}`
/// pads to three digits), `{date}` (2026-12-31), `{time}` (14-05-09), `{title}` and `{author}` from the document,
/// `{pages}` its page count, `{folder}` the original's folder name. Characters a Mac file name can't hold are
/// replaced; an empty result falls back to the original name.
public struct NameTemplate: Codable, Equatable, Sendable {
    public var pattern: String
    /// First counter value, and the step between files.
    public var start = 1
    public var step = 1
    /// With a counter, numbers already used in the folder are skipped, so a second run continues after the first.
    public var continueNumbering = true
    public init(_ pattern: String = "{name}") { self.pattern = pattern }

    public struct Values: Sendable {
        public var name: String
        public var tool = ""
        public var title = ""
        public var author = ""
        public var pages = 0
        public var folder = ""
        public var date = Date()
        public init(name: String) { self.name = name }
    }

    public var usesCounter: Bool { pattern.contains("{n}") || pattern.contains("{n:") }

    /// The name (without extension) for one file and counter value.
    public func expand(_ v: Values, counter: Int) -> String { render(v, counter: counter, clean: true) }
    /// Fields expanded in free text (document properties): no file-name clean-up.
    public func expandText(_ v: Values) -> String { render(v, counter: start, clean: false) }

    private func render(_ v: Values, counter: Int, clean: Bool) -> String {
        var out = ""
        var rest = Substring(pattern)
        while let open = rest.firstIndex(of: "{") {
            out += rest[..<open]
            guard let close = rest[open...].firstIndex(of: "}") else { out += rest[open...]; rest = ""; break }
            let field = rest[rest.index(after: open)..<close]
            out += value(String(field), v, counter: counter) ?? "{\(field)}"
            rest = rest[rest.index(after: close)...]
        }
        out += rest
        guard clean else { return out }
        let safe = Self.safe(out)
        return safe.isEmpty ? Self.safe(v.name) : safe
    }

    private func value(_ field: String, _ v: Values, counter: Int) -> String? {
        let parts = field.split(separator: ":", maxSplits: 1).map(String.init)
        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        switch parts[0].lowercased() {
        case "name": return v.name
        case "tool": return v.tool
        case "title": return v.title.isEmpty ? v.name : v.title
        case "author": return v.author
        case "pages": return String(v.pages)
        case "folder": return v.folder
        case "date": df.dateFormat = parts.count > 1 ? parts[1] : "yyyy-MM-dd"; return df.string(from: v.date)
        case "time": df.dateFormat = parts.count > 1 ? parts[1] : "HH-mm-ss"; return df.string(from: v.date)
        case "n":
            let digits = parts.count > 1 ? Int(parts[1]) ?? 1 : 1
            let s = String(counter)
            return String(repeating: "0", count: max(0, digits - s.count)) + s
        default: return nil
        }
    }

    /// A file name a Mac (and other systems) accepts: no slashes, colons or control characters, no leading dot,
    /// at most 200 characters.
    public static func safe(_ s: String) -> String {
        let bad = CharacterSet(charactersIn: "/:\\?%*|\"<>").union(.controlCharacters).union(.newlines)
        var t = String(String.UnicodeScalarView(s.unicodeScalars.map { bad.contains($0) ? "-" : $0 }))
        t = t.trimmingCharacters(in: .whitespaces)
        while t.hasPrefix(".") { t.removeFirst() }
        return String(t.prefix(200))
    }
}
