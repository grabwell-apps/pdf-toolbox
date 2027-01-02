import XCTest
import PDFKit
import ImageIO
@testable import PDFToolboxCore

/// Redaction removes content for good: nothing under a mark survives in any stream of the output, the text around
/// it keeps its place, and pages that can't be cleaned become pictures.
final class RedactionTests: XCTestCase {
    let producer = "Test"
    let helvetica = "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>"

    /// Every decoded stream of a file, joined, to look for leftovers.
    func allStreams(_ d: Data) throws -> Data {
        let g = try PDFFile(data: d)
        var out = Data()
        for n in g.objectNumbers { if case .stream = g.object(PDFRef(n)), let s = try? g.streamData(ref: PDFRef(n)) { out.append(s) } }
        return out
    }
    func text(_ d: Data, page: Int = 0) -> String { PDFDocument(data: d)?.page(at: page)?.string ?? "" }
    func contains(_ d: Data, _ s: String) -> Bool { d.range(of: Data(s.utf8)) != nil }

    var secretPage: Data {
        StandardSamples.page("BT /F1 24 Tf 40 300 Td (Secret Name) Tj ET BT /F1 12 Tf 40 100 Td (Public line) Tj ET",
                             resources: "<< /Font << /F1 3 0 R >> >>", objects: [helvetica])
    }

    func testTextUnderMarkIsRemovedAndNeighboursStay() throws {
        let f = try PDFFile(data: secretPage)
        let before = PDFDocument(data: secretPage)!.page(at: 0)!
        let nameBefore = before.selection(for: (before.string! as NSString).range(of: "Name"))!.bounds(for: before)
        let r = try Redactor.apply(f, marks: [RedactionMark(page: 0, rect: CGRect(x: 38, y: 292, width: 72, height: 30))], producer: producer)
        let t = text(r.data)
        XCTAssertFalse(t.contains("Secret"), t)
        XCTAssertTrue(t.contains("Name") && t.contains("Public line"), t)
        XCTAssertFalse(contains(try allStreams(r.data), "Secret"), "no stream holds the removed word")
        XCTAssertGreaterThanOrEqual(r.report.glyphs, 6)
        XCTAssertTrue(r.report.rasterised.isEmpty)
        let after = PDFDocument(data: r.data)!.page(at: 0)!
        let nameAfter = after.selection(for: (after.string! as NSString).range(of: "Name"))!.bounds(for: after)
        XCTAssertEqual(nameAfter.minX, nameBefore.minX, accuracy: 0.5, "the text after the hole keeps its place")
    }

    /// A mark drawn snugly around one line takes nothing from the next line, even when the font's bounding box is
    /// much taller than its line (the Mac's Helvetica: box -481…1122, line -230…770; found on a real Mac).
    func testSnugMarkLeavesTheNextLineWhole() throws {
        let font = "<< /Type /Font /Subtype /TrueType /BaseFont /Helvetica /FirstChar 32 /LastChar 122 /Widths [\((32...122).map { _ in "556" }.joined(separator: " "))] /FontDescriptor 4 0 R >>"
        let desc = "<< /Type /FontDescriptor /FontName /Helvetica /Flags 32 /FontBBox [-951 -481 1445 1122] /ItalicAngle 0 /Ascent 770 /Descent -230 /CapHeight 717 /StemV 0 >>"
        let d = StandardSamples.page("BT /F1 14 Tf 50 300 Td (Secret line) Tj 0 -21 Td (Public line) Tj ET", resources: "<< /Font << /F1 3 0 R >> >>", objects: [font, desc])
        // From 6.5 pt under the first baseline to above its capitals; the next line's capitals reach 289.8.
        let r = try Redactor.apply(try PDFFile(data: d), marks: [RedactionMark(page: 0, rect: CGRect(x: 48, y: 293.5, width: 120, height: 20))], producer: producer)
        let s = try allStreams(r.data)
        XCTAssertFalse(contains(s, "Secret"))
        XCTAssertTrue(contains(s, "Public line"), String(decoding: s, as: UTF8.self))
    }

