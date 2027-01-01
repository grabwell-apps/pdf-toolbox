import Foundation
import CoreGraphics

/// A page's tab order (T-A5.47): rows, columns, the document structure, the stored (manual) order, or not set.
public enum TabOrder: Equatable, Sendable {
    case rows, columns, structure, unspecified
    /// Widgets in this order (the rest follow).
    case manual([PDFRef])
    var tabsName: String? {
        switch self { case .rows: return "R"; case .columns: return "C"; case .structure: return "S"; case .unspecified, .manual: return nil }
    }
    public init(tabs: String?) {
        switch tabs { case "R": self = .rows; case "C": self = .columns; case "S": self = .structure; default: self = .unspecified }
    }
}

/// Moving between fields while filling: the order Tab follows, page by page.
public enum FormNavigation {
    public struct Stop: Hashable, Sendable {
        public var field: String
        public var widget: Int
        public var page: Int
        public var rect: CGRect
        public init(field: String, widget: Int, page: Int, rect: CGRect) { self.field = field; self.widget = widget; self.page = page; self.rect = rect }
        /// The same box of the same field (position aside, so a moved box is still the same stop).
        public static func == (a: Stop, b: Stop) -> Bool { a.field == b.field && a.widget == b.widget }
        public func hash(into h: inout Hasher) { h.combine(field); h.combine(widget) }
    }

    /// Every widget Tab can reach, in order. Read-only and hidden fields are skipped (unless `includeAll`).
    /// A page with no setting uses rows when `automatic` is on, otherwise the stored order.
    public static func order(_ form: PDFForm, automatic: Bool = true, includeAll: Bool = false) -> [Stop] {
        var byPage: [Int: [Stop]] = [:]
        var refOf: [String: Int] = [:]
        for fl in form.fields where includeAll || !fl.isReadOnly {
            // A radio group is one stop (its chosen button, or the first); arrows move within it.
            let chosen = fl.kind == .radio && !includeAll ? (fl.widgets.firstIndex { $0.onState != nil && $0.onState == fl.value.text } ?? 0) : nil
            for (i, w) in fl.widgets.enumerated() where (includeAll || !w.isHidden) && (chosen == nil || chosen == i) {
                let s = Stop(field: fl.name, widget: i, page: w.page, rect: w.rect)
                byPage[w.page, default: []].append(s)
                if let r = w.ref { refOf["\(fl.name)#\(i)"] = r.num }
            }
        }
        var out: [Stop] = []
        for p in byPage.keys.sorted() {
            let stops = byPage[p]!
            let tabs = form.pageTabs[p]
            let mode: String = tabs ?? (automatic ? "R" : "A")
            switch mode {
            case "R": out += rows(stops)
            case "C": out += stops.sorted { abs($0.rect.minX - $1.rect.minX) > 2 ? $0.rect.minX < $1.rect.minX : $0.rect.maxY > $1.rect.maxY }
            default:
                // Stored order: position in /Annots.
                let order = form.annotOrder[p] ?? []
                func pos(_ s: Stop) -> Int { refOf["\(s.field)#\(s.widget)"].flatMap { order.firstIndex(of: $0) } ?? Int.max }
                out += stops.enumerated().sorted { a, b in pos(a.element) != pos(b.element) ? pos(a.element) < pos(b.element) : a.offset < b.offset }.map(\.element)
            }
        }
        return out
    }

    /// Top to bottom in rows (fields whose vertical middles are within half a field height share a row), left to
    /// right within a row.
    static func rows(_ stops: [Stop]) -> [Stop] {
        let sorted = stops.sorted { $0.rect.midY > $1.rect.midY }
        var rows: [[Stop]] = []
        for s in sorted {
            if let last = rows.last?.first, abs(last.rect.midY - s.rect.midY) <= max(4, min(last.rect.height, s.rect.height) / 2) {
                rows[rows.count - 1].append(s)
            } else { rows.append([s]) }
        }
        return rows.flatMap { $0.sorted { $0.rect.minX < $1.rect.minX } }
    }

    /// The next stop after (or before, `back`) the given one, wrapping around.
    public static func next(after current: Stop?, in order: [Stop], back: Bool = false) -> Stop? {
        guard !order.isEmpty else { return nil }
        guard let c = current, let i = order.firstIndex(where: { $0.field == c.field && $0.widget == c.widget }) else {
            return back ? order.last : order.first
        }
        return order[(i + (back ? order.count - 1 : 1)) % order.count]
    }
}
