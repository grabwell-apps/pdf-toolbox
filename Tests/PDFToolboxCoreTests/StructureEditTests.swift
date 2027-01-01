import XCTest
import PDFKit
@testable import PDFToolboxCore

/// Bookmarks, find and replace in page text, layers, links, destinations, attachments and portfolios (M12).
final class StructureEditTests: XCTestCase {
    let producer = "Test"
    let helvetica = "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>"

    /// Pages with text: page n says "Chapter n" in 20 pt and a body line in 11 pt.
    func book(_ n: Int = 4, extra: String = "") -> Data {
        var m = MiniPDF()
        let cat = m.reserve(), pages = m.reserve()
        let font = m.add(helvetica)
        var kids: [Int] = []
        for k in 1...n {
            let c = m.add(MiniPDF.stream("BT /F1 20 Tf 50 340 Td (Chapter \(k)) Tj ET BT /F1 11 Tf 50 300 Td (Body text for page \(k) see www.example.com today) Tj ET \(k == 1 ? extra : "")"))
            kids.append(m.add("<< /Type /Page /Parent \(pages) 0 R /MediaBox [0 0 400 400] /Resources << /Font << /F1 \(font) 0 R >> >> /Contents \(c) 0 R >>"))
        }
        m.set(pages, "<< /Type /Pages /Kids [\(kids.map { "\($0) 0 R" }.joined(separator: " "))] /Count \(n) >>")
        m.set(cat, "<< /Type /Catalog /Pages \(pages) 0 R >>")
        return m.data(root: cat)
    }
    func file(_ d: Data) throws -> PDFFile { try PDFFile(data: d) }
    func text(_ d: Data, _ p: Int = 0) -> String { PDFDocument(data: d)?.page(at: p)?.string ?? "" }

    // MARK: bookmarks

    func testGenerateBookmarksFromTextStyles() throws {
        let f = try file(book())
        let sizes = OutlineTools.textSizes(f)
        XCTAssertEqual(sizes.first?.size, 20)
        let items = OutlineTools.generate(f, rules: [OutlineTools.StyleRule(minSize: 19, maxSize: 21)])
        XCTAssertEqual(items.map(\.title), ["Chapter 1", "Chapter 2", "Chapter 3", "Chapter 4"])
        XCTAssertEqual(items.compactMap(OutlineTools.page), [0, 1, 2, 3])
        let d = try OutlineTools.write(f, outline: items, producer: producer)
        let back = try file(d).outline
        XCTAssertEqual(back.map(\.title), items.map(\.title))
        XCTAssertEqual(PDFDocument(data: d)?.outlineRoot?.numberOfChildren, 4)
        // Two levels: chapters, and body lines under them.
        let nested = OutlineTools.generate(f, rules: [OutlineTools.StyleRule(minSize: 19, maxSize: 21), OutlineTools.StyleRule(minSize: 10.5, maxSize: 11.5, level: 1)])
        XCTAssertEqual(nested.count, 4)
        XCTAssertEqual(nested[0].children.count, 1)
        XCTAssertTrue(nested[0].children[0].title.hasPrefix("Body text"))
    }

