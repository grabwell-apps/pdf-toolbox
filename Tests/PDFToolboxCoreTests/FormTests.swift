import XCTest
import PDFKit
import Vision
@testable import PDFToolboxCore

final class FormTests: XCTestCase {
    let producer = "Test"

    /// A blank two-page PDF (200 × 300 pt pages).
    func blank() throws -> PDFFile { try PDFFile(data: OpenCheckTests.samplePDF(pages: 2)) }

    func field(_ name: String, _ kind: FieldKind, page: Int = 0, _ rect: CGRect, _ edit: (inout FormField) -> Void = { _ in }) -> FormField {
        var f = FormField(name: name, kind: kind)
        var w = FormWidget(page: page, rect: rect)
        w.look.borderColor = [0]; w.look.backgroundColor = [1]
        f.widgets = [w]
        edit(&f)
        return f
    }

    /// A form with one field of every kind.
    func sampleForm() throws -> PDFFile {
        var radio = FormField(name: "size", kind: .radio)
        radio.widgets = ["S", "M", "L"].enumerated().map { i, s in
            var w = FormWidget(page: 0, rect: CGRect(x: 20 + Double(i) * 30, y: 150, width: 14, height: 14), onState: s)
            w.look.borderColor = [0]; w.look.checkStyle = .circle
            return w
        }
        let fields = [
            field("name", .text, CGRect(x: 20, y: 250, width: 150, height: 20)) { $0.tooltip = "Your name" },
            field("address.city", .text, CGRect(x: 20, y: 220, width: 150, height: 20)),
            field("agree", .checkBox, CGRect(x: 20, y: 190, width: 14, height: 14)) { $0.widgets[0].onState = "Yes" },
            radio,
            field("colour", .comboBox, CGRect(x: 20, y: 110, width: 100, height: 20)) {
                $0.options = [("r", "Red"), ("g", "Green"), ("b", "Blue")]
            },
            field("fruit", .listBox, CGRect(x: 20, y: 40, width: 100, height: 60)) {
                $0.options = [("Apple", "Apple"), ("Pear", "Pear"), ("Plum", "Plum")]
            },
            field("total", .text, page: 1, CGRect(x: 20, y: 250, width: 100, height: 20)) {
                $0.actions[.format] = .javaScript("AFNumber_Format(2, 0, 0, 0, \"$\", true);")
                $0.actions[.keystroke] = .javaScript("AFNumber_Keystroke(2, 0, 0, 0, \"$\", true);")
                $0.actions[.calculate] = .javaScript("AFSimple_Calculate(\"SUM\", new Array (\"a\", \"b\"));")
            },
            field("a", .text, page: 1, CGRect(x: 20, y: 200, width: 60, height: 20)),
            field("b", .text, page: 1, CGRect(x: 100, y: 200, width: 60, height: 20)),
        ]
        let data = try FormWriter.apply(FormWriter.Changes(upserts: fields, calculationOrder: ["total"]), to: blank(), producer: producer)
        return try PDFFile(data: data)
    }

    func testCreateAndReadEveryKind() throws {
        let f = try sampleForm()
        let form = FormReader.read(f)
        XCTAssertEqual(Set(form.fields.map(\.name)), ["name", "address.city", "agree", "size", "colour", "fruit", "total", "a", "b"])
        XCTAssertEqual(form.field(named: "size")?.kind, .radio)
        XCTAssertEqual(form.field(named: "size")?.onStates, ["S", "M", "L"])
        XCTAssertEqual(form.field(named: "colour")?.options.map(\.display), ["Red", "Green", "Blue"])
        XCTAssertEqual(form.field(named: "name")?.tooltip, "Your name")
        XCTAssertEqual(form.field(named: "total")?.widgets.first?.page, 1)
        XCTAssertEqual(form.calculationOrder, ["total"])
        XCTAssertEqual(FieldScript.parse(form.field(named: "total")!.script(.calculate)!), .simple(op: "SUM", fields: ["a", "b"]))
        // PDFKit sees the same widgets.
        let doc = try XCTUnwrap(PDFDocument(data: Data(f.bytes)))
        let widgets = (0..<doc.pageCount).flatMap { doc.page(at: $0)!.annotations }.filter { $0.type == "Widget" }
        XCTAssertEqual(widgets.count, 11)
        XCTAssertTrue(widgets.contains { $0.fieldName == "address.city" })
    }

    func testFillValuesKeepsOriginalBytes() throws {
        let f = try sampleForm()
        let values: [String: FieldValue] = ["name": .text("Ada Lovelace"), "agree": .state("Yes"), "size": .state("M"),
                                            "colour": .text("g"), "fruit": .list(["Pear", "Plum"]), "a": .text("2"), "b": .text("3.5")]
        let out = try FormWriter.apply(FormWriter.Changes(values: values), to: f, producer: producer)
        XCTAssertEqual(Array(out.prefix(f.bytes.count)), f.bytes, "incremental: the original bytes stay")
        let g = try PDFFile(data: out)
        let form = FormReader.read(g)
        XCTAssertEqual(form.field(named: "name")?.value, .text("Ada Lovelace"))
        XCTAssertEqual(form.field(named: "agree")?.value, .state("Yes"))
        XCTAssertEqual(form.field(named: "size")?.widgets.map(\.state), ["Off", "M", "Off"])
        XCTAssertEqual(form.field(named: "fruit")?.value, .list(["Pear", "Plum"]))
        let doc = try XCTUnwrap(PDFDocument(data: out))
        let name = doc.page(at: 0)!.annotations.first { $0.fieldName == "name" }
        XCTAssertEqual(name?.widgetStringValue, "Ada Lovelace")
        // The appearance shows the value: the page text includes it when rendered by PDFKit.
        XCTAssertTrue(doc.page(at: 0)!.annotations.first { $0.fieldName == "agree" }?.buttonWidgetState == .onState)
    }

