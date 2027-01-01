import XCTest
import PDFKit
@testable import PDFToolboxCore

/// Remove Hidden Information: examine lists what a file holds; apply removes the chosen kinds and nothing else.
final class SanitizeTests: XCTestCase {
    let producer = "Test"

    /// A page with one of every kind of hidden data.
    func loaded() -> Data {
        var m = MiniPDF()
        let cat = m.reserve(), pages = m.reserve(), pg = m.reserve()
        let font = m.add("<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>")
        let off = m.add("<< /Type /OCG /Name (Draft notes) >>"), on = m.add("<< /Type /OCG /Name (Body) >>")
        let content = """
        BT /F1 12 Tf 60 300 Td (Visible body) Tj ET
        q BT 3 Tr /F1 12 Tf 60 280 Td (InvisibleOCR) Tj ET Q
        /OC /L0 BDC BT /F1 12 Tf 60 260 Td (LayerSecret) Tj ET EMC
        /OC /L1 BDC BT /F1 12 Tf 60 240 Td (LayerKept) Tj ET EMC
        BT /F1 12 Tf 60 20 Td (OutsideCrop) Tj ET
        """
        let c = m.add(MiniPDF.stream(content))
        let thumb = m.add(MiniPDF.stream("xx", extra: "/Width 1 /Height 1 /BitsPerComponent 8 /ColorSpace /DeviceGray"))
        let xmp = m.add(MiniPDF.stream("<x:xmpmeta>XMPSECRET</x:xmpmeta>", extra: "/Type /Metadata /Subtype /XML"))
        let note = m.add("<< /Type /Annot /Subtype /Text /Rect [10 10 20 20] /Contents (NoteSecret) >>")
        let link = m.add("<< /Type /Annot /Subtype /Link /Rect [60 300 120 315] /A << /S /JavaScript /JS (app.alert\\(1\\)) >> >>")
        let att = m.add(MiniPDF.stream("ATTACHED-BYTES", extra: "/Type /EmbeddedFile"))
        let spec = m.add("<< /Type /Filespec /F (a.txt) /EF << /F \(att) 0 R >> >>")
        let field = m.add("<< /Type /Annot /Subtype /Widget /FT /Tx /T (name) /V (FieldValue) /Rect [200 100 300 120] /P \(pg) 0 R >>")
        let js = m.add("<< /S /JavaScript /JS (this.print\\(\\)) >>")
        let outline = m.reserve(), item = m.reserve()
        m.set(item, "<< /Title (BookmarkSecret) /Parent \(outline) 0 R /Dest [\(pg) 0 R /Fit] >>")
        m.set(outline, "<< /Type /Outlines /First \(item) 0 R /Last \(item) 0 R /Count 1 >>")
        m.set(pg, """
        << /Type /Page /Parent \(pages) 0 R /MediaBox [0 0 400 400] /CropBox [0 100 400 400] /Contents \(c) 0 R
           /Resources << /Font << /F1 \(font) 0 R >> /Properties << /L0 \(off) 0 R /L1 \(on) 0 R >> >>
           /Thumb \(thumb) 0 R /PieceInfo << /App << /Private (PIECE) >> >> /AA << /O \(js) 0 R >>
           /Annots [\(note) 0 R \(link) 0 R \(field) 0 R] >>
        """)
        m.set(pages, "<< /Type /Pages /Kids [\(pg) 0 R] /Count 1 >>")
        m.set(cat, """
        << /Type /Catalog /Pages \(pages) 0 R /Metadata \(xmp) 0 R /Outlines \(outline) 0 R /OpenAction \(js) 0 R
           /Names << /EmbeddedFiles << /Names [(a.txt) \(spec) 0 R] >> /JavaScript << /Names [(init) \(js) 0 R] >> >>
           /AcroForm << /Fields [\(field) 0 R] >>
           /OCProperties << /OCGs [\(off) 0 R \(on) 0 R] /D << /OFF [\(off) 0 R] /Order [\(off) 0 R \(on) 0 R] >> >> >>
        """)
        let info = m.add("<< /Title (TitleSecret) /Author (AuthorSecret) >>")
        return m.data(root: cat, info: info)
    }

    func has(_ d: Data, _ s: String) -> Bool { d.range(of: Data(s.utf8)) != nil }
    func allText(_ d: Data) throws -> Data {
        let g = try PDFFile(data: d)
        var out = d
        for n in g.objectNumbers { if case .stream = g.object(PDFRef(n)), let s = try? g.streamData(ref: PDFRef(n)) { out.append(s) } }
        return out
    }

    func testExamineFindsEveryKind() throws {
        let found = Dictionary(uniqueKeysWithValues: DocumentSanitizer.examine(try PDFFile(data: loaded())).map { ($0.kind, $0.count) })
        for k in DocumentSanitizer.Kind.allCases where k != .tags {
            XCTAssertNotNil(found[k], "\(k) found")
        }
        XCTAssertNil(found[.tags])
        XCTAssertEqual(found[.links], 1)
        XCTAssertEqual(found[.comments], 1)
        XCTAssertEqual(found[.hiddenLayers], 1)
    }

