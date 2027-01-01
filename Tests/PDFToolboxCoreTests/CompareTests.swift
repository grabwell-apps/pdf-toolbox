import XCTest
import PDFKit
@testable import PDFToolboxCore

final class CompareTests: XCTestCase {
    /// A PDF whose pages hold these lines of text (Helvetica 14), optionally with a grey box on a page.
    func pdf(_ pages: [[String]], box: (page: Int, rect: CGRect)? = nil, font: String = "Helvetica", size: CGFloat = 14,
             colour: CGColor = CGColor(gray: 0, alpha: 1), title: String = "Sample", top: CGFloat = 430, gap: CGFloat = 30) -> Data {
        let data = NSMutableData()
        var media = CGRect(x: 0, y: 0, width: 400, height: 500)
        let ctx = CGContext(consumer: CGDataConsumer(data: data)!, mediaBox: &media, [kCGPDFContextTitle: title] as CFDictionary)!
        for (i, lines) in pages.enumerated() {
            ctx.beginPDFPage(nil)
            for (n, line) in lines.enumerated() {
                let s = NSAttributedString(string: line, attributes: [.font: CTFontCreateWithName(font as CFString, size, nil), .foregroundColor: colour])
                ctx.textPosition = CGPoint(x: 40, y: top - CGFloat(n) * gap)
                CTLineDraw(CTLineCreateWithAttributedString(s), ctx)
            }
            if let b = box, b.page == i { ctx.setFillColor(gray: 0.3, alpha: 1); ctx.fill(b.rect) }
            ctx.endPDFPage()
        }
        ctx.closePDF()
        return data as Data
    }

    func run(_ a: Data, _ b: Data, _ o: DocumentCompare.Options = .init()) throws -> DocumentCompare.Result {
        DocumentCompare.compare(old: PDFDocument(data: a)!, new: PDFDocument(data: b)!, oldFile: try PDFFile(data: a), newFile: try PDFFile(data: b), options: o)
    }

    func testWordsAddedRemovedReplaced() throws {
        let a = pdf([["The quick brown fox jumps over the dog.", "A second line stays the same."]])
        let b = pdf([["The slow brown fox jumps over the lazy dog.", "A second line stays the same."]])
        let r = try run(a, b)
        XCTAssertEqual(r.changes.map(\.kind), [.replaced, .inserted], "\(r.changes.map(\.summary))")
        XCTAssertEqual(r.changes.first?.oldText, "quick"); XCTAssertEqual(r.changes.first?.newText, "slow")
        XCTAssertEqual(r.changes.last?.newText, "lazy")
        XCTAssertFalse(r.changes[0].oldRects[0]?.isEmpty ?? true, "the change has a place on the old page")
        XCTAssertTrue(r.documentDifferences.isEmpty, "\(r.documentDifferences)")
        XCTAssertTrue(try run(a, a).isEmpty, "a document compared with itself has no differences")
        XCTAssertFalse(try run(a, b).noResemblance)
        XCTAssertTrue(try run(a, pdf([["Zebra xylophone quartz"]])).noResemblance)
    }

    func testOptionsPunctuationSpellingCase() throws {
        let a = pdf([["Hello, world and colour or Test"]]), b = pdf([["Hello world and color or test"]])
        XCTAssertEqual(try run(a, b).changes.count, 3)
        var o = DocumentCompare.Options(); o.punctuation = false; o.spelling = false; o.ignoreCase = true
        let r = try run(a, b, o); XCTAssertTrue(r.changes.isEmpty, "\(r.changes.map(\.summary))")
    }

    func testWholePagesInsertedAndDeleted() throws {
        let a = pdf([["First page alpha words here"], ["Middle page that will be removed entirely"], ["Last page omega words"]])
        let b = pdf([["First page alpha words here"], ["Last page omega words"], ["A brand new closing page appears"]])
        let r = try run(a, b)
        XCTAssertEqual(r.count(.pageDeleted), 1); XCTAssertEqual(r.count(.pageInserted), 1)
        XCTAssertEqual(r.changes.first { $0.kind == .pageDeleted }?.oldPage, 1)
        XCTAssertEqual(r.changes.first { $0.kind == .pageInserted }?.newPage, 2)
        XCTAssertEqual(r.count(.deleted) + r.count(.inserted) + r.count(.replaced), 0, "page words aren't listed one by one")
        XCTAssertTrue(r.pagePairs.contains { $0.old == 2 && $0.new == 1 }, "pages that moved are paired")
        XCTAssertTrue(r.documentDifferences.isEmpty)
    }