    func testFillAndOverlayText() throws {
        var look = RedactionLook(); look.fill = "000000"; look.overlayText = "(b)(6)"
        let r = try Redactor.apply(try PDFFile(data: secretPage), marks: [RedactionMark(page: 0, rect: CGRect(x: 38, y: 292, width: 72, height: 30), look: look)], producer: producer)
        let t = text(r.data)
        XCTAssertTrue(t.contains("(b)(6)"), "overlay text is real text: \(t)")
        XCTAssertTrue(contains(try allStreams(r.data), " rg"), "the area is filled")
    }

    func testWidthsAndTJ() throws {
        let font = "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica /FirstChar 32 /LastChar 122 /Widths [\((32...122).map { _ in "500" }.joined(separator: " "))] >>"
        let d = StandardSamples.page("BT /F1 10 Tf 50 200 Td [(AAAA) -1000 (BBBB) 200 (CCCC)] TJ ET", resources: "<< /Font << /F1 3 0 R >> >>", objects: [font])
        // Each glyph is 5 pt: AAAA 50–70, gap 10, BBBB 80–100, CCCC from 98.
        let r = try Redactor.apply(try PDFFile(data: d), marks: [RedactionMark(page: 0, rect: CGRect(x: 81, y: 195, width: 13, height: 15))], producer: producer)
        let s = try allStreams(r.data)
        XCTAssertTrue(contains(s, "AAAA") && contains(s, "CCCC"))
        XCTAssertFalse(contains(s, "BBBB"))
    }

    func testImageIsCutAndOriginalGone() throws {
        let hex = String(repeating: "40", count: 100) + ">"
        let img = MiniPDF.stream(hex, extra: "/Type /XObject /Subtype /Image /Width 10 /Height 10 /ColorSpace /DeviceGray /BitsPerComponent 8 /Filter /ASCIIHexDecode ")
        let d = StandardSamples.page("q 100 0 0 100 100 100 cm /Im1 Do Q", resources: "<< /XObject << /Im1 3 0 R >> >>", objects: [img])
        // Left half of the picture (x 100–150).
        let r = try Redactor.apply(try PDFFile(data: d), marks: [RedactionMark(page: 0, rect: CGRect(x: 90, y: 90, width: 60, height: 120))], options: { var o = RedactionOptions(); return o }(), producer: producer)
        XCTAssertEqual(r.report.imagesCut, 1)
        let g = try PDFFile(data: r.data)
        var images: [Data] = []
        for n in g.objectNumbers { if case .stream(let sd, _) = g.object(PDFRef(n)), sd.name("Subtype") == "Image", let s = try? g.streamData(ref: PDFRef(n)) { images.append(s) } }
        XCTAssertEqual(images.count, 1, "only the cut copy is in the file")
        let px = [UInt8](images[0])
        XCTAssertEqual(px.count, 100)
        XCTAssertEqual(px[0], 255, "covered pixels are blanked")
        XCTAssertEqual(px[4], 255)
        XCTAssertEqual(px[9], 0x40, "uncovered pixels stay")
    }

    func testCoveredImageIsRemoved() throws {
        let img = MiniPDF.stream(String(repeating: "40", count: 4) + ">", extra: "/Type /XObject /Subtype /Image /Width 2 /Height 2 /ColorSpace /DeviceGray /BitsPerComponent 8 /Filter /ASCIIHexDecode ")
        let d = StandardSamples.page("q 50 0 0 50 100 100 cm /Im1 Do Q", resources: "<< /XObject << /Im1 3 0 R >> >>", objects: [img])
        let r = try Redactor.apply(try PDFFile(data: d), marks: [RedactionMark(page: 0, rect: CGRect(x: 90, y: 90, width: 80, height: 80))], producer: producer)
        XCTAssertEqual(r.report.imagesRemoved, 1)
        let g = try PDFFile(data: r.data)
        XCTAssertFalse(g.objectNumbers.contains { if case .stream(let sd, _) = g.object(PDFRef($0)) { return sd.name("Subtype") == "Image" }; return false })
    }