    func testApplyRemovesEverythingChosen() throws {
        let r = try DocumentSanitizer.apply(try PDFFile(data: loaded()), kinds: DocumentSanitizer.Kind.usual, producer: producer)
        let all = try allText(r.data)
        for secret in ["TitleSecret", "AuthorSecret", "XMPSECRET", "NoteSecret", "ATTACHED-BYTES", "FieldValue", "BookmarkSecret",
                       "InvisibleOCR", "LayerSecret", "OutsideCrop", "PIECE", "app.alert", "this.print"] {
            XCTAssertFalse(has(all, secret), "\(secret) is gone")
        }
        XCTAssertTrue(has(all, "Visible body") && has(all, "LayerKept"), "visible content stays")
        let g = try PDFFile(data: r.data)
        XCTAssertTrue(DocumentSanitizer.examine(g).isEmpty, "nothing is left to find: \(DocumentSanitizer.examine(g))")
        XCTAssertEqual(g.mediaBox(0), [0, 100, 400, 400])
        XCTAssertFalse(r.removed.isEmpty)
    }

    func testOnlyChosenKindsGo() throws {
        let r = try DocumentSanitizer.apply(try PDFFile(data: loaded()), kinds: [.metadata, .thumbnails], producer: producer)
        let all = try allText(r.data)
        XCTAssertFalse(has(all, "TitleSecret") || has(all, "XMPSECRET"))
        XCTAssertTrue(has(all, "NoteSecret") && has(all, "ATTACHED-BYTES") && has(all, "BookmarkSecret") && has(all, "InvisibleOCR"))
        let kinds = Set(DocumentSanitizer.examine(try PDFFile(data: r.data)).map(\.kind))
        XCTAssertFalse(kinds.contains(.metadata) || kinds.contains(.thumbnails))
        XCTAssertTrue(kinds.isSuperset(of: [.comments, .attachments, .scripts, .bookmarks]))
    }

    func testFieldsAreDrawnIntoThePage() throws {
        var m = MiniPDF()
        let cat = m.reserve(), pages = m.reserve(), pg = m.reserve()
        let ap = m.add(MiniPDF.stream("BT /Helv 10 Tf 2 5 Td (Shown) Tj ET", extra: "/Type /XObject /Subtype /Form /BBox [0 0 100 20] /Resources << /Font << /Helv << /Type /Font /Subtype /Type1 /BaseFont /Helvetica >> >> >>"))
        let field = m.add("<< /Type /Annot /Subtype /Widget /FT /Tx /F 4 /T (name) /V (Shown) /Rect [100 100 200 120] /P \(pg) 0 R /AP << /N \(ap) 0 R >> >>")
        let c = m.add(MiniPDF.stream(""))
        m.set(pg, "<< /Type /Page /Parent \(pages) 0 R /MediaBox [0 0 400 400] /Contents \(c) 0 R /Annots [\(field) 0 R] >>")
        m.set(pages, "<< /Type /Pages /Kids [\(pg) 0 R] /Count 1 >>")
        m.set(cat, "<< /Type /Catalog /Pages \(pages) 0 R /AcroForm << /Fields [\(field) 0 R] >> >>")
        let r = try DocumentSanitizer.apply(try PDFFile(data: m.data(root: cat)), kinds: [.formFields], producer: producer)
        let g = try PDFFile(data: r.data)
        XCTAssertTrue((g.array(g.pages[0].dict["Annots"]) ?? []).isEmpty)
        XCTAssertTrue(PDFDocument(data: r.data)?.page(at: 0)?.string?.contains("Shown") == true, "the field's look stays as page content")
    }

    func testTagsOnlyWhenAsked() throws {
        var m = MiniPDF()
        let cat = m.reserve(), pages = m.reserve(), pg = m.reserve()
        let c = m.add(MiniPDF.stream(""))
        let root = m.add("<< /Type /StructTreeRoot /K [] >>")
        m.set(pg, "<< /Type /Page /Parent \(pages) 0 R /MediaBox [0 0 400 400] /Contents \(c) 0 R /StructParents 0 >>")
        m.set(pages, "<< /Type /Pages /Kids [\(pg) 0 R] /Count 1 >>")
        m.set(cat, "<< /Type /Catalog /Pages \(pages) 0 R /StructTreeRoot \(root) 0 R /MarkInfo << /Marked true >> >>")
        let f = try PDFFile(data: m.data(root: cat))
        XCTAssertEqual(DocumentSanitizer.examine(f).map(\.kind), [.tags])
        let kept = try PDFFile(data: DocumentSanitizer.apply(f, kinds: DocumentSanitizer.Kind.usual, producer: producer).data)
        XCTAssertNotNil(kept.catalog["StructTreeRoot"])
        let gone = try PDFFile(data: DocumentSanitizer.apply(f, kinds: [.tags], producer: producer).data)
        XCTAssertNil(gone.catalog["StructTreeRoot"])
        XCTAssertNil(gone.pages[0].dict["StructParents"])
    }

    func testProtectedFileNeedsPermission() throws {
        var s = Protection.Settings()
        s.permissions = PDFPermissions(printing: .none, changes: .none, copying: false)
        let d = try Protection.protect(try PDFFile(data: loaded()), name: "a", settings: s, userPassword: "", ownerPassword: "boss1", producer: producer)
        let f = try PDFFile(data: d)
        XCTAssertThrowsError(try DocumentSanitizer.apply(f, kinds: [.metadata], producer: producer))
    }
}

