import XCTest
import PDFKit
@testable import PDFToolboxCore

final class PageRangeTests: XCTestCase {
    func testForms() throws {
        XCTAssertEqual(try PageRange.parse("1, 3, 5-7", pageCount: 10).pages, [0, 2, 4, 5, 6])
        XCTAssertEqual(try PageRange.parse("-3", pageCount: 10).pages, [0, 1, 2])
        XCTAssertEqual(try PageRange.parse("8-", pageCount: 10).pages, [7, 8, 9])
        XCTAssertEqual(try PageRange.parse("^1", pageCount: 10).pages, [9])
        XCTAssertEqual(try PageRange.parse("^3-^1", pageCount: 10).pages, [7, 8, 9])
        XCTAssertEqual(try PageRange.parse("2,2", pageCount: 3).pages, [1, 1])
        XCTAssertEqual(try PageRange.parse("all", pageCount: 3).pages, [0, 1, 2])
        XCTAssertEqual(try PageRange.parse("3-1", pageCount: 3, allowReversed: true).pages, [2, 1, 0])
    }
    func testProblems() {
        XCTAssertThrowsError(try PageRange.parse("", pageCount: 3)) { XCTAssertEqual($0 as? PageRange.Problem, .empty) }
        XCTAssertThrowsError(try PageRange.parse("4", pageCount: 3)) { XCTAssertEqual($0 as? PageRange.Problem, .outOfRange("4", pageCount: 3)) }
        XCTAssertThrowsError(try PageRange.parse("a", pageCount: 3)) { XCTAssertEqual($0 as? PageRange.Problem, .notUnderstood("a")) }
        XCTAssertThrowsError(try PageRange.parse("3-1", pageCount: 3)) { XCTAssertEqual($0 as? PageRange.Problem, .backwards("3-1")) }
        XCTAssertThrowsError(try PageRange.parse("0", pageCount: 3))
    }
    func testDescribe() {
        XCTAssertEqual(PageRange.describe([0, 1, 2, 4, 6, 7]), "1-3, 5, 7-8")
    }
}

final class OutputNamingTests: XCTestCase {
    func testFreeNames() {
        let dir = URL(fileURLWithPath: "/tmp/x")
        var taken: Set<String> = ["/tmp/x/report-merged.pdf", "/tmp/x/report-merged 2.pdf"]
        let u = OutputNaming.freeURL(directory: dir, base: "report", suffix: "merged") { taken.contains($0.path) }
        XCTAssertEqual(u.lastPathComponent, "report-merged 3.pdf")
        taken = []
        XCTAssertEqual(OutputNaming().output(for: URL(fileURLWithPath: "/a/b.pdf"), suffix: "rotated") { _ in false }?.path, "/a/b-rotated.pdf")
        var o = OutputNaming(); o.folder = .ask
        XCTAssertNil(o.output(for: URL(fileURLWithPath: "/a/b.pdf"), suffix: "x"))
    }
}

final class ViewOptionTests: XCTestCase {
    func testZoom() {
        XCTAssertEqual(ZoomMode.scale(.fitWidth, page: CGSize(width: 100, height: 200), view: CGSize(width: 224, height: 100))!, 2, accuracy: 0.001)
        XCTAssertEqual(ZoomMode.scale(.fitPage, page: CGSize(width: 100, height: 200), view: CGSize(width: 224, height: 224))!, 1, accuracy: 0.001)
        XCTAssertEqual(ZoomMode.next(after: 1, zoomIn: true), 1.1)
        XCTAssertEqual(ZoomMode.next(after: 1, zoomIn: false), 0.9)
        XCTAssertEqual(ZoomMode.next(after: 64, zoomIn: true), 64)
    }
    func testLayouts() {
        XCTAssertEqual(PageLayout.fromDocument("TwoColumnRight"), .twoPagesCoverContinuous)
        XCTAssertNil(PageLayout.fromDocument("Bogus"))
        XCTAssertTrue(PageLayout.twoPagesCover.cover && PageLayout.twoPagesCover.twoUp && !PageLayout.twoPagesCover.continuous)
    }
}

