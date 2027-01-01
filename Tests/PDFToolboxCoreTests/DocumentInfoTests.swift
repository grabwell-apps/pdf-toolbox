import XCTest
import PDFKit
@testable import PDFToolboxCore

final class DocumentInfoTests: XCTestCase {
    func testPDFDates() {
        let d = PDFDate.parse("D:20261230143000+05'30'")!
        XCTAssertEqual(PDFDate.parse(PDFDate.format(d)), d)
        XCTAssertEqual(PDFDate.parse("D:2026"), PDFDate.parse("D:20260101000000Z"))
        XCTAssertNil(PDFDate.parse("garbage"))
        XCTAssertEqual(PDFDate.format(d, timeZone: TimeZone(identifier: "UTC")!), "D:20261230090000Z")
    }

    func testMetadataEditIsAnIncrementalUpdateAndSyncsXMP() throws {
        let original = PDFCoreTests.sample(pages: 2)
        let f = try PDFFile(data: original)
        var m = DocumentMetadata.read(f)
        m.title = "Annual report"
        m.author = "Ann Writer; Bo Editor"
        m.subject = "Numbers"
        m.keywords = ["finance", "2026", "Finance"]
        m.trapped = .no
        m.custom = [.init(name: "Department", value: "Accounts")]
        XCTAssertEqual(m.duplicateKeywords, ["Finance"])
        var ch = DocumentChanges(); ch.metadata = m
        let out = try DocumentEditor.apply(ch, to: f, name: "a", producer: "Test")
        XCTAssertEqual(out.prefix(original.count), original, "original bytes untouched")

        let g = try PDFFile(data: out)
        let back = DocumentMetadata.read(g)
        XCTAssertEqual(back.title, "Annual report")
        XCTAssertEqual(back.keywords, ["finance", "2026", "Finance"])
        XCTAssertEqual(back.trapped, .no)
        XCTAssertEqual(back.custom.first?.value, "Accounts")
        XCTAssertNotNil(back.modified)
        let x = XMP.read(back.xmp ?? "")
        XCTAssertEqual(x.title, "Annual report")
        XCTAssertEqual(x.creators, ["Ann Writer", "Bo Editor"])
        XCTAssertEqual(x.subjects.count, 3)
        XCTAssertTrue(DocumentMetadata.mismatches(g).isEmpty, "\(DocumentMetadata.mismatches(g))")
        XCTAssertEqual(PDFDocument(data: out)?.documentAttributes?[PDFDocumentAttribute.titleAttribute] as? String, "Annual report")

        // Editing again keeps other XMP content and replaces ours.
        var m2 = back; m2.title = "Second"
        var ch2 = DocumentChanges(); ch2.metadata = m2
        let out2 = try DocumentEditor.apply(ch2, to: g, name: "a", producer: "Test")
        let x2 = XMP.read(DocumentMetadata.read(try PDFFile(data: out2)).xmp ?? "")
        XCTAssertEqual(x2.title, "Second")
        XCTAssertEqual(x2.properties.filter { $0.name == "dc:title" }.count, 1)

        // Delete all.
        var del = DocumentChanges(); del.deleteAllMetadata = true
        let gone = DocumentMetadata.read(try PDFFile(data: try DocumentEditor.apply(del, to: try PDFFile(data: out2), name: "a", producer: "Test")))
        XCTAssertEqual(gone.title, "")
        XCTAssertNil(gone.xmp)
    }

    func testXMPUpdateKeepsForeignProperties() {
        let existing = """
        <?xpacket begin="" id="W5M0MpCehiHzreSzNTczkc9d"?><x:xmpmeta xmlns:x="adobe:ns:meta/"><rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
        <rdf:Description rdf:about="" xmlns:pdfaid="http://www.aiim.org/pdfa/ns/id/" xmlns:dc="http://purl.org/dc/elements/1.1/" pdfaid:part="2" pdfaid:conformance="B">
        <dc:title><rdf:Alt><rdf:li xml:lang="x-default">Old</rdf:li></rdf:Alt></dc:title></rdf:Description></rdf:RDF></x:xmpmeta><?xpacket end="w"?>
        """
        var m = DocumentMetadata(); m.title = "New"; m.xmp = existing
        let out = XMP.read(m.xmpPacket())
        XCTAssertEqual(out.title, "New")
        XCTAssertEqual(out.pdfaPart, "2")
        XCTAssertEqual(out.pdfaConformance, "B")
    }

    func testViewerSettingsRoundTrip() throws {
        let f = try PDFFile(data: PDFCoreTests.sample(pages: 3))
        var v = ViewerSettings.read(f)
        XCTAssertEqual(v.layout, .viewerDefault)
        v.layout = .twoPageRight; v.pane = .fullScreen; v.paneAfterFullScreen = .bookmarks
        v.openPage = 2; v.zoom = .percent(150)
        v.showTitle = true; v.rightToLeft = true; v.printScalingNone = true; v.duplex = .longEdge
        v.printRanges = [0...1]; v.copies = 2; v.language = "ur-PK"; v.baseURL = "https://example.com/"
        var ch = DocumentChanges(); ch.viewer = v
        let out = try DocumentEditor.apply(ch, to: f, name: "a", producer: "Test")
        XCTAssertEqual(ViewerSettings.read(try PDFFile(data: out)), v)
        XCTAssertEqual(PDFDocument(data: out)?.pageCount, 3)
    }

