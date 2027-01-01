import XCTest
import PDFKit
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
@testable import PDFToolboxCore

/// Editing page content (M12): objects are read from the page, edits rewrite only what they touch.
final class EditTests: XCTestCase {
    let producer = "Test"
    let helvetica = "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>"
    var res: String { "<< /Font << /F1 3 0 R >> >>" }

    func page(_ content: String) -> Data { StandardSamples.page(content, resources: res, objects: [helvetica]) }
    func text(_ d: Data) -> String { PDFDocument(data: d)?.page(at: 0)?.string ?? "" }
    func bounds(_ d: Data, _ s: String) -> CGRect? {
        guard let p = PDFDocument(data: d)?.page(at: 0), let str = p.string else { return nil }
        let r = (str as NSString).range(of: s)
        guard r.location != NSNotFound else { return nil }
        return p.selection(for: r)?.bounds(for: p)
    }
    func model(_ d: Data) throws -> PageModel { try PageObjects.read(try PDFFile(data: d), page: 0) }
    func edit(_ d: Data, _ e: [PageEdit]) throws -> PageEditor.Outcome { try PageEditor.apply(try PDFFile(data: d), page: 0, edits: e, producer: producer) }

    var mixed: Data {
        let img = MiniPDF.stream(String(repeating: "40", count: 4) + ">", extra: "/Type /XObject /Subtype /Image /Width 2 /Height 2 /ColorSpace /DeviceGray /BitsPerComponent 8 /Filter /ASCIIHexDecode ")
        let content = """
        1 0 0 rg 20 20 60 40 re f
        q 50 0 0 50 200 50 cm /Im1 Do Q
        BT /F1 12 Tf 40 300 Td (First line of text) Tj 0 -14 Td (second line here) Tj ET
        BT /F1 24 Tf 40 200 Td (Heading) Tj ET
        """
        return StandardSamples.page(content, resources: "<< /Font << /F1 3 0 R >> /XObject << /Im1 4 0 R >> >>", objects: [helvetica, img])
    }

    func testObjectsAndParagraphs() throws {
        let m = try model(mixed)
        let kinds = m.objects.map(\.kind)
        XCTAssertEqual(kinds.filter { $0 == .path }.count, 1)
        XCTAssertEqual(kinds.filter { $0 == .image }.count, 1)
        let texts = m.objects.filter { $0.kind == .text }
        XCTAssertEqual(texts.count, 2, "two lines 14 pt apart are one paragraph; the heading is its own")
        XCTAssertEqual(texts[0].text, "First line of text\nsecond line here")
        XCTAssertEqual(texts[0].fontName, "Helvetica")
        XCTAssertEqual(texts[0].fontSize, 12, accuracy: 0.01)
        XCTAssertEqual(texts[1].text, "Heading")
        let path = m.objects.first { $0.kind == .path }!
        XCTAssertEqual(path.fill, "FF0000")
        XCTAssertEqual(path.bounds.minX, 20, accuracy: 0.01)
        XCTAssertEqual(path.bounds.width, 60, accuracy: 0.01)
        let image = m.objects.first { $0.kind == .image }!
        XCTAssertEqual(image.bounds, CGRect(x: 200, y: 50, width: 50, height: 50))
        XCTAssertEqual(image.pixels, CGSize(width: 2, height: 2))
        XCTAssertEqual(m.object(at: CGPoint(x: 45, y: 302))?.kind, .text)
        XCTAssertEqual(m.object(at: CGPoint(x: 225, y: 75))?.kind, .image)
    }

    func testDeletingTextKeepsWhatFollowsInPlace() throws {
        let d = page("BT /F1 12 Tf 40 300 Td (Left) Tj [-20000] TJ (Right) Tj ET")
        let m = try model(d)
        let texts = m.objects.filter { $0.kind == .text }
        XCTAssertEqual(texts.map(\.text), ["Left", "Right"])
        let before = try XCTUnwrap(bounds(d, "Right"))
        let r = try edit(d, [.delete([texts[0].id])])
        XCTAssertFalse(text(r.data).contains("Left"), text(r.data))
        let after = try XCTUnwrap(bounds(r.data, "Right"))
        XCTAssertEqual(after.minX, before.minX, accuracy: 0.5)
        XCTAssertEqual(after.minY, before.minY, accuracy: 0.5)
        XCTAssertFalse(String(decoding: try PDFFile(data: r.data).pageContent(0), as: UTF8.self).contains("(Left)"), "the characters are gone, not hidden")
    }

    func testDeletePathAndImage() throws {
        let m = try model(mixed)
        let ids = Set(m.objects.filter { $0.kind != .text }.map(\.id))
        let r = try edit(mixed, [.delete(ids)])
        let after = try model(r.data)
        XCTAssertTrue(after.objects.allSatisfy { $0.kind == .text })
        XCTAssertTrue(text(r.data).contains("Heading"))
    }