    func testDrawingIsCutAlongTheMark() throws {
        let d = StandardSamples.page("0 0 1 rg 50 50 300 40 re f 1 w 50 300 m 350 300 l S")
        let mark = CGRect(x: 150, y: 20, width: 100, height: 300)
        let r = try Redactor.apply(try PDFFile(data: d), marks: [RedactionMark(page: 0, rect: mark)], producer: producer)
        XCTAssertEqual(r.report.drawingsCut, 2)
        let ops = PDFContent.tokenize(try PDFFile(data: r.data).pageContent(0))
        // No point of any drawing lies inside the mark (the fill box drawn over it is skipped: it is tagged).
        var inside = false, ours = false
        for op in ops {
            if op.name == "BMC" { ours = true }
            guard !ours, ["m", "l"].contains(op.name), let x = op.operands[0].numberValue, let y = op.operands[1].numberValue else { continue }
            if x > mark.minX + 0.01, x < mark.maxX - 0.01, y > mark.minY + 0.01, y < mark.maxY - 0.01 { inside = true }
        }
        XCTAssertFalse(inside)
    }

    func testAnnotationsAndFieldsUnderMarkGo() throws {
        var m = MiniPDF()
        let cat = m.reserve(), pages = m.reserve(), pg = m.reserve()
        let note = m.add("<< /Type /Annot /Subtype /Text /Rect [100 100 120 120] /Contents (secret note) >>")
        let link = m.add("<< /Type /Annot /Subtype /Link /Rect [300 300 350 320] /A << /S /URI /URI (https://example.org) >> >>")
        let field = m.add("<< /Type /Annot /Subtype /Widget /FT /Tx /T (ssn) /V (123-45-6789) /Rect [100 150 200 170] /P \(pg) 0 R >>")
        let c = m.add(MiniPDF.stream(""))
        m.set(pg, "<< /Type /Page /Parent \(pages) 0 R /MediaBox [0 0 400 400] /Contents \(c) 0 R /Annots [\(note) 0 R \(link) 0 R \(field) 0 R] >>")
        m.set(pages, "<< /Type /Pages /Kids [\(pg) 0 R] /Count 1 >>")
        m.set(cat, "<< /Type /Catalog /Pages \(pages) 0 R /AcroForm << /Fields [\(field) 0 R] >> >>")
        let d = m.data(root: cat)
        let r = try Redactor.apply(try PDFFile(data: d), marks: [RedactionMark(page: 0, rect: CGRect(x: 90, y: 90, width: 120, height: 90))], producer: producer)
        let g = try PDFFile(data: r.data)
        let subtypes = (g.array(g.pages[0].dict["Annots"]) ?? []).compactMap { g.dict($0)?.name("Subtype") }
        XCTAssertEqual(subtypes, ["Link"])
        XCTAssertNil(g.dict(g.catalog["AcroForm"])?["Fields"].flatMap { g.array($0) }?.first, "the field goes with its box")
        XCTAssertFalse(contains(r.data, "123-45-6789") || contains(r.data, "secret note"))
    }

    func testRedactAnnotationsBecomeMarks() throws {
        var m = MiniPDF()
        let cat = m.reserve(), pages = m.reserve(), pg = m.reserve(), font = m.add(helvetica)
        let red = m.add("<< /Type /Annot /Subtype /Redact /Rect [38 292 110 322] /IC [1 0 0] /OverlayText (Removed) /Q 1 /DA (0 0 1 rg /Helv 8 Tf) >>")
        let c = m.add(MiniPDF.stream("BT /F1 24 Tf 40 300 Td (Secret Name) Tj ET"))
        m.set(pg, "<< /Type /Page /Parent \(pages) 0 R /MediaBox [0 0 400 400] /Resources << /Font << /F1 \(font) 0 R >> >> /Contents \(c) 0 R /Annots [\(red) 0 R] >>")
        m.set(pages, "<< /Type /Pages /Kids [\(pg) 0 R] /Count 1 >>")
        m.set(cat, "<< /Type /Catalog /Pages \(pages) 0 R >>")
        let f = try PDFFile(data: m.data(root: cat))
        let marks = Redactor.marks(in: f)
        XCTAssertEqual(marks.count, 1)
        XCTAssertEqual(marks[0].look.fill, "FF0000")
        XCTAssertEqual(marks[0].look.overlayText, "Removed")
        XCTAssertEqual(marks[0].look.alignment, .center)
        XCTAssertEqual(marks[0].look.fontSize, 8)
        let r = try Redactor.apply(f, marks: marks, producer: producer)
        let g = try PDFFile(data: r.data)
        XCTAssertNil(g.array(g.pages[0].dict["Annots"])?.first, "the applied mark is gone")
        XCTAssertTrue(text(r.data).contains("Removed") && !text(r.data).contains("Secret"))
    }

