import XCTest
import PDFKit
@testable import PDFToolboxCore

final class RedactSearchTests: XCTestCase {
    func found(_ text: String, _ q: RedactSearch.Query) throws -> [String] {
        try RedactSearch.ranges(in: text, query: q).map { (text as NSString).substring(with: $0.0) }
    }

    func testTermsCaseWholeWordsAndPhrases() throws {
        var q = RedactSearch.Query(); q.terms = ["smith", "John  Smith"]
        let t = "John\nSmith met Smithers and smith."
        XCTAssertEqual(try found(t, q), ["John\nSmith", "Smith", "smith"])
        q.wholeWords = true; q.terms = ["smith"]
        XCTAssertEqual(try found(t, q), ["Smith", "smith"])
        q.matchCase = true
        XCTAssertEqual(try found(t, q), ["smith"])
        q = RedactSearch.Query(); q.terms = ["mith"]; q.wholeWordAroundHit = true
        XCTAssertEqual(try found("Mr Smithers", q), ["Smithers"])
    }

    func testRegexAndErrors() throws {
        var q = RedactSearch.Query(); q.regex = true; q.terms = [#"\d{4}-\d{2}-\d{2}"#]
        XCTAssertEqual(try found("on 2026-12-31 and 2027-01-01", q), ["2026-12-31", "2027-01-01"])
        q.terms = ["(unclosed"]
        XCTAssertThrowsError(try found("x", q))
        q.regex = false
        XCTAssertEqual(try found("a (unclosed b", q), ["(unclosed"], "plain terms are taken literally")
        q.terms = [String(repeating: "a", count: 5000)]
        XCTAssertThrowsError(try found("x", q))
    }

    func testPatterns() throws {
        func p(_ pat: RedactSearch.Pattern, _ text: String) -> [String] {
            pat.matches(in: text).map { (text as NSString).substring(with: $0) }
        }
        XCTAssertEqual(p(.phoneUS, "call (555) 123-4567 or 1-555-123-4567, ext 123-4567; id 5551234567"), ["(555) 123-4567", "1-555-123-4567", "123-4567"])
        XCTAssertEqual(p(.creditCard, "4111 1111 1111 1111 / 4111 1111 1111 1112 / 378282246310005"), ["4111 1111 1111 1111", "378282246310005"])
        XCTAssertEqual(Set(p(.usSSN, "123-45-6789 123 45 6789 000-12-3456")), ["123-45-6789", "123 45 6789"])
        XCTAssertEqual(p(.email, "Mail a.b@example.co.uk."), ["a.b@example.co.uk"])
        XCTAssertEqual(p(.dateEN, "On 12/31/2026, 31 December 2026 and Dec 31st, 2026"), ["12/31/2026", "31 December 2026", "Dec 31st, 2026"])
        XCTAssertEqual(p(.dateDE, "am 31.12.2026 bzw. 31. Dezember 2026"), ["31.12.2026", "31. Dezember 2026"])
        XCTAssertEqual(p(.dateFR, "le 1er janvier 2027"), ["1er janvier 2027"])
        XCTAssertEqual(p(.usRouting, "routing 021000021 or 021000022"), ["021000021"])
        XCTAssertEqual(p(.accountNumber, "Account No. 12345678 and Acct#: 987654321"), ["12345678", "987654321"])
        XCTAssertEqual(p(.phoneFR, "tél. 01 23 45 67 89 ou +33 1 23 45 67 89"), ["01 23 45 67 89", "+33 1 23 45 67 89"])
        XCTAssertEqual(p(.frSIRET, "SIRET 732 829 320 00074"), ["732 829 320 00074"])
        XCTAssertEqual(p(.dePension, "RV-Nr. 12 150385 M 123"), ["12 150385 M 123"])
        XCTAssertEqual(p(.phoneUK, "ring 020 7946 0018"), ["020 7946 0018"])
        XCTAssertEqual(p(.caSIN, "SIN 046 454 286 or 046 454 287"), ["046 454 286"])
        XCTAssertEqual(p(.dateJP, "2026年12月31日と令和8年1月5日"), ["2026年12月31日", "令和8年1月5日"])
        XCTAssertEqual(p(.phoneJP, "電話 03-1234-5678"), ["03-1234-5678"])
        let people = p(.personNames, "Yesterday Margaret Thatcher met Barack Obama in London.")
        XCTAssertTrue(people.contains("Barack Obama"), "people: \(people)")
        let places = p(.places, "Last year she moved from Paris to Berlin, and then to New York City.")
        XCTAssertFalse(places.isEmpty, "the system tagger finds places: \(places)")
        for loc in RedactSearch.Locale.allCases { XCTAssertGreaterThanOrEqual(loc.patterns.count, 5, "\(loc)") }
    }

    func testOverlappingHitsMerge() throws {
        var q = RedactSearch.Query(); q.terms = ["John Smith", "Smith Jr"]
        XCTAssertEqual(try found("Dr John Smith Jr here", q), ["John Smith Jr"])
    }

    func testHitsOnAPageBecomeMarksThatRemoveTheText() throws {
        let d = StandardSamples.page("BT /F1 14 Tf 40 300 Td (Ring 555-123-4567 now) Tj ET BT /F1 14 Tf 40 200 Td (Mail jo@example.org) Tj ET",
                                     resources: "<< /Font << /F1 3 0 R >> >>", objects: ["<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>"])
        var q = RedactSearch.Query(); q.patterns = [.phoneUS, .email]
        let hits = try RedactSearch.find(PDFDocument(data: d)!, query: q)
        XCTAssertEqual(hits.map(\.text), ["555-123-4567", "jo@example.org"])
        XCTAssertTrue(hits[0].context.contains("Ring"))
        let r = try Redactor.apply(try PDFFile(data: d), marks: RedactSearch.marks(hits, look: RedactionLook()), producer: "T")
        let t = PDFDocument(data: r.data)!.page(at: 0)!.string!
        XCTAssertFalse(t.contains("555") || t.contains("example"), t)
        XCTAssertTrue(t.contains("Ring") && t.contains("now") && t.contains("Mail"), t)
    }

    func testCodeSets() {
        XCTAssertEqual(RedactionCodeSet.builtIn.map(\.codes.count), [16, 11])
    }
}
