import Foundation

/// What the Compare window remembers (T-A13.1, T-A13.22, T-A13.38): the last files, page ranges and options, recent
/// pairs, colours and how results are shown.
public struct CompareSettings: Codable, Equatable, Sendable {
    public enum Mode: String, Codable, CaseIterable, Sendable {
        /// Words, styles, pictures and comments.
        case text
        /// What the pages look like, pixel by pixel.
        case visual
        case both
        public var title: String {
            switch self {
            case .text: L("Text and content")
            case .visual: L("What the pages look like")
            case .both: L("Both")
            }
        }
    }
    public enum Preset: String, Codable, CaseIterable, Sendable {
        case printed, differentPrinter, scanned, custom
        public var title: String {
            switch self {
            case .printed: L("Printed documents (same printer)")
            case .differentPrinter: L("Printed documents (different printer)")
            case .scanned: L("Scanned documents")
            case .custom: L("Custom")
            }
        }
        public var settings: VisualCompare.Settings? {
            switch self {
            case .printed: .printed
            case .differentPrinter: { var s = VisualCompare.Settings(); s.cell = 10; s.tolerance = 64; s.minPixels = 6; return s }()
            case .scanned: .scanned
            case .custom: nil
            }
        }
    }
    /// Text in pages without any (T-A13.27).
    public enum ScanText: String, Codable, CaseIterable, Sendable {
        /// Only the text the files have.
        case fileOnly
        /// Recognise pages that have no text.
        case automatic
        /// Recognise every page, even ones with text.
        case always
        public var title: String {
            switch self {
            case .fileOnly: L("Text in the files only")
            case .automatic: L("Recognise pages without text")
            case .always: L("Recognise every page (slower)")
            }
        }
    }
    public enum Layout: String, Codable, CaseIterable, Sendable {
        case sideBySide, stacked, oldOnly, newOnly, overlay
        public var title: String {
            switch self {
            case .sideBySide: L("Side by Side")
            case .stacked: L("One Above the Other")
            case .oldOnly: L("Old Only")
            case .newOnly: L("New Only")
            case .overlay: L("Overlay")
            }
        }
    }
    public struct Pair: Codable, Equatable, Sendable {
        public var old: String
        public var new: String
        public var date: Date
        public init(old: String, new: String, date: Date = Date()) { self.old = old; self.new = new; self.date = date }
    }

    public var options = DocumentCompare.Options()
    public var mode = Mode.text
    public var preset = Preset.printed
    public var visual = VisualCompare.Settings()
    public var scanText = ScanText.fileOnly
    public var colours = CompareReport.Colours()
    public var layout = Layout.sideBySide
    public var linkScrolling = true
    public var showMarks = true
    /// Overlay: how much of the new page shows over the old one, 0–1 (T-A13.9).
    public var overlayBlend = 0.5
    /// Subject of saved difference marks; the date is added (T-A13.42).
    public var markupSubject = "Differences"
    /// Last files (paths) and page ranges.
    public var lastOld = ""
    public var lastNew = ""
    public var oldRange = ""
    public var newRange = ""
    public var recentPairs: [Pair] = []
    /// Kinds of difference hidden in the results list (remembered).
    public var hiddenFilters: [String] = []

    public init() {}

    public init(from decoder: Decoder) throws {
        self.init()
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func get<T: Decodable>(_ k: CodingKeys, _ into: inout T) { if let v = try? c.decode(T.self, forKey: k) { into = v } }
        get(.options, &options); get(.mode, &mode); get(.preset, &preset); get(.visual, &visual); get(.scanText, &scanText)
        get(.colours, &colours); get(.layout, &layout); get(.linkScrolling, &linkScrolling); get(.showMarks, &showMarks)
        get(.overlayBlend, &overlayBlend); get(.markupSubject, &markupSubject); get(.lastOld, &lastOld); get(.lastNew, &lastNew)
        get(.oldRange, &oldRange); get(.newRange, &newRange); get(.recentPairs, &recentPairs)
        get(.hiddenFilters, &hiddenFilters)
    }

    /// The visual settings in force (the preset's, or the custom ones).
    public var visualInForce: VisualCompare.Settings { preset.settings ?? visual }

    /// Remembers a pair at the top of the recent list (10 kept, no repeats).
    public mutating func remember(old: String, new: String, date: Date = Date()) {
        lastOld = old; lastNew = new
        recentPairs.removeAll { $0.old == old && $0.new == new }
        recentPairs.insert(Pair(old: old, new: new, date: date), at: 0)
        if recentPairs.count > 10 { recentPairs.removeLast(recentPairs.count - 10) }
    }
}

/// Earlier saved versions inside one file (T-A13.23): each incremental save adds a section that ends with its own
/// end-of-file marker; the bytes up to a marker are the document as it was then.
public enum DocumentRevisions {
    public struct Revision: Equatable, Sendable {
        /// 1 = the first saved version.
        public var number: Int
        /// Bytes from the start of the file.
        public var length: Int
    }

    /// The saved versions, oldest first; the last one is the whole file. A file saved once has one.
    public static func list(_ bytes: [UInt8]) -> [Revision] {
        let marker = Array("%%EOF".utf8)
        var ends: [Int] = []
        var i = 0
        let n = bytes.count
        while i + marker.count <= n {
            if bytes[i] == 0x25, bytes[i + 1] == 0x25, Array(bytes[i..<(i + marker.count)]) == marker {
                var e = i + marker.count
                // The end of line after the marker belongs to the revision.
                if e < n, bytes[e] == 0x0D { e += 1 }
                if e < n, bytes[e] == 0x0A { e += 1 }
                ends.append(e)
                i = e
            } else { i += 1 }
        }
        // A fast-web-view (linearised) file has a marker after its first page's section that isn't a version.
        let head = String(decoding: bytes.prefix(1024), as: UTF8.self)
        if head.contains("/Linearized"), !ends.isEmpty { ends.removeFirst() }
        // Only prefixes that open as a document on their own count.
        var out: [Revision] = []
        for e in ends where e < n - 16 {
            if let f = try? PDFFile(data: Data(bytes[0..<e])), f.pageCount > 0 { out.append(Revision(number: out.count + 1, length: e)) }
        }
        out.append(Revision(number: out.count + 1, length: n))
        return out
    }

    public static func data(_ bytes: [UInt8], _ r: Revision) -> Data { Data(bytes[0..<min(r.length, bytes.count)]) }
}