    func testFormContentIsRewritten() throws {
        let form = MiniPDF.stream("BT /F1 20 Tf 0 0 Td (Hidden words) Tj ET", extra: "/Type /XObject /Subtype /Form /BBox [0 -10 300 30] /Resources << /Font << /F1 3 0 R >> >> ")
        let d = StandardSamples.page("q 1 0 0 1 50 200 cm /Fm1 Do Q", resources: "<< /XObject << /Fm1 4 0 R >> >>", objects: [helvetica, form])
        // "Hidden " runs from x 50 to about 119 at 20 pt; the mark stops before "words".
        let r = try Redactor.apply(try PDFFile(data: d), marks: [RedactionMark(page: 0, rect: CGRect(x: 40, y: 190, width: 75, height: 40))], producer: producer)
        let s = try allStreams(r.data)
        XCTAssertFalse(contains(s, "Hidden"), "the old form is not kept")
        XCTAssertTrue(text(r.data).contains("words"))
    }

    func testUnmeasurableFontFallsBackToPicture() throws {
        let type0 = "<< /Type /Font /Subtype /Type0 /BaseFont /Mystery /Encoding /90ms-RKSJ-H /DescendantFonts [<< /Type /Font /Subtype /CIDFontType0 /BaseFont /Mystery /CIDSystemInfo << /Registry (Adobe) /Ordering (Japan1) /Supplement 2 >> >>] >>"
        let d = StandardSamples.page("BT /F1 20 Tf 50 200 Td (Secret) Tj ET BT /F2 12 Tf 50 50 Td (Other page text) Tj ET",
                                     resources: "<< /Font << /F1 3 0 R /F2 4 0 R >> >>", objects: [type0, helvetica])
        let r = try Redactor.apply(try PDFFile(data: d), marks: [RedactionMark(page: 0, rect: CGRect(x: 45, y: 190, width: 100, height: 30))], producer: producer)
        XCTAssertNotNil(r.report.rasterised[0])
        XCTAssertFalse(contains(try allStreams(r.data), "Secret"))
        XCTAssertTrue(text(r.data).isEmpty, "a fallback page is a picture")
    }

    func testOldRevisionIsNotKept() throws {
        // An incremental update replaced the content; the first revision's text is still in the file's bytes.
        var d = secretPage
        let f0 = try PDFFile(data: d)
        let newContent = "BT /F1 24 Tf 40 300 Td (Secret Name) Tj ET"
        var tail = "\n99 0 obj\n<< /Length \(newContent.utf8.count) >>\nstream\n\(newContent)\nendstream\nendobj\n"
        _ = f0
        tail = tail.replacingOccurrences(of: "99", with: "99")
        d.append(Data(tail.utf8))
        let r = try Redactor.apply(try PDFFile(data: d), marks: [RedactionMark(page: 0, rect: CGRect(x: 38, y: 292, width: 72, height: 30))], producer: producer)
        XCTAssertFalse(contains(r.data, "Secret"), "the whole file is rewritten, so loose old objects don't come along")
    }