    func testHeadersAndFootersCanBeIgnored() throws {
        let a = pdf([["Report draft 1", "Body text that matters", "Page 1 of 9"]], top: 478, gap: 230)
        let b = pdf([["Report draft 2", "Body text that matters", "Page 1 of 10"]], top: 478, gap: 230)
        XCTAssertEqual(try run(a, b).changes.count, 2)
        var o = DocumentCompare.Options(); o.ignoreHeadersFooters = true
        let rr = try run(a, b, o); XCTAssertEqual(rr.changes.count, 0, "\(rr.changes.map { "\($0.summary) \($0.newRects)" })")
    }

    func testStyleChangesWhenAsked() throws {
        let a = pdf([["Same words in a line"]]), b = pdf([["Same words in a line"]], size: 18)
        XCTAssertTrue(try run(a, b).changes.isEmpty)
        var o = DocumentCompare.Options(); o.styles = true
        let r = try run(a, b, o)
        XCTAssertEqual(r.count(.style), 1, "\(r.changes.map(\.summary))")
        XCTAssertTrue(r.changes.first?.detail.contains("14.0 → 18.0") == true)
    }

    func testDocumentDifferences() throws {
        let a = pdf([["Text"]], title: "Version A"), b = pdf([["Text"], ["More"]], title: "Version B")
        let r = try run(a, b)
        XCTAssertTrue(r.documentDifferences.contains { $0.field == L("Pages") && $0.old == "1" && $0.new == "2" })
        XCTAssertTrue(r.documentDifferences.contains { $0.field == L("Title") && $0.new == "Version B" })
    }

    func testVisualCompareFindsTheChangedArea() throws {
        let a = pdf([["Same text"]]), b = pdf([["Same text"]], box: (0, CGRect(x: 200, y: 100, width: 80, height: 40)))
        let res = VisualCompare.compare(old: PageRender.document(a)!, new: PageRender.document(b)!, pairs: [(0, 0)])
        XCTAssertEqual(res.count, 1)
        XCTAssertGreaterThan(res[0].changed, 0)
        XCTAssertEqual(res[0].rects.count, 1)
        let r = res[0].rects[0]
        XCTAssertTrue(r.insetBy(dx: -10, dy: -10).contains(CGRect(x: 200, y: 100, width: 80, height: 40)) && r.width < 110, "\(r)")
        XCTAssertEqual(VisualCompare.compare(old: PageRender.document(a)!, new: PageRender.document(a)!, pairs: [(0, 0)]).first?.rects.count, 0)
        XCTAssertNotNil(VisualCompare.overlay(old: PageRender.document(a)!, new: PageRender.document(b)!, oldPage: 0, newPage: 0))
    }

    func testReports() throws {
        let a = pdf([["The quick brown fox"]]), b = pdf([["The slow brown fox"]])
        let r = try run(a, b)
        let (oa, na) = try CompareReport.annotated(old: try PDFFile(data: a), new: try PDFFile(data: b), result: r, author: "T", producer: "T")
        let marksOld = AnnotationReader.read(try PDFFile(data: oa)), marksNew = AnnotationReader.read(try PDFFile(data: na))
        XCTAssertEqual(marksOld.count, 2); XCTAssertEqual(marksNew.count, 2, "a mark and the page's note")
        XCTAssertTrue(marksNew.contains { $0.contents.contains("slow") })
        XCTAssertTrue(marksNew.contains { $0.kind == .note && $0.contents.contains(String(format: L("Content changed in %d places."), 1)) })
        XCTAssertEqual(r.wordsMatched, 3); XCTAssertEqual(r.wordsAdded, 1); XCTAssertEqual(r.wordsDeleted, 1)
        XCTAssertTrue(CompareReport.isComparisonResult(try PDFFile(data: na)))
        XCTAssertFalse(CompareReport.isComparisonResult(try PDFFile(data: b)))
        let rep = CompareReport.sideBySide(old: PDFDocument(data: a)!, new: PDFDocument(data: b)!, result: r, oldName: "a.pdf", newName: "b.pdf")
        let doc = PDFDocument(data: rep)!
        XCTAssertEqual(doc.pageCount, 2, "a summary page and one page pair")
        XCTAssertTrue(CompareReport.isComparisonResult(try PDFFile(data: rep)))
        XCTAssertTrue(doc.page(at: 0)!.string!.contains("Replaced: 1"))
        XCTAssertTrue(CompareReport.summaryLines(try run(a, a), oldName: "a", newName: "a").contains(L("No differences were found.")))
    }

