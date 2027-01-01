import Foundation
import CoreGraphics

/// The comment list's logic (T-A8.84–T-A8.90): threads, review status, grouping, filters and search.
public struct CommentList: Sendable {
    public enum Grouping: String, CaseIterable, Codable, Sendable {
        case page, type, author, created, modified, colour, subject, status, statusAndAuthor, lastStatusAuthor
        public var title: String {
            switch self {
            case .page: return "Page"
            case .type: return "Type"
            case .author: return "Author"
            case .created: return "Date Created"
            case .modified: return "Date Modified"
            case .colour: return "Color"
            case .subject: return "Subject"
            case .status: return "Status"
            case .statusAndAuthor: return "Status and Author"
            case .lastStatusAuthor: return "Author of Last Status"
            }
        }
    }

    /// Review states (Acrobat's review model) and the simple "marked" check box.
    public static let reviewStates = ["Accepted", "Rejected", "Cancelled", "Completed", "None"]

    public struct Filter: Equatable, Codable, Sendable {
        public var kinds: Set<String> = []        // kind names; empty = all
        public var authors: Set<String> = []
        public var colours: Set<String> = []      // hex
        public var statuses: Set<String> = []
        /// nil = all; true = only checked; false = only unchecked.
        public var checked: Bool? = nil
        public var showHidden = false
        public var text = ""
        public init() {}
        public var isActive: Bool { !kinds.isEmpty || !authors.isEmpty || !colours.isEmpty || !statuses.isEmpty || checked != nil || !text.isEmpty }
    }

    public struct Group: Identifiable, Sendable {
        public var id: String { title }
        public var title: String
        public var items: [Annotation]
    }

    public let all: [Annotation]
    public init(_ all: [Annotation]) { self.all = all }

    /// Top-level comments (not replies, not status records, not links or fields).
    public var topLevel: [Annotation] { all.filter { $0.isComment && !$0.isReply && !$0.isStatusReply } }

    public func replies(to a: Annotation) -> [Annotation] {
        all.filter { $0.inReplyTo == a.id && $0.isReply && !$0.isStatusReply }.sorted { ($0.created ?? .distantPast) < ($1.created ?? .distantPast) }
    }

    /// Status history of a comment, oldest first (T-A8.86): Review model and the Marked check box are kept apart.
    public func statusHistory(_ a: Annotation, model: String = "Review") -> [Annotation] {
        all.filter { $0.inReplyTo == a.id && $0.stateModel == model }.sorted { ($0.modified ?? $0.created ?? .distantPast) < ($1.modified ?? $1.created ?? .distantPast) }
    }
    public func status(_ a: Annotation) -> String? { statusHistory(a).last?.state.flatMap { $0 == "None" ? nil : $0 } }
    public func isChecked(_ a: Annotation) -> Bool { statusHistory(a, model: "Marked").last?.state == "Marked" }

    public func matches(_ a: Annotation, _ f: Filter) -> Bool {
        if !f.showHidden, a.isHidden || a.noView { return false }
        if !f.kinds.isEmpty, !f.kinds.contains(a.kindName) { return false }
        if !f.authors.isEmpty, !f.authors.contains(a.author) { return false }
        if !f.colours.isEmpty, !f.colours.contains(a.color?.hex ?? a.interior?.hex ?? "") { return false }
        if !f.statuses.isEmpty, !f.statuses.contains(status(a) ?? "None") { return false }
        if let c = f.checked, isChecked(a) != c { return false }
        if !f.text.isEmpty {
            let t = f.text.lowercased()
            let hay = ([a.contents, a.author, a.subject, a.kindName] + replies(to: a).map(\.contents)).joined(separator: "\n").lowercased()
            if !hay.contains(t) { return false }
        }
        return true
    }

    /// Comments in visual order on the page (top to bottom, then left to right).
    static func visualOrder(_ a: Annotation, _ b: Annotation) -> Bool {
        if a.page != b.page { return a.page < b.page }
        if abs(a.rect.maxY - b.rect.maxY) > 2 { return a.rect.maxY > b.rect.maxY }
        return a.rect.minX < b.rect.minX
    }

