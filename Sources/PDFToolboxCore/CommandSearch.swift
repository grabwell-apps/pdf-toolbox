import Foundation

/// "Type to find any command, tool, setting or recent file" (T-A15.3). Items come from the app; matching is ours:
/// every typed word must appear (as a prefix of a word, or as letters in order for a single short word).
public struct CommandItem: Identifiable, Equatable, Sendable {
    public enum Kind: String, Sendable { case tool, command, setting, file }
    public let id: String
    public let title: String
    public let kind: Kind
    public let keywords: [String]
    public init(id: String, title: String, kind: Kind, keywords: [String] = []) {
        self.id = id; self.title = title; self.kind = kind; self.keywords = keywords
    }
}

public enum CommandSearch {
    /// Higher is better; nil = no match.
    public static func score(_ item: CommandItem, query: String) -> Int? {
        let q = query.lowercased().split(separator: " ").map(String.init).filter { !$0.isEmpty }
        if q.isEmpty { return 0 }
        let title = item.title.lowercased()
        let words = (title + " " + item.keywords.joined(separator: " ").lowercased())
            .split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
        var total = 0
        for term in q {
            if title.hasPrefix(term) { total += 100 }
            else if words.contains(where: { $0.hasPrefix(term) }) { total += 60 }
            else if title.contains(term) { total += 30 }
            else if q.count == 1, isSubsequence(term, of: title) { total += 10 }
            else { return nil }
        }
        let kindBonus: Int
        switch item.kind { case .tool: kindBonus = 5; case .command: kindBonus = 4; case .file: kindBonus = 2; case .setting: kindBonus = 1 }
        return total + kindBonus - min(title.count, 40) / 10
    }

    static func isSubsequence(_ a: String, of b: String) -> Bool {
        var it = b.makeIterator()
        for ch in a { while true { guard let c = it.next() else { return false }; if c == ch { break } } }
        return true
    }

    public static func search(_ items: [CommandItem], query: String, limit: Int = 20) -> [CommandItem] {
        items.compactMap { i in score(i, query: query).map { (i, $0) } }
            .sorted { $0.1 != $1.1 ? $0.1 > $1.1 : $0.0.title < $1.0.title }
            .prefix(limit).map(\.0)
    }
}
