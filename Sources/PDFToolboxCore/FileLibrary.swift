import Foundation

/// The files the user has opened: recent list with pins, favourites, history grouped by time, and the last page of
/// each (T-A15.5, T-A15.6, T-A15.7, T-A1.16 "restore the last page").
public struct LibraryEntry: Codable, Equatable, Sendable, Identifiable {
    public var path: String
    /// Finds the file again after it was moved or renamed.
    public var bookmark: Data?
    public var lastOpened: Date
    public var pinned = false
    public var favourite = false
    public var lastPage = 0
    /// Zoom mode and scale (custom zoom) and page layout when the document closed (T-A15.102).
    public var lastZoom: String?
    public var lastScale: Double?
    public var lastLayout: String?
    public var pageCount = 0
    /// The user's own page bookmarks for this file (T-A1.41), kept here, not in the PDF.
    public var bookmarks: [PageBookmark] = []
    public var id: String { path }
    public var url: URL { URL(fileURLWithPath: path) }
    public var name: String { url.lastPathComponent }
}

public struct PageBookmark: Codable, Equatable, Sendable, Identifiable {
    public var id = UUID()
    public var page: Int
    public var title: String
    public init(page: Int, title: String) { self.page = page; self.title = title }
}

public final class FileLibrary {
    public static let maxRecent = 50
    let defaults: UserDefaults
    public private(set) var entries: [LibraryEntry] = []
    public var onChange: (() -> Void)?
    /// Injected clock and bookmark maker, so tests are repeatable.
    var now: () -> Date
    var makeBookmark: (URL) -> Data?

    public init(defaults: UserDefaults, now: @escaping () -> Date = Date.init,
                makeBookmark: @escaping (URL) -> Data? = { try? $0.bookmarkData() }) {
        self.defaults = defaults
        self.now = now
        self.makeBookmark = makeBookmark
        if let d = defaults.data(forKey: Identifiers.libraryKey), let e = try? JSONDecoder().decode([LibraryEntry].self, from: d) {
            entries = e
        }
    }

    func save() {
        if let d = try? JSONEncoder().encode(entries) { defaults.set(d, forKey: Identifiers.libraryKey) }
        onChange?()
    }

    /// Records that `url` was opened (moves it to the top of the recent list).
    public func opened(_ url: URL, pageCount: Int) {
        let path = url.standardizedFileURL.path
        if let i = entries.firstIndex(where: { $0.path == path }) {
            entries[i].lastOpened = now(); entries[i].pageCount = pageCount
            entries[i].bookmark = makeBookmark(url) ?? entries[i].bookmark
        } else {
            entries.append(LibraryEntry(path: path, bookmark: makeBookmark(url), lastOpened: now(), pageCount: pageCount))
        }
        trim(); save()
    }

    /// Remembers the page a document was on when it closed.
    public func closed(_ url: URL, page: Int, zoom: String? = nil, scale: Double? = nil, layout: String? = nil) {
        let path = url.standardizedFileURL.path
        guard let i = entries.firstIndex(where: { $0.path == path }) else { return }
        entries[i].lastPage = page
        if let zoom { entries[i].lastZoom = zoom; entries[i].lastScale = scale }
        if let layout { entries[i].lastLayout = layout }
        save()
    }

    public func entry(for url: URL) -> LibraryEntry? { entries.first(where: { $0.path == url.standardizedFileURL.path }) }

