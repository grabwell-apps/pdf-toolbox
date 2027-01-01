import XCTest
import PDFKit
@testable import PDFToolboxCore

final class AnnotationTests: XCTestCase {
    let producer = "Test"

    /// One comment of every kind the app makes, on page 0 (or 1).
    func everyKind() -> [Annotation] {
        var out: [Annotation] = []
        func add(_ k: AnnotKind, _ r: CGRect, _ edit: (inout Annotation) -> Void = { _ in }) {
            var a = Annotation(kind: k, page: 0, rect: r)
            a.author = "Tester"; a.contents = "\(k.rawValue) note"; a.color = .red
            edit(&a)
            a.updateRect()
            out.append(a)
        }
        add(.note, CGRect(x: 50, y: 700, width: 20, height: 20)) { $0.icon = "Comment"; $0.color = .yellow }
        add(.square, CGRect(x: 100, y: 600, width: 120, height: 60)) { $0.interior = .blue; $0.borderWidth = 3; $0.dash = [4, 2] }
        add(.circle, CGRect(x: 250, y: 600, width: 80, height: 80)) { $0.cloudy = 1 }
        add(.line, .zero) { $0.points = [CGPoint(x: 60, y: 500), CGPoint(x: 260, y: 520)]; $0.endEnding = .closedArrow; $0.interior = .red }
        add(.polygon, .zero) { $0.points = [CGPoint(x: 300, y: 450), CGPoint(x: 380, y: 470), CGPoint(x: 350, y: 540)] }
        add(.polyLine, .zero) { $0.points = [CGPoint(x: 400, y: 450), CGPoint(x: 450, y: 500), CGPoint(x: 500, y: 460)]; $0.startEnding = .circle }
        add(.ink, .zero) { $0.ink = [[CGPoint(x: 80, y: 400), CGPoint(x: 120, y: 430), CGPoint(x: 160, y: 390)], [CGPoint(x: 90, y: 380)]]; $0.borderWidth = 2 }
        add(.highlight, .zero) { $0.quads = [Annotation.quad(CGRect(x: 72, y: 300, width: 200, height: 14))]; $0.color = .yellow }
        add(.underline, .zero) { $0.quads = [Annotation.quad(CGRect(x: 72, y: 280, width: 150, height: 14))] }
        add(.squiggly, .zero) { $0.quads = [Annotation.quad(CGRect(x: 72, y: 260, width: 150, height: 14))] }
        add(.strikeOut, .zero) { $0.quads = [Annotation.quad(CGRect(x: 72, y: 240, width: 150, height: 14))] }
        add(.caret, CGRect(x: 230, y: 240, width: 10, height: 12))
        add(.freeText, CGRect(x: 300, y: 300, width: 180, height: 50)) {
            $0.contents = "Typed text box\nsecond line"; $0.borderColor = .red; $0.textColor = .blue; $0.color = .white; $0.fontSize = 11; $0.bold = true
        }
        add(.freeText, CGRect(x: 300, y: 200, width: 150, height: 40)) {
            $0.intent = "FreeTextCallout"; $0.contents = "Callout"; $0.borderColor = .black
            $0.callout = [CGPoint(x: 250, y: 150), CGPoint(x: 280, y: 180), CGPoint(x: 300, y: 180)]
        }
        add(.stamp, CGRect(x: 60, y: 120, width: 160, height: 50)) { $0.icon = "Approved"; $0.color = nil; $0.rotation = 15; $0.stampDetail = "By Tester" }
        add(.fileAttachment, CGRect(x: 520, y: 700, width: 16, height: 20)) { $0.fileData = Data("hello".utf8); $0.fileName = "hello.txt" }
        add(.sound, CGRect(x: 520, y: 650, width: 20, height: 20)) { $0.fileData = Data(repeating: 0, count: 200) }
        return out
    }

