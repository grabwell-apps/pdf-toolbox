import AppKit
import PDFKit
import PDFToolboxCore

/// Self-tests for M21: each Shortcuts and Siri action run through the bridge the actions call (the same path
/// Shortcuts takes once the app is allowed to run actions).
extension SelfTest {
    static func shortcutsTests(_ dir: URL, _ gw: RecordingGateway) throws {
        ShortcutsJobs.connect()
        let a = dir.appendingPathComponent("shortcuts-a.pdf"), b = dir.appendingPathComponent("shortcuts-b.pdf")
        try samplePDF(pages: 3).write(to: a)
        try samplePDF(pages: 1).write(to: b)
        func run(_ job: String, _ files: [URL], _ o: [String: String] = [:]) -> ShortcutsOutput? {
            var out: ShortcutsOutput?
            let done = DispatchSemaphore(value: 0)
            Task.detached { out = try? await ShortcutsBridge.run?(job, files, o); done.signal() }
            // The main thread keeps turning so jobs that open windows can finish.
            while done.wait(timeout: .now()) == .timedOut { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
            return out
        }
        func files(_ o: ShortcutsOutput?) -> [URL] { if case .files(let u)? = o { return u }; return [] }
        func pages(_ u: URL?) -> Int { u.flatMap { PDFDocument(url: $0)?.pageCount } ?? -1 }

        check(pages(files(run("combine", [a, b], ["name": "Joined"])).first) == 4, "Combine PDFs joins the files")
        check(files(run("split", [a])).count == 3, "Split PDF gives one file a page")
        check(pages(files(run("insert", [a, b], ["after": "1"])).first) == 4, "Insert Pages puts pages after a page")
        check(pages(files(run("delete", [a], ["pages": "1-2"])).first) == 1, "Delete Pages removes pages")
        check(pages(files(run("extract", [a], ["pages": "2"])).first) == 1, "Extract Pages keeps the pages asked for")
        check(files(run("rotate", [a], ["degrees": "180"])).first.flatMap { PDFDocument(url: $0)?.page(at: 0)?.rotation } == 180, "Rotate turns the pages")
        if case .text(let t)? = run("text", [a], ["pages": "2"]) { check(t.contains("Page 2 of the sample"), "Get Text gives the page's text") } else { check(false, "Get Text gives text") }
        if case .numbers(let n)? = run("find", [a], ["text": "bravo"]) { check(n == [2], "Find Text gives the pages where it is") } else { check(false, "Find Text gives pages") }
        check(files(run("images", [a], ["format": "jpeg", "ppi": "40"])).count == 3, "Make Images gives a picture a page")
        check(pages(files(run("compress", [a])).first) == 3, "Reduce File Size gives the smaller copy")
        AppModel.shared.readTextEngineOverride = SelfTestEngine()
        let scan = dir.appendingPathComponent("shortcuts-scan.pdf")
        try scannedSample().write(to: scan)
        check(files(run("ocr", [scan])).first.flatMap { PDFDocument(url: $0)?.page(at: 0)?.string }?.contains("Scanned") == true, "Make PDF Searchable adds the text")
        AppModel.shared.readTextEngineOverride = nil
        if case .text(let s)? = run("summarise", [a]) { check(!s.isEmpty, "Summarise PDF gives a summary") } else { check(false, "Summarise PDF gives text") }
        check(run("automation", [a], ["automation": "No such automation"]) == nil, "an unknown automation is an error")

        ExternalEntry.selfTestOpened = []
        _ = run("open", [a], ["page": "3"])
        let opened = ExternalEntry.selfTestOpened.first as? PDFFileDocument
        check((opened?.windowControllers.first as? DocumentWindowController)?.viewer.pdfView.currentPage.flatMap { opened?.pdf?.index(for: $0) } == 2, "Open PDF opens at the page asked for")
        opened?.close()

        // Mark Up: returns the copy once its window closes.
        var marked: URL?
        let done = DispatchSemaphore(value: 0)
        Task.detached { if case .files(let u)? = try? await ShortcutsBridge.run?("markup", [a], [:]) { marked = u.first }; done.signal() }
        let until = Date().addingTimeInterval(10)
        while ShortcutsJobs.markUpWindowForTests == nil, Date() < until { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
        check(ShortcutsJobs.markUpWindowForTests?.comments.tool == .highlight, "Mark Up opens a copy with the comment tools")
        ShortcutsJobs.markUpWindowForTests?.window?.close()
        while done.wait(timeout: .now()) == .timedOut, Date() < until { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
        check(marked != nil && marked != a && FileManager.default.fileExists(atPath: marked!.path), "closing it hands the marked-up copy to the shortcut")
        ShortcutsJobs.markUpWindowForTests = nil
        for d in ExternalEntry.selfTestOpened { d.close() }
        ExternalEntry.selfTestOpened = []
    }
}