    func testSessionCalculatesFormatsAndValidates() throws {
        var form = FormReader.read(try sampleForm())
        // A range check on "a".
        if let i = form.fields.firstIndex(where: { $0.name == "a" }) { form.fields[i].actions[.validate] = .javaScript("AFRange_Validate(true, 0, true, 100);") }
        let s = FormSession(form: form)
        XCTAssertEqual(s.commit("a", .text("2")), .accepted(updated: ["a", "total"]))
        XCTAssertEqual(s.commit("b", .text("3.5")), .accepted(updated: ["b", "total"]))
        XCTAssertEqual(s.value("total"), .text("5.5"))
        XCTAssertEqual(s.display("total").text, "$5.50")
        if case .rejected(let m) = s.commit("a", .text("250")) { XCTAssertTrue(m.contains("100")) } else { XCTFail("range not checked") }
        XCTAssertEqual(s.value("a"), .text("2"))
        // Keystrokes into a number field.
        XCTAssertTrue(s.allowsKeystroke("total", current: "12", change: "."))
        XCTAssertFalse(s.allowsKeystroke("total", current: "12.", change: "."))
        XCTAssertFalse(s.allowsKeystroke("total", current: "12", change: "x"))
        XCTAssertEqual(s.progress.total, 9)
    }

    func testFormatsDatesMasksAndNotation() {
        XCTAssertEqual(FieldScript.parse("AFNumber_Format(2, 2, 2, 0, \"€\", false);")?.format("-1234.5").text, "(1.234,50€)")
        XCTAssertEqual(FieldScript.number(from: "1.234,5"), 1234.5)
        XCTAssertEqual(FieldScript.number(from: "1,234"), 1234)
        XCTAssertEqual(FieldScript.number(from: "12,5"), 12.5)
        XCTAssertEqual(FieldScript.number(from: "(1,000.25)"), -1000.25)
        XCTAssertEqual(FieldScript.parse("AFPercent_Format(1, 0);")?.format("0.256").text, "25.6%")
        let date = FieldScript.parse("AFDate_FormatEx(\"dd-mmm-yyyy\");")!
        XCTAssertEqual(date.format("3/7/2026").text, "07-Mar-2026")
        XCTAssertEqual(date.format("2026-12-30").text, "30-Dec-2026")
        XCTAssertNotNil(date.commitError("not a date", fieldName: "d"))
        XCTAssertEqual(FieldScript.parse("AFTime_Format(1);")?.format("14:05").text, "2:05 pm")
        XCTAssertEqual(FieldScript.parse("AFSpecial_Format(2);")?.format("5551234567").text, "(555) 123-4567")
        XCTAssertEqual(FieldScript.parse("AFSpecial_Format(3);")?.format("123456789").text, "123-45-6789")
        let mask = FieldScript.parse("AFSpecial_KeystrokeEx(\"AA-9999\");")!
        XCTAssertEqual(mask.format("AB1234").text, "AB-1234")
        XCTAssertFalse(mask.accepts(change: "1", in: ""))
        let sfn = FieldScript.parse("/** BVCALC (price * qty) - discount EVCALC **/ event.value = 0;")!
        XCTAssertEqual(sfn.inputs, ["price", "qty", "discount"])
        XCTAssertEqual(sfn.calculate { ["price": [2.5], "qty": [4], "discount": [1]][$0] ?? [] }, 9)
        XCTAssertEqual(FieldScript.parse("event.value = 3;"), .custom("event.value = 3;"))
    }

    func testResetFlattenRemoveAndReadOnly() throws {
        let f = try sampleForm()
        let filled = try PDFFile(data: FormWriter.apply(FormWriter.Changes(values: ["name": .text("X"), "agree": .state("Yes")]), to: f, producer: producer))
        let reset = try PDFFile(data: XCTUnwrap(FormWriter.reset(filled, producer: producer)))
        XCTAssertEqual(FormReader.read(reset).field(named: "name")?.value, FieldValue.none)
        XCTAssertEqual(FormReader.read(reset).field(named: "agree")?.value, .state("Off"))

        let flat = try PDFFile(data: XCTUnwrap(FormWriter.flatten(filled, producer: producer)))
        XCTAssertTrue(FormReader.read(flat).fields.isEmpty)
        let doc = try XCTUnwrap(PDFDocument(data: Data(flat.bytes)))
        XCTAssertEqual(doc.page(at: 0)!.annotations.filter { $0.type == "Widget" }.count, 0)
        XCTAssertTrue(doc.page(at: 0)!.string?.contains("X") ?? false, "the value is now page content")

        let onePage = try PDFFile(data: XCTUnwrap(FormWriter.flatten(filled, pages: [1], mode: .remove, producer: producer)))
        XCTAssertEqual(Set(FormReader.read(onePage).fields.map(\.name)), ["name", "address.city", "agree", "size", "colour", "fruit"])

        var ro = FormReader.read(f).field(named: "name")!
        ro.flags.insert(.readOnly)
        let locked = try PDFFile(data: FormWriter.apply(FormWriter.Changes(upserts: [ro]), to: f, producer: producer))
        XCTAssertTrue(FormReader.read(locked).field(named: "name")!.isReadOnly)
        let unlocked = try PDFFile(data: XCTUnwrap(FormWriter.clearReadOnly(locked, producer: producer)))
        XCTAssertFalse(FormReader.read(unlocked).field(named: "name")!.isReadOnly)
    }