    func testEveryKindRoundTripsAndKeepsOriginalBytes() throws {
        let src = PDFCoreTests.sample(pages: 2)
        let f = try PDFFile(data: src)
        let made = everyKind()
        let out = try AnnotationWriter.apply(.init(upserts: made), to: f, producer: producer)
        XCTAssertTrue(out.starts(with: src), "incremental: the original bytes come first")

        let back = AnnotationReader.read(try PDFFile(data: out)).filter(\.isComment)
        XCTAssertEqual(back.count, made.count)
        for m in made {
            let b = try XCTUnwrap(back.first { $0.id == m.id }, m.subtype)
            XCTAssertEqual(b.subtype, m.subtype)
            XCTAssertEqual(b.contents, m.contents)
            XCTAssertEqual(b.author, "Tester")
            XCTAssertEqual(b.rect.minX, m.rect.minX, accuracy: 0.01, m.subtype)
            XCTAssertEqual(b.points.count, m.points.count)
            XCTAssertEqual(b.quads.count, m.quads.count)
            XCTAssertEqual(b.ink.count, m.ink.count)
            XCTAssertNotNil(b.raw["AP"], "\(m.subtype) has an appearance")
            XCTAssertNotNil(b.created)
        }
        let sq = back.first { $0.kind == .square }!
        XCTAssertEqual(sq.dash, [4, 2]); XCTAssertEqual(sq.borderWidth, 3); XCTAssertEqual(sq.interior, .blue)
        XCTAssertEqual(back.first { $0.kind == .circle }!.cloudy, 1)
        XCTAssertEqual(back.first { $0.kind == .line }!.endEnding, .closedArrow)
        let ft = back.first { $0.kind == .freeText && $0.intent == nil }!
        XCTAssertEqual(ft.fontSize, 11); XCTAssertEqual(ft.textColor, .blue); XCTAssertEqual(ft.borderColor, .red); XCTAssertTrue(ft.bold)
        let co = back.first { $0.intent == "FreeTextCallout" }!
        XCTAssertEqual(co.callout.count, 3)
        XCTAssertEqual(co.frame.minX, 300, accuracy: 0.5, "the text box inside a callout is kept through /RD")
        let st = back.first { $0.kind == .stamp }!
        XCTAssertEqual(st.rotation, 15); XCTAssertEqual(st.frame.width, 160, accuracy: 0.5)
        XCTAssertEqual(back.first { $0.kind == .fileAttachment }!.fileName, "hello.txt")

        // PDFKit sees them (pop-ups are extra annotations there).
        let doc = try XCTUnwrap(PDFDocument(data: out))
        let kitTypes = Set(doc.page(at: 0)!.annotations.compactMap(\.type))
        for t in ["Square", "Circle", "Line", "Ink", "Highlight", "FreeText", "Stamp", "Text"] { XCTAssertTrue(kitTypes.contains(t), t) }
    }