    func testBulkTools() {
        let p = { (n: Int) in PDFTarget.page(n, view: [.name("Fit")]) }
        var items = [PDFOutlineItem(title: "zeta  part", target: p(3), children: [PDFOutlineItem(title: "b child", target: p(3)), PDFOutlineItem(title: "a child", target: p(2))]),
                     PDFOutlineItem(title: "Alpha", target: p(1)),
                     PDFOutlineItem(title: "alpha", target: p(1), children: [PDFOutlineItem(title: "Inner", target: p(1))])]
        let numbered = OutlineTools.addText(items, prefix: "%[Index] ", suffix: " (p. %[Page])", trimSpaces: true)
        XCTAssertEqual(numbered[0].title, "1 zeta part (p. 4)")
        XCTAssertEqual(numbered[0].children[1].title, "1.2 a child (p. 3)")
        XCTAssertEqual(OutlineTools.changeCase(items, to: .title, keep: ["of"])[0].title, "Zeta  Part")
        XCTAssertEqual(OutlineTools.changeCase(items, to: .sentence)[0].children[0].title, "B child")
        let byTitle = OutlineTools.sort(items, by: .title)
        XCTAssertEqual(byTitle.map(\.title), ["Alpha", "alpha", "zeta  part"])
        XCTAssertEqual(byTitle[2].children.map(\.title), ["a child", "b child"])
        XCTAssertEqual(OutlineTools.sort(items, by: .page).map(\.title), ["Alpha", "alpha", "zeta  part"])
        let merged = OutlineTools.mergeDuplicates(items)
        XCTAssertEqual(merged.merged, 1)
        XCTAssertEqual(merged.items.count, 2)
        XCTAssertEqual(merged.items[1].children.map(\.title), ["Inner"])
        let rep = OutlineTools.replace(items, find: "(\\w+) child", with: "child $1", options: TextMatchOptions(regex: true))
        XCTAssertEqual(rep.count, 2)
        XCTAssertEqual(rep.items[0].children[0].title, "child b")
        XCTAssertEqual(OutlineTools.everyNthPage(pageCount: 10, every: 3).map(\.title), ["Page 1", "Page 4", "Page 7", "Page 10"])
        // Tree edits.
        OutlineTools.move(from: [1], to: [0, 0], in: &items)
        XCTAssertEqual(items[0].children.map(\.title), ["Alpha", "b child", "a child"])
        XCTAssertEqual(OutlineTools.promote([0, 0], in: &items), [1])
        XCTAssertEqual(items.map(\.title), ["zeta  part", "Alpha", "alpha"])
        XCTAssertEqual(OutlineTools.demote([1], in: &items), [0, 2])
        XCTAssertEqual(OutlineTools.count(items), 6)
        // Checks.
        let bad = [PDFOutlineItem(title: " ", target: .page(9, view: [])), PDFOutlineItem(title: "x", target: .none)]
        XCTAssertEqual(OutlineTools.validate(bad, pageCount: 3).count, 3)
        // Actions.
        let web = PDFOutlineItem(title: "site", target: .action(.dict(PDFDict([("S", .name("URI")), ("URI", .text("https://example.com"))]))))
        XCTAssertEqual(OutlineTools.removeActions([web] + items, kinds: [.web]).count, 1)
        XCTAssertEqual(OutlineTools.removeActions([web] + items, kinds: [.web], deleteBookmarks: true).items.count, items.count)
    }

    func testTextExportImportAndHTML() {
        let items = [PDFOutlineItem(title: "One", target: .page(0, view: []), children: [PDFOutlineItem(title: "One.a", target: .page(1, view: []))]),
                     PDFOutlineItem(title: "Two", target: .page(2, view: []))]
        let t = OutlineTools.exportText(items)
        XCTAssertEqual(t, "One\t1\n\tOne.a\t2\nTwo\t3\n")
        let back = OutlineTools.importText(t, pageCount: 3)
        XCTAssertEqual(back.map(\.title), ["One", "Two"])
        XCTAssertEqual(back[0].children.first?.title, "One.a")
        XCTAssertEqual(OutlineTools.page(back[0].children[0]), 1)
        XCTAssertTrue(OutlineTools.exportHTML(items, title: "Doc & <b>").contains("Doc &amp; &lt;b&gt;"))
        let toc = OutlineTools.fromContents(["Introduction ........ 1", "Methods 3", "nonsense"], pageOffset: 0, pageCount: 4)
        XCTAssertEqual(toc.map(\.title), ["Introduction", "Methods"])
        XCTAssertEqual(toc.compactMap(OutlineTools.page), [0, 2])
    }

    // MARK: find and replace in page text