    func testTaggedAlternateTextOfRemovedContentGoes() throws {
        var m = MiniPDF()
        let cat = m.reserve(), pages = m.reserve(), pg = m.reserve(), font = m.add(helvetica)
        let c = m.add(MiniPDF.stream("/P << /MCID 0 /ActualText (Secret Name) >> BDC BT /F1 24 Tf 40 300 Td (Secret Name) Tj ET EMC"))
        let elem = m.add("<< /Type /StructElem /S /P /Pg \(pg) 0 R /K 0 /Alt (Secret Name) >>")
        let root = m.add("<< /Type /StructTreeRoot /K [\(elem) 0 R] >>")
        m.set(pg, "<< /Type /Page /Parent \(pages) 0 R /MediaBox [0 0 400 400] /Resources << /Font << /F1 \(font) 0 R >> >> /Contents \(c) 0 R /StructParents 0 >>")
        m.set(pages, "<< /Type /Pages /Kids [\(pg) 0 R] /Count 1 >>")
        m.set(cat, "<< /Type /Catalog /Pages \(pages) 0 R /StructTreeRoot \(root) 0 R /MarkInfo << /Marked true >> >>")
        let r = try Redactor.apply(try PDFFile(data: m.data(root: cat)), marks: [RedactionMark(page: 0, rect: CGRect(x: 38, y: 292, width: 72, height: 30))], producer: producer)
        let streams = try allStreams(r.data)
        XCTAssertFalse(contains(r.data, "Secret") || contains(streams, "Secret"))
    }

