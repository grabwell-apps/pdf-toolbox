import Foundation

/// Page ranges as typed in every dialog: "1, 3, 5-7", "-7" (1 to 7), "7-" (7 to the end), "^1" (last page),
/// "^3-^1" (third from the end to the last), "all", in any order, repeats allowed. Pages are 1-based for people and
/// returned 0-based.
public struct PageRange: Equatable, Sendable {
    public enum Problem: Error, Equatable, CustomStringConvertible {
        case empty
        case notUnderstood(String)
        case outOfRange(String, pageCount: Int)
        case backwards(String)
        public var description: String {
            switch self {
            case .empty: return L("Type the pages, for example 1, 3, 5-7.")
            case .notUnderstood(let part): return String(format: L("“%@” isn’t a page or a range. Use numbers like 1, 3, 5-7, 7- or ^1 for the last page."), part)
            case .outOfRange(let part, let n): return String(format: L("“%@” is outside the document, which has %d pages."), part, n)
            case .backwards(let part): return String(format: L("“%@” goes backwards. Write the first page first."), part)
            }
        }
    }

    /// The pages in the order typed (0-based), repeats kept.
    public let pages: [Int]

    public init(pages: [Int]) { self.pages = pages }

    /// Parses `text` for a document of `pageCount` pages. `allowReversed` lets "7-3" mean 7, 6, 5, 4, 3.
    public static func parse(_ text: String, pageCount: Int, allowReversed: Bool = false) throws -> PageRange {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { throw Problem.empty }
        if ["all", "*"].contains(trimmed.lowercased()) { return PageRange(pages: Array(0..<pageCount)) }
        var out: [Int] = []
        for raw in trimmed.split(whereSeparator: { $0 == "," || $0 == ";" }) {
            let part = raw.trimmingCharacters(in: .whitespaces)
            if part.isEmpty { continue }
            let dash = part.firstIndex(where: { $0 == "-" || $0 == "–" })
            func page(_ s: Substring) throws -> Int? {
                let t = s.trimmingCharacters(in: .whitespaces)
                if t.isEmpty { return nil }
                let fromEnd = t.hasPrefix("^")
                guard let n = Int(fromEnd ? String(t.dropFirst()) : t), n >= 1 else { throw Problem.notUnderstood(part) }
                let p = fromEnd ? pageCount - n + 1 : n
                guard p >= 1, p <= pageCount else { throw Problem.outOfRange(part, pageCount: pageCount) }
                return p
            }
            if let d = dash {
                let a = try page(part[..<d]) ?? 1
                let b = try page(part[part.index(after: d)...]) ?? pageCount
                if a <= b { out += (a...b).map { $0 - 1 } }
                else if allowReversed { out += stride(from: a, through: b, by: -1).map { $0 - 1 } }
                else { throw Problem.backwards(part) }
            } else if let p = try page(Substring(part)) {
                out.append(p - 1)
            }
        }
        if out.isEmpty { throw Problem.empty }
        return PageRange(pages: out)
    }

    /// Writes 0-based pages back in the short form ("1-3, 5"), in the given order.
    public static func describe(_ pages: [Int]) -> String {
        var parts: [String] = []
        var i = 0
        while i < pages.count {
            var j = i
            while j + 1 < pages.count && pages[j + 1] == pages[j] + 1 { j += 1 }
            parts.append(j > i ? "\(pages[i] + 1)-\(pages[j] + 1)" : "\(pages[i] + 1)")
            i = j + 1
        }
        return parts.joined(separator: ", ")
    }
}
