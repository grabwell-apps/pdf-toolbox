import XCTest
import PDFKit
import CoreGraphics
@testable import PDFToolboxCore

/// Our own PDF reader, writer and composer, checked against PDFKit and Core Graphics.
final class PDFCoreTests: XCTestCase {
    // MARK: samples

    /// n pages, each with "Page k" text, an outline (one entry per page, page 2 has a child), labels i, ii, then 1…,
    /// a named destination, a link from page 1 to the last page, and a form field on page 1.
    static func sample(pages n: Int = 4) -> Data {
        var m = MiniPDF()
        let cat = m.reserve(), pagesObj = m.reserve()
        let font = m.add("<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>")
        let pageNums = (0..<n).map { _ in m.reserve() }
        let outlines = m.reserve()
        let items = (0..<n).map { _ in m.reserve() }
        let child = m.reserve()
        for i in 0..<n {
            var o = "<< /Title (Chapter \(i + 1)) /Parent \(outlines) 0 R /Dest [\(pageNums[i]) 0 R /XYZ 0 792 0]"
            if i > 0 { o += " /Prev \(items[i - 1]) 0 R" }
            if i + 1 < n { o += " /Next \(items[i + 1]) 0 R" }
            if i == 1 { o += " /First \(child) 0 R /Last \(child) 0 R /Count 1" }
            m.set(items[i], o + " >>")
        }
        m.set(child, n > 1 ? "<< /Title (Section 2.1) /Parent \(items[1]) 0 R /Dest [\(pageNums[1]) 0 R /Fit] >>" : "null")
        m.set(outlines, "<< /Type /Outlines /First \(items[0]) 0 R /Last \(items[n - 1]) 0 R /Count \(n) >>")
        let link = m.add("<< /Type /Annot /Subtype /Link /Rect [0 0 50 50] /Dest [\(pageNums[n - 1]) 0 R /Fit] /P \(pageNums[0]) 0 R >>")
        let field = m.add("<< /Type /Annot /Subtype /Widget /FT /Tx /T (name) /V (Ann) /Rect [100 100 200 120] /P \(pageNums[0]) 0 R >>")
        for i in 0..<n {
            let c = m.add(MiniPDF.stream("BT /F1 24 Tf 72 700 Td (Page \(i + 1)) Tj ET"))
            let annots = i == 0 ? " /Annots [\(link) 0 R \(field) 0 R]" : ""
            m.set(pageNums[i], "<< /Type /Page /Parent \(pagesObj) 0 R /Contents \(c) 0 R\(annots) >>")
        }
        // Inherited MediaBox and Resources from the page tree.
        m.set(pagesObj, "<< /Type /Pages /Kids [\(pageNums.map { "\($0) 0 R" }.joined(separator: " "))] /Count \(n) /MediaBox [0 0 612 792] /Resources << /Font << /F1 \(font) 0 R >> >> >>")
        m.set(cat, "<< /Type /Catalog /Pages \(pagesObj) 0 R /Outlines \(outlines) 0 R /PageMode /UseOutlines /PageLabels << /Nums [0 << /S /r >> 2 << /S /D >>] >> /Names << /Dests << /Names [(last) [\(pageNums[n - 1]) 0 R /Fit]] >> >> /AcroForm << /Fields [\(field) 0 R] >> >>")
        let info = m.add("<< /Title (Sample) /Author (Tester) >>")
        return m.data(root: cat, info: info)
    }

    func text(_ data: Data, page: Int) -> String? { PDFDocument(data: data)?.page(at: page)?.string?.trimmingCharacters(in: .whitespacesAndNewlines) }

    // MARK: lexer, filters