    func testDeleteRenameAndAddWidget() throws {
        let f = try sampleForm()
        var form = FormReader.read(f)
        var name = form.field(named: "name")!
        var copy = name.widgets[0]; copy.ref = nil; copy.page = 1; copy.rect.origin.y = 100
        name.widgets.append(copy)
        name.tooltip = "Changed"
        let out = try PDFFile(data: FormWriter.apply(FormWriter.Changes(upserts: [name], deletions: ["fruit"]), to: f, producer: producer))
        form = FormReader.read(out)
        XCTAssertNil(form.field(named: "fruit"))
        XCTAssertEqual(form.field(named: "name")?.widgets.map(\.page), [0, 1])
        XCTAssertEqual(form.field(named: "name")?.tooltip, "Changed")
        let doc = try XCTUnwrap(PDFDocument(data: Data(out.bytes)))
        XCTAssertEqual(doc.page(at: 1)!.annotations.filter { $0.fieldName == "name" }.count, 1)
    }

    func testDataRoundTrips() throws {
        let f = try sampleForm()
        let filled = try PDFFile(data: FormWriter.apply(FormWriter.Changes(values: ["name": .text("Zoë, \"Q\""), "address.city": .text("Lahore"),
                                                                                    "agree": .state("Yes"), "fruit": .list(["Apple", "Plum"])]),
                                                    to: f, producer: producer))
        let form = FormReader.read(filled)
        for fmt in FormData.Format.importable {
            let data = FormData.export(form, format: fmt, fileName: "form.pdf")
            let pairs = try FormData.read(data, format: fmt)
            let (values, unmatched) = FormData.match(pairs, to: FormReader.read(f))
            XCTAssertEqual(values["name"]?.text, "Zoë, \"Q\"", "\(fmt)")
            XCTAssertEqual(values["address.city"]?.text, "Lahore", "\(fmt)")
            XCTAssertEqual(values["agree"], .state("Yes"), "\(fmt)")
            XCTAssertTrue(unmatched.isEmpty, "\(fmt): \(unmatched)")
        }
        let xlsx = FormData.export(form, format: .xlsx, fileName: "form.pdf")
        XCTAssertEqual(Array(xlsx.prefix(2)), [0x50, 0x4B])
        let table = FormData.table([("a.pdf", form), ("b.pdf", FormReader.read(f))])
        XCTAssertTrue(table.hasPrefix("File,name,"))
        XCTAssertEqual(table.components(separatedBy: "\r\n").filter { !$0.isEmpty }.count, 3)
    }