    func testWholePageWipe() throws {
        var o = RedactionOptions(); o.wholePages = [0: RedactionLook()]
        let r = try Redactor.apply(try PDFFile(data: secretPage), marks: [], options: o, producer: producer)
        XCTAssertTrue(text(r.data).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        XCTAssertFalse(contains(try allStreams(r.data), "Public"))
    }

    /// Opt-in (GPDF_REAL_FILES): redacts the first word of each file's first page and checks the area is empty after.
    func testRealFilesRedaction() throws {
        guard let listPath = ProcessInfo.processInfo.environment["GPDF_REAL_FILES"] else { throw XCTSkip("set GPDF_REAL_FILES") }
        let list = try String(contentsOfFile: listPath, encoding: .utf8).split(separator: "\n").map(String.init)
        var ok = 0, skipped = 0, pictures: [String: Int] = [:], problems: [String] = []
        for path in list {
            autoreleasepool {
                guard let data = FileManager.default.contents(atPath: path), let kit = PDFDocument(data: data), !kit.isLocked,
                      let page = kit.page(at: 0), let str = page.string as NSString?, str.length > 8 else { skipped += 1; return }
                // The first word of four letters or more.
                guard let m = try? NSRegularExpression(pattern: "[A-Za-z]{4,}").firstMatch(in: str as String, range: NSRange(location: 0, length: str.length)),
                      let sel = page.selection(for: m.range) else { skipped += 1; return }
                let word = str.substring(with: m.range)
                let box = sel.bounds(for: page)
                guard box.width > 1, box.height > 1 else { skipped += 1; return }
                do {
                    let f = try PDFFile(data: data)
                    if f.needsPassword || f.security.map({ !$0.canModify }) == true { skipped += 1; return }
                    let r = try Redactor.apply(f, marks: [RedactionMark(page: 0, rect: box)], producer: "test")
                    guard let k2 = PDFDocument(data: r.data), k2.pageCount == kit.pageCount, let p2 = k2.page(at: 0) else { problems.append("unreadable: \(path)"); return }
                    if let why = r.report.rasterised[0] { pictures[why, default: 0] += 1 }
                    let left = p2.selection(for: box.insetBy(dx: box.width * 0.2, dy: box.height * 0.3))?.string ?? ""
                    if left.contains(word) { problems.append("still there (\(word)): \(path)"); return }
                    ok += 1
                } catch { problems.append("\(error): \(path)") }
            }
        }
        print("redaction real files: \(ok) ok, \(skipped) skipped, pictures \(pictures), \(problems.count) problems")
        for p in problems.prefix(30) { print("  " + p) }
        XCTAssertTrue(problems.isEmpty)
    }

    func testGeometryCutsFillsExactly() {
        let square: [CGPoint] = RedactGeometry.rect(CGRect(x: 0, y: 0, width: 10, height: 10))
        let mark = RedactGeometry.rect(CGRect(x: 4, y: -5, width: 2, height: 20))
        let pieces = RedactGeometry.cutFill(square, outside: RedactGeometry.outsideRegions(mark))
        let area = pieces.reduce(0.0) { acc, p in
            var a = 0.0
            for i in p.indices { let u = p[i], v = p[(i + 1) % p.count]; a += u.x * v.y - v.x * u.y }
            return acc + abs(a) / 2
        }
        XCTAssertEqual(area, 80, accuracy: 0.001)
        let runs = RedactGeometry.cutStroke([CGPoint(x: 0, y: 5), CGPoint(x: 10, y: 5)], mark: mark)
        XCTAssertEqual(runs.count, 2)
    }

    // MARK: round 2: blur, pixelate, whiteout (T-A7.14, T-A7.61)

    /// The pictures of a file, decoded by ImageIO (JPEG streams).
    func pictures(_ d: Data) throws -> [CGImage] {
        let g = try PDFFile(data: d)
        var out: [CGImage] = []
        for n in g.objectNumbers {
            guard case .stream(let sd, let raw) = g.object(PDFRef(n)), sd.name("Subtype") == "Image", sd.name("Filter") == "DCTDecode",
                  let src = CGImageSourceCreateWithData(raw as CFData, nil), let img = CGImageSourceCreateImageAtIndex(src, 0, nil) else { continue }
            out.append(img)
        }
        return out
    }
    /// Darkest and lightest grey of a picture.
    func range(_ img: CGImage) -> (Int, Int) {
        let ctx = CGContext(data: nil, width: img.width, height: img.height, bitsPerComponent: 8, bytesPerRow: img.width,
                            space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)!
        ctx.draw(img, in: CGRect(x: 0, y: 0, width: img.width, height: img.height))
        let px = UnsafeBufferPointer(start: ctx.data!.assumingMemoryBound(to: UInt8.self), count: img.width * img.height)
        return (Int(px.min()!), Int(px.max()!))
    }

    func testBlurRemovesTextAndDrawsASoftPicture() throws {
        var look = RedactionLook(); look.effect = .blur
        let r = try Redactor.apply(try PDFFile(data: secretPage), marks: [RedactionMark(page: 0, rect: CGRect(x: 38, y: 292, width: 150, height: 30), look: look)], producer: producer)
        XCTAssertFalse(text(r.data).contains("Secret"))
        XCTAssertTrue(text(r.data).contains("Public line"))
        let streams = try allStreams(r.data)
        XCTAssertFalse(contains(streams, "Secret"))
        XCTAssertTrue(contains(streams, "/GRdFx0 Do"), "the blurred picture is drawn over the area")
        let pics = try pictures(r.data)
        XCTAssertEqual(pics.count, 1)
        let (lo, hi) = range(pics[0])
        XCTAssertGreaterThan(lo, 60, "no sharp black strokes are left (darkest \(lo), lightest \(hi))")
    }

    func testPixelateMakesBlocks() throws {
        var look = RedactionLook(); look.effect = .extraPixelate
        let r = try Redactor.apply(try PDFFile(data: secretPage), marks: [RedactionMark(page: 0, rect: CGRect(x: 38, y: 292, width: 150, height: 30), look: look)], producer: producer)
        XCTAssertFalse(contains(try allStreams(r.data), "Secret"))
        let pic = try XCTUnwrap(try pictures(r.data).first)
        // 16 pt blocks at 100 dpi are about 22 pixels: a 150 × 30 pt area has only a handful of distinct columns.
        let ctx = CGContext(data: nil, width: pic.width, height: pic.height, bitsPerComponent: 8, bytesPerRow: pic.width,
                            space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)!
        ctx.draw(pic, in: CGRect(x: 0, y: 0, width: pic.width, height: pic.height))
        let px = ctx.data!.assumingMemoryBound(to: UInt8.self)
        let row = pic.height / 2
        var changes = 0
        for x in 1..<pic.width where abs(Int(px[row * pic.width + x]) - Int(px[row * pic.width + x - 1])) > 12 { changes += 1 }
        XCTAssertLessThan(changes, 14, "a pixelated row changes only at block edges (\(changes) changes over \(pic.width) pixels)")
    }

    func testEffectOnAPageThatBecomesAPicture() throws {
        let type0 = "<< /Type /Font /Subtype /Type0 /BaseFont /Mystery /Encoding /90ms-RKSJ-H /DescendantFonts [<< /Type /Font /Subtype /CIDFontType0 /BaseFont /Mystery /CIDSystemInfo << /Registry (Adobe) /Ordering (Japan1) /Supplement 2 >> >>] >>"
        let d = StandardSamples.page("BT /F1 20 Tf 50 200 Td (Secret) Tj ET BT /F2 12 Tf 50 50 Td (Other page text) Tj ET",
                                     resources: "<< /Font << /F1 3 0 R /F2 4 0 R >> >>", objects: [type0, helvetica])
        var look = RedactionLook(); look.effect = .pixelate
        let r = try Redactor.apply(try PDFFile(data: d), marks: [RedactionMark(page: 0, rect: CGRect(x: 45, y: 190, width: 100, height: 30), look: look)], producer: producer)
        XCTAssertNotNil(r.report.rasterised[0])
        XCTAssertFalse(contains(try allStreams(r.data), "Secret"))
        XCTAssertFalse(contains(try allStreams(r.data), "GRdFx"), "the effect is painted into the page picture, not drawn on top")
    }

    func testEffectTravelsInTheMarkAndOldSettingsStillRead() throws {
        var look = RedactionLook(); look.effect = .extraBlur; look.fill = "333333"
        let a = Annotation.redactionMark(page: 0, rect: CGRect(x: 10, y: 10, width: 50, height: 20), look: look, author: "T")
        XCTAssertEqual(a.raw.name(RedactionLook.effectKey), "extraBlur")
        XCTAssertEqual(a.redactionLook.effect, .extraBlur)
        XCTAssertEqual(a.interior?.hex.uppercased().replacingOccurrences(of: "#", with: ""), "333333", "other apps fill with this colour")
        let old = try JSONDecoder().decode(RedactionLook.self, from: Data(#"{"overlayText":"x","textColour":"FFFFFF","alignment":1,"repeatText":false}"#.utf8))
        XCTAssertNil(old.fill); XCTAssertNil(old.effect); XCTAssertEqual(old.overlayText, "x")
        let back = try JSONDecoder().decode(RedactionLook.self, from: JSONEncoder().encode(look))
        XCTAssertEqual(back, look)
    }

    func testBackgroundColourAroundAnArea() throws {
        let d = StandardSamples.page("0.9 0.85 0.6 rg 0 0 400 400 re f 0 0 0 rg BT /F1 24 Tf 40 300 Td (Secret Name) Tj ET",
                                     resources: "<< /Font << /F1 3 0 R >> >>", objects: [helvetica])
        let doc = try XCTUnwrap(PDFDocument(data: d))
        let hex = RedactionMarks.backgroundColour(doc, page: 0, box: [0, 0, 400, 400], areas: [CGRect(x: 38, y: 292, width: 80, height: 30)])
        let v = Int(hex, radix: 16)!
        XCTAssertEqual(Double((v >> 16) & 255), 0.9 * 255, accuracy: 12, hex)
        XCTAssertEqual(Double((v >> 8) & 255), 0.85 * 255, accuracy: 12, hex)
        XCTAssertEqual(Double(v & 255), 0.6 * 255, accuracy: 12, hex)
    }

    func testWhiteStaysWhiteNextToText() throws {
        // The area cuts through a line of text, so the ring crosses soft letter edges: the page is still white.
        let d = StandardSamples.page("0 0 0 rg BT /F1 24 Tf 40 300 Td (Account 4471-2210) Tj ET",
                                     resources: "<< /Font << /F1 3 0 R >> >>", objects: [helvetica])
        let doc = try XCTUnwrap(PDFDocument(data: d))
        XCTAssertEqual(RedactionMarks.backgroundColour(doc, page: 0, box: [0, 0, 400, 400], areas: [CGRect(x: 120, y: 296, width: 110, height: 24)]), "FFFFFF")
    }
}