    func testMoveImageAndPath() throws {
        let m = try model(mixed)
        let image = m.objects.first { $0.kind == .image }!, path = m.objects.first { $0.kind == .path }!
        let r = try edit(mixed, [.transform([image.id, path.id], CGAffineTransform(translationX: 50, y: 20))])
        let after = try model(r.data)
        let i2 = after.objects.first { $0.kind == .image }!, p2 = after.objects.first { $0.kind == .path }!
        XCTAssertEqual(i2.bounds.minX, 250, accuracy: 0.01)
        XCTAssertEqual(i2.bounds.minY, 70, accuracy: 0.01)
        XCTAssertEqual(p2.bounds.minX, 70, accuracy: 0.01)
        // Scaling about a corner.
        let s = CGAffineTransform(translationX: 200, y: 50).scaledBy(x: 2, y: 2).translatedBy(x: -200, y: -50)
        let r2 = try edit(mixed, [.transform([image.id], s)])
        XCTAssertEqual(try model(r2.data).objects.first { $0.kind == .image }!.bounds, CGRect(x: 200, y: 50, width: 100, height: 100))
    }

    func testMoveTextKeepsItsCharacters() throws {
        let m = try model(mixed)
        let heading = m.objects.first { $0.text == "Heading" }!
        let before = try XCTUnwrap(bounds(mixed, "Heading"))
        let r = try edit(mixed, [.transform([heading.id], CGAffineTransform(translationX: 30, y: -100))])
        let after = try XCTUnwrap(bounds(r.data, "Heading"))
        XCTAssertEqual(after.minX - before.minX, 30, accuracy: 0.5)
        XCTAssertEqual(after.minY - before.minY, -100, accuracy: 0.5)
        XCTAssertEqual(text(r.data).components(separatedBy: "Heading").count, 2, "drawn once")
    }

    func testColourOpacityAndOrder() throws {
        let m = try model(mixed)
        let path = m.objects.first { $0.kind == .path }!, heading = m.objects.first { $0.text == "Heading" }!
        let r = try edit(mixed, [.fill([path.id, heading.id], "00FF00"), .opacity([path.id], 0.5)])
        let after = try model(r.data)
        XCTAssertEqual(after.objects.first { $0.kind == .path }?.fill, "00FF00")
        XCTAssertEqual(after.objects.first { $0.text == "Heading" }?.fill, "00FF00")
        let f = try PDFFile(data: r.data)
        let gs = f.dict(f.dict(f.pages[0].dict["Resources"])?["ExtGState"])
        XCTAssertEqual(gs?.pairs.count, 1)
        // Back: the image goes before the path.
        let image = m.objects.first { $0.kind == .image }!
        let r2 = try edit(mixed, [.back([image.id])])
        let o2 = try model(r2.data).objects.filter { $0.kind != .text }
        XCTAssertEqual(o2.map(\.kind), [.image, .path])
        let r3 = try edit(mixed, [.front([path.id])])
        XCTAssertEqual(try model(r3.data).objects.filter { $0.kind != .text }.map(\.kind), [.image, .path])
    }

    func testReplaceTextInTheSameFont() throws {
        let m = try model(mixed)
        let para = m.objects.first { $0.kind == .text }!
        let r = try edit(mixed, [.text(object: para.id, "Changed words that wrap onto a new line because they are long", nil)])
        let t = text(r.data)
        XCTAssertFalse(t.contains("First line"), t)
        XCTAssertTrue(t.replacingOccurrences(of: "\n", with: " ").contains("Changed words"), t)
        XCTAssertTrue(r.substitutions.isEmpty, "Helvetica has every character")
        let after = try model(r.data).objects.filter { $0.kind == .text && $0.text.hasPrefix("Changed") }
        XCTAssertEqual(after.count, 1)
        XCTAssertGreaterThanOrEqual(after[0].lines.count, 2, "wrapped within the paragraph's width")
        XCTAssertLessThanOrEqual(after[0].bounds.maxX, para.bounds.maxX + 2)
        XCTAssertEqual(after[0].runs[0].origin.y, para.runs[0].origin.y, accuracy: 0.01, "first baseline stays")
    }

