import XCTest
import PDFKit
@testable import PDFToolboxCore

/// Printing to our app (M19): the print menu entry, the inbox, names from templates, control codes, saving with
/// each clash choice, joining jobs, and preparing a job (control page, properties, automation).
final class PrintJobsTests: XCTestCase {
    var dir: URL!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("printjobs-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: dir) }

    func pdf(_ pages: [String]) -> Data {
        let data = NSMutableData()
        var media = CGRect(x: 0, y: 0, width: 400, height: 500)
        let ctx = CGContext(consumer: CGDataConsumer(data: data)!, mediaBox: &media, nil)!
        for text in pages {
            ctx.beginPDFPage(nil)
            for (n, line) in text.components(separatedBy: "\n").enumerated() {
                let s = NSAttributedString(string: line, attributes: [.font: CTFontCreateWithName("Helvetica" as CFString, 7, nil)])
                ctx.textPosition = CGPoint(x: 10, y: 400 - CGFloat(n) * 20)
                CTLineDraw(CTLineCreateWithAttributedString(s), ctx)
            }
            ctx.endPDFPage()
        }
        ctx.closePDF()
        return data as Data
    }

    func job(_ pages: [String], title: String = "Report", app: String = "Pages") throws -> PrintJob {
        let u = dir.appendingPathComponent(UUID().uuidString + ".pdf")
        try pdf(pages).write(to: u)
        return PrintJob(file: u, title: title, app: app, date: Date(timeIntervalSince1970: 1_800_000_000), pages: pages.count, name: title)
    }

    func testDocumentNamesLoseAppNamesAndExtensions() {
        XCTAssertEqual(PrintJobs.documentName("Microsoft Word - Report.docx", app: "Microsoft Word"), "Report")
        XCTAssertEqual(PrintJobs.documentName("Notes.txt - TextEdit", app: "TextEdit"), "Notes")
        XCTAssertEqual(PrintJobs.documentName("Budget 2027", app: ""), "Budget 2027")
        XCTAssertEqual(PrintJobs.documentName("  ", app: ""), L("Printed document"))
    }

    func testNameTemplateFields() throws {
        var j = try job(["a", "b"])
        j.title = "Report"
        let n = PrintNaming.expand("{title} {app} {date:yyyy} {pages}p {n:3} {user} {env:GPDF_T}", job: j, counter: 7, computer: "Mac", user: "sam", environment: ["GPDF_T": "x"])
        XCTAssertEqual(n, "Report Pages 2027 2p 007 sam x")
        XCTAssertEqual(PrintNaming.expand("{title}/{computer}", job: j, counter: 1, computer: "Mac"), "Report-Mac", "slashes can't be in a name")
        XCTAssertEqual(PrintNaming.badCharacters("a:b/{date:HH:mm}"), "/:", "only the fixed text is checked, not formats in fields")
        XCTAssertEqual(PrintNaming.expand("{unknown}", job: j, counter: 1), "{unknown}")
    }

    func testControlCodes() {
        let c = ControlCodes.find("Dear @@filename: Invoice 42@@ and @@Folder:~/Bills@@ @@command:rm -rf /@@ @@title:Q1@@")
        XCTAssertEqual(c["filename"], "Invoice 42")
        XCTAssertEqual(c["folder"], "~/Bills")
        XCTAssertEqual(c["title"], "Q1")
        XCTAssertNil(c["command"], "codes never run commands")
        XCTAssertTrue(ControlCodes.onlyCodes(" @@filename:A@@\n@@title:B@@ "))
        XCTAssertFalse(ControlCodes.onlyCodes("Total @@filename:A@@"))
        XCTAssertFalse(ControlCodes.onlyCodes("No codes"))
    }

    func testServiceScriptHandsTheJobToTheInbox() throws {
        let services = dir.appendingPathComponent("PDF Services"), inbox = dir.appendingPathComponent("Inbox")
        let staging = dir.appendingPathComponent("Hand-over's")
        let url = try PrintJobs.installService(folder: services, staging: staging, bundleID: "app.example.none", appName: "Our App")
        XCTAssertEqual(url.lastPathComponent, String(format: L("Send to %@"), "Our App"))
        XCTAssertTrue(PrintJobs.serviceInstalled(folder: services, appName: "Our App"))
        XCTAssertTrue(FileManager.default.isExecutableFile(atPath: url.path))
        // Run a copy that doesn't start any app, as macOS would: title, options, spooled PDF.
        let script = try String(contentsOf: url, encoding: .utf8).replacingOccurrences(of: "/usr/bin/open -b 'app.example.none'", with: "true")
        XCTAssertNotEqual(script, try String(contentsOf: url, encoding: .utf8), "the script starts the app")
        let copy = dir.appendingPathComponent("run.sh"); try script.write(to: copy, atomically: true, encoding: .utf8)
        let spooled = dir.appendingPathComponent("spool.pdf"); try pdf(["Hello"]).write(to: spooled)
        let p = Process(); p.executableURL = URL(fileURLWithPath: "/bin/sh"); p.arguments = [copy.path, "Microsoft Word - Memo.docx", "", spooled.path]
        try p.run(); p.waitUntilExit()
        XCTAssertEqual(p.terminationStatus, 0)
        XCTAssertTrue(PrintJobs.isPrivateFolder(staging), "the script makes the hand-over folder private")
        XCTAssertTrue(PrintJobs.waiting(in: inbox, settings: PrintSettings()).isEmpty, "the script never writes the inbox itself")
        XCTAssertEqual(PrintJobs.collect(from: staging, into: inbox), 1)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: staging.path), [])
        var s = PrintSettings(); s.nameTemplate = "{title} {date:yyyy}"
        let jobs = PrintJobs.waiting(in: inbox, settings: s)
        XCTAssertEqual(jobs.count, 1)
        XCTAssertEqual(jobs.first?.title, "Memo")
        // The app in front is recorded (when there is one: not on a machine without a screen session).
        let front = Process(), pipe = Pipe()
        front.executableURL = URL(fileURLWithPath: "/usr/bin/lsappinfo"); front.arguments = ["front"]; front.standardOutput = pipe
        try front.run(); front.waitUntilExit()
        if String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).contains("ASN:") {
            XCTAssertFalse(jobs.first?.app.isEmpty ?? true, "the printing app's name is read")
            XCTAssertFalse(jobs.first?.app.contains("ASN") ?? true, jobs.first?.app ?? "")
        }
        XCTAssertTrue(jobs.first?.name.hasPrefix("Memo 20") == true)
        try PrintJobs.removeService(folder: services, appName: "Our App")
        XCTAssertFalse(PrintJobs.serviceInstalled(folder: services, appName: "Our App"))
        PrintJobs.discard(jobs[0])
        XCTAssertTrue(PrintJobs.waiting(in: inbox, settings: s).isEmpty)
    }

    func testHandOverRefusesFoldersThatArentOurOwn() throws {
        let open = dir.appendingPathComponent("open"), inbox = dir.appendingPathComponent("Inbox")
        try FileManager.default.createDirectory(at: open, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o777])
        try pdf(["X"]).write(to: open.appendingPathComponent("a.pdf"))
        XCTAssertFalse(PrintJobs.isPrivateFolder(open))
        XCTAssertEqual(PrintJobs.collect(from: open, into: inbox), 0, "nothing is taken from a folder others can write")
        let link = dir.appendingPathComponent("link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: open)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: open.path)
        XCTAssertTrue(PrintJobs.isPrivateFolder(open))
        XCTAssertFalse(PrintJobs.isPrivateFolder(link), "a link is never the hand-over folder")
        XCTAssertFalse(PrintJobs.prepareStaging(link))
        XCTAssertEqual(PrintJobs.staging(bundleID: "app.x", user: 501).path, "/private/tmp/app.x.print.501")
    }

    func testCodesSetTheNameWhenOn() throws {
        let u = dir.appendingPathComponent("1.pdf")
        try pdf(["Body", "@@filename:Invoice 7.pdf@@\n@@folder:\(dir.path)@@"]).write(to: u)
        var s = PrintSettings()
        XCTAssertEqual(PrintJobs.job(file: u, settings: s)?.codes, [:], "codes are only read when turned on")
        s.controlCodes = true
        let j = try XCTUnwrap(PrintJobs.job(file: u, settings: s))
        XCTAssertEqual(j.name, "Invoice 7")
        XCTAssertEqual(PrintJobs.folder(for: j, settings: s).standardizedFileURL.path, dir.standardizedFileURL.path)
        var missing = j; missing.codes["folder"] = "/no/such/folder"
        XCTAssertEqual(PrintJobs.folder(for: missing, settings: s), FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0])
        // The control page goes; the rest stays.
        let out = try PrintJobs.prepare(j, settings: s, automation: nil, context: BatchContext(producer: "T"))
        XCTAssertEqual(PDFDocument(data: out)?.pageCount, 1)
    }

    func testSaveClashChoices() throws {
        let target = dir.appendingPathComponent("out.pdf")
        let one = pdf(["One"]), two = pdf(["Two"])
        XCTAssertEqual(try PrintJobs.save(one, to: target, clash: .ask, producer: "T"), target)
        XCTAssertThrowsError(try PrintJobs.save(two, to: target, clash: .ask, producer: "T"))
        let numbered = try PrintJobs.save(two, to: target, clash: .number, producer: "T")
        XCTAssertEqual(numbered.lastPathComponent, "out 2.pdf")
        try PrintJobs.save(two, to: target, clash: .append, producer: "T")
        XCTAssertEqual(PDFDocument(url: target)?.page(at: 1)?.string?.contains("Two"), true)
        try PrintJobs.save(pdf(["Zero"]), to: target, clash: .prepend, producer: "T")
        XCTAssertEqual(PDFDocument(url: target)?.pageCount, 3)
        XCTAssertEqual(PDFDocument(url: target)?.page(at: 0)?.string?.contains("Zero"), true)
        try PrintJobs.save(two, to: target, clash: .overwrite, producer: "T")
        XCTAssertEqual(PDFDocument(url: target)?.pageCount, 1)
        // Protected files aren't added to.
        let f = try PDFFile(data: one)
        let locked = try Protection.protect(f, name: "x", settings: Protection.Settings(), userPassword: "pw", ownerPassword: "owner", producer: "T")
        try locked.write(to: target)
        XCTAssertThrowsError(try PrintJobs.save(two, to: target, clash: .append, producer: "T")) { e in
            XCTAssertTrue("\(e)".contains("password"), "\(e)")
        }
    }

    func testCombineAndAutomation() throws {
        let a = try job(["A1", "A2"], title: "A"), b = try job(["B1"], title: "B")
        let joined = try PrintJobs.combine([b, a], producer: "T")
        let d = try XCTUnwrap(PDFDocument(data: joined))
        XCTAssertEqual(d.pageCount, 3)
        XCTAssertEqual(d.page(at: 0)?.string?.contains("B1"), true, "jobs join in the order given")
        var j = a; j.codes = ["title": "Quarter", "author": "Sam"]
        var s = PrintSettings(); s.controlCodes = true
        let auto = Automation(name: "Reverse", steps: [.reversePages])
        let out = try PrintJobs.prepare(j, settings: s, automation: auto, context: BatchContext(producer: "T"))
        let o = try XCTUnwrap(PDFDocument(data: out))
        XCTAssertEqual(o.page(at: 0)?.string?.contains("A2"), true, "the automation's steps run on the printed PDF")
        XCTAssertEqual(o.documentAttributes?[PDFDocumentAttribute.titleAttribute] as? String, "Quarter", "codes set the document's properties")
    }

    func testSettingsDecodeOldAndPartialValues() throws {
        let s = try JSONDecoder().decode(PrintSettings.self, from: Data(#"{"after":"saveAutomatically","clash":"append","unknown":1}"#.utf8))
        XCTAssertEqual(s.after, .saveAutomatically)
        XCTAssertEqual(s.clash, .append)
        XCTAssertEqual(s.nameTemplate, "{title}")
    }
}