final class ThemeTests: XCTestCase {
    func testThemes() {
        XCTAssertEqual(ReadingTheme.normal.apply(.white), .white)
        XCTAssertEqual(ReadingTheme.invert.apply(.white), .black)
        // Dark: white paper becomes black, black text becomes white.
        XCTAssertEqual(ReadingTheme.dark.apply(.white).luminance, 0, accuracy: 0.001)
        XCTAssertEqual(ReadingTheme.dark.apply(.black).luminance, 1, accuracy: 0.001)
        // Dark keeps hue: a pure red stays reddest in red.
        let r = ReadingTheme.dark.apply(RGB(r: 1, g: 0, b: 0))
        XCTAssertTrue(r.r >= r.g && r.r >= r.b)
        let y = ReadingTheme.yellowOnBlack.apply(.black)
        XCTAssertEqual(y, RGB(r: 1, g: 1, b: 0))
        XCTAssertEqual(ReadingTheme.yellowOnBlack.apply(.white), .black)
        let c = ReadingTheme.custom.apply(.white, text: .black, paper: RGB(r: 0.9, g: 0.8, b: 0.7))
        XCTAssertEqual(c.r, 0.9, accuracy: 0.001)
    }
}

final class SettingsTests: XCTestCase {
    func testRoundTripAndTolerance() throws {
        let domain = "app.grabwell.pdf.unittests.\(UUID().uuidString)"
        let store = SettingsStore(domain: domain)
        defer { store.removeScratchDomain() }
        store.update { $0.openIn = .window; $0.pageIndicator = .never }
        XCTAssertEqual(SettingsStore(domain: domain).settings.openIn, .window)
        // A stored value with a field of the wrong type and an unknown field keeps the rest.
        let raw = #"{"openIn":"window","defaultZoom":42,"futureThing":true,"slideshowLoop":true}"#
        store.defaults.set(Data(raw.utf8), forKey: Identifiers.settingsKey)
        let s = SettingsStore(domain: domain).settings
        XCTAssertEqual(s.openIn, .window); XCTAssertEqual(s.defaultZoom, .fitWidth); XCTAssertTrue(s.slideshowLoop)
        // Unreadable JSON: defaults, a copy kept.
        store.defaults.set(Data("nonsense".utf8), forKey: Identifiers.settingsKey)
        let bad = SettingsStore(domain: domain)
        XCTAssertTrue(bad.hadProblem); XCTAssertEqual(bad.settings, AppSettings())
        XCTAssertNotNil(bad.defaults.data(forKey: Identifiers.settingsKey + ".unreadable-copy"))
        // Export and import.
        store.update { $0.authorName = "Tester" }
        let d = try store.exportData()
        store.resetAll(); XCTAssertNotEqual(store.settings.authorName, "Tester")
        try store.importData(d); XCTAssertEqual(store.settings.authorName, "Tester")
    }
}