    /// Renders page `i` and returns the colour at a point in page space.
    func pixel(_ data: Data, page i: Int = 0, at p: CGPoint) throws -> (r: Double, g: Double, b: Double) {
        let doc = try XCTUnwrap(CGPDFDocument(CGDataProvider(data: data as CFData)!))
        let page = try XCTUnwrap(doc.page(at: i + 1))
        let box = page.getBoxRect(.mediaBox)
        let w = Int(box.width), h = Int(box.height)
        var buf = [UInt8](repeating: 0, count: w * h * 4)
        let ctx = CGContext(data: &buf, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(CGColor(gray: 1, alpha: 1)); ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        ctx.drawPDFPage(page)
        // Annotations aren't drawn by drawPDFPage, so draw appearance forms ourselves through PDFKit instead.
        if let kdoc = PDFDocument(data: data), let kp = kdoc.page(at: i) {
            ctx.saveGState()
            kp.draw(with: .mediaBox, to: ctx)
            ctx.restoreGState()
        }
        let x = Int(p.x), y = h - 1 - Int(p.y)
        let o = (y * w + x) * 4
        return (Double(buf[o]) / 255, Double(buf[o + 1]) / 255, Double(buf[o + 2]) / 255)
    }

    func testAppearancesDrawWhereTheCommentIs() throws {
        let f = try PDFFile(data: PDFCoreTests.sample(pages: 1))
        var sq = Annotation(kind: .square, page: 0, rect: CGRect(x: 100, y: 100, width: 100, height: 100))
        sq.interior = AnnotColor(0, 0, 1); sq.color = nil
        var hl = Annotation(kind: .highlight, page: 0, rect: .zero)
        hl.quads = [Annotation.quad(CGRect(x: 300, y: 300, width: 100, height: 20))]; hl.color = .yellow; hl.updateRect()
        var half = Annotation(kind: .square, page: 0, rect: CGRect(x: 400, y: 100, width: 100, height: 100))
        half.interior = AnnotColor(0, 0, 0); half.color = nil; half.opacity = 0.5
        let out = try AnnotationWriter.apply(.init(upserts: [sq, hl, half]), to: f, producer: producer)
        let blue = try pixel(out, at: CGPoint(x: 150, y: 150))
        XCTAssertLessThan(blue.r, 0.1); XCTAssertGreaterThan(blue.b, 0.9)
        let yellow = try pixel(out, at: CGPoint(x: 350, y: 310))
        XCTAssertGreaterThan(yellow.r, 0.9); XCTAssertLessThan(yellow.b, 0.5)
        let grey = try pixel(out, at: CGPoint(x: 450, y: 150))
        XCTAssertEqual(grey.r, 0.5, accuracy: 0.12, "opacity 50% is applied once")
        let white = try pixel(out, at: CGPoint(x: 250, y: 50))
        XCTAssertGreaterThan(white.r, 0.9)
    }

    func testEditDeleteRepliesAndPopups() throws {
        let f = try PDFFile(data: PDFCoreTests.sample(pages: 1))
        var note = Annotation(kind: .note, page: 0, rect: CGRect(x: 50, y: 700, width: 20, height: 20)); note.contents = "parent"
        let out1 = try AnnotationWriter.apply(.init(upserts: [note]), to: f, producer: producer)
        let f1 = try PDFFile(data: out1)
        var parent = AnnotationReader.read(f1).first { $0.isComment }!
        XCTAssertNotNil(parent.raw["Popup"], "notes get a pop-up")
        let reply = CommentList.reply(to: parent, text: "a reply", author: "B")
        let status = CommentList.statusRecord(for: parent, state: "Accepted", author: "B")
        let out2 = try AnnotationWriter.apply(.init(upserts: [reply, status]), to: f1, producer: producer)
        let f2 = try PDFFile(data: out2)
        let list = CommentList(AnnotationReader.read(f2))
        parent = list.topLevel[0]
        XCTAssertEqual(list.topLevel.count, 1)
        XCTAssertEqual(list.replies(to: parent).map(\.contents), ["a reply"])
        XCTAssertEqual(list.status(parent), "Accepted")

        // Move the parent: the change is a new revision, the old one stays readable.
        var moved = parent; moved.move(dx: 100, dy: -50)
        let out3 = try AnnotationWriter.apply(.init(upserts: [moved]), to: f2, producer: producer)
        XCTAssertTrue(out3.starts(with: out2))
        let p3 = AnnotationReader.read(try PDFFile(data: out3)).first { $0.id == parent.id }!
        XCTAssertEqual(p3.rect.minX, 150, accuracy: 0.01)

        // Deleting the parent removes its replies, status records and pop-up.
        let out4 = try AnnotationWriter.apply(.init(deletions: [p3]), to: try PDFFile(data: out3), producer: producer)
        let f4 = try PDFFile(data: out4)
        XCTAssertEqual(AnnotationReader.read(f4).filter(\.isComment).count, 0)
        XCTAssertFalse(f4.array(f4.pages[0].dict["Annots"])?.contains { f4.dict($0)?.name("Subtype") == "Popup" } ?? false)
    }

    func testFlattenDrawsIntoThePageAndRemoveAll() throws {
        let f = try PDFFile(data: PDFCoreTests.sample(pages: 2))
        var sq = Annotation(kind: .square, page: 1, rect: CGRect(x: 100, y: 100, width: 100, height: 100)); sq.interior = AnnotColor(0, 0.8, 0); sq.color = nil
        var st = Annotation(kind: .stamp, page: 1, rect: CGRect(x: 300, y: 300, width: 160, height: 50)); st.icon = "Draft"; st.rotation = 30
        var hidden = Annotation(kind: .square, page: 1, rect: CGRect(x: 300, y: 100, width: 50, height: 50)); hidden.interior = .red; hidden.isPrintable = false
        let withComments = try AnnotationWriter.apply(.init(upserts: [sq, st, hidden]), to: f, producer: producer)
        let flat = try XCTUnwrap(try AnnotationWriter.flatten(try PDFFile(data: withComments), nonPrinting: .leave, producer: producer))
        let ff = try PDFFile(data: flat)
        let left = AnnotationReader.read(ff).filter(\.isComment)
        XCTAssertEqual(left.map(\.kind), [.square], "the non-printing one is left")
        // The green box is now part of the page itself: drawn without any annotations.
        let doc = CGPDFDocument(CGDataProvider(data: flat as CFData)!)!
        let page = doc.page(at: 2)!
        var buf = [UInt8](repeating: 0, count: 4)
        let ctx = CGContext(data: &buf, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.translateBy(x: -150, y: -150)
        ctx.drawPDFPage(page)
        XCTAssertGreaterThan(buf[1], 150); XCTAssertLessThan(buf[0], 60)
        XCTAssertTrue(PDFDocument(data: flat)!.page(at: 1)!.string != nil)

        let cleared = try XCTUnwrap(try AnnotationWriter.removeAll(from: ff, producer: producer))
        XCTAssertEqual(AnnotationReader.read(try PDFFile(data: cleared)).filter(\.isComment).count, 0)
        XCTAssertEqual(AnnotationReader.read(try PDFFile(data: cleared)).count, AnnotationReader.read(ff).count - 1, "links stay")
        XCTAssertNil(try AnnotationWriter.removeAll(from: try PDFFile(data: cleared), producer: producer), "nothing left to remove")
    }

    func testXFDFAndFDFRoundTrip() throws {
        let made = everyKind().filter { $0.kind != .sound && $0.kind != .fileAttachment }
        let xml = CommentExport.xfdf(made, fileName: "a.pdf")
        XCTAssertTrue(xml.contains("xmlns=\"http://ns.adobe.com/xfdf/\""))
        let (back, dropped) = try CommentExport.importXFDF(Data(xml.utf8), pageCount: 2)
        XCTAssertEqual(dropped, 0)
        XCTAssertEqual(back.count, made.count)
        for m in made {
            let b = try XCTUnwrap(back.first { $0.id == m.id })
            XCTAssertEqual(b.subtype, m.subtype); XCTAssertEqual(b.contents, m.contents)
            XCTAssertEqual(b.points.count, m.points.count, m.subtype); XCTAssertEqual(b.quads.count, m.quads.count)
            XCTAssertEqual(b.ink.count, m.ink.count); XCTAssertEqual(b.color?.hex, m.color?.hex)
        }
        var far = made[0]; far.page = 9
        XCTAssertEqual(try CommentExport.importXFDF(Data(CommentExport.xfdf([far], fileName: "a").utf8), pageCount: 2).dropped, 1)

        let fdf = CommentExport.fdf(made, fileName: "a.pdf")
        XCTAssertTrue(fdf.starts(with: Data("%FDF-1.2".utf8)))
        let (fb, fd) = try CommentExport.importFDF(fdf, pageCount: 2)
        XCTAssertEqual(fd, 0)
        XCTAssertEqual(Set(fb.map(\.subtype)), Set(made.map(\.subtype)))
        XCTAssertEqual(fb.first { $0.kind == .square }?.dash, [4, 2])

        // Imported comments can be written into a file.
        let f = try PDFFile(data: PDFCoreTests.sample(pages: 2))
        let out = try AnnotationWriter.apply(.init(upserts: back), to: f, producer: producer)
        XCTAssertEqual(AnnotationReader.read(try PDFFile(data: out)).filter(\.isComment).count, made.count)
    }

    func testSummariesAndCSV() throws {
        var a = Annotation(kind: .highlight, page: 0, rect: CGRect(x: 0, y: 0, width: 10, height: 10)); a.author = "Ann"; a.contents = "Check, \"this\""
        var b = Annotation(kind: .note, page: 1, rect: CGRect(x: 0, y: 0, width: 10, height: 10)); b.author = "Bo"; b.contents = "Note"
        let r = CommentList.reply(to: b, text: "agreed", author: "Ann")
        var ink = Annotation(kind: .ink, page: 1, rect: .zero); ink.ink = [[.zero, CGPoint(x: 5, y: 5)]]
        let list = [a, b, r, ink]
        let txt = CommentExport.summary(list, fileName: "f.pdf", format: .text, markedText: [a.id: "marked words"])
        XCTAssertTrue(txt.contains("Page 1")); XCTAssertTrue(txt.contains("marked words")); XCTAssertTrue(txt.contains("↳ Ann: agreed"))
        XCTAssertFalse(txt.contains("Drawing"), "pen drawings are left out")
        let html = CommentExport.summary(list, fileName: "f.pdf", format: .html)
        XCTAssertTrue(html.contains("&quot;") || html.contains("\"this\""))
        XCTAssertTrue(CommentExport.summary(list, fileName: "f.pdf", format: .markdown).hasPrefix("# Comments in f.pdf"))
        let csv = CommentExport.csv(list)
        let lines = csv.split(separator: "\n")
        XCTAssertEqual(lines[0], "Thread,Page,Author,Comment,In Reply To,Last Modified (UTC)")
        XCTAssertTrue(csv.contains("\"Check, \"\"this\"\"\""))
        XCTAssertTrue(lines.contains { $0.hasPrefix("2,2,Ann,agreed,Bo") }, csv)
        let tsv = CommentExport.csv(list, fields: [.page, .author], separator: "\t", filePrefix: "/x/f.pdf")
        XCTAssertTrue(tsv.hasPrefix("File\tPage\tAuthor"))

        let pdf = CommentSummary.make(source: PDFCoreTests.sample(pages: 2), comments: list, fileName: "f.pdf")
        let doc = try XCTUnwrap(PDFDocument(data: pdf))
        XCTAssertEqual(doc.pageCount, 2)
        XCTAssertTrue(doc.page(at: 1)!.string!.contains("agreed"))
        var o = CommentSummary.Options(); o.layout = .commentsOnly
        XCTAssertTrue(PDFDocument(data: CommentSummary.make(source: PDFCoreTests.sample(pages: 2), comments: list, fileName: "f", options: o))!.string!.contains("Summary of Comments"))
    }

    func testCommentListGroupsFiltersAndNeighbours() {
        var a = Annotation(kind: .square, page: 1, rect: CGRect(x: 0, y: 500, width: 10, height: 10)); a.author = "Zed"; a.color = .red
        var b = Annotation(kind: .note, page: 0, rect: CGRect(x: 0, y: 100, width: 10, height: 10)); b.author = "Amy"; b.color = .yellow; b.contents = "find me"
        var c = Annotation(kind: .note, page: 0, rect: CGRect(x: 0, y: 700, width: 10, height: 10)); c.author = "Amy"
        let s = CommentList.statusRecord(for: a, state: "Rejected", author: "Amy")
        let list = CommentList([a, b, c, s])
        XCTAssertEqual(list.topLevel.count, 3)
        let byPage = list.groups(by: .page)
        XCTAssertEqual(byPage.map(\.title), ["Page 1", "Page 2"])
        XCTAssertEqual(byPage[0].items.map(\.id), [c.id, b.id], "top of the page first")
        XCTAssertEqual(list.groups(by: .author).map(\.title), ["Amy", "Zed"])
        XCTAssertEqual(list.groups(by: .status).map(\.title).sorted(), ["None", "Rejected"])
        var f = CommentList.Filter(); f.text = "FIND"
        XCTAssertEqual(list.groups(by: .page, filter: f).flatMap(\.items).map(\.id), [b.id])
        f = CommentList.Filter(); f.statuses = ["Rejected"]
        XCTAssertEqual(list.groups(by: .page, filter: f).flatMap(\.items).map(\.id), [a.id])
        XCTAssertEqual(list.neighbour(of: c.id, forward: true)?.id, b.id)
        XCTAssertEqual(list.neighbour(of: a.id, forward: true)?.id, c.id, "wraps round")
        XCTAssertEqual(list.neighbour(of: nil, forward: false)?.id, a.id)
    }

    func testMeasurement() {
        let s = Measurement.scale(paper: 1, paperUnit: "in", real: 10, realUnit: "ft")
        XCTAssertEqual(s.ratio, "1 in = 10 ft")
        var d = Annotation(kind: .line, page: 0, rect: .zero)
        d.points = [CGPoint(x: 0, y: 0), CGPoint(x: 144, y: 0)]; d.measure = s; d.intent = "LineDimension"
        XCTAssertEqual(Measurement.value(d)!.value, 20, accuracy: 1e-9)
        XCTAssertEqual(Measurement.label(d, locale: Locale(identifier: "en_US")), "20.00 ft")
        XCTAssertEqual(Measurement.label(d, locale: Locale(identifier: "de_DE")), "20,00 ft")
        var ar = Annotation(kind: .polygon, page: 0, rect: .zero)
        ar.points = [CGPoint(x: 0, y: 0), CGPoint(x: 72, y: 0), CGPoint(x: 72, y: 72), CGPoint(x: 0, y: 72)]; ar.measure = s
        XCTAssertEqual(Measurement.value(ar)!.value, 100, accuracy: 1e-9)
        XCTAssertEqual(Measurement.format(3.375, scale: MeasureScale(unit: "ft-in", precision: 2)), "3' 4.5\"")
        let cal = Measurement.calibrate(points: 144, real: 5, unit: "m")
        XCTAssertEqual(cal.factor * 144, 5, accuracy: 1e-9)
        let csv = Measurement.csv([d, ar])
        XCTAssertTrue(csv.contains("Alt. Value")); XCTAssertTrue(csv.contains("Area,100.00,sq ft,40.00 ft"))

        var m = AddingMachine()
        m.enter(10, "+"); m.enter(5, "+"); m.enter(3, "-")
        XCTAssertEqual(m.subtotal(), 12)
        m.taxRate = 10; m.addTax()
        XCTAssertEqual(m.total(), 13.2, accuracy: 1e-9)
        m.enter(4, "*"); m.enter(2.5, "+")
        XCTAssertEqual(m.total(), 10, accuracy: 1e-9)
        XCTAssertEqual(m.grand(), 23.2, accuracy: 1e-9)
    }

    func testProtectedFiles() throws {
        let src = try PDFFile(data: PDFCoreTests.sample(pages: 1))
        var s = Protection.Settings(level: .aes256)
        s.permissions = PDFPermissions(printing: .highResolution, changes: .none, copying: true)
        let locked = try Protection.protect(src, name: "a", settings: s, userPassword: "u", ownerPassword: "o", producer: producer)
        let asUser = try PDFFile(data: locked); XCTAssertTrue(asUser.authenticate(password: "u"))
        let note = Annotation(kind: .note, page: 0, rect: CGRect(x: 10, y: 10, width: 20, height: 20))
        XCTAssertThrowsError(try AnnotationWriter.apply(.init(upserts: [note]), to: asUser, producer: producer)) { e in
            guard case PageToolError.notAllowed = e else { return XCTFail("\(e)") }
        }
        let asOwner = try PDFFile(data: locked); XCTAssertTrue(asOwner.authenticate(password: "o"))
        let out = try AnnotationWriter.apply(.init(upserts: [note]), to: asOwner, producer: producer)
        let doc = try XCTUnwrap(PDFDocument(data: out))
        XCTAssertTrue(doc.isLocked)
        XCTAssertTrue(doc.unlock(withPassword: "u"))
        XCTAssertTrue(doc.page(at: 0)!.annotations.contains { $0.type == "Text" })
        let back = try PDFFile(data: out); XCTAssertTrue(back.authenticate(password: "u"))
        XCTAssertEqual(AnnotationReader.read(back).filter(\.isComment).count, 1)
    }

    func testDynamicStampKeepsItsDetail() throws {
        let src = try PDFFile(data: PDFCoreTests.sample(pages: 1))
        var a = Annotation(kind: .stamp, page: 0, rect: CGRect(x: 100, y: 100, width: 150, height: 50))
        a.icon = "Approved"; a.stampDetail = "By Ann at 10:00, 1 Jan 2027"
        let out = try AnnotationWriter.apply(.init(upserts: [a]), to: src, producer: producer)
        let back = AnnotationReader.read(try PDFFile(data: out)).filter(\.isComment)
        XCTAssertEqual(back.first?.stampDetail, a.stampDetail)
    }

    func testTextStampTokensFillWhenPlaced() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("gpdf-stamps-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let lib = StampLibrary(folder: dir)
        let e = try lib.addText("No. %counter% by %name%", color: .blue, title: "Numbered", category: "Text")
        XCTAssertEqual(e.template, "No. %counter% by %name%")
        let first = try XCTUnwrap(lib.placed(e, name: "Ann", counterFormat: "%03d"))
        XCTAssertTrue(PDFDocument(data: first)?.string?.contains("No. 001 by Ann") == true)
        let second = try XCTUnwrap(lib.placed(e, name: "Ann", counterFormat: "%03d"))
        XCTAssertTrue(PDFDocument(data: second)?.string?.contains("No. 002") == true)
        XCTAssertEqual(StampLibrary(folder: dir).entries.first?.template, e.template, "the template is saved")
        let plain = try lib.addText("CHECKED", color: .green, title: "Checked", category: "Text")
        XCTAssertNil(plain.template)
    }

    func testStampsAndLibrary() throws {
        XCTAssertEqual(Stamps.title(for: "NotApproved"), "Not Approved")
        XCTAssertEqual(Stamps.title(for: "MyOwnThing"), "My Own Thing")
        XCTAssertTrue(Stamps.fill("%name% on %date% #%counter%", name: "Ann", counter: 7, counterFormat: "%03d").hasSuffix("#007"))
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("gpdf-stamps-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let lib = StampLibrary(folder: dir)
        let e = try lib.add(title: "Mine", category: "", content: StampLibrary.textStamp("CHECKED", color: .green))
        XCTAssertEqual(e.category, "Custom")
        XCTAssertNotNil(lib.data(e))
        let pages = try lib.addPages(of: PDFCoreTests.sample(pages: 2), title: "Pg", category: "Pages")
        XCTAssertEqual(pages.map(\.title), ["Pg 1", "Pg 2"])
        try lib.setFavourite(e.id, true)
        XCTAssertEqual(lib.nextCounter("n"), 1); XCTAssertEqual(lib.nextCounter("n"), 2)
        let again = StampLibrary(folder: dir)
        XCTAssertEqual(again.entries.count, 3); XCTAssertTrue(again.entries[0].favourite); XCTAssertEqual(again.counters["n"], 2)
        try again.remove(e.id)
        XCTAssertEqual(StampLibrary(folder: dir).entries.count, 2)

        // A custom stamp draws its own content.
        var st = Annotation(kind: .stamp, page: 0, rect: CGRect(x: 100, y: 100, width: 200, height: 60))
        st.stampPDF = lib.data(again.entries[0])
        let out = try AnnotationWriter.apply(.init(upserts: [st]), to: try PDFFile(data: PDFCoreTests.sample(pages: 1)), producer: producer)
        XCTAssertEqual(AnnotationReader.read(try PDFFile(data: out)).filter(\.isComment).first?.kind, .stamp)
    }

    func testSnappingAndArranging() {
        XCTAssertEqual(Snapping.grid(CGPoint(x: 10, y: 17), spacing: 36, subdivisions: 4, threshold: 3), CGPoint(x: 9, y: 18))
        XCTAssertNil(Snapping.grid(CGPoint(x: 13, y: 13), spacing: 36, subdivisions: 4, threshold: 1))
        XCTAssertEqual(Snapping.axes(CGPoint(x: 101, y: 50), xs: [100], ys: [80], threshold: 3), CGPoint(x: 100, y: 50))
        let p = Snapping.angleStep(CGPoint(x: 100, y: 3), from: .zero)
        XCTAssertEqual(p.y, 0, accuracy: 1e-9)
        let rects = [CGRect(x: 0, y: 0, width: 10, height: 10), CGRect(x: 50, y: 20, width: 10, height: 10), CGRect(x: 100, y: 5, width: 20, height: 10)]
        XCTAssertEqual(Arrange.align(rects, .left, to: Arrange.union(rects)).map(\.dx), [0, -50, -100])
        let d = Arrange.distribute([CGRect(x: 0, y: 0, width: 10, height: 10), CGRect(x: 20, y: 0, width: 10, height: 10), CGRect(x: 100, y: 0, width: 10, height: 10)], horizontally: true)
        XCTAssertEqual(d[1].dx, 30, accuracy: 1e-9)
    }

    func testHitTesting() {
        var line = Annotation(kind: .line, page: 0, rect: .zero)
        line.points = [CGPoint(x: 0, y: 0), CGPoint(x: 100, y: 0)]; line.updateRect()
        XCTAssertTrue(line.hitTest(CGPoint(x: 50, y: 2)))
        XCTAssertFalse(line.hitTest(CGPoint(x: 50, y: 30)))
        var sq = Annotation(kind: .square, page: 0, rect: CGRect(x: 0, y: 0, width: 100, height: 100))
        XCTAssertTrue(sq.hitTest(CGPoint(x: 1, y: 50)))
        XCTAssertFalse(sq.hitTest(CGPoint(x: 50, y: 50)), "an unfilled box is picked by its border")
        sq.interior = .red
        XCTAssertTrue(sq.hitTest(CGPoint(x: 50, y: 50)))
    }
}