    func testFindAndReplacePageText() throws {
        let f = try file(book(2))
        let hits = PageTextReplace.find(f, find: "body TEXT", replaceWith: "Main words", options: TextMatchOptions())
        XCTAssertEqual(hits.count, 2)
        XCTAssertEqual(hits[0].found, "Body text")
        XCTAssertEqual(hits[0].preview.prefix(20), "Main words for page ")
        XCTAssertEqual(hits[0].bounds.minX, 50, accuracy: 1)
        XCTAssertTrue(PageTextReplace.find(f, find: "body TEXT", options: TextMatchOptions(matchCase: true)).isEmpty)
        XCTAssertEqual(PageTextReplace.find(f, find: "page", options: TextMatchOptions(wholeWord: true)).count, 2)
        XCTAssertTrue(PageTextReplace.find(f, find: "pag", options: TextMatchOptions(wholeWord: true)).isEmpty)
        let r = try PageTextReplace.replace(f, hits: [hits[1]], producer: producer)
        XCTAssertEqual(r.replaced, 1)
        XCTAssertTrue(text(r.data, 0).contains("Body text"), "only the chosen hit")
        XCTAssertTrue(text(r.data, 1).contains("Main words for page 2"), text(r.data, 1))
        // Regular expression with groups.
        let re = PageTextReplace.find(f, find: "page (\\d)", replaceWith: "sheet #$1", options: TextMatchOptions(regex: true))
        let r2 = try PageTextReplace.replace(f, hits: re, producer: producer)
        XCTAssertTrue(text(r2.data, 0).contains("sheet #1"), text(r2.data, 0))
        // Accents.
        XCTAssertEqual(TextMatchOptions(ignoreAccents: true).replacements(in: "Café crème", find: "cafe", with: "x").count, 1)
    }

    // MARK: layers

    func testLayers() throws {
        let f = try file(book(2))
        var a = LayerTools.Settings(name: "Notes"); a.print = false
        let d1 = try LayerTools.update(f, adding: [a, LayerTools.Settings(name: "Draft")], producer: producer)
        let g = try file(d1)
        var layers = LayerTools.list(g)
        XCTAssertEqual(layers.map(\.name), ["Notes", "Draft"])
        XCTAssertEqual(layers[0].print, false)
        XCTAssertTrue(layers.allSatisfy(\.on))
        // Move the heading onto "Draft", then hide Draft and flatten: the heading goes, the body stays.
        let m = try PageObjects.read(g, page: 0)
        let heading = m.objects.first { $0.text == "Chapter 1" }!
        let d2 = try LayerTools.move(g, page: 0, objects: [heading.id], to: layers[1].id, producer: producer)
        let h = try file(d2)
        XCTAssertTrue(String(decoding: try h.pageContent(0), as: UTF8.self).contains("/OC"))
        layers = LayerTools.list(h)
        var off = LayerTools.Settings(layers[1]); off.on = false; off.name = "Draft (old)"
        let d3 = try LayerTools.update(h, changes: [layers[1].id: off], producer: producer)
        let k = try file(d3)
        XCTAssertEqual(LayerTools.list(k).map(\.name), ["Notes", "Draft (old)"])
        XCTAssertEqual(LayerTools.list(k).map(\.on), [true, false])
        let flat = try LayerTools.flatten(k, producer: producer)
        let fl = try file(flat)
        XCTAssertTrue(LayerTools.list(fl).isEmpty)
        XCTAssertFalse(text(flat).contains("Chapter 1"), text(flat))
        XCTAssertTrue(text(flat).contains("Body text"))
        XCTAssertFalse(String(decoding: try fl.pageContent(0), as: UTF8.self).contains("/OC"))
        // Delete a layer keeping its content: the heading stays and is no longer optional.
        let d4 = try LayerTools.update(h, removing: [LayerTools.list(h)[1].id], producer: producer)
        XCTAssertEqual(LayerTools.list(try file(d4)).map(\.name), ["Notes"])
        XCTAssertTrue(text(d4).contains("Chapter 1"))
        let d5 = try LayerTools.update(h, removing: [LayerTools.list(h)[1].id], removeContent: true, producer: producer)
        XCTAssertFalse(text(d5).contains("Chapter 1"))
    }