final class LibraryTests: XCTestCase {
    func testRecentPinsHistory() {
        let domain = "app.grabwell.pdf.unittests.\(UUID().uuidString)"
        let d = UserDefaults(suiteName: domain)!
        defer { d.removePersistentDomain(forName: domain) }
        var clock = Date(timeIntervalSince1970: 1_800_000_000)
        let lib = FileLibrary(defaults: d, now: { clock }, makeBookmark: { _ in nil })
        lib.opened(URL(fileURLWithPath: "/a/old.pdf"), pageCount: 3)
        clock += 10
        lib.opened(URL(fileURLWithPath: "/a/new.pdf"), pageCount: 5)
        XCTAssertEqual(lib.recent().map(\.name), ["new.pdf", "old.pdf"])
        lib.setPinned("/a/old.pdf", true)
        XCTAssertEqual(lib.recent().map(\.name), ["old.pdf", "new.pdf"])
        XCTAssertEqual(lib.recent(filter: "NE").map(\.name), ["new.pdf"])
        lib.closed(URL(fileURLWithPath: "/a/new.pdf"), page: 4)
        XCTAssertEqual(FileLibrary(defaults: d).lastPage(of: URL(fileURLWithPath: "/a/new.pdf")), 4)
        let nu = URL(fileURLWithPath: "/a/new.pdf")
        lib.addBookmark(nu, page: 3, title: "Results"); lib.addBookmark(nu, page: 1, title: "Intro"); lib.addBookmark(nu, page: 3, title: "Results 2")
        XCTAssertEqual(lib.bookmarks(of: nu).map(\.title), ["Intro", "Results 2"])
        lib.renameBookmark(nu, id: lib.bookmarks(of: nu)[0].id, title: "Start")
        lib.removeBookmark(nu, id: lib.bookmarks(of: nu)[1].id)
        XCTAssertEqual(lib.bookmarks(of: nu).map(\.title), ["Start"])
        lib.clearRecent()
        XCTAssertEqual(Set(lib.recent().map(\.name)), ["old.pdf", "new.pdf"])  // pinned and bookmarked files stay
        lib.removeBookmark(nu, id: lib.bookmarks(of: nu)[0].id); lib.clearRecent()
        XCTAssertEqual(lib.recent().map(\.name), ["old.pdf"])
        clock += 2 * 86400
        XCTAssertEqual(lib.history().first?.0, .lastWeek)
        for i in 0..<(FileLibrary.maxRecent + 5) { lib.opened(URL(fileURLWithPath: "/b/\(i).pdf"), pageCount: 1) ; clock += 1 }
        XCTAssertEqual(lib.entries.count, FileLibrary.maxRecent + 1)  // the pinned one stays on top of the limit
        XCTAssertNil(lib.resolve(lib.entries[0], exists: { _ in false }))
    }
}

final class CatalogAndSearchTests: XCTestCase {
    func testCatalog() {
        XCTAssertEqual(Set(ToolCatalog.all.map(\.id)).count, ToolCatalog.all.count)
        ToolCatalog.builtMilestone = 1
        XCTAssertTrue(ToolCatalog.available.allSatisfy { $0.milestone == 1 })
        XCTAssertFalse(ToolCatalog.grouped().isEmpty)
        // Every milestone 1–15 has at least one tool or is a viewer milestone.
        XCTAssertEqual(Set(ToolCatalog.all.map(\.milestone)).subtracting(Array(1...15)), [])
    }
    func testSearch() {
        let items = [CommandItem(id: "zoomIn", title: "Zoom In", kind: .command),
                     CommandItem(id: "merge", title: "Merge", kind: .tool, keywords: ["combine"]),
                     CommandItem(id: "f", title: "Quarterly report.pdf", kind: .file)]
        XCTAssertEqual(CommandSearch.search(items, query: "zoom").first?.id, "zoomIn")
        XCTAssertEqual(CommandSearch.search(items, query: "comb").first?.id, "merge")
        XCTAssertEqual(CommandSearch.search(items, query: "qrt").first?.id, "f")
        XCTAssertTrue(CommandSearch.search(items, query: "zoom report").isEmpty)
    }
}