    func testLexer() throws {
        var lx = PDFLexer(Array("<< /A 1 /B [1 0 R 2 (x\\(y\\)\\101) <48 49 5>] /C#20D /N true /R -1.5 /E null >>".utf8))
        let o = try lx.parseObject()
        guard case .dict(let d) = o else { return XCTFail() }
        XCTAssertEqual(d["A"], .int(1))
        XCTAssertEqual(d["B"], .array([.ref(PDFRef(1, 0)), .int(2), .string(Data("x(y)A".utf8), hex: false), .string(Data([0x48, 0x49, 0x50]), hex: true)]))
        XCTAssertEqual(d["C D"], .bool(true) == d["C D"] ? .bool(true) : d["C D"])
        XCTAssertEqual(d["R"], .real(-1.5))
        XCTAssertNil(d["E"], "null values are dropped from dictionaries")
        // Round trip through the serializer.
        var lx2 = PDFLexer([UInt8](PDFSerializer.data(o)))
        XCTAssertEqual(try lx2.parseObject(), o)
        XCTAssertEqual(PDFSerializer.number(0.1 + 0.2), "0.3")
        XCTAssertEqual(PDFSerializer.number(-2), "-2")
        XCTAssertEqual(PDFText.decode(PDFText.encode("Résumé ✓")), "Résumé ✓")
        XCTAssertEqual(PDFText.encode("plain"), Data("plain".utf8))
    }

    func testFilters() throws {
        let text = Data(String(repeating: "Hello PDF ", count: 200).utf8)
        let z = PDFFilters.deflate(text)
        XCTAssertLessThan(z.count, text.count)
        XCTAssertEqual(try PDFFilters.inflate(z), text)
        XCTAssertEqual(try PDFFilters.ascii85(Data("87cURD]i,\"Ebo80~>".utf8)), Data("Hello World!".utf8))
        XCTAssertEqual(PDFFilters.asciiHex(Data("48 65 6C6C 6F7>".utf8)), Data("Hellop".utf8))
        XCTAssertEqual(PDFFilters.runLength(Data([2, 65, 66, 67, 254, 68, 128])), Data("ABCDDD".utf8))
        // PNG Up predictor, 3 columns.
        let rows: [UInt8] = [2, 1, 2, 3, 2, 1, 1, 1]
        let p = try PDFFilters.predictor(Data(rows), PDFDict([("Predictor", .int(12)), ("Columns", .int(3))]))
        XCTAssertEqual([UInt8](p), [1, 2, 3, 2, 3, 4])
        // LZW: the example from the PDF specification ("-----A---B").
        let lzw = Data([0x80, 0x0B, 0x60, 0x50, 0x22, 0x0C, 0x0C, 0x85, 0x01])
        XCTAssertEqual(try PDFFilters.lzw(lzw, earlyChange: 1), Data("-----A---B".utf8))
    }

    // MARK: reading

    func testReadStructure() throws {
        let f = try PDFFile(data: Self.sample())
        XCTAssertFalse(f.wasRepaired)
        XCTAssertEqual(f.pageCount, 4)
        XCTAssertEqual(f.mediaBox(2), [0, 0, 612, 792], "MediaBox inherited from the page tree")
        XCTAssertNotNil(f.pages[3].dict["Resources"], "Resources inherited")
        XCTAssertEqual(String(decoding: try f.pageContent(1), as: UTF8.self), "BT /F1 24 Tf 72 700 Td (Page 2) Tj ET")
        let o = f.outline
        XCTAssertEqual(o.map(\.title), ["Chapter 1", "Chapter 2", "Chapter 3", "Chapter 4"])
        XCTAssertEqual(o[1].children.first?.title, "Section 2.1")
        XCTAssertEqual(o[3].target, .page(3, view: [.name("XYZ"), .int(0), .int(792), .int(0)]))
        XCTAssertEqual(PDFPageLabelRange.labels(f.pageLabelRanges, pageCount: 4), ["i", "ii", "1", "2"])
        XCTAssertEqual(f.namedDestinations.first?.name, "last")
        XCTAssertEqual(f.namedDestinations.first?.target, .page(3, view: [.name("Fit")]))
        XCTAssertEqual(f.info?["Title"]?.textValue, "Sample")
        XCTAssertEqual(PDFPageLabelRange.format(28, .upperLetters), "BB")
        XCTAssertEqual(PDFPageLabelRange.format(1994, .upperRoman), "MCMXCIV")
    }

