import AppKit
import PDFKit
import PDFToolboxCore

/// Self-tests for M13: the Batch Actions window (files, steps, output, run, report, retry, log), automations (save,
/// run on chosen files, asked settings, export and import), protected files and the Protect step's passwords,
/// watch folders, the menu and the Tools window. Every prompt is answered by the recording gateway.
extension SelfTest {
    static func batchTests(_ dir: URL, _ gw: RecordingGateway) throws {
        let folder = dir.appendingPathComponent("batch-in")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for i in 1...3 { try samplePDF(pages: 3).write(to: folder.appendingPathComponent("file\(i).pdf")) }
        try samplePDF(pages: 2, password: "pw").write(to: folder.appendingPathComponent("locked.pdf"))
        try Data("not a pdf".utf8).write(to: folder.appendingPathComponent("notes.xyz"))
        let m = BatchModel()

        // Files: a folder adds its files in Finder order; removing and clearing.
        m.add([folder])
        check(m.files.map(\.lastPathComponent) == ["file1.pdf", "file2.pdf", "file3.pdf", "locked.pdf", "notes.xyz"], "Add Folder lists the folder’s files in order")
        check(m.message.contains("1"), "files that can’t become PDFs are announced")
        m.selectedFiles = [m.files[4]]; m.removeSelected()
        check(m.files.count == 4, "Remove takes the selected file out")

        // Steps: Export stays last; problems shown.
        m.addStep(.export(BatchExport(.txt)))
        m.addStep(.rotate(degrees: 90, pages: "1"))
        check(m.steps.map(\.step.kind) == ["rotate", "export"], "steps added after Export go before it")
        m.steps = [Automation.Step(.export(BatchExport(.txt))), Automation.Step(.reversePages)]
        check(m.problems.contains(L("Export must be the last step.")), "a step after Export is a problem")
        m.steps = []
        m.addStep(.rotate(degrees: 90, pages: "1")); m.addStep(.deletePages("^1"))
        m.selectedStep = 1; m.moveStep(-1)
        check(m.steps.first?.step.kind == "deletePages", "steps move up and down")
        m.moveStep(1)

        // Run: the protected file asks for its password (left empty → skipped); the rest are done.
        m.output = BatchOutput(); m.output.folder = .subfolder
        gw.answers = [""]
        var b = gw.log.count
        m.run()
        guard let r = m.report else { check(false, "a run gives a report"); return }
        check(r.count(.done) == 3 && r.count(.skipped) == 1, "three files done, the protected one skipped: \(r.summary)")
        check(gw.log.dropFirst(b).contains("ask “locked.pdf” is protected"), "a protected file asks for its password")
        let out = folder.appendingPathComponent("Processed/file1-processed.pdf")
        check(PDFDocument(url: out).map { $0.pageCount == 2 && $0.page(at: 0)?.rotation == 90 } == true, "results go to the subfolder with the steps applied")
        check(m.message == r.summary, "the window shows the summary")
        // With the password it goes through.
        gw.answers = ["pw"]
        m.run(files: [folder.appendingPathComponent("locked.pdf")], steps: m.steps, output: m.output, title: "t", automationID: nil)
        check(m.report?.count(.done) == 1, "the right password opens a protected file")
        // Log and results.
        let log = dir.appendingPathComponent("batch-log.txt")
        gw.saveAnswers = [log]; m.saveLog()
        check(((try? String(contentsOf: log, encoding: .utf8)) ?? "").contains("locked.pdf"), "the log is saved")
        b = gw.log.count; m.showResults()
        check(gw.log.dropFirst(b).contains { $0.hasPrefix("reveal ") }, "Show Results shows the files in Finder (recorded)")

        // Replace originals asks first; Cancel stops.
        m.output.folder = .replaceOriginal
        gw.buttonAnswers = [1]
        b = gw.log.count; m.report = nil
        m.run()
        check(m.report == nil && gw.log.dropFirst(b).contains("alert Replace the original files?"), "replacing originals asks first")
        m.output = BatchOutput()

        // Protect asks for the passwords at run time; they aren't stored with the steps.
        m.steps = [Automation.Step(.protect(Protection.Settings()))]
        gw.answers = ["open", "owner"]
        m.run(files: [folder.appendingPathComponent("file1.pdf")], steps: m.steps, output: m.output, title: "p", automationID: nil)
        let locked = m.report?.outputs.first.flatMap { PDFDocument(url: $0) }
        check(locked?.isLocked == true && locked?.unlock(withPassword: "open") == true, "Protect uses the passwords asked when it runs")
        check(!(String(data: (try? Automation.export([m.currentAutomation(name: "x")])) ?? Data(), encoding: .utf8) ?? "").contains("owner"), "passwords are not saved")

        // Automations: save, edit, run on chosen files with an asked setting, count runs.
        m.steps = [Automation.Step(.deletePages("1"), askWhenRun: true)]
        m.output = BatchOutput(); m.output.name = NameTemplate("{name}-short")
        m.saveAsAutomation("Trim")
        check(m.library.automations.map(\.name) == ["Trim"], "Save as Automation adds it to the library")
        check(FileManager.default.fileExists(atPath: AppModel.shared.dataFolder.appendingPathComponent("Automations.json").path), "the library is saved")
        let auto = m.library.automations[0]
        gw.chooseAnswers = [[folder.appendingPathComponent("file2.pdf")]]
        gw.answers = ["1-2"]
        b = gw.log.count
        m.runAutomation(auto)
        check(gw.log.dropFirst(b).contains("ask " + L("Delete Pages") + " 1-2") || gw.log.dropFirst(b).contains { $0.hasPrefix("ask ") }, "a step set to ask asks when it runs")
        check(PDFDocument(url: folder.appendingPathComponent("file2-short.pdf"))?.pageCount == 1, "the asked value is used")
        check(m.library.automations[0].runCount == 1, "runs are counted")
        m.addSuggested(Automation.suggested[0])
        check(m.library.automations.count == 2 && m.library.automations[1].name == L("Prepare for E-mail"), "a suggested automation is added")
        m.load(m.library.automations[1])
        check(m.steps.first?.step.kind == "compress" && m.editing == m.library.automations[1].id, "Edit puts an automation in the window")
        m.duplicate(m.library.automations[0].id)
        check(m.library.automations.contains { $0.name == "Trim 2" }, "Duplicate makes a copy with a new name")
        // Export and import.
        let file = dir.appendingPathComponent("autos.json")
        gw.saveAnswers = [file]; m.exportAsk(m.library.automations.map(\.id))
        let before = m.library.automations.count
        gw.chooseAnswers = [[file]]; m.importAsk()
        check(m.library.automations.count == before * 2 && m.message.contains(String(before)), "an exported file imports again")
        let foreign = dir.appendingPathComponent("foreign.json")
        try Data(#"{"name": "Theirs", "steps": [{"step": {"kind": "reversePages"}}, {"step": {"kind": "teleport"}}]}"#.utf8).write(to: foreign)
        m.importFile(foreign)
        check(m.message.contains("1") && m.library.automations.contains { $0.name == "Theirs" }, "unknown steps are left out and counted")
        let bad = dir.appendingPathComponent("bad.json"); try Data("{}".utf8).write(to: bad)
        m.importFile(bad)
        check(m.message == L("This file isn’t an automation file."), "a wrong file is refused")
        m.delete(m.library.automations[0].id)
        check(!m.library.automations.contains { $0.id == auto.id }, "an automation is deleted")

        // Watch folders: a file put in the folder is processed once settled; originals move aside.
        let watched = dir.appendingPathComponent("watched")
        try FileManager.default.createDirectory(at: watched, withIntermediateDirectories: true)
        let wm = WatchFolderManager(url: dir.appendingPathComponent("watch.json")) { m.library }
        wm.add(watched)
        guard let wid = wm.selected else { check(false, "a watch folder is added"); return }
        let rev = m.library.automations.first { $0.name == "Theirs" }!
        wm.update(wid) { $0.automationID = rev.id; $0.settleSeconds = 1 }
        check(wm.status[wid]?.state == .watching, "an enabled folder with an automation is watching")
        try samplePDF(pages: 2).write(to: watched.appendingPathComponent("in.pdf"))
        let t0 = Date()
        wm.tick(now: t0)
        check(!FileManager.default.fileExists(atPath: watched.appendingPathComponent("Output/in.pdf").path), "a new file waits until it settles")
        b = gw.log.count
        wm.tick(now: t0.addingTimeInterval(2))
        let outFiles = (try? FileManager.default.contentsOfDirectory(atPath: watched.appendingPathComponent(L("Output")).path)) ?? []
        check(outFiles.contains { $0.hasSuffix(".pdf") }, "the settled file is processed into Output: \(outFiles)")
        check(FileManager.default.fileExists(atPath: watched.appendingPathComponent(L("Originals") + "/in.pdf").path), "the original moves to Originals")
        check(outFiles.contains(L("Watch folder log") + ".txt"), "a log is kept beside the results")
        check(gw.log.dropFirst(b).contains { $0.hasPrefix("notify ") }, "a notice says files were processed (recorded)")
        check(wm.status[wid]?.processed == 1, "the folder counts processed files")
        try Data("%PDF-1.4 broken".utf8).write(to: watched.appendingPathComponent("broken.pdf"))
        wm.tick(now: t0.addingTimeInterval(3)); wm.tick(now: t0.addingTimeInterval(5))
        check(FileManager.default.fileExists(atPath: watched.appendingPathComponent(L("Failed") + "/broken.pdf").path), "a file that fails moves to Failed")
        wm.update(wid) { $0.enabled = false }
        check(wm.status[wid]?.state == .stopped, "a folder turned off stops")
        wm.update(wid) { $0.enabled = true; $0.automationID = UUID() }
        if case .problem = wm.status[wid]?.state { check(true, "") } else { check(false, "a missing automation is shown as a problem") }
        let again = WatchFolderManager(url: dir.appendingPathComponent("watch.json")) { m.library }
        check(again.folders.count == 1, "watch folders are remembered")
        wm.remove(wid)
        check(wm.folders.isEmpty, "a watch folder is removed")

        // Menu, Tools window and the command line's parser.
        let menu = MainMenu.build(target: AppDelegate())
        let titles = menu.items.flatMap { $0.submenu?.items ?? [] }.map(\.title)
        check(titles.contains(L("Batch Actions…")) && titles.contains(L("Watch Folders…")), "Tools has Batch Actions and Watch Folders")
        check(ToolCatalog.available.contains { $0.id == "batch" }, "the Tools window offers Batch Actions")
        AppDelegate().runTool("batch")
        check(ToolWindow.open["batch"] != nil, "the Batch Actions tile opens its window")
        ToolWindow.open["batch"]?.close()
        check(BatchCommandLine.wanted(["app", "--batch"]) && !BatchCommandLine.wanted(["app", "--selftest"]), "the command line is recognised")
        try batchForwardTests(dir, gw)
    }

    /// Batch details: refusing to start, name clashes, pauses, steps turned off, Resume, logs, passwords of open
    /// documents, missing watch folders, command links and Services.
    static func batchForwardTests(_ dir: URL, _ gw: RecordingGateway) throws {
        let folder = dir.appendingPathComponent("batch-fw")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let files = try (1...3).map { i -> URL in let u = folder.appendingPathComponent("doc\(i).pdf"); try samplePDF(pages: 3).write(to: u); return u }
        let m = BatchModel()
        m.steps = [Automation.Step(.reversePages)]

        // A missing file stops the run before it starts, with the reason.
        var b = gw.log.count
        m.report = nil
        m.run(files: files + [folder.appendingPathComponent("gone.pdf")], steps: m.steps, output: BatchOutput(), title: "t", automationID: nil)
        check(m.report == nil && gw.log.dropFirst(b).contains("alert " + L("The run can’t start")) && m.message.contains("gone.pdf"), "a missing file stops the run before it starts")
        var o = BatchOutput(); o.name = NameTemplate("{name}"); o.conflict = .overwrite
        m.run(files: files, steps: m.steps, output: o, title: "t", automationID: nil)
        check(m.report == nil, "settings that would save over the originals are refused")

        // Name clashes asked: Replace, then Keep Both for the rest.
        o = BatchOutput(); o.folder = .subfolder; o.name = NameTemplate("{name}")
        m.run(files: files, steps: m.steps, output: o, title: "t", automationID: nil)
        o.conflict = .ask
        gw.buttonAnswers = [0, 1]; gw.checkboxAnswers = [false, true]
        b = gw.log.count
        m.run(files: files, steps: m.steps, output: o, title: "t", automationID: nil)
        let asked = gw.log.dropFirst(b).filter { $0.contains(L("already exists").replacingOccurrences(of: "“%@” ", with: "")) }
        check(asked.count == 2, "each clash asks until “the same for the rest” is ticked: \(asked)")
        check(m.report?.outputs.map(\.lastPathComponent) == ["doc1.pdf", "doc2 2.pdf", "doc3 2.pdf"], "Replace and Keep Both are applied")
        gw.buttonAnswers = [3]; gw.checkboxAnswers = [false]
        m.run(files: files, steps: m.steps, output: o, title: "Clash", automationID: nil)
        check(m.report?.count(.stopped) == 3, "Stop at a clash leaves the files for Resume")
        // Resume runs the stopped files with the same setup.
        gw.buttonAnswers = [1]; gw.checkboxAnswers = [true]
        m.resume()
        check(m.report?.count(.done) == 3 && m.report?.title == "Clash (resumed)", "Resume carries on with the stopped files")

        // A pause stops before each file; "don't pause again" lets the rest through; Stop ends the run.
        m.steps = [Automation.Step(.pause("Check it")), Automation.Step(.reversePages)]
        gw.buttonAnswers = [0]; gw.checkboxAnswers = [true]
        b = gw.log.count
        m.run(files: files, steps: m.steps, output: BatchOutput(), title: "p", automationID: nil)
        check(gw.log.dropFirst(b).filter { $0 == "alert Check it" }.count == 1 && m.report?.count(.done) == 3, "a pause asks once when told not to pause again")
        gw.buttonAnswers = [1]; gw.checkboxAnswers = [false]
        m.run(files: files, steps: m.steps, output: BatchOutput(), title: "p", automationID: nil)
        check(m.report?.count(.stopped) == 3, "Stop at a pause stops the run")
        // A step turned off is skipped.
        m.steps = [Automation.Step(.pause("Never")), Automation.Step(.deletePages("1"))]
        m.steps[0].enabled = false
        b = gw.log.count
        m.run(files: [files[0]], steps: m.steps, output: BatchOutput(), title: "off", automationID: nil)
        check(!gw.log.dropFirst(b).contains("alert Never") && m.report.flatMap { $0.outputs.first }.flatMap { PDFDocument(url: $0) }?.pageCount == 2, "a step turned off is skipped")
        m.addStep(.pause("x"))
        check(m.steps.last?.step.kind == "pause", "Pause with a Message is a step")

        // Stop at the first failure; a log saved with the results.
        let broken = folder.appendingPathComponent("broken.pdf"); try Data("%PDF-1.4 broken".utf8).write(to: broken)
        m.steps = [Automation.Step(.reversePages)]; m.lenientRetry = false
        o = BatchOutput(); o.stopOnFailure = true; o.saveLog = true
        m.run(files: [broken] + files, steps: m.steps, output: o, title: "Fail", automationID: nil)
        check(m.report?.count(.failed) == 1 && m.report?.count(.stopped) == 3, "the first failure stops the run when asked")
        check(m.report?.logFile.map { FileManager.default.fileExists(atPath: $0.path) && $0.lastPathComponent.hasPrefix("Fail " + L("log")) } == true, "a log is saved with the results")
        m.lenientRetry = true

        // A password already given in the app is used without asking.
        let locked = folder.appendingPathComponent("locked.pdf"); try samplePDF(pages: 2, password: "pw").write(to: locked)
        m.knownPasswords[locked.standardizedFileURL] = "pw"
        b = gw.log.count
        m.run(files: [locked], steps: m.steps, output: BatchOutput(), title: "k", automationID: nil)
        check(m.report?.count(.done) == 1 && !gw.log.dropFirst(b).contains { $0.hasPrefix("ask ") }, "a document unlocked in the app doesn’t ask again")

        // Watch folders that went away are announced at start (recorded notice).
        let wm = WatchFolderManager(url: dir.appendingPathComponent("watch-fw.json")) { m.library }
        let temp = dir.appendingPathComponent("watch-gone"); try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
        wm.add(temp); try FileManager.default.removeItem(at: temp)
        b = gw.log.count; wm.start()
        check(gw.log.dropFirst(b).contains("notify " + L("Some watched folders couldn’t be found.")), "missing watch folders are announced at start")

        // Command links: read, refused when unknown; Batch fills the window, nothing runs.
        check(ExternalEntry.route(URL(string: "x://tool/merge")!) == .tool("merge"), "a tool link is read")
        check(ExternalEntry.route(URL(string: "x://tool/teleport")!) == nil, "an unknown tool is refused")
        check(ExternalEntry.route(URL(string: "x://open?file=/tmp/a.pdf&page=3")!) == .open(URL(fileURLWithPath: "/tmp/a.pdf"), page: 3), "an open link carries its page")
        let q = files[0].path.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed)!
        let shared = AppDelegate.batchModel
        let before = shared.files.count, runsBefore = shared.report?.entries.count
        b = gw.log.count
        check(ExternalEntry.handle(URL(string: "x://batch?file=\(q)")!) && shared.files.contains(files[0]) && shared.files.count >= before, "a batch link fills Batch Actions")
        check(shared.report?.entries.count == runsBefore, "a link never runs anything by itself")
        check(!ExternalEntry.handle(URL(string: "x://nothing")!) && gw.log.dropFirst(b).contains("alert " + L("This link can’t be opened")), "an unknown link says so")
        shared.clearFiles()
        // Services: files handed over on a private pasteboard (never the clipboard) go to Batch Actions.
        let pb = NSPasteboard.withUniqueName()
        pb.clearContents(); pb.writeObjects([files[1] as NSURL])
        var err: NSString?
        ServicesProvider().addToBatch(pb, userData: nil, error: &err)
        pb.releaseGlobally()
        check(err == nil && shared.files == [files[1]], "the Services item adds the Finder selection to Batch Actions")
        shared.clearFiles()
        ToolWindow.open["batch"]?.close()
    }
}