    public func groups(by g: Grouping, filter: Filter = Filter(), pageLabel: (Int) -> String = { "Page \($0 + 1)" },
                       locale: Locale = .current) -> [Group] {
        let items = topLevel.filter { matches($0, filter) }.sorted(by: Self.visualOrder)
        let df = DateFormatter(); df.locale = locale; df.dateStyle = .medium; df.timeStyle = .none
        func key(_ a: Annotation) -> (String, String) {   // (sort key, title)
            switch g {
            case .page: return (String(format: "%06d", a.page), pageLabel(a.page))
            case .type: return (a.kindName, a.kindName)
            case .author: return (a.author.lowercased(), a.author.isEmpty ? "No Author" : a.author)
            case .created:
                let d = a.created ?? .distantPast
                return (String(format: "%012.0f", -d.timeIntervalSince1970), a.created.map { df.string(from: $0) } ?? "No Date")
            case .modified:
                let d = a.modified ?? a.created ?? .distantPast
                return (String(format: "%012.0f", -d.timeIntervalSince1970), (a.modified ?? a.created).map { df.string(from: $0) } ?? "No Date")
            case .colour: let c = a.color ?? a.interior; return (c?.hex ?? "~", c?.name.capitalized ?? "No Color")
            case .subject: return (a.subject.lowercased(), a.subject.isEmpty ? a.kindName : a.subject)
            case .status: let s = status(a) ?? "None"; return (s, s)
            case .statusAndAuthor:
                let h = statusHistory(a).last
                let s = (h?.state ?? "None") + (h.map { " by \($0.author)" } ?? "")
                return (s, s)
            case .lastStatusAuthor: let s = statusHistory(a).last?.author ?? "No Status"; return (s, s)
            }
        }
        var order: [String] = []
        var map: [String: (String, [Annotation])] = [:]
        for a in items {
            let (k, t) = key(a)
            if map[k] == nil { order.append(k); map[k] = (t, []) }
            map[k]!.1.append(a)
        }
        return order.sorted().map { Group(title: map[$0]!.0, items: map[$0]!.1) }
    }

    /// Values for the filter menus.
    public var authors: [String] { Array(Set(topLevel.map(\.author))).sorted() }
    public var kinds: [String] { Array(Set(topLevel.map(\.kindName))).sorted() }
    public var colours: [String] { Array(Set(topLevel.compactMap { ($0.color ?? $0.interior)?.hex })).sorted() }

    /// The comment after (or before) `id` in list order, wrapping round (T-A8.84 next/previous comment).
    public func neighbour(of id: String?, forward: Bool, filter: Filter = Filter()) -> Annotation? {
        let items = topLevel.filter { matches($0, filter) }.sorted(by: Self.visualOrder)
        guard !items.isEmpty else { return nil }
        guard let id, let i = items.firstIndex(where: { $0.id == id }) else { return forward ? items.first : items.last }
        return items[(i + (forward ? 1 : items.count - 1)) % items.count]
    }

    /// A new reply to `a` (T-A8.85).
    public static func reply(to a: Annotation, text: String, author: String, date: Date = Date()) -> Annotation {
        var r = Annotation(kind: .note, page: a.page, rect: CGRect(x: a.rect.minX, y: a.rect.maxY - 20, width: 20, height: 20))
        r.contents = text; r.author = author; r.created = date; r.modified = date
        r.inReplyTo = a.id; r.replyType = "R"
        r.flags = 4 | 8 | 16 | 2      // hidden: shown in the parent's thread, not as an icon of its own
        r.icon = "Comment"; r.color = a.color
        r.subject = "Reply"
        return r
    }

    /// A status record (T-A8.86): Review states or the Marked check box, by `author`.
    public static func statusRecord(for a: Annotation, state: String, model: String = "Review", author: String, date: Date = Date()) -> Annotation {
        var r = reply(to: a, text: "\(state) set by \(author)", author: author, date: date)
        r.state = state; r.stateModel = model
        return r
    }
}