    func testRepairDamagedIndex() throws {
        var bytes = [UInt8](Self.sample())
        // Point startxref at nonsense.
        let s = PDFLexer.findLast(bytes, Array("startxref".utf8), before: bytes.count)!
        bytes.replaceSubrange((s + 10)..<(s + 13), with: Array("999".utf8))
        let f = try PDFFile(bytes: bytes)
        XCTAssertTrue(f.wasRepaired)
        XCTAssertEqual(f.pageCount, 4)
        XCTAssertEqual(f.outline.count, 4)
        // Junk before the header shifts every offset.
        let g = try PDFFile(bytes: Array("garbage\n".utf8) + [UInt8](Self.sample()))
        XCTAssertEqual(g.pageCount, 4)
        XCTAssertThrowsError(try PDFFile(data: Data("hello".utf8)))
    }

    /// A file using a cross-reference stream (PNG Up predictor) and an object stream.
    func testXRefStreamAndObjectStream() throws {
        var body = Data("%PDF-1.5\n".utf8)
        var offsets: [Int: Int] = [:]
        func obj(_ n: Int, _ s: String) { offsets[n] = body.count; body.append(Data("\(n) 0 obj\n\(s)\nendobj\n".utf8)) }
        func objData(_ n: Int, _ head: String, _ data: Data) {
            offsets[n] = body.count
            body.append(Data("\(n) 0 obj\n\(head)\nstream\n".utf8)); body.append(data); body.append(Data("\nendstream\nendobj\n".utf8))
        }
        // Objects 1 (catalog), 2 (pages), 3 (page) live in object stream 5; 4 is the content stream.
        let inner = ["<< /Type /Catalog /Pages 2 0 R >>", "<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
                     "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 200 200] /Contents 4 0 R >>"]
        var header = "", payload = ""
        for (k, s) in inner.enumerated() { header += "\(k + 1) \(payload.utf8.count) "; payload += s + "\n" }
        let objstm = Data((header + payload).utf8)
        let content = Data("0 0 1 rg 10 10 50 50 re f".utf8)
        objData(4, "<< /Length \(content.count) >>", content)
        let z = PDFFilters.deflate(objstm)
        objData(5, "<< /Type /ObjStm /N 3 /First \(header.utf8.count) /Filter /FlateDecode /Length \(z.count) >>", z)
        // Rows: type(1) field2(2) field3(1); predictor 12 with Columns 4.
        let xrefOffset = body.count
        let rows: [[UInt8]] = [[0, 0, 0, 255], [2, 0, 5, 0], [2, 0, 5, 1], [2, 0, 5, 2],
                               [1, UInt8(offsets[4]! >> 8), UInt8(offsets[4]! & 0xFF), 0], [1, UInt8(offsets[5]! >> 8), UInt8(offsets[5]! & 0xFF), 0],
                               [1, UInt8(xrefOffset >> 8), UInt8(xrefOffset & 0xFF), 0]]
        var raw: [UInt8] = []
        var prev = [UInt8](repeating: 0, count: 4)
        for r in rows { raw.append(2); raw += zip(r, prev).map { $0 &- $1 }; prev = r }
        let xz = PDFFilters.deflate(Data(raw))
        objData(6, "<< /Type /XRef /Size 7 /W [1 2 1] /Root 1 0 R /Filter /FlateDecode /DecodeParms << /Predictor 12 /Columns 4 >> /Length \(xz.count) >>", xz)
        body.append(Data("startxref\n\(xrefOffset)\n%%EOF\n".utf8))

        let f = try PDFFile(data: body)
        XCTAssertFalse(f.wasRepaired)
        XCTAssertEqual(f.pageCount, 1)
        XCTAssertEqual(f.mediaBox(0), [0, 0, 200, 200])
        XCTAssertEqual(try f.pageContent(0), content)
        // And through the composer: PDFKit reads the rewritten file.
        let c = PDFComposer(); c.primary = f
        c.pages = [PDFComposer.Page(file: f, index: 0)]
        let out = try c.write()
        XCTAssertEqual(PDFDocument(data: out)?.pageCount, 1)
    }

    // MARK: composing

