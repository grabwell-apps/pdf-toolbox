import Foundation

/// A page mark saved under a name (T-A10.6, T-A10.11, T-A10.21).
public struct NamedMark: Codable, Equatable, Sendable, Identifiable {
    public var name: String
    public var mark: PageMark
    public var id: String { "\(mark.kind.rawValue):\(name)" }
    public init(name: String, mark: PageMark) { self.name = name; self.mark = mark }
}

/// Remembered page-mark choices: the last settings of each kind, saved settings, and where Bates series stopped.
public struct PageMarkSettings: Codable, Equatable, Sendable {
    public var watermark = Watermark()
    public var headerFooter = HeaderFooter()
    public var pageNumbers = HeaderFooter.pageNumbers("Page {page} of {pages}")
    public var bates = HeaderFooter.batesNumbers(BatesSettings())
    public var background = Background()
    public var lineNumbers = LineNumbers()
    public var saved: [NamedMark] = []
    /// The next Bates number of each prefix, so a new run can continue a series (T-A10.56).
    public var batesNext: [String: Int] = [:]
    public init() {}

    public init(from decoder: Decoder) throws {
        self.init()
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func get<T: Decodable>(_ k: CodingKeys, _ into: inout T) { if let v = try? c.decode(T.self, forKey: k) { into = v } }
        get(.watermark, &watermark); get(.headerFooter, &headerFooter); get(.pageNumbers, &pageNumbers)
        get(.bates, &bates); get(.background, &background); get(.lineNumbers, &lineNumbers); get(.saved, &saved); get(.batesNext, &batesNext)
    }

    /// Built-in settings that are always offered (T-A10.6): Draft and Confidential.
    public static var builtIn: [NamedMark] {
        var draft = Watermark(); draft.source = .text("DRAFT"); draft.font.color = MarkColor(0.45, 0.45, 0.45)
        var conf = Watermark(); conf.source = .text("CONFIDENTIAL")
        return [NamedMark(name: "Draft", mark: .watermark(draft)), NamedMark(name: "Confidential", mark: .watermark(conf))]
    }

    /// Ready-made headers and footers.
    public static var builtInHeaders: [NamedMark] {
        var details = HeaderFooter(); details.texts = ["{title}", "", "{author}", "", "", ""]
        var legal = HeaderFooter(); legal.texts = ["", "", "", "Confidential", "{file}", "Page {page} of {pages}"]
        var stamp = HeaderFooter(); stamp.texts = ["", "", "{date} {time}", "", "", ""]
        return [NamedMark(name: "Document details", mark: .headerFooter(details)), NamedMark(name: "Confidential footer", mark: .headerFooter(legal)),
                NamedMark(name: "Date and time", mark: .headerFooter(stamp))]
    }

    /// Saved settings of one kind, built-in ones first.
    public func saved(_ kind: MarkKind) -> [NamedMark] {
        (kind == .watermark ? Self.builtIn : kind == .headerFooter ? Self.builtInHeaders : []) + saved.filter { $0.mark.kind == kind }
    }

    /// Saves (or replaces) settings under a name.
    public mutating func save(_ name: String, _ mark: PageMark) {
        let n = name.trimmingCharacters(in: .whitespaces)
        guard !n.isEmpty else { return }
        saved.removeAll { $0.name == n && $0.mark.kind == mark.kind }
        saved.append(NamedMark(name: n, mark: mark))
    }
}

extension MarkPages {
    /// Range text for a list of 0-based pages: "1-3, 7".
    public static func rangeText(_ pages: [Int]) -> String {
        let s = Array(Set(pages)).sorted()
        var parts: [String] = []
        var i = 0
        while i < s.count {
            var j = i
            while j + 1 < s.count && s[j + 1] == s[j] + 1 { j += 1 }
            parts.append(i == j ? "\(s[i] + 1)" : "\(s[i] + 1)-\(s[j] + 1)")
            i = j + 1
        }
        return parts.joined(separator: ", ")
    }
}

extension PageMarks {
    /// One page of the document with a mark on it, for a preview (numbers count as in the real run).
    public static func preview(_ mark: PageMark, file: PDFFile, page: Int, fileName: String, removing kinds: Set<MarkKind> = [],
                               date: Date = Date()) throws -> Data {
        let job = PageJob(producer: "preview")
        var pages = (0..<file.pageCount).map { OutPage(file, $0) }
        if !kinds.isEmpty { pages = remove(kinds, from: pages, file: file, only: [page]).pages }
        let r = try apply([mark], to: pages, file: file, fileName: fileName, job: job, date: date, only: [page])
        return try PageTools.rewrite(file, name: fileName, pages: [r.pages[page]], producer: "preview", outline: .none, job: job)
    }
}