    func testImportPagesAsLayer() throws {
        let f = try file(book(3))
        let stamp = try file(StandardSamples.page("BT /F1 30 Tf 100 100 Td (OVERLAY) Tj ET", resources: "<< /Font << /F1 3 0 R >> >>", objects: [helvetica]))
        var o = LayerTools.Import(); o.pages = [0, 2]; o.opacity = 0.5; o.layer = LayerTools.Settings(name: "Stamp")
        let d = try LayerTools.importLayer(f, from: stamp, options: o, producer: producer)
        XCTAssertTrue(text(d, 0).contains("OVERLAY"))
        XCTAssertFalse(text(d, 1).contains("OVERLAY"))
        XCTAssertTrue(text(d, 2).contains("OVERLAY"))
        XCTAssertEqual(LayerTools.list(try file(d)).map(\.name), ["Stamp"])
    }

    // MARK: links and destinations

    func testLinks() throws {
        let f = try file(book(3))
        let d = try LinkTools.apply(f, add: [LinkTools.NewLink(page: 0, rect: CGRect(x: 50, y: 335, width: 100, height: 25), action: .page(2, zoom: .fitPage, top: nil)),
                                             LinkTools.NewLink(page: 1, rect: CGRect(x: 10, y: 10, width: 50, height: 20), action: .web("https://example.org"))], producer: producer)
        let g = try file(d)
        let links = LinkTools.list(g)
        XCTAssertEqual(links.count, 2)
        XCTAssertEqual(links[0].action, .page(2, zoom: .fitPage, top: nil))
        XCTAssertEqual(links[1].action, .web("https://example.org"))
        let kit = PDFDocument(data: d)!
        XCTAssertEqual(kit.page(at: 0)?.annotations.first?.destination?.page.map { kit.index(for: $0) }, 2)
        // Change and delete.
        var ch = links[0]; ch.action = .web("https://example.net"); ch.look.visible = true
        let d2 = try LinkTools.apply(g, change: [ch], delete: [links[1]], producer: producer)
        let after = LinkTools.list(try file(d2))
        XCTAssertEqual(after.count, 1)
        XCTAssertEqual(after[0].action, .web("https://example.net"))
        XCTAssertTrue(after[0].look.visible)
        XCTAssertNil(LinkTools.webAddress("file:///etc/passwd"))
        XCTAssertEqual(LinkTools.webAddress("www.example.com"), "https://www.example.com")
        XCTAssertEqual(LinkTools.webAddress("me@example.com"), "mailto:me@example.com")
        XCTAssertTrue(LinkTools.csv(after).contains("web,\"https://example.net\""))
    }

    func testBulkLinks() throws {
        let f = try file(book(3))
        let r = try LinkTools.linkWebAddresses(f, producer: producer)
        XCTAssertEqual(r.count, 3)
        let g = try file(r.data)
        XCTAssertEqual(LinkTools.list(g).first?.action, .web("https://www.example.com"))
        XCTAssertEqual(try LinkTools.linkWebAddresses(g, producer: producer).count, 0, "already linked")
        XCTAssertEqual(try LinkTools.removeWebLinks(g, producer: producer).count, 3)
        let ph = try LinkTools.linkPhrase(f, phrase: "chapter", options: TextMatchOptions(), action: .page(0, zoom: .inherit, top: nil), producer: producer)
        XCTAssertEqual(ph.count, 3)
        // Page numbers on a contents page.
        let toc = StandardSamples.page("BT /F1 12 Tf 50 300 Td (Introduction 2) Tj 0 -20 Td (Methods 3) Tj ET", resources: "<< /Font << /F1 3 0 R >> >>", objects: [helvetica])
        let joined = try PageTools.merge([PageInput(file: try file(toc), name: "a"), PageInput(file: f, name: "b")], producer: producer)
        let pn = try LinkTools.linkPageNumbers(try file(joined), page: 0, area: nil, producer: producer)
        XCTAssertEqual(pn.count, 2)
        XCTAssertEqual(LinkTools.list(try file(pn.data)).map(\.action), [.page(1, zoom: .inherit, top: nil), .page(2, zoom: .inherit, top: nil)])
    }