    func testOneLineAndInstalledFontFallback() throws {
        let m = try model(mixed)
        let para = m.objects.first { $0.kind == .text }!
        let r = try edit(mixed, [.lines(object: para.id, [1: "price ≈ 5 €"])])
        let t = text(r.data)
        XCTAssertTrue(t.contains("First line of text"), t)
        XCTAssertTrue(t.contains("price ≈ 5 €"), t)
        XCTAssertFalse(t.contains("second line"), t)
        XCTAssertEqual(r.substitutions.count, 1, "\(r.substitutions)")
        let f = try PDFFile(data: r.data)
        let fonts = f.dict(f.dict(f.pages[0].dict["Resources"])?["Font"])!
        let added = fonts.pairs.compactMap { f.dict($0.1) }.first { $0.name("Subtype") == "Type0" }
        XCTAssertNotNil(added, "an embedded Type0 font")
        let desc = f.dict(f.array(added?["DescendantFonts"])?.first).flatMap { f.dict($0["FontDescriptor"]) }
        XCTAssertNotNil(desc?["FontFile2"])
        XCTAssertNotNil(added?["ToUnicode"])
        let newLine = try XCTUnwrap(bounds(r.data, "price"))
        let old = try XCTUnwrap(bounds(mixed, "second"))
        XCTAssertEqual(newLine.minX, old.minX, accuracy: 1)
        XCTAssertEqual(newLine.minY, old.minY, accuracy: 3)
    }

    func testAddText() throws {
        var st = PageTextStyle(font: "Arial", size: 18, colour: "0000FF")
        st.alignment = .center
        let r = try edit(mixed, [.addText(CGRect(x: 100, y: 380, width: 200, height: 0), "Grüße aus Köln\nzweite Zeile", st)])
        let t = text(r.data)
        XCTAssertTrue(t.contains("Grüße aus Köln"), t)
        XCTAssertTrue(t.contains("zweite Zeile"), t)
        let b = try XCTUnwrap(bounds(r.data, "Grüße aus Köln"))
        XCTAssertEqual(b.midX, 200, accuracy: 3, "centred in the box")
        XCTAssertLessThanOrEqual(b.maxY, 381)
        let added = try model(r.data).objects.first { $0.text.hasPrefix("Grüße") }
        XCTAssertEqual(added?.fill, "0000FF")
        XCTAssertThrowsError(try edit(mixed, [.addText(CGRect(x: 10, y: 10, width: 0, height: 0), "\u{E000}\u{E001}", PageTextStyle())]))
    }

    func png(alpha: Bool) -> Data {
        let ctx = CGContext(data: nil, width: 4, height: 4, bitsPerComponent: 8, bytesPerRow: 16, space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: alpha ? 0.5 : 1))
        ctx.fill(CGRect(x: 0, y: 0, width: 4, height: 4))
        let out = NSMutableData()
        let dest = CGImageDestinationCreateWithData(out, UTType.png.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(dest, ctx.makeImage()!, nil)
        CGImageDestinationFinalize(dest)
        return out as Data
    }

    func testAddAndReplaceImage() throws {
        let r = try edit(mixed, [.addImage(CGRect(x: 300, y: 300, width: 80, height: 40), png(alpha: true))])
        let m = try model(r.data)
        let images = m.objects.filter { $0.kind == .image }
        XCTAssertEqual(images.count, 2)
        XCTAssertEqual(images[1].bounds, CGRect(x: 320, y: 300, width: 40, height: 40), "fitted, keeping its shape")
        let f = try PDFFile(data: r.data)
        let xo = f.dict(f.dict(f.pages[0].dict["Resources"])?["XObject"])!
        XCTAssertTrue(xo.pairs.contains { f.dict($0.1)?["SMask"] != nil }, "transparency kept as a soft mask")
        XCTAssertTrue(xo.pairs.allSatisfy { $0.1.refValue != nil }, "pictures are objects of their own, never streams inside the resources")
        XCTAssertEqual(ImageExport.embeddedImages(f, pages: [0], minimumSide: 1).count, 2, "added pictures can be saved out")
        // Replace the original picture.
        let old = m.objects.first { $0.kind == .image }!
        let r2 = try edit(r.data, [.replaceImage(old.id, png(alpha: false))])
        let m2 = try model(r2.data)
        XCTAssertEqual(m2.objects.filter { $0.kind == .image }.first?.pixels, CGSize(width: 4, height: 4))
        XCTAssertEqual(m2.objects.filter { $0.kind == .image }.first?.bounds, old.bounds, "same place")
        XCTAssertThrowsError(try edit(mixed, [.addImage(CGRect(x: 0, y: 0, width: 10, height: 10), Data("not a picture".utf8))]))
    }

