import XCTest
import AppKit
@testable import PDFToolboxCore

/// A stand-in Mac: chosen apps "installed", scripts and programs answered from the test, files written as the app would.
final class FakeOfficeHost: OfficeHost {
    var installed: Set<String> = []
    var scriptErrors: [String: Int] = [:]     // bundle id → AppleScript error number
    var scripts: [String] = []
    var processes: [[String]] = []
    let pdf = ConvertSamples.page { ctx in ConvertSamples.text(ctx, "Converted", x: 50, y: 700) }

    func installedApp(_ bundleID: String) -> URL? { installed.contains(bundleID) ? URL(fileURLWithPath: "/Applications/\(bundleID).app") : nil }
    func runAppleScript(_ source: String) -> (errorNumber: Int, message: String) {
        scripts.append(source)
        for (id, n) in scriptErrors where source.contains("\"\(id)\"") { return (n, "refused") }
        // The output path is the second quoted path in the script.
        let paths = source.components(separatedBy: "\"").enumerated().filter { $0.offset % 2 == 1 && $0.element.hasPrefix("/") }.map(\.element)
        if let out = paths.last { try? pdf.write(to: URL(fileURLWithPath: out)) }
        return (0, "")
    }
    func runProcess(_ program: URL, _ arguments: [String], timeout: TimeInterval) -> (status: Int32, output: String) {
        processes.append(arguments)
        guard let i = arguments.firstIndex(of: "--outdir"), let input = arguments.last else { return (1, "bad") }
        let out = URL(fileURLWithPath: arguments[i + 1]).appendingPathComponent((input as NSString).lastPathComponent).deletingPathExtension().appendingPathExtension("pdf")
        try? pdf.write(to: out)
        return (0, "convert \(input) -> \(out.path)")
    }
}

final class OfficeConvertTests: XCTestCase {
    var work: URL!
    override func setUpWithError() throws {
        work = FileManager.default.temporaryDirectory.appendingPathComponent("office-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: work) }

    func input(_ name: String) throws -> URL {
        let u = work.appendingPathComponent(name)
        try Data("fake".utf8).write(to: u)
        return u
    }

    func testRouteOrder() {
        let h = FakeOfficeHost()
        h.installed = ["com.microsoft.Word", "com.apple.iWork.Pages", "org.libreoffice.script"]
        XCTAssertEqual(OfficeConvert.routes(forExtension: "DOCX", host: h), [.word, .pages, .libreOffice])
        XCTAssertEqual(OfficeConvert.routes(forExtension: "odp", host: h), [.libreOffice])
        XCTAssertEqual(OfficeConvert.routes(forExtension: "key", host: h), [.libreOffice])
        XCTAssertTrue(OfficeConvert.supportedExtensions.contains("numbers"))
    }

    func testScriptQuotesPaths() throws {
        let s = try XCTUnwrap(OfficeConvert.script(.pages, input: "/tmp/a \"b\".pages", output: "/tmp/out.pdf"))
        XCTAssertTrue(s.contains(#"POSIX file "/tmp/a \"b\".pages""#))
        XCTAssertTrue(s.contains("export theDoc"))
        XCTAssertTrue(s.contains("if not wasRunning"))
        XCTAssertNil(OfficeConvert.script(.libreOffice, input: "a", output: "b"))
    }

    func testFirstAppConverts() throws {
        let h = FakeOfficeHost(); h.installed = ["com.microsoft.Word", "com.apple.iWork.Pages"]
        let r = try OfficeConvert.convert(try input("Letter.docx"), host: h, workFolder: work).get()
        XCTAssertEqual(r.route, .word)
        XCTAssertTrue(r.skipped.isEmpty)
        XCTAssertTrue(r.data.starts(with: Data("%PDF".utf8)))
        XCTAssertEqual(h.scripts.count, 1)
    }

    func testFailureMovesOnButPermissionStops() throws {
        let h = FakeOfficeHost(); h.installed = ["com.microsoft.Word", "com.apple.iWork.Pages"]
        h.scriptErrors = ["com.microsoft.Word": -2700]
        let r = try OfficeConvert.convert(try input("Letter.docx"), host: h, workFolder: work).get()
        XCTAssertEqual(r.route, .pages)
        XCTAssertEqual(r.skipped.map(\.0), [.word])

        let h2 = FakeOfficeHost(); h2.installed = ["com.microsoft.Word", "com.apple.iWork.Pages"]
        h2.scriptErrors = ["com.microsoft.Word": -1743]
        switch OfficeConvert.convert(try input("Letter.docx"), host: h2, workFolder: work) {
        case .success: XCTFail("should stop at the permission")
        case .failure(let f):
            XCTAssertEqual(f, .automationDenied(.word))
            XCTAssertTrue(f.description.contains("Automation"))
        }
        XCTAssertEqual(h2.scripts.count, 1)
    }

    func testLibreOfficeHeadless() throws {
        let h = FakeOfficeHost(); h.installed = ["org.libreoffice.script"]
        let r = try OfficeConvert.convert(try input("Sheet.ods"), host: h, workFolder: work).get()
        XCTAssertEqual(r.route, .libreOffice)
        let args = try XCTUnwrap(h.processes.first)
        XCTAssertTrue(args.contains("--headless"))
        XCTAssertTrue(args.first?.hasPrefix("-env:UserInstallation=file://") == true)
        // Work files are cleaned up.
        let left = try FileManager.default.contentsOfDirectory(atPath: work.path).filter { $0 != "Sheet.ods" }
        XCTAssertTrue(left.isEmpty, "\(left)")
    }

    func testNoAppAndFallbacks() throws {
        let h = FakeOfficeHost()
        switch OfficeConvert.convert(try input("Deck.pptx"), host: h, workFolder: work) {
        case .success: XCTFail()
        case .failure(let f): XCTAssertEqual(f, .noApp("pptx"))
        }
        // Without any app, Word files still convert through macOS's own reader.
        let attr = NSAttributedString(string: "Hello from Word")
        let docx = try attr.data(from: NSRange(location: 0, length: attr.length), documentAttributes: [.documentType: NSAttributedString.DocumentType.officeOpenXML])
        var o = PDFCreate.ConvertOptions(); o.officeHost = h; o.workFolder = work
        let made = try PDFCreate.convert(name: "Note.docx", data: docx, options: o)
        XCTAssertEqual(made.first?.name, "Note.pdf")
        XCTAssertThrowsError(try PDFCreate.convert(name: "Book.xlsx", data: Data("x".utf8), options: o))
    }
}
