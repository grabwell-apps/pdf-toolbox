import XCTest
import CoreGraphics
@testable import PDFToolboxCore

final class ViewerExtrasTests: XCTestCase {
    func testTextCopy() {
        let raw = "The ﬁrst line\nof a para-\u{00AD}\ngraph.\n\nSecond  para."
        XCTAssertEqual(TextCopy.clean(raw, joinLines: false, splitLigatures: true, singleSpaces: false),
                       "The first line\nof a para-graph.\n\nSecond  para.")
        XCTAssertEqual(TextCopy.clean(raw, joinLines: true, splitLigatures: true, singleSpaces: true),
                       "The first line of a para-graph.\n\nSecond para.")
        XCTAssertEqual(TextCopy.clean("ﬂow", joinLines: false, splitLigatures: false, singleSpaces: false), "ﬂow")
        XCTAssertEqual(TextCopy.clean("a\r\nb", joinLines: true, splitLigatures: false, singleSpaces: false), "a b")
    }

    func testWebSearch() {
        let g = WebSearchProvider(name: "G", template: "https://example.com/s?q={q}")
        XCTAssertEqual(g.url(for: "  café & co\n")?.absoluteString, "https://example.com/s?q=caf%C3%A9%20%26%20co")
        XCTAssertNil(g.url(for: "   "))
        XCTAssertNil(WebSearchProvider(name: "x", template: "https://example.com/").url(for: "a"), "no {q}")
        XCTAssertNil(WebSearchProvider(name: "x", template: "javascript:alert({q})").url(for: "a"), "only web addresses")
        XCTAssertEqual(WebSearchProvider.defaults.count, 4)
        XCTAssertTrue(PromptCatalog.all.contains { $0.id == PromptCatalog.notPDF })
    }

    func testPhysicalScale() {
        // A 1512-point-wide screen that is 302 mm wide: about 127 points per inch.
        let s = PhysicalScale.scale(pointsWide: 1512, millimetresWide: 302)!
        XCTAssertEqual(s, 1512 / (302 / 25.4) / 72, accuracy: 0.0001)
        XCTAssertNil(PhysicalScale.scale(pointsWide: 1512, millimetresWide: 0), "unknown size (projectors) gives no scale")
    }

    func testSessions() throws {
        let domain = "app.grabwell.pdf.unittests.sessions.\(UUID().uuidString)"
        let d = UserDefaults(suiteName: domain)!
        defer { d.removePersistentDomain(forName: domain) }
        let store = SessionStore(defaults: d)
        store.save(SavedSession(name: "Work", saved: Date(timeIntervalSince1970: 100), files: [.init(path: "/a.pdf", bookmark: nil, page: 3)]))
        store.save(SavedSession(name: "Home", saved: Date(timeIntervalSince1970: 200), files: []))
        store.save(SavedSession(name: "work", saved: Date(timeIntervalSince1970: 300), files: [.init(path: "/b.pdf", bookmark: nil, page: 0)]))
        XCTAssertEqual(store.list.map(\.name), ["work", "Home"], "same name (any case) replaces; newest first")
        XCTAssertEqual(SessionStore(defaults: d).list.count, 2, "kept between launches")
        store.rename("Home", to: "House")
        XCTAssertEqual(Set(store.list.map(\.name)), ["work", "House"])
        store.remove("work")
        XCTAssertEqual(store.list.map(\.name), ["House"])
        let s = SavedSession(name: "F", saved: Date(timeIntervalSince1970: 1000), files: [.init(path: "/c.pdf", bookmark: Data([1, 2]), page: 7)])
        XCTAssertEqual(try SessionStore.read(fileData: try SessionStore.fileData(s)), s)
        XCTAssertThrowsError(try SessionStore.read(fileData: Data("nope".utf8)))
    }

    /// A PDF with named destinations (new and old style), an embedded file, a pinned file and a thread.
    func catalogSample() -> CGPDFDocument {
        var m = MiniPDF()
        let cat = m.reserve(), pages = m.reserve()
        let p = (0..<3).map { _ in m.reserve() }
        let ef = m.add(MiniPDF.stream("hello file", extra: "/Type /EmbeddedFile /Params << /Size 10 /ModDate (D:20261230120000Z) >> "))
        let spec = m.add("<< /Type /Filespec /F (old.txt) /UF (hello.txt) /Desc (Greeting) /EF << /F \(ef) 0 R >> >>")
        let pin = m.add("<< /Type /Annot /Subtype /FileAttachment /Rect [0 0 10 10] /FS << /F (pin.bin) /EF << /F \(m.add(MiniPDF.stream("xyz"))) 0 R >> >> >>")
        let th = m.reserve(), b1 = m.reserve(), b2 = m.reserve(), b3 = m.reserve()
        m.set(th, "<< /Type /Thread /F \(b1) 0 R >>")
        m.set(b1, "<< /P \(p[2]) 0 R /N \(b2) 0 R >>"); m.set(b2, "<< /P \(p[0]) 0 R /N \(b3) 0 R >>"); m.set(b3, "<< /P \(p[1]) 0 R /N \(b1) 0 R >>")
        let kidTree = m.add("<< /Names [(b-dest) [\(p[1]) 0 R /Fit] (a-dest) << /D [\(p[2]) 0 R /XYZ 0 0 0] >>] /Limits [(a-dest) (b-dest)] >>")
        for (i, n) in p.enumerated() {
            m.set(n, "<< /Type /Page /Parent \(pages) 0 R /MediaBox [0 0 200 200]" + (i == 1 ? " /Annots [\(pin) 0 R]" : "") + " >>")
        }
        m.set(pages, "<< /Type /Pages /Kids [\(p.map { "\($0) 0 R" }.joined(separator: " "))] /Count 3 >>")
        m.set(cat, "<< /Type /Catalog /Pages \(pages) 0 R /Dests << /old [\(p[0]) 0 R /Fit] >> /Threads [\(th) 0 R] /Names << /Dests << /Kids [\(kidTree) 0 R] >> /EmbeddedFiles << /Names [(hello) \(spec) 0 R] >> >> >>")
        return CGPDFDocument(CGDataProvider(data: m.data(root: cat) as CFData)!)!
    }

    func testCatalogReader() {
        let doc = catalogSample()
        XCTAssertEqual(doc.numberOfPages, 3)
        XCTAssertEqual(CatalogReader.namedDestinations(doc), [.init(name: "a-dest", page: 2), .init(name: "b-dest", page: 1), .init(name: "old", page: 0)])
        let a = CatalogReader.attachments(doc, withData: true)
        XCTAssertEqual(a.count, 2)
        XCTAssertEqual(a[0].name, "hello.txt", "the Unicode name wins")
        XCTAssertEqual(a[0].description, "Greeting")
        XCTAssertEqual(a[0].size, 10)
        XCTAssertNotNil(a[0].modified)
        XCTAssertEqual(a[0].data, Data("hello file".utf8))
        XCTAssertNil(a[0].page)
        XCTAssertEqual(a[1].name, "pin.bin"); XCTAssertEqual(a[1].page, 1); XCTAssertEqual(a[1].data, Data("xyz".utf8))
        XCTAssertNil(CatalogReader.attachments(doc)[0].data, "data only when asked")
        let t = CatalogReader.threads(doc)
        XCTAssertEqual(t, [.init(title: "Article 1", beads: [2, 0, 1])], "beads in reading order; the ring stops at the first bead")
    }

    func testMiniPDFText() {
        XCTAssertEqual(MiniPDF.text("a(b)\\c"), "(a\\(b\\)\\\\c)")
    }
}