    func testNamedDestinationsSurviveEditsAndCanBeSet() throws {
        let f = try file(book(3))
        let d = try LinkTools.setDestinations(f, [LinkTools.Destination(name: "intro", page: 1, view: [.name("Fit")])], producer: producer)
        XCTAssertEqual(LinkTools.destinations(try file(d)).map(\.name), ["intro"])
        // Any other whole-document edit keeps them.
        let e = try OutlineTools.write(try file(d), outline: [PDFOutlineItem(title: "x", target: .page(0, view: []))], producer: producer)
        XCTAssertEqual(LinkTools.destinations(try file(e)).first?.page, 1)
        let (outline, dests) = LinkTools.bookmarksToDestinations([PDFOutlineItem(title: "Start", target: .page(2, view: [.name("Fit")]))], existing: LinkTools.destinations(try file(e)))
        XCTAssertEqual(dests.map(\.name), ["intro", "Start"])
        let w = try OutlineTools.write(try file(e), outline: outline, destinations: dests, producer: producer)
        let back = try file(w)
        XCTAssertEqual(LinkTools.destinations(back).count, 2)
        let wk = PDFDocument(data: w)!
        let first = wk.outlineRoot?.child(at: 0)
        let dest = first?.destination ?? (first?.action as? PDFActionGoTo)?.destination
        XCTAssertEqual(dest?.page.map { wk.index(for: $0) }, 2, "the bookmark goes through the name")
        XCTAssertEqual(back.outline.first.flatMap(OutlineTools.page), 2)
        let none = try LinkTools.setDestinations(back, [], producer: producer)
        XCTAssertTrue(LinkTools.destinations(try file(none)).isEmpty)
    }

    // MARK: attachments and portfolios

    func testAttachments() throws {
        let f = try file(book(1))
        let d = try AttachmentTools.apply(f, add: [PDFComposer.NewAttachment(name: "notes.txt", data: Data("hello".utf8), description: "Notes"),
                                                   PDFComposer.NewAttachment(name: "run.sh", data: Data("echo".utf8))], producer: producer)
        var items = AttachmentTools.list(try file(d), withData: true)
        XCTAssertEqual(items.map(\.name), ["notes.txt", "run.sh"])
        XCTAssertEqual(items[0].data, Data("hello".utf8))
        XCTAssertEqual(items[0].description, "Notes")
        XCTAssertEqual(items[0].size, 5)
        XCTAssertFalse(items[1].mayOpen)
        let d2 = try AttachmentTools.apply(try file(d), remove: ["run.sh"], descriptions: ["notes.txt": "Changed"], producer: producer)
        items = AttachmentTools.list(try file(d2))
        XCTAssertEqual(items.map(\.name), ["notes.txt"])
        XCTAssertEqual(items[0].description, "Changed")
    }

    func testPortfolio() throws {
        let p = try AttachmentTools.portfolio(files: [("one.pdf", book(2)), ("two.pdf", book(1)), ("readme.txt", Data("x".utf8))], producer: producer)
        let f = try file(p)
        XCTAssertTrue(AttachmentTools.isPortfolio(f))
        XCTAssertEqual(AttachmentTools.list(f).count, 3)
        XCTAssertTrue(text(p).contains("one.pdf"))
        let flat = try AttachmentTools.flatten(f, producer: producer)
        XCTAssertEqual(try file(flat.data).pageCount, 3)
        XCTAssertEqual(flat.leftOut, ["readme.txt"])
        XCTAssertEqual(try file(flat.data).outline.map(\.title), ["one", "two"])
    }
}