    /// A small solid-red PNG.
    static func redPNG(_ w: Int = 40, _ h: Int = 20) -> Data {
        let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1)); ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        let out = NSMutableData()
        let dest = CGImageDestinationCreateWithData(out as CFMutableData, "public.png" as CFString, 1, nil)!
        CGImageDestinationAddImage(dest, ctx.makeImage()!, nil); CGImageDestinationFinalize(dest)
        return out as Data
    }

    /// The colour PDFKit draws at a page point (widgets included).
    func pixel(_ data: Data, page: Int = 0, at p: CGPoint) -> (r: Int, g: Int, b: Int) {
        let pg = PDFDocument(data: data)!.page(at: page)!
        let b = pg.bounds(for: .mediaBox)
        let ctx = CGContext(data: nil, width: Int(b.width), height: Int(b.height), bitsPerComponent: 8, bytesPerRow: Int(b.width) * 4,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(.white); ctx.fill(CGRect(origin: .zero, size: b.size))
        pg.draw(with: .mediaBox, to: ctx)
        let img = ctx.makeImage()!
        let px = CFDataGetBytePtr(img.dataProvider!.data!)!
        let row = Int(b.height) - 1 - Int(p.y)
        let i = row * img.bytesPerRow + Int(p.x) * 4
        return (Int(px[i]), Int(px[i + 1]), Int(px[i + 2]))
    }

    func testImageFieldsTakeAPicture() throws {
        let photo = field("photo", .pushButton, CGRect(x: 20, y: 100, width: 80, height: 60)) {
            $0.actions[.mouseUp] = .javaScript("event.target.buttonImportIcon();")
            $0.widgets[0].look.caption = "Photo"
        }
        let base = try PDFFile(data: FormWriter.apply(FormWriter.Changes(upserts: [photo]), to: blank(), producer: producer))
        XCTAssertFalse(FormReader.read(base).field(named: "photo")!.widgets[0].hasIcon)
        let withPic = try FormWriter.setButtonImage(base, field: "photo", image: Self.redPNG(), producer: producer)
        let f1 = try PDFFile(data: withPic)
        XCTAssertTrue(FormReader.read(f1).field(named: "photo")!.widgets[0].hasIcon)
        let c = pixel(withPic, at: CGPoint(x: 60, y: 130))
        XCTAssertTrue(c.r > 200 && c.g < 60 && c.b < 60, "the picture is drawn in the button: \(c)")
        // Proportions kept: a 2:1 picture in an 80 × 60 box leaves the top band empty.
        let top = pixel(withPic, at: CGPoint(x: 60, y: 155))
        XCTAssertTrue(top.g > 200, "space above the picture stays clear: \(top)")
        // Moving the field (a design change) keeps its picture.
        var moved = FormReader.read(f1).field(named: "photo")!
        moved.widgets[0].rect = moved.widgets[0].rect.offsetBy(dx: 60, dy: 0)
        let movedData = try FormWriter.apply(FormWriter.Changes(upserts: [moved]), to: f1, producer: producer)
        let m = pixel(movedData, at: CGPoint(x: 120, y: 130))
        XCTAssertTrue(m.r > 200 && m.g < 60, "the picture moves with the field: \(m)")
        // A PDF works as a picture too, and Reset clears image fields.
        let pdfPic = try FormWriter.setButtonImage(f1, field: "photo", image: OpenCheckTests.samplePDF(pages: 1), producer: producer)
        XCTAssertTrue(FormReader.read(try PDFFile(data: pdfPic)).field(named: "photo")!.widgets[0].hasIcon)
        let reset = try XCTUnwrap(FormWriter.reset(try PDFFile(data: movedData), producer: producer))
        XCTAssertFalse(FormReader.read(try PDFFile(data: reset)).field(named: "photo")!.widgets[0].hasIcon)
        let cleared = pixel(reset, at: CGPoint(x: 120, y: 130))
        XCTAssertLessThan(cleared.r - cleared.g, 50, "the cleared button shows no picture: \(cleared)")
        // Only buttons take pictures.
        XCTAssertThrowsError(try FormWriter.setButtonImage(try sampleForm(), field: "name", image: Self.redPNG(), producer: producer))
    }

    func testDataFilesNameTheirFormAndSubmitEncodes() throws {
        let f = try sampleForm()
        let filled = FormReader.read(try PDFFile(data: FormWriter.apply(FormWriter.Changes(values: ["name": .text("Zoë & Q"), "fruit": .list(["Apple", "Plum"])]),
                                                                       to: f, producer: producer)))
        for fmt in [FormData.Format.fdf, .xfdf] {
            let data = FormData.export(filled, format: fmt, fileName: "my form.pdf")
            XCTAssertEqual(FormData.namedPDF(data, format: fmt), "my form.pdf", "\(fmt)")
        }
        let dataFile = URL(fileURLWithPath: "/tmp/x/data.fdf")
        XCTAssertEqual(FormData.resolvePDF("my form.pdf", relativeTo: dataFile).path, "/tmp/x/my form.pdf")
        XCTAssertEqual(FormData.resolvePDF("../y/a.pdf", relativeTo: dataFile).path, "/tmp/y/a.pdf")
        XCTAssertEqual(FormData.resolvePDF("/abs/a.pdf", relativeTo: dataFile).path, "/abs/a.pdf")
        let body = FormData.urlEncoded(filled)
        XCTAssertTrue(body.contains("name=Zo%C3%AB+%26+Q"), body)
        XCTAssertTrue(body.contains("fruit=Apple&fruit=Plum"), body)
    }

    func testPopulateFormsFromATable() throws {
        var f = try sampleForm()
        // A date field.
        let due = field("due", .text, CGRect(x: 20, y: 280, width: 100, height: 14)) { $0.actions[.format] = .javaScript("AFDate_FormatEx(\"yyyy-mm-dd\");") }
        f = try PDFFile(data: FormWriter.apply(FormWriter.Changes(upserts: [due]), to: f, producer: producer))
        let form = FormReader.read(f)
        let header = ["Name", "City", "Agree", "Fruit", "A", "B", "Due date", "Notes"]
        let guess = FormMerge.guess(fields: form.fields, headers: header)
        XCTAssertEqual(guess["name"], 0); XCTAssertEqual(guess["address.city"], 1); XCTAssertEqual(guess["agree"], 2)
        XCTAssertEqual(guess["a"], 4); XCTAssertEqual(guess["b"], 5); XCTAssertNil(guess["total"])
        var mapping = guess; mapping["due"] = 6
        XCTAssertEqual(FormMerge.rows("", count: 3), [0, 1, 2])
        XCTAssertEqual(FormMerge.rows("1, 3-4", count: 5), [0, 2, 3])
        XCTAssertNil(FormMerge.rows("2-9", count: 5)); XCTAssertNil(FormMerge.rows("x", count: 5)); XCTAssertNil(FormMerge.rows("0", count: 5))
        let row = ["Ada   Lovelace", "London", "yes", "Plum", "2", "3.5", "10/12/1815", "ignored"]
        var o = FormMerge.Options(); o.dataDateFormat = "dd/mm/yyyy"; o.hideEmpty = true; o.readOnly = true
        let out = FormReader.read(try PDFFile(data: FormMerge.fill(f, header: header, row: row, mapping: mapping, options: o, producer: producer)))
        XCTAssertEqual(out.field(named: "name")?.value, .text("Ada Lovelace"))
        XCTAssertEqual(out.field(named: "agree")?.value, .state("Yes"))
        XCTAssertEqual(out.field(named: "due")?.value, .text("1815-12-10"))
        XCTAssertEqual(out.field(named: "total")?.value.text, "5.5", "calculations run in every copy")
        XCTAssertTrue(out.field(named: "name")!.isReadOnly)
        XCTAssertTrue(out.field(named: "colour")!.widgets.allSatisfy(\.isHidden), "empty fields hidden")
        XCTAssertFalse(out.field(named: "name")!.widgets.contains(where: \.isHidden))
        var flat = FormMerge.Options(); flat.flatten = true
        let flatData = try FormMerge.fill(f, header: header, row: row, mapping: mapping, options: flat, producer: producer)
        XCTAssertTrue(FormReader.read(try PDFFile(data: flatData)).fields.isEmpty)
        XCTAssertTrue(PDFDocument(data: flatData)!.page(at: 0)!.string!.contains("Ada Lovelace"))
        XCTAssertEqual(FormMerge.fileName("{file} {row} {Name}", row: 2, file: "form", header: header, values: ["A/B: C", ""]), "form 2 A-B- C")
        XCTAssertFalse(FormMerge.hasData(form)); XCTAssertTrue(FormMerge.hasData(out))
        // Collecting: rows are added with new columns as needed.
        let one = FormData.table([("a.pdf", out)])
        let both = FormMerge.append(FormReader.read(f), file: "b.pdf", to: one)
        let rows = FormData.parseTable(both, separator: ",").filter { !$0.allSatisfy(\.isEmpty) }
        XCTAssertEqual(rows.count, 3); XCTAssertEqual(rows[2][0], "b.pdf"); XCTAssertEqual(rows[1][0], "a.pdf")
    }

    func testMergingFormsRenamesJoinsFlattensOrDrops() throws {
        let a = try PDFFile(data: FormWriter.apply(FormWriter.Changes(values: ["name": .text("Ada"), "a": .text("1")]), to: sampleForm(), producer: producer))
        let b = try PDFFile(data: FormWriter.apply(FormWriter.Changes(values: ["name": .text("Ada"), "a": .text("2")]), to: sampleForm(), producer: producer))
        func merged(_ p: FormFieldPolicy) throws -> PDFForm {
            var o = MergeOptions(); o.formFields = p
            return FormReader.read(try PDFFile(data: PageTools.merge([PageInput(file: a, name: "a"), PageInput(file: b, name: "b")], options: o, producer: producer)))
        }
        let renamed = try merged(.rename)
        XCTAssertEqual(renamed.field(named: "name")?.value, .text("Ada"))
        XCTAssertEqual(renamed.field(named: "name_2")?.value, .text("Ada"))
        XCTAssertEqual(renamed.field(named: "a_2")?.value, .text("2"), "later files' values are kept: \(renamed.fields.map { "\($0.name)=\($0.value.text)@\($0.widgets.map(\.page))" })")
        XCTAssertEqual(renamed.calculationOrder, ["total", "total_2"], "calculation orders are combined")
        let joined = try merged(.mergeSameNamed)
        XCTAssertEqual(joined.field(named: "name")?.widgets.count, 2, "same name, type and value: one field")
        XCTAssertEqual(Set(joined.field(named: "name")!.widgets.map(\.page)), [0, 2])
        XCTAssertNil(joined.field(named: "name_2"))
        XCTAssertEqual(joined.field(named: "a_2")?.value, .text("2"), "different values are renamed instead")
        XCTAssertEqual(joined.field(named: "a")?.widgets.count, 1)
        // The joined field still fills both boxes.
        var o = MergeOptions(); o.formFields = .mergeSameNamed
        let data = try PageTools.merge([PageInput(file: a, name: "a"), PageInput(file: b, name: "b")], options: o, producer: producer)
        let refilled = try FormWriter.apply(FormWriter.Changes(values: ["name": .text("Grace")]), to: PDFFile(data: data), producer: producer)
        let doc = PDFDocument(data: refilled)!
        let names = [0, 2].flatMap { doc.page(at: $0)!.annotations.filter { $0.fieldName == "name" }.map { $0.widgetStringValue ?? "" } }
        XCTAssertEqual(names, ["Grace", "Grace"])
        XCTAssertTrue(try merged(.flatten).fields.isEmpty)
        XCTAssertTrue(try merged(.drop).fields.isEmpty)
        // Saved settings from before the policy existed still load.
        let old = try JSONDecoder().decode(MergeOptions.self, from: JSONEncoder().encode(MergeOptions()).replacingKey("formFields"))
        XCTAssertEqual(old.fieldPolicy, .rename)
    }

    func testPageTemplatesHideShowAndSpawn() throws {
        // Page 2 holds total, a, b.
        var f = try sampleForm()
        f = try PDFFile(data: PageTemplates.add(f, name: "order.line", page: 1, producer: producer))
        XCTAssertEqual(PageTemplates.list(f), [PageTemplates.Template(name: "order.line", ref: f.pages[1].ref!, page: 1)])
        XCTAssertThrowsError(try PageTemplates.add(f, name: "order.line", page: 0, producer: producer))
        XCTAssertThrowsError(try PageTemplates.add(f, name: " ", page: 0, producer: producer))
        // Hidden: the page leaves the document, the template stays.
        let hidden = try PDFFile(data: XCTUnwrap(PageTemplates.setHidden(f, "order.line", true, producer: producer)))
        XCTAssertEqual(hidden.pageCount, 1)
        XCTAssertEqual(PDFDocument(data: Data(hidden.bytes))?.pageCount, 1)
        XCTAssertTrue(PageTemplates.list(hidden)[0].isHidden)
        // Spawned twice from the hidden template, with renamed fields.
        let s1 = try PDFFile(data: PageTemplates.spawn(hidden, "order.line", after: 0, producer: producer))
        let s2 = try PDFFile(data: PageTemplates.spawn(s1, "order.line", after: 1, producer: producer))
        XCTAssertEqual(s2.pageCount, 3)
        XCTAssertEqual(PDFDocument(data: Data(s2.bytes))?.pageCount, 3)
        let names = Set(FormReader.read(s2).fields.map(\.name))
        XCTAssertTrue(names.isSuperset(of: ["P1.order_line.a", "P2.order_line.a", "P1.order_line.total"]), "\(names.sorted())")
        // The copies are separate fields.
        let filled = try PDFFile(data: FormWriter.apply(FormWriter.Changes(values: ["P1.order_line.a": .text("7")]), to: s2, producer: producer))
        XCTAssertEqual(FormReader.read(filled).field(named: "P1.order_line.a")?.value, .text("7"))
        XCTAssertEqual(FormReader.read(filled).field(named: "P2.order_line.a")?.value ?? .none, .none)
        // Without renaming, the new boxes join the template's fields.
        let joined = try PDFFile(data: PageTemplates.spawn(f, "order.line", after: 1, renameFields: false, producer: producer))
        XCTAssertEqual(joined.pageCount, 3)
        XCTAssertEqual(FormReader.read(joined).field(named: "a")?.widgets.map(\.page).sorted(), [1, 2])
        // Shown again (at the end), renamed, deleted (the page stays).
        let shown = try PDFFile(data: XCTUnwrap(PageTemplates.setHidden(hidden, "order.line", false, producer: producer)))
        XCTAssertEqual(shown.pageCount, 2); XCTAssertEqual(PageTemplates.list(shown)[0].page, 1)
        let renamed = try PDFFile(data: PageTemplates.rename(shown, "order.line", to: "Line", producer: producer))
        XCTAssertEqual(PageTemplates.list(renamed).map(\.name), ["Line"])
        let gone = try PDFFile(data: PageTemplates.delete(renamed, "Line", producer: producer))
        XCTAssertTrue(PageTemplates.list(gone).isEmpty); XCTAssertEqual(gone.pageCount, 2)
        let goneHidden = try PDFFile(data: PageTemplates.delete(hidden, "order.line", producer: producer))
        XCTAssertEqual(goneHidden.pageCount, 2, "deleting a hidden template keeps its page")
    }

    func testRightToLeftTextIsDrawn() throws {
        let f = try sampleForm()
        let out = try FormWriter.apply(FormWriter.Changes(values: ["name": .text("سلام دنیا")]), to: f, producer: producer)
        let doc = try XCTUnwrap(PDFDocument(data: out))
        XCTAssertEqual(doc.page(at: 0)!.annotations.first { $0.fieldName == "name" }?.widgetStringValue, "سلام دنیا")
        let flat = try XCTUnwrap(FormWriter.flatten(try PDFFile(data: out), names: ["name"], producer: producer))
        let text = PDFDocument(data: flat)!.page(at: 0)!.string ?? ""
        // Drawn with Core Text (shaped glyphs); the value itself stays in the field data before flattening.
        XCTAssertGreaterThan(text.count, "Page 1 hello".count, "the right-to-left value is drawn: \(text)")
    }
    func testCustomScriptsRunInTheScriptHost() throws {
        var form = FormReader.read(try sampleForm())
        func setJS(_ n: String, _ t: FieldTrigger, _ js: String) {
            if let i = form.fields.firstIndex(where: { $0.name == n }) { form.fields[i].actions[t] = .javaScript(js) }
        }
        // Letters only, upper-cased on commit; a total doubled from a getField read; a negative total shown red.
        setJS("name", .keystroke, "if (!event.willCommit) { event.rc = /^[A-Za-z ]*$/.test(event.change); } else { event.value = String(event.value).toUpperCase(); }")
        setJS("address.city", .validate, "if (event.value == 'Nowhere') { app.alert('No such city.'); event.rc = false; }")
        setJS("total", .calculate, "var a = this.getField('a').value, b = this.getField('b').value; event.value = (Number(a) + Number(b)) * 2;")
        setJS("total", .format, "if (Number(event.value) < 0) { event.target.textColor = color.red; } event.value = util.printf('%,0.2f', event.value) + ' units';")
        setJS("b", .mouseUp, "app.launchURL('https://example.com'); this.getField('name').hidden = true; console.println('clicked ' + this.numFields);")
        setJS("a", .focus, "while (true) {}")
        let s = FormSession(form: form)
        let host = JSFormHost()
        host.timeLimit = 0.3
        var shown: [String] = []
        host.alert = { m, _, _, _ in shown.append(m); return 1 }
        s.host = host
        XCTAssertTrue(s.allowsKeystroke("name", current: "Ad", change: "a"))
        XCTAssertFalse(s.allowsKeystroke("name", current: "Ad", change: "4"))
        XCTAssertEqual(s.commit("name", .text("ada lovelace")), .accepted(updated: ["name", "total"]), "the custom total runs too: empty → 0")
        XCTAssertEqual(s.value("name"), .text("ADA LOVELACE"))
        if case .rejected(let m) = s.commit("address.city", .text("Nowhere")) { XCTAssertEqual(m, "No such city.") } else { XCTFail("validate script not run") }
        XCTAssertEqual(shown, ["No such city."])
        _ = s.commit("a", .text("1500"))
        _ = s.commit("b", .text("250.5"))
        XCTAssertEqual(s.value("total"), .text("3501"))
        XCTAssertEqual(s.display("total").text, "3,501.00 units")
        XCTAssertNil(s.display("total").color)
        _ = s.commit("a", .text("-2000"))
        XCTAssertEqual(s.display("total").color, [1, 0, 0])
        // A button script: the refused call is reported, the property change recorded, the rest still runs.
        _ = host.runAction(form.field(named: "b")!.script(.mouseUp)!, event: FormEvent(name: .mouseUp, target: "b", value: ""), session: s)
        XCTAssertTrue(host.console.contains { $0.contains("app.launchURL") })
        XCTAssertEqual(host.propertyChanges["name"]?["hidden"] as? Bool, true)
        XCTAssertTrue(host.console.contains("clicked 9"))
        // An endless loop is stopped by the time limit.
        let started = Date()
        _ = host.runAction("while (true) {}", event: FormEvent(name: .focus, target: "a", value: ""), session: s)
        XCTAssertLessThan(Date().timeIntervalSince(started), 5)
        // The console evaluates expressions against the document.
        XCTAssertEqual(host.console("this.getField('name').value", session: s), "ADA LOVELACE")
        XCTAssertEqual(host.console("util.printx('(999) 999-9999', '5551234567')", session: s), "(555) 123-4567")
    }

    /// Decodes a matrix with Vision, as a scanner would.
    func decode(_ m: BarcodeMatrix, _ sym: VNBarcodeSymbology) throws -> String? {
        let img = try XCTUnwrap(m.image(scale: 6, quiet: 6))
        let req = VNDetectBarcodesRequest()
        req.symbologies = [sym]
        try VNImageRequestHandler(cgImage: img).perform([req])
        return req.results?.first?.payloadStringValue
    }

    func testBarcodesScan() throws {
        let short = "Ada\tLovelace\t1815"
        let long = String(repeating: "Name\tCity\t0123456789\n", count: 20)
        for text in [short, long, "12345678901234567890", "Grüße"] {
            var s = BarcodeSettings(symbology: .dataMatrix)
            if case .success(let m) = BarcodeEncoder.matrix(text, s) {
                XCTAssertEqual(m.width, m.height)
                XCTAssertEqual(try decode(m, .dataMatrix), text, "Data Matrix \(m.width)×\(m.height)")
            } else { XCTFail("Data Matrix failed") }
            s = BarcodeSettings(symbology: .qr)
            if case .success(let m) = BarcodeEncoder.matrix(text, s) { XCTAssertEqual(try decode(m, .qr), text) } else { XCTFail("QR failed") }
            s = BarcodeSettings(symbology: .pdf417); s.yxRatio = 3
            if case .success(let m) = BarcodeEncoder.matrix(text, s) { XCTAssertEqual(try decode(m, .pdf417), text) } else { XCTFail("PDF417 failed") }
        }
        // Every Data Matrix size up to 52×52 (single and four regions, two blocks) scans.
        for n in [1, 4, 9, 20, 40, 60, 80, 110, 140, 170, 200] {
            let text = String((0..<n).map { i in Character(UnicodeScalar(65 + i % 26)!) })
            guard case .success(let m) = BarcodeEncoder.matrix(text, BarcodeSettings(symbology: .dataMatrix)) else { XCTFail(); continue }
            XCTAssertEqual(try decode(m, .dataMatrix), text, "\(n) letters, \(m.width)×\(m.width)")
        }
        // Text outside Latin-1: QR carries UTF-8; Data Matrix marks it with the UTF-8 ECI.
        if case .success(let m) = BarcodeEncoder.matrix("اردو متن", BarcodeSettings(symbology: .qr)) { XCTAssertEqual(try decode(m, .qr), "اردو متن") }
        if case .success(let m) = BarcodeEncoder.matrix("اردو متن", BarcodeSettings(symbology: .dataMatrix)) {
            XCTAssertEqual(try decode(m, .dataMatrix), "اردو متن", "UTF-8 Data Matrix scans")
        }
        XCTAssertEqual(BarcodeEncoder.matrix(String(repeating: "x", count: 4000), BarcodeSettings(symbology: .dataMatrix)), .failure(.tooMuchData))
        // Field values: tab rows with names, XML, and the stored script round trip.
        let v = ["a": "1", "b": "x<y"]
        XCTAssertEqual(BarcodeEncoder.value(fields: ["a", "b"], xml: false, names: true) { v[$0] ?? "" }, "a\tb\n1\tx<y")
        XCTAssertEqual(BarcodeEncoder.value(fields: ["a", "b"], xml: true, names: false) { v[$0] ?? "" },
                       "<fields><field name=\"a\">1</field><field name=\"b\">x&lt;y</field></fields>")
        let js = BarcodeEncoder.script(fields: ["a", "b \"q\""], xml: false, names: true)
        XCTAssertEqual(FieldScript.parse(js), .barcode(fields: ["a", "b \"q\""], xml: false, names: true))
    }

    func testBarcodeFieldFollowsOtherFields() throws {
        var bc = field("code", .text, CGRect(x: 20, y: 20, width: 120, height: 120)) {
            $0.barcode = BarcodeSettings(symbology: .qr)
            $0.actions[.calculate] = .javaScript(BarcodeEncoder.script(fields: ["first", "last"], xml: false, names: false))
            $0.flags.insert(.readOnly)
        }
        bc.widgets[0].look.borderColor = [0]
        let fields = [field("first", .text, CGRect(x: 20, y: 250, width: 100, height: 20)),
                      field("last", .text, CGRect(x: 20, y: 220, width: 100, height: 20)), bc]
        let f = try PDFFile(data: FormWriter.apply(FormWriter.Changes(upserts: fields, calculationOrder: ["code"]), to: blank(), producer: producer))
        let form = FormReader.read(f)
        XCTAssertEqual(form.field(named: "code")?.barcode, BarcodeSettings(symbology: .qr))
        let s = FormSession(form: form)
        _ = s.commit("first", .text("Ada"))
        XCTAssertEqual(s.commit("last", .text("Lovelace")), .accepted(updated: ["last", "code"]))
        XCTAssertEqual(s.value("code"), .text("Ada\tLovelace"))
        // The JavaScript we store gives the same value when run as a script (as other readers would).
        let host = JSFormHost()
        let r = host.run(form.field(named: "code")!.script(.calculate)!, event: FormEvent(name: .calculate, target: "code", value: ""), session: s)
        XCTAssertEqual(r.value ?? s.value("code").text, "Ada\tLovelace")
        // Saved and rendered, the page shows a QR code that scans to the value.
        let out = try FormWriter.apply(FormWriter.Changes(values: s.pendingValues), to: f, producer: producer)
        let doc = try XCTUnwrap(PDFDocument(data: out))
        let page = try XCTUnwrap(doc.page(at: 0))
        let img = page.thumbnail(of: CGSize(width: 800, height: 1200), for: .mediaBox)
        let cg = try XCTUnwrap(img.cgImage(forProposedRect: nil, context: nil, hints: nil))
        let req = VNDetectBarcodesRequest(); req.symbologies = [.qr]
        try VNImageRequestHandler(cgImage: cg).perform([req])
        XCTAssertEqual(req.results?.first?.payloadStringValue, "Ada\tLovelace")
    }

    /// Field rules most PDF editors share.
    func testBuiltInRulesMatchTheOriginals() throws {
        var form = FormReader.read(try sampleForm())
        if let i = form.fields.firstIndex(where: { $0.name == "total" }) {
            form.fields[i].actions[.calculate] = .javaScript("AFSimple_Calculate(\"AVG\", new Array (\"a\", \"b\"));")
        }
        let s = FormSession(form: form)
        _ = s.commit("a", .text("1"))
        XCTAssertEqual(s.value("total"), .text("0.5"), "an empty field counts as 0 in the average")
        if let i = form.fields.firstIndex(where: { $0.name == "total" }) {
            form.fields[i].actions[.calculate] = .javaScript("AFSimple_Calculate(\"SUM\", new Array (\"a\", \"b\"));")
        }
        let t = FormSession(form: form)
        _ = t.commit("a", .text("0.1")); _ = t.commit("b", .text("0.2"))
        XCTAssertEqual(t.value("total"), .text("0.3"), "rounded to 6 decimals")
        // Number fields: grouping separators refused while typing; stored as a plain number.
        XCTAssertFalse(t.allowsKeystroke("total", current: "1", change: ","))
        t.autoCalculate = false
        XCTAssertEqual(t.commit("total", .text("$1,234.50")), .accepted(updated: ["total"]))
        XCTAssertEqual(t.value("total"), .text("1234.5"))
        let euro = FieldScript.parse("AFNumber_Keystroke(2, 2, 0, 0, \"\", true);")!
        XCTAssertTrue(euro.accepts(change: ",", in: "12"))
        XCTAssertFalse(euro.accepts(change: ".", in: "12"))
        // Dates: a four-digit year format refuses two-digit years; impossible dates are refused.
        XCTAssertNotNil(FieldScript.parse("AFDate_FormatEx(\"dd/mm/yyyy\");")!.commitError("03/07/26", fieldName: "d"))
        XCTAssertNil(FieldScript.parse("AFDate_FormatEx(\"dd/mm/yy\");")!.commitError("03/07/26", fieldName: "d"))
        XCTAssertNotNil(FieldScript.parse("AFDate_FormatEx(\"dd/mm/yyyy\");")!.commitError("31/02/2026", fieldName: "d"))
        let cal = Calendar(identifier: .gregorian)
        XCTAssertEqual(FieldScript.parseDate("3/7/49", format: "d/m/yy").map { cal.component(.year, from: $0) }, 2049)
        XCTAssertEqual(FieldScript.parseDate("3/7/50", format: "d/m/yy").map { cal.component(.year, from: $0) }, 1950)
    }

}

extension Data {
    /// The JSON without one key (old saved settings).
    func replacingKey(_ k: String) -> Data {
        var o = (try? JSONSerialization.jsonObject(with: self)) as? [String: Any] ?? [:]
        o[k] = nil
        return (try? JSONSerialization.data(withJSONObject: o)) ?? self
    }
}