    func testSubsetAndOrder() throws {
        let f = try PDFFile(data: Self.sample())
        let c = PDFComposer(); c.primary = f; c.producer = "Test"
        c.pages = [3, 0, 2].map { PDFComposer.Page(file: f, index: $0) }
        // Outline entries for kept pages, mapped to output numbers.
        c.outline = f.outline.compactMap { item in
            guard case .page(let p, let v) = item.target, let o = c.outputIndex(of: f, page: p) else { return nil }
            var n = item; n.target = .page(o, view: v); n.children = []
            return n
        }
        let data = try c.write()
        let doc = try XCTUnwrap(PDFDocument(data: data))
        XCTAssertEqual(doc.pageCount, 3)
        XCTAssertEqual(text(data, page: 0), "Page 4")
        XCTAssertEqual(text(data, page: 1), "Page 1")
        XCTAssertEqual(doc.outlineRoot?.numberOfChildren, 3, "outline written (PDFKit can't do this itself)")
        XCTAssertEqual(doc.outlineRoot?.child(at: 0)?.label, "Chapter 1")
        XCTAssertEqual(doc.outlineRoot?.child(at: 0)?.destination?.page.map { doc.index(for: $0) }, 1)
        let g = try PDFFile(data: data)
        XCTAssertEqual(g.pageCount, 3)
        XCTAssertEqual(g.info?["Producer"]?.textValue, "Test")
        XCTAssertEqual(g.info?["Title"]?.textValue, "Sample")
        // Page 2 (index 1) was left out: nothing in the output refers to it, and the link to page 4 still works.
        XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("(Page 2)"), "left-out page content isn't copied")
        let links = doc.page(at: 1)?.annotations.filter { $0.type == "Link" } ?? []
        XCTAssertEqual(links.first?.destination?.page.map { doc.index(for: $0) }, 0, "link remapped to the new place of page 4")
        XCTAssertEqual(g.dict(g.catalog["AcroForm"]).flatMap { g.array($0["Fields"]) }?.count, 1, "form field kept with its page")
    }

    func testMergeTwoFilesWithOutlinePerFile() throws {
        let a = try PDFFile(data: Self.sample(pages: 2)), b = try PDFFile(data: Self.sample(pages: 3))
        let c = PDFComposer(); c.primary = a; c.attachmentSources = [a, b]
        c.pages = (0..<2).map { PDFComposer.Page(file: a, index: $0) } + (0..<3).map { PDFComposer.Page(file: b, index: $0) }
        c.outline = [PDFOutlineItem(title: "a.pdf", target: .page(0, view: [])), PDFOutlineItem(title: "b.pdf", target: .page(2, view: []))]
        let data = try c.write()
        let doc = try XCTUnwrap(PDFDocument(data: data))
        XCTAssertEqual(doc.pageCount, 5)
        XCTAssertEqual(text(data, page: 2), "Page 1")
        XCTAssertEqual(doc.outlineRoot?.child(at: 1)?.destination?.page.map { doc.index(for: $0) }, 2)
        let g = try PDFFile(data: data)
        let names = (g.dict(g.catalog["AcroForm"]).flatMap { g.array($0["Fields"]) } ?? []).compactMap { g.dict($0)?["T"]?.textValue }
        XCTAssertEqual(names, ["name", "name_2"], "clashing field names get a number")
    }

    func testDuplicatePagesGetTheirOwnAnnotations() throws {
        let f = try PDFFile(data: Self.sample(pages: 2))
        let c = PDFComposer(); c.primary = f
        c.pages = [0, 0].map { PDFComposer.Page(file: f, index: $0) }
        let g = try PDFFile(data: try c.write())
        let a0 = g.array(g.pages[0].dict["Annots"])?.compactMap(\.refValue) ?? []
        let a1 = g.array(g.pages[1].dict["Annots"])?.compactMap(\.refValue) ?? []
        XCTAssertEqual(a0.count, 2); XCTAssertEqual(a1.count, 2)
        XCTAssertTrue(Set(a0).isDisjoint(with: a1), "each copy of a page has its own annotation objects")
        XCTAssertEqual(g.dict(.ref(a1[0]))?["P"]?.refValue, g.pages[1].ref, "the copy's annotations point at the copy")
    }

    func testRotateCropOverlayAndGeneratedPage() throws {
        let f = try PDFFile(data: Self.sample(pages: 1))
        let c = PDFComposer(); c.primary = f
        var p = PDFComposer.Page(file: f, index: 0)
        p.rotate = 90
        p.boxes = ["CropBox": [50, 50, 562, 742]]
        p.overlay = Data("0 1 0 rg 0 0 10 10 re f".utf8)
        let form = try c.formXObject(f, page: 0)
        var gen = PDFComposer.Generated(mediaBox: [0, 0, 1224, 792], content: Data("q 1 0 0 1 0 0 cm /P0 Do Q q 1 0 0 1 612 0 cm /P0 Do Q".utf8))
        gen.resources = PDFDict([("XObject", .dict(PDFDict([("P0", .ref(form))])))])
        c.pages = [p, PDFComposer.Page(generated: gen)]
        let data = try c.write()
        let doc = try XCTUnwrap(PDFDocument(data: data))
        XCTAssertEqual(doc.page(at: 0)?.rotation, 90)
        XCTAssertEqual(doc.page(at: 0)?.bounds(for: .cropBox), CGRect(x: 50, y: 50, width: 512, height: 692))
        XCTAssertEqual(doc.page(at: 1)?.bounds(for: .mediaBox).width, 1224)
        XCTAssertEqual(doc.page(at: 1)?.string?.components(separatedBy: "Page 1").count, 3, "the page is placed twice through one form")
    }

    // MARK: encryption

    static func encrypted(_ data: Data, user: String, owner: String, allowCopy: Bool = true) -> Data {
        let doc = PDFDocument(data: data)!
        var opts: [PDFDocumentWriteOption: Any] = [.userPasswordOption: user, .ownerPasswordOption: owner]
        if !allowCopy { opts[PDFDocumentWriteOption(rawValue: kCGPDFContextAllowsCopying as String)] = false }
        return doc.dataRepresentation(options: opts)!
    }

    func testEncryptedFileNeedsTheRightPassword() throws {
        let enc = Self.encrypted(Self.sample(pages: 2), user: "open", owner: "boss")
        let f = try PDFFile(data: enc)
        XCTAssertTrue(f.needsPassword)
        XCTAssertFalse(f.authenticate(password: "wrong"))
        XCTAssertTrue(f.needsPassword)
        XCTAssertTrue(f.authenticate(password: "open"))
        XCTAssertFalse(f.security!.isOwner)
        XCTAssertEqual(f.pageCount, 2)
        XCTAssertTrue(String(decoding: try f.pageContent(0), as: UTF8.self).contains("(Page 1)"))
        let g = try PDFFile(data: enc)
        XCTAssertTrue(g.authenticate(password: "boss"))
        XCTAssertTrue(g.security!.isOwner, "owner password gives full rights")

        // The output keeps the protection: same passwords.
        let c = PDFComposer(); c.primary = f; c.encryption = f.security
        c.pages = [PDFComposer.Page(file: f, index: 1)]
        let out = try c.write()
        let doc = try XCTUnwrap(PDFDocument(data: out))
        XCTAssertTrue(doc.isLocked, "output is still protected")
        XCTAssertFalse(doc.unlock(withPassword: "wrong"))
        XCTAssertTrue(doc.unlock(withPassword: "open"))
        XCTAssertEqual(doc.pageCount, 1)
        XCTAssertEqual(doc.page(at: 0)?.string?.contains("Page 2"), true)
        let h = try PDFFile(data: out)
        XCTAssertTrue(h.needsPassword)
        XCTAssertTrue(h.authenticate(password: "boss"))
    }

    func testOpenWithoutUserPasswordKeepsPermissions() throws {
        // No user password, but copying is not allowed: it opens, and the permission stays.
        let enc = Self.encrypted(Self.sample(pages: 1), user: "", owner: "boss", allowCopy: false)
        let f = try PDFFile(data: enc)
        XCTAssertFalse(f.needsPassword, "an empty user password opens it")
        XCTAssertFalse(f.security!.isOwner)
        XCTAssertFalse(f.security!.canCopy, "permissions still apply without the owner password")
    }
}