final class UpdateAndLinkTests: XCTestCase {
    func testUpdates() {
        let json = #"[{"tag_name":"v0.2.0","name":"0.2.0","draft":false,"prerelease":false,"body":"n","html_url":"https://x/r","assets":[{"browser_download_url":"https://x/a.dmg"}]},{"tag_name":"v0.3.0","draft":true},{"tag_name":"v0.10.0-beta","prerelease":true},{"tag_name":"v0.1.5","draft":false}]"#
        let n = Updates.newest(in: Data(json.utf8))
        XCTAssertEqual(n?.version, "0.2.0"); XCTAssertEqual(n?.dmg?.lastPathComponent, "a.dmg")
        XCTAssertEqual(Updates.compare("0.10.0", "0.9.3"), 1)
        XCTAssertEqual(Updates.compare("1.0", "1.0.0"), 0)
        XCTAssertEqual(Updates.outcome(current: "0.1.0", newest: n, skipped: nil), .available(n!))
        XCTAssertEqual(Updates.outcome(current: "0.1.0", newest: n, skipped: "0.2.0"), .skipped(n!))
        XCTAssertEqual(Updates.outcome(current: "0.2.0", newest: n, skipped: nil), .upToDate)
        let now = Date()
        XCTAssertTrue(Updates.isDue(.weekly, last: nil, now: now))
        XCTAssertFalse(Updates.isDue(.weekly, last: now - 86400, now: now))
        XCTAssertTrue(Updates.isDue(.daily, last: now - 90000, now: now))
        XCTAssertFalse(Updates.isDue(.never, last: nil, now: now))
    }
    func testLinks() {
        XCTAssertEqual(LinkPolicy.decide(URL(string: "https://Example.com/a")!, confirmWebLinks: true, trustedHosts: []), .ask(host: "example.com"))
        XCTAssertEqual(LinkPolicy.decide(URL(string: "https://example.com/a")!, confirmWebLinks: true, trustedHosts: ["example.com"]), .open)
        XCTAssertEqual(LinkPolicy.decide(URL(string: "https://example.com/a")!, confirmWebLinks: false, trustedHosts: []), .open)
        if case .refuse = LinkPolicy.decide(URL(string: "file:///etc/hosts")!, confirmWebLinks: false, trustedHosts: []) {} else { XCTFail() }
        if case .refuse = LinkPolicy.decide(URL(string: "javascript:alert(1)")!, confirmWebLinks: false, trustedHosts: []) {} else { XCTFail() }
    }
}

final class OpenCheckTests: XCTestCase {
    static func samplePDF(pages: Int = 2, password: String? = nil) -> Data {
        let data = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: 200, height: 300)
        var info: [CFString: Any] = [:]
        if let p = password { info[kCGPDFContextUserPassword] = p; info[kCGPDFContextOwnerPassword] = p }
        let ctx = CGContext(consumer: CGDataConsumer(data: data)!, mediaBox: &box, info as CFDictionary)!
        for i in 0..<pages {
            ctx.beginPDFPage(nil)
            let s = NSAttributedString(string: "Page \(i + 1) hello", attributes: [.font: CTFontCreateWithName("Helvetica" as CFString, 14, nil)])
            ctx.textPosition = CGPoint(x: 20, y: 250)
            CTLineDraw(CTLineCreateWithAttributedString(s), ctx)
            ctx.endPDFPage()
        }
        ctx.closePDF()
        return data as Data
    }
    func testChecks() {
        XCTAssertEqual(OpenCheck.check(data: Self.samplePDF()), .ok)
        XCTAssertEqual(OpenCheck.check(data: Self.samplePDF(password: "secret")), .needsPassword)
        XCTAssertEqual(OpenCheck.check(data: Data()), .empty)
        XCTAssertEqual(OpenCheck.check(data: Data([0x89, 0x50, 0x4E, 0x47, 0, 0, 0, 0])), .notPDF(kind: "a PNG picture"))
        XCTAssertEqual(OpenCheck.check(data: Data("%PDF-1.7\ngarbage".utf8)), .damaged)
        XCTAssertNotNil(OpenCheck.message(.damaged, name: "a.pdf"))
        // A locked document opens only with its password.
        let doc = PDFDocument(data: Self.samplePDF(password: "secret"))!
        XCTAssertFalse(doc.unlock(withPassword: "wrong"))
        XCTAssertTrue(doc.unlock(withPassword: "secret"))
    }
}