    /// The PDF files next to `url` in its folder, in Finder's name order, and the neighbour before or after it
    /// (T-A1.95). nil at either end.
    public static func neighbour(of url: URL, forward: Bool, fileManager: FileManager = .default) -> URL? {
        let dir = url.deletingLastPathComponent()
        guard let items = try? fileManager.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) else { return nil }
        let pdfs = items.filter { $0.pathExtension.lowercased() == "pdf" }
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
        guard let i = pdfs.firstIndex(where: { $0.standardizedFileURL.path == url.standardizedFileURL.path }) else { return nil }
        let j = forward ? i + 1 : i - 1
        return pdfs.indices.contains(j) ? pdfs[j] : nil
    }

    public func lastPage(of url: URL) -> Int? {
        entries.first(where: { $0.path == url.standardizedFileURL.path }).map { $0.lastPage }
    }

    public func bookmarks(of url: URL) -> [PageBookmark] {
        entries.first(where: { $0.path == url.standardizedFileURL.path })?.bookmarks ?? []
    }
    /// Adds a bookmark for `page` (replacing one already on that page) and keeps them in page order.
    public func addBookmark(_ url: URL, page: Int, title: String) {
        mutate(url.standardizedFileURL.path) { e in
            e.bookmarks.removeAll { $0.page == page }
            e.bookmarks.append(PageBookmark(page: page, title: title))
            e.bookmarks.sort { $0.page < $1.page }
        }
    }
    public func renameBookmark(_ url: URL, id: UUID, title: String) {
        mutate(url.standardizedFileURL.path) { e in if let i = e.bookmarks.firstIndex(where: { $0.id == id }) { e.bookmarks[i].title = title } }
    }
    public func removeBookmark(_ url: URL, id: UUID) {
        mutate(url.standardizedFileURL.path) { e in e.bookmarks.removeAll { $0.id == id } }
    }

    public func setPinned(_ path: String, _ on: Bool) { mutate(path) { $0.pinned = on } }
    public func setFavourite(_ path: String, _ on: Bool) { mutate(path) { $0.favourite = on } }
    public func remove(_ path: String) { entries.removeAll { $0.path == path }; save() }
    /// "Clear Menu": removes everything that isn't pinned or a favourite.
    public func clearRecent() { entries.removeAll { !$0.pinned && !$0.favourite && $0.bookmarks.isEmpty }; save() }

    func mutate(_ path: String, _ f: (inout LibraryEntry) -> Void) {
        guard let i = entries.firstIndex(where: { $0.path == path }) else { return }
        f(&entries[i]); save()
    }

    /// Unpinned non-favourites beyond the limit drop off, oldest first.
    func trim() {
        let loose = entries.filter { !$0.pinned && !$0.favourite && $0.bookmarks.isEmpty }.sorted { $0.lastOpened > $1.lastOpened }
        if loose.count > Self.maxRecent {
            let drop = Set(loose.dropFirst(Self.maxRecent).map(\.path))
            entries.removeAll { drop.contains($0.path) }
        }
    }

    /// Pinned first, then most recent; filtered by name when `filter` isn't empty.
    public func recent(filter: String = "") -> [LibraryEntry] {
        let f = filter.trimmingCharacters(in: .whitespaces).lowercased()
        return entries.filter { f.isEmpty || $0.name.lowercased().contains(f) }
            .sorted { ($0.pinned ? 1 : 0, $0.lastOpened) > ($1.pinned ? 1 : 0, $1.lastOpened) }
    }

    public var favourites: [LibraryEntry] { entries.filter(\.favourite).sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending } }

    public enum Period: String, CaseIterable, Sendable {
        case lastHour, today, yesterday, lastWeek, lastMonth, older
        public var title: String {
            switch self {
            case .lastHour: return L("Last Hour"); case .today: return L("Today"); case .yesterday: return L("Yesterday")
            case .lastWeek: return L("Last Week"); case .lastMonth: return L("Last Month"); case .older: return L("Older")
            }
        }
    }

    /// History grouped by when each file was last opened.
    public func history(calendar: Calendar = .current) -> [(Period, [LibraryEntry])] {
        let t = now()
        func period(_ d: Date) -> Period {
            if t.timeIntervalSince(d) < 3600 { return .lastHour }
            if calendar.isDate(d, inSameDayAs: t) { return .today }
            if let y = calendar.date(byAdding: .day, value: -1, to: t), calendar.isDate(d, inSameDayAs: y) { return .yesterday }
            if t.timeIntervalSince(d) < 7 * 86400 { return .lastWeek }
            if t.timeIntervalSince(d) < 31 * 86400 { return .lastMonth }
            return .older
        }
        let sorted = entries.sorted { $0.lastOpened > $1.lastOpened }
        return Period.allCases.compactMap { p in
            let e = sorted.filter { period($0.lastOpened) == p }
            return e.isEmpty ? nil : (p, e)
        }
    }

    /// Where the file is now: its path, or where its bookmark points after a move. Nil when it's gone.
    public func resolve(_ e: LibraryEntry, exists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }) -> URL? {
        if exists(e.path) { return e.url }
        var stale = false
        if let b = e.bookmark, let u = try? URL(resolvingBookmarkData: b, bookmarkDataIsStale: &stale), exists(u.path) { return u }
        return nil
    }
}
