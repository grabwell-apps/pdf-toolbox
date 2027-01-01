import XCTest
@testable import PDFToolboxCore

final class SequenceDiffTests: XCTestCase {
    func words(_ s: String) -> [String] { s.split(separator: " ").map(String.init) }

    /// Applying the edits to the old sequence must give the new one, and equal parts must really be equal.
    func check(_ a: [String], _ b: [String], file: StaticString = #filePath, line: UInt = #line) -> [SequenceDiff.Edit] {
        let e = SequenceDiff.edits(a, b)
        var rebuilt: [String] = []
        var oi = 0, ni = 0
        for x in e {
            XCTAssertEqual(x.old.lowerBound, oi, file: file, line: line); XCTAssertEqual(x.new.lowerBound, ni, file: file, line: line)
            switch x.kind {
            case .equal: XCTAssertEqual(Array(a[x.old]), Array(b[x.new]), file: file, line: line); rebuilt += a[x.old]
            case .delete: break
            case .insert, .replace: rebuilt += b[x.new]
            }
            oi = x.old.upperBound; ni = x.new.upperBound
        }
        XCTAssertEqual(oi, a.count, file: file, line: line); XCTAssertEqual(ni, b.count, file: file, line: line)
        XCTAssertEqual(rebuilt, b, file: file, line: line)
        return e
    }

    func testSimpleChanges() {
        let e = check(words("the quick brown fox jumps"), words("the slow brown fox leaps high"))
        XCTAssertEqual(e.map(\.kind), [.equal, .replace, .equal, .replace])
        XCTAssertEqual(check(words("a b c"), words("a b c")).map(\.kind), [.equal])
        XCTAssertEqual(check([], words("a b")).map(\.kind), [.insert])
        XCTAssertEqual(check(words("a b"), []).map(\.kind), [.delete])
        XCTAssertEqual(check(words("a b c d"), words("a d")).map(\.kind), [.equal, .delete, .equal])
    }

    func testRepeatedWordsAndMoves() {
        _ = check(words("the the the cat the the"), words("the the dog the the the"))
        _ = check(words("one two three four five six"), words("four five six one two three"))
        let a = (0..<3000).map { "w\($0 % 50)" }
        var b = a; b.insert("NEW", at: 1500); b.remove(at: 10)
        let e = check(a, b)
        XCTAssertLessThanOrEqual(e.filter { $0.kind != .equal }.count, 4)
    }

    func testLongDocumentsStayFast() {
        let a = (0..<40000).map { "word\($0)" }
        var b = a; b[20000] = "changed"; b.insert("added", at: 30000)
        let t = Date()
        let e = check(a, b)
        XCTAssertEqual(e.filter { $0.kind != .equal }.count, 2)
        XCTAssertLessThan(Date().timeIntervalSince(t), 5)
    }

    func testSmallDistance() {
        XCTAssertEqual(SequenceDiff.smallDistance("colour", "color"), 1)
        XCTAssertEqual(SequenceDiff.smallDistance("cat", "cut"), 1)
        XCTAssertEqual(SequenceDiff.smallDistance("cat", "dog"), 2)
        XCTAssertEqual(SequenceDiff.smallDistance("", "a"), 1)
    }
}