    func testLookAlikeCharactersMatchUnlessExact() throws {
        let a = pdf([["\u{201C}Quoted\u{201D} text \u{2013} co\u{00AD}operate and \u{FB01}nal"]])
        let b = pdf([["\"Quoted\" text - cooperate and final"]])
        let r = try run(a, b); XCTAssertTrue(r.changes.isEmpty, "\(r.changes.map(\.summary))")
        var o = DocumentCompare.Options(); o.exactCharacters = true
        XCTAssertFalse(try run(a, b, o).changes.isEmpty)
    }

    func testSavedRevisionsAndRememberedPairs() throws {
        let a = pdf([["The quick brown fox"]])
        XCTAssertEqual(DocumentRevisions.list(Array(a)).count, 1)
        var note = Annotation(kind: .note, page: 0, rect: CGRect(x: 20, y: 20, width: 20, height: 20)); note.contents = "Later"
        let b = try AnnotationWriter.apply(.init(upserts: [note]), to: try PDFFile(data: a), producer: "T")
        let revs = DocumentRevisions.list(Array(b))
        XCTAssertEqual(revs.map { $0.number }, [1, 2])
        let first = DocumentRevisions.data(Array(b), revs[0])
        XCTAssertEqual(AnnotationReader.read(try PDFFile(data: first)).count, 0, "the first version has no note yet")
        XCTAssertEqual(AnnotationReader.read(try PDFFile(data: DocumentRevisions.data(Array(b), revs[1]))).count, 1)
        // Compared, the two versions differ by one comment.
        let r = try run(first, b)
        XCTAssertEqual(r.changes.map { $0.kind }, [DocumentCompare.Kind.comment])

        var s = CompareSettings()
        for i in 0..<12 { s.remember(old: "/a\(i).pdf", new: "/b.pdf") }
        s.remember(old: "/a3.pdf", new: "/b.pdf")
        XCTAssertEqual(s.recentPairs.count, 10); XCTAssertEqual(s.recentPairs.first?.old, "/a3.pdf"); XCTAssertEqual(s.lastOld, "/a3.pdf")
        XCTAssertEqual(s.recentPairs.filter { $0.old == "/a3.pdf" }.count, 1)
        let back = try JSONDecoder().decode(CompareSettings.self, from: Data(#"{"mode":"visual","layout":"nonsense"}"#.utf8))
        XCTAssertEqual(back.mode, .visual); XCTAssertEqual(back.layout, .sideBySide, "an unknown value keeps the default")
    }

    /// Opt-in: each listed PDF compared with itself (no changes) and with a copy missing its second page (that page deleted).
    func testRealFilesCompare() throws {
        guard let listPath = ProcessInfo.processInfo.environment["GPDF_REAL_FILES"] else { throw XCTSkip("set GPDF_REAL_FILES") }
        let list = try String(contentsOfFile: listPath, encoding: .utf8).split(separator: "\n").map(String.init).prefix(200)
        var ok = 0, skipped = 0, problems: [String] = [], slowest = (0.0, ""), words = 0
        for path in list {
            autoreleasepool {
                guard let data = FileManager.default.contents(atPath: path), let a = PDFDocument(data: data), !a.isLocked,
                      a.pageCount >= 3, a.pageCount <= 300, (a.page(at: 1)?.string?.count ?? 0) > 200,
                      let f = try? PDFFile(data: data) else { skipped += 1; return }
                let t0 = Date()
                let same = DocumentCompare.compare(old: a, new: a, oldFile: f, newFile: f, options: .init())
                guard let bd = try? PageTools.extract(PageInput(file: f, name: "t", pages: (0..<a.pageCount).filter { $0 != 1 }), producer: "T"),
                      let bf = try? PDFFile(data: bd), let b2 = PDFDocument(data: bd) else { skipped += 1; return }
                let cut = DocumentCompare.compare(old: a, new: b2, oldFile: f, newFile: bf, options: .init())
                let dt = Date().timeIntervalSince(t0)
                if dt > slowest.0 { slowest = (dt, "\((path as NSString).lastPathComponent) \(a.pageCount)p") }
                words += DocumentCompare.words(a, options: .init()).count
                let others = cut.changes.filter { $0.kind != .pageDeleted }.count
                if !same.changes.isEmpty { problems.append("\(path): \(same.changes.count) changes against itself") }
                else if cut.count(.pageDeleted) < 1 || others > 3 {
                    problems.append("\(path): deleted \(cut.count(.pageDeleted)), other \(others): \(cut.changes.prefix(3).map(\.summary))")
                } else { ok += 1 }
            }
        }
        print("real compare: ok \(ok), skipped \(skipped), problems \(problems.count); slowest \(String(format: "%.1f", slowest.0)) s (\(slowest.1)); words \(words)")
        problems.prefix(15).forEach { print("  " + $0) }
    }
}
