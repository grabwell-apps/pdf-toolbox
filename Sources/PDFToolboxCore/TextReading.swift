import Foundation

/// Plain-text reading of a document: the Text View window and reflowed reading (T-A1.112, T-A1.113).
public enum TextReflow {
    /// Joins the lines of one page into paragraphs: a line break stays only where a paragraph seems to end
    /// (an empty line, a line ending a sentence that is clearly shorter than the others, or a list item next).
    /// Words broken with a hyphen at a line end are joined again.
    public static func reflow(_ text: String) -> String {
        let lines = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
            .components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
        let typical = lines.map(\.count).filter { $0 > 0 }.sorted().last.map { Double($0) } ?? 0
        var out = ""
        var current = ""
        func flush() { if !current.isEmpty { out += (out.isEmpty ? "" : "\n\n") + current; current = "" } }
        for (i, line) in lines.enumerated() {
            if line.isEmpty { flush(); continue }
            if isListItem(line) { flush() }
            if current.isEmpty { current = line }
            else if current.hasSuffix("-"), let f = line.first, f.isLowercase { current = String(current.dropLast()) + line }
            else { current += " " + line }
            let next = i + 1 < lines.count ? lines[i + 1] : ""
            let ends = line.last.map { ".!?:;”\"".contains($0) } ?? false
            if ends && Double(line.count) < typical * 0.8 { flush() }
            else if !next.isEmpty && isListItem(next) { flush() }
        }
        flush()
        return out
    }
    static func isListItem(_ s: String) -> Bool {
        if let f = s.first, "•‣◦▪–-*".contains(f), s.dropFirst().first == " " { return true }
        let digits = s.prefix { $0.isNumber }
        if !digits.isEmpty, digits.count <= 3, let after = s.dropFirst(digits.count).first, after == "." || after == ")" { return true }
        return false
    }
}

/// Attachments whose type can run programs are never opened from a PDF (T-A1.119): they can only be saved.
public enum AttachmentSafety {
    static let risky: Set<String> = ["app", "command", "tool", "sh", "bash", "zsh", "csh", "ksh", "pkg", "mpkg", "scpt", "scptd",
                                     "applescript", "workflow", "action", "terminal", "jar", "exe", "bat", "cmd", "com", "msi",
                                     "vbs", "vbe", "ps1", "js", "jse", "wsf", "osax", "kext", "prefpane", "plugin", "dylib",
                                     "py", "pl", "rb", "webloc", "inetloc", "fileloc", "url", "lnk", "scr", "reg", "dmg", "iso"]
    public static func mayOpen(_ name: String) -> Bool { !risky.contains((name as NSString).pathExtension.lowercased()) }
}