    func testScriptsRoundTrip() throws {
        let f = try PDFFile(data: PDFCoreTests.sample(pages: 1))
        var s = DocumentScripts()
        s.scripts = [.init(name: "init", code: "var a = 1;"), .init(name: "helpers", code: "function h() {}")]
        s.actions[.willPrint] = "app.alert('printing');"
        var ch = DocumentChanges(); ch.scripts = s
        let g = try PDFFile(data: try DocumentEditor.apply(ch, to: f, name: "a", producer: "Test"))
        let back = DocumentScripts.read(g)
        XCTAssertEqual(back.scripts.map(\.name), ["helpers", "init"])
        XCTAssertEqual(back.actions[.willPrint], "app.alert('printing');")
        XCTAssertEqual(DocumentAnalysis.analyse(g).scripts, 2)
        var none = back; none.scripts = []; none.actions = [:]
        var ch2 = DocumentChanges(); ch2.scripts = none
        XCTAssertTrue(DocumentScripts.read(try PDFFile(data: try DocumentEditor.apply(ch2, to: g, name: "a", producer: "Test"))).isEmpty)
    }

    func testEditingNeedsPermission() throws {
        var s = Protection.Settings(); s.permissions.changes = .none
        let enc = try Protection.protect(try PDFFile(data: PDFCoreTests.sample(pages: 1)), name: "a", settings: s,
                                         userPassword: "", ownerPassword: "o", producer: "T")
        let f = try PDFFile(data: enc)
        var ch = DocumentChanges(); var m = DocumentMetadata(); m.title = "x"; ch.metadata = m
        XCTAssertThrowsError(try DocumentEditor.apply(ch, to: f, name: "a", producer: "T"))
        XCTAssertTrue(f.authenticate(password: "o"))
        let out = try DocumentEditor.apply(ch, to: f, name: "a", producer: "T")
        let g = try PDFFile(data: out)
        XCTAssertFalse(g.needsPassword)
        XCTAssertEqual(DocumentMetadata.read(g).title, "x")
        XCTAssertFalse(g.security!.canModify, "protection stays")
    }

    func testRepairedFileIsRewrittenThenUpdated() throws {
        var bytes = [UInt8](PDFCoreTests.sample(pages: 2))
        // Break the startxref offset.
        if let r = PDFLexer.findLast(bytes, Array("startxref".utf8), before: bytes.count) {
            for k in (r + 10)..<min(r + 14, bytes.count) where bytes[k] >= 48 && bytes[k] <= 57 { bytes[k] = 57 }
        }
        let f = try PDFFile(bytes: bytes)
        XCTAssertTrue(f.wasRepaired)
        var ch = DocumentChanges(); var m = DocumentMetadata.read(f); m.title = "Fixed"; ch.metadata = m
        let g = try PDFFile(data: try DocumentEditor.apply(ch, to: f, name: "a", producer: "T"))
        XCTAssertFalse(g.wasRepaired)
        XCTAssertEqual(DocumentMetadata.read(g).title, "Fixed")
        XCTAssertEqual(g.pageCount, 2)
    }

    func testAnalysisAndFonts() throws {
        let f = try PDFFile(data: PDFCoreTests.sample(pages: 2))
        let a = DocumentAnalysis.analyse(f)
        XCTAssertEqual(a.pageCount, 2)
        XCTAssertEqual(a.fonts.count, 1)
        XCTAssertEqual(a.fonts.first?.name, "Helvetica")
        XCTAssertFalse(a.fonts.first!.embedded)
        XCTAssertEqual(a.fonts.first?.pages, [0, 1])
        XCTAssertEqual(a.formFields, 1)
        XCTAssertEqual(a.bookmarks, 3)
        XCTAssertEqual(a.annotations["Link"], 1)
        XCTAssertTrue(a.reportText(fileName: "x.pdf").contains("All permissions") == false)
        XCTAssertTrue(a.hints.contains { $0.contains("not embedded") })
        let space = DocumentAnalysis.spaceUsage(f)
        XCTAssertTrue(space.rows.contains { $0.category == "Page contents" && $0.count == 2 })
        XCTAssertEqual(TextStatistics.count(["Hello big world", "", "two words"]).words, 5)
        XCTAssertEqual(MetadataTable.fileName(fromTitle: " A/B: report.\nsecond"), "A-B- report.pdf")
        XCTAssertNil(MetadataTable.fileName(fromTitle: "  "))
        XCTAssertEqual(MetadataTable.tsv([["a\tb", "c"]], fields: [.fileName, .title]), "File name\tTitle\na b\tc\n")
    }

    func testRestrictionsListed() throws {
        var s = Protection.Settings(); s.permissions = PDFPermissions(printing: .lowResolution, changes: .commentAndFill, copying: false)
        let enc = try Protection.protect(try PDFFile(data: PDFCoreTests.sample(pages: 1)), name: "a", settings: s, userPassword: "", ownerPassword: "o", producer: "T")
        let a = DocumentAnalysis.analyse(try PDFFile(data: enc))
        XCTAssertEqual(a.protection.access, .user)
        XCTAssertFalse(a.protection.hasOpenPassword)
        XCTAssertEqual(a.restrictions, ["High-quality printing", "Page changes", "Changing content", "Copying text and images"])
    }
}