    func testDuplicateOntoOtherPages() throws {
        var mp = MiniPDF()
        let cat = mp.reserve(), pages = mp.reserve()
        let font = mp.add(helvetica)
        let c1 = mp.add(MiniPDF.stream("BT /F1 20 Tf 50 350 Td (Logo text) Tj ET"))
        let c2 = mp.add(MiniPDF.stream("BT /F2 12 Tf 50 100 Td (Body) Tj ET"))
        let p1 = mp.add("<< /Type /Page /Parent \(pages) 0 R /MediaBox [0 0 400 400] /Resources << /Font << /F1 \(font) 0 R >> >> /Contents \(c1) 0 R >>")
        let p2 = mp.add("<< /Type /Page /Parent \(pages) 0 R /MediaBox [0 0 400 400] /Resources << /Font << /F2 \(font) 0 R >> >> /Contents \(c2) 0 R >>")
        mp.set(pages, "<< /Type /Pages /Kids [\(p1) 0 R \(p2) 0 R] /Count 2 >>")
        mp.set(cat, "<< /Type /Catalog /Pages \(pages) 0 R >>")
        let d = mp.data(root: cat)
        let f = try PDFFile(data: d)
        let logo = try PageObjects.read(f, page: 0).objects.first { $0.kind == .text }!
        let out = try PageEditor.duplicate(f, page: 0, objects: [logo.id], to: [1], producer: producer)
        let doc = PDFDocument(data: out)!
        XCTAssertTrue(doc.page(at: 1)!.string!.contains("Logo text"))
        XCTAssertTrue(doc.page(at: 1)!.string!.contains("Body"))
    }

    func testUneditedContentIsKeptAsItWas() throws {
        let r = try edit(mixed, [])
        let a = PDFContent.tokenize(try PDFFile(data: mixed).pageContent(0))
        let b = PDFContent.tokenize(try PDFFile(data: r.data).pageContent(0))
        XCTAssertEqual(Array(b.dropFirst().dropLast()), a, "only wrapped in q … Q")
    }

    /// Opt-in (GPDF_REAL_FILES): on each file's first page, rewrites one line with its own text and takes another
    /// paragraph out; the rest of the page's text stays readable.
    func testRealFilesEdit() throws {
        guard let listPath = ProcessInfo.processInfo.environment["GPDF_REAL_FILES"] else { throw XCTSkip("set GPDF_REAL_FILES") }
        let list = try String(contentsOfFile: listPath, encoding: .utf8).split(separator: "\n").map(String.init)
        var tried = 0
        var ok = 0, skipped = 0, problems: [String] = [], why: [String: Int] = [:]
        let start = Date()
        func squash(_ s: String) -> String { s.filter { !$0.isWhitespace } }
        for path in list {
            autoreleasepool {
                guard tried < 100, let data = FileManager.default.contents(atPath: path), let kit = PDFDocument(data: data), !kit.isLocked,
                      (kit.page(at: 0)?.string?.count ?? 0) > 40 else { return }
                tried += 1
                let m: PageModel
                do { m = try PageObjects.read(try PDFFile(data: data), page: 0) } catch { problems.append("\((path as NSString).lastPathComponent): read \(error)"); return }
                guard let f = try? PDFFile(data: data) else { return }
                if m.objects.allSatisfy({ $0.kind != .text }) { why[m.unmeasuredText > 0 ? "unmeasured" : "no text", default: 0] += 1 }
                let texts = m.objects.filter { $0.kind == .text && $0.text.range(of: "[A-Za-z]{4,}", options: .regularExpression) != nil && $0.lines.count >= 1 }
                guard let target = texts.first(where: { $0.lines.count >= 2 }) ?? texts.first else { skipped += 1; return }
                let name = (path as NSString).lastPathComponent
                let line = target.lineText(target.lines[0])
                do {
                    let r = try PageEditor.apply(f, page: 0, edits: [.lines(object: target.id, [0: line])], producer: producer)
                    guard let after = PDFDocument(data: r.data)?.page(at: 0)?.string else { problems.append("\(name): unreadable"); return }
                    // Right-to-left lines drawn in visual order come back in another order (a known limit).
                    let rtl = line.unicodeScalars.contains { (0x0590...0x08FF).contains($0.value) || (0xFB1D...0xFEFF).contains($0.value) }
                    if !rtl, !squash(after).contains(squash(line)) { problems.append("\(name): line not read back “\(line.prefix(40))”"); return }
                    if let other = texts.first(where: { $0.id != target.id }) {
                        let r2 = try PageEditor.apply(f, page: 0, edits: [.delete([other.id])], producer: producer)
                        let t2 = squash(PDFDocument(data: r2.data)?.page(at: 0)?.string ?? "")
                        if t2.isEmpty { problems.append("\(name): page text gone after a delete"); return }
                    }
                    ok += 1
                } catch let e as PageEditError {
                    if case .noFont = e { skipped += 1 } else { problems.append("\(name): \(e)") }
                } catch { problems.append("\(name): \(error)") }
            }
        }
        print("REAL edit ok \(ok) skipped \(skipped) problems \(problems.count) in \(Int(Date().timeIntervalSince(start))) s")
        for p in problems.prefix(30) { print("REAL", p) }
        print("REAL why", why)
        XCTAssertGreaterThanOrEqual(Double(ok), Double(ok + problems.count) * 0.85)
    }
}
