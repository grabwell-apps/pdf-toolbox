import XCTest
import PDFKit
@testable import PDFToolboxCore

/// M13: file gathering, output names, the batch runner (steps, skipping, retries, conflicts, parallel runs, log),
/// automations as files and the watch-folder scanner.
final class BatchTests: XCTestCase {
    var dir: URL!
    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("gpdf-batch-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: dir) }

    func sample(_ name: String, pages: Int = 3, password: String? = nil, in folder: URL? = nil) throws -> URL {
        let u = (folder ?? dir).appendingPathComponent(name)
        try OpenCheckTests.samplePDF(pages: pages, password: password).write(to: u)
        return u
    }
    var context: BatchContext { var c = BatchContext(producer: "Test"); c.trash = { try FileManager.default.removeItem(at: $0) }; return c }

    func testNameTemplate() {
        var v = NameTemplate.Values(name: "report")
        v.tool = "compressed"; v.pages = 12; v.folder = "Docs"; v.title = "Annual"
        v.date = ISO8601DateFormatter().date(from: "2026-12-31T10:20:30Z")!
        XCTAssertEqual(NameTemplate("{name}-{tool}").expand(v, counter: 1), "report-compressed")
        XCTAssertEqual(NameTemplate("{n:3} {title} ({pages})").expand(v, counter: 7), "007 Annual (12)")
        XCTAssertEqual(NameTemplate("{folder}/{name}:x").expand(v, counter: 1), "Docs-report-x", "slashes and colons are replaced")
        XCTAssertEqual(NameTemplate("{unknown}").expand(v, counter: 1), "{unknown}", "unknown fields stay as typed")
        XCTAssertEqual(NameTemplate("...").expand(v, counter: 1), "report", "an empty result falls back to the name")
        XCTAssertTrue(NameTemplate("{n}").usesCounter && !NameTemplate("{name}").usesCounter)
        XCTAssertEqual(NameTemplate("{title} / {author}").expandText(v), "Annual / ", "free text keeps slashes")
    }

    func testGather() throws {
        let sub = dir.appendingPathComponent("sub"); try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
        let a = try sample("b10.pdf"), b = try sample("b2.pdf"), c = try sample("c.pdf", in: sub)
        try Data().write(to: dir.appendingPathComponent(".hidden.pdf"))
        try Data().write(to: dir.appendingPathComponent("half.pdf.download"))
        try Data("x".utf8).write(to: dir.appendingPathComponent("notes.txt"))
        var o = BatchInputs.Options()
        XCTAssertEqual(BatchInputs.gather([dir], options: o).map(\.lastPathComponent), ["b2.pdf", "b10.pdf"], "Finder order, PDFs only, no hidden or partial files")
        o.includeSubfolders = true
        XCTAssertEqual(Set(BatchInputs.gather([dir], options: o)), Set([a, b, c].map(\.standardizedFileURL)))
        XCTAssertEqual(BatchInputs.gather([a, a, dir.appendingPathComponent("b10.pdf")]).count, 1, "each file once")
        o.extensions = []
        XCTAssertTrue(BatchInputs.gather([dir], options: o).contains { $0.lastPathComponent == "notes.txt" })
    }

    func testRunStepsAndLog() throws {
        let a = try sample("a.pdf", pages: 4), b = try sample("b.pdf", pages: 2)
        var meta = BatchStep.MetadataEdit(); meta.title = "{name} copy"; meta.author = "Batch"
        let steps: [BatchStep] = [.rotate(degrees: 90, pages: "1"), .deletePages("^1"), .metadata(meta)]
        let r = BatchRunner.run([a, b], steps: steps, output: BatchOutput(), context: context, title: "Test run")
        XCTAssertEqual(r.count(.done), 2, r.text)
        XCTAssertEqual(r.outputs.map(\.lastPathComponent), ["a-processed.pdf", "b-processed.pdf"])
        let doc = PDFDocument(url: try XCTUnwrap(r.outputs.first, r.text))!
        XCTAssertEqual(doc.pageCount, 3, "the last page was deleted")
        XCTAssertEqual(doc.page(at: 0)?.rotation, 90)
        XCTAssertEqual(doc.documentAttributes?[PDFDocumentAttribute.titleAttribute] as? String, "a copy")
        XCTAssertTrue(r.text.contains("Test run") && r.text.contains("2 done, 0 skipped, 0 failed") && r.text.contains("a-processed.pdf"))
        XCTAssertTrue(r.csv.hasPrefix("status,input,outputs") && r.csv.contains("done"))
        XCTAssertTrue(FileManager.default.fileExists(atPath: a.path), "originals are kept")
    }

    func testSkipAndCarryOn() throws {
        let ok = try sample("ok.pdf"), locked = try sample("locked.pdf", password: "pw")
        let txt = dir.appendingPathComponent("note.txt"); try Data("hello".utf8).write(to: txt)
        let broken = dir.appendingPathComponent("broken.pdf"); try Data("%PDF-1.7\nnot really".utf8).write(to: broken)
        var c = context; c.lenientRetry = false
        var r = BatchRunner.run([ok, locked, txt, broken], steps: [.reversePages], output: BatchOutput(), context: c)
        XCTAssertEqual(r.entries.map(\.status), [.done, .skipped, .skipped, .failed], r.text)
        XCTAssertTrue(r.entries[1].message.contains("password"))
        XCTAssertEqual(r.entries[2].message, L("Not a PDF."))
        // With the password, the protected file goes through and stays protected.
        c.password = { $0.lastPathComponent == "locked.pdf" ? "pw" : nil }
        r = BatchRunner.run([locked], steps: [.reversePages], output: BatchOutput(), context: c)
        XCTAssertEqual(r.count(.done), 1, r.text)
        XCTAssertTrue(PDFDocument(url: try XCTUnwrap(r.outputs.first, r.text))!.isEncrypted, "a protected file keeps its protection")
        // A wrong password says so.
        c.password = { _ in "nope" }
        r = BatchRunner.run([locked], steps: [.reversePages], output: BatchOutput(), context: c)
        XCTAssertEqual(r.entries.first?.message, L("The password given doesn’t open it."))
        // Remove Protection needs the permissions password; the run never removes it without one.
        c.password = { _ in nil }
        r = BatchRunner.run([locked], steps: [.removeProtection], output: BatchOutput(), context: c)
        XCTAssertEqual(r.count(.done), 0)
        // Other kinds become PDFs when a converter is given.
        c.convert = { _ in OpenCheckTests.samplePDF(pages: 1) }
        r = BatchRunner.run([txt], steps: [.reversePages], output: BatchOutput(), context: c)
        XCTAssertEqual(r.count(.done), 1)
        XCTAssertEqual(r.outputs.first?.pathExtension, "pdf")
    }

    func testLenientRetryRepairs() throws {
        // A file with a broken cross-reference offset still goes through (repaired on reading, or by the retry).
        var bytes = OpenCheckTests.samplePDF(pages: 2)
        if let r = bytes.range(of: Data("startxref".utf8), options: .backwards) { bytes.replaceSubrange(r.upperBound..<bytes.count, with: Data("\n999999\n%%EOF\n".utf8)) }
        let u = dir.appendingPathComponent("damaged.pdf"); try bytes.write(to: u)
        let r = BatchRunner.run([u], steps: [.reversePages], output: BatchOutput(), context: context)
        XCTAssertEqual(r.count(.done), 1, r.text)
    }

    func testOutputsAndConflicts() throws {
        let a = try sample("a.pdf")
        var o = BatchOutput()
        o.folder = .subfolder; o.name = NameTemplate("{name}")
        var r = BatchRunner.run([a], steps: [.reversePages], output: o, context: context)
        XCTAssertEqual(r.outputs.first?.deletingLastPathComponent().lastPathComponent, "Processed")
        r = BatchRunner.run([a], steps: [.reversePages], output: o, context: context)
        XCTAssertEqual(r.outputs.first?.lastPathComponent, "a 2.pdf", "keep both adds a number")
        o.conflict = .skip
        r = BatchRunner.run([a], steps: [.reversePages], output: o, context: context)
        XCTAssertEqual(r.entries.first?.status, .skipped)
        o.conflict = .overwrite
        r = BatchRunner.run([a], steps: [.reversePages], output: o, context: context)
        XCTAssertEqual(r.outputs.first?.lastPathComponent, "a.pdf")
        // Counters continue after numbers already used.
        o = BatchOutput(); o.folder = .chosen; o.chosenPath = dir.appendingPathComponent("out").path; o.name = NameTemplate("doc-{n:2}")
        let b = try sample("b.pdf")
        r = BatchRunner.run([a, b], steps: [.reversePages], output: o, context: context)
        XCTAssertEqual(r.outputs.map(\.lastPathComponent), ["doc-01.pdf", "doc-02.pdf"])
        r = BatchRunner.run([a, b], steps: [.reversePages], output: o, context: context)
        XCTAssertEqual(r.outputs.map(\.lastPathComponent), ["doc-03.pdf", "doc-04.pdf"], r.text)
        // Replace the original.
        o = BatchOutput(); o.folder = .replaceOriginal
        r = BatchRunner.run([b], steps: [.deletePages("1")], output: o, context: context)
        XCTAssertEqual(r.outputs.first?.standardizedFileURL, b.standardizedFileURL, "written over the original")
        XCTAssertEqual(PDFDocument(url: b)?.pageCount, 2)
        // Originals moved aside, or to the Trash (a stand-in here).
        let c = try sample("c.pdf")
        o = BatchOutput(); o.sourceAfter = .move; o.movePath = dir.appendingPathComponent("done").path
        r = BatchRunner.run([c], steps: [.reversePages], output: o, context: context)
        XCTAssertFalse(FileManager.default.fileExists(atPath: c.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: dir.appendingPathComponent("done/c.pdf").path))
        let d = try sample("d.pdf")
        var trashed: [URL] = []
        var ctx = context; ctx.trash = { trashed.append($0) }
        o.sourceAfter = .trash
        _ = BatchRunner.run([d], steps: [.reversePages], output: o, context: ctx)
        XCTAssertEqual(trashed.map(\.lastPathComponent), ["d.pdf"])
        // A run folder per run.
        o = BatchOutput(); o.folderPerRun = true
        r = BatchRunner.run([a], steps: [.reversePages], output: o, context: context)
        XCTAssertTrue(r.outputs.first?.deletingLastPathComponent().lastPathComponent.hasPrefix(L("Run")) == true)
    }

    func testSplitAndExport() throws {
        let a = try sample("a.pdf", pages: 5)
        var r = BatchRunner.run([a], steps: [.split(everyPages: 2)], output: BatchOutput(), context: context)
        XCTAssertEqual(r.outputs.map(\.lastPathComponent), ["a-part-1.pdf", "a-part-2.pdf", "a-part-3.pdf"])
        XCTAssertEqual(r.outputs.map { PDFDocument(url: $0)?.pageCount ?? 0 }, [2, 2, 1])
        r = BatchRunner.run([a], steps: [.reversePages, .export(BatchExport(.txt))], output: BatchOutput(), context: context)
        XCTAssertEqual(r.outputs.first?.pathExtension, "txt")
        XCTAssertTrue(((try? String(contentsOf: try XCTUnwrap(r.outputs.first, r.text), encoding: .utf8)) ?? "").contains("Page 5 hello"))
        var e = BatchExport(.png); e.dpi = 36
        r = BatchRunner.run([a], steps: [.keepPages("1-2"), .export(e)], output: BatchOutput(), context: context)
        XCTAssertEqual(r.outputs.count, 2)
        XCTAssertEqual(r.outputs.first?.pathExtension, "png")
        r = BatchRunner.run([a], steps: [.export(BatchExport(.txt)), .reversePages], output: BatchOutput(), context: context)
        XCTAssertEqual(r.entries.first?.status, .failed, "export must be last")
    }

    func testParallelAndStop() throws {
        let files = try (0..<6).map { try sample("f\($0).pdf") }
        var c = context; c.parallel = 3
        let r = BatchRunner.run(files, steps: [.reversePages], output: BatchOutput(), context: c)
        XCTAssertEqual(r.count(.done), 6)
        XCTAssertEqual(r.entries.map(\.input.lastPathComponent), files.map(\.lastPathComponent), "the log keeps the input order")
        var n = 0
        let stopped = BatchRunner.run(files, steps: [.reversePages], output: BatchOutput(), context: context, cancelled: { n += 1; return n > 2 })
        XCTAssertTrue(stopped.stopped && stopped.count(.done) == 2 && stopped.count(.stopped) == 4)
    }

    func testOtherSteps() throws {
        let a = try sample("a.pdf", pages: 2)
        let steps: [BatchStep] = [.pageMark(.headerFooter(HeaderFooter.pageNumbers("{page}/{pages}"))), .compress(PDFOptimizer.Options(preset: .medium)),
                                  .removeHidden([.metadata]), .flattenComments, .removeComments]
        let r = BatchRunner.run([a], steps: steps, output: BatchOutput(), context: context)
        XCTAssertEqual(r.count(.done), 1, r.text)
        XCTAssertTrue(PDFDocument(url: try XCTUnwrap(r.outputs.first, r.text))!.page(at: 1)!.string!.contains("2/2"))
        var p = context; p.newPasswords = ("open", "owner")
        let locked = BatchRunner.run([a], steps: [.protect(Protection.Settings())], output: BatchOutput(), context: p)
        let doc = PDFDocument(url: try XCTUnwrap(locked.outputs.first, locked.text))!
        XCTAssertTrue(doc.isLocked && doc.unlock(withPassword: "open"))
        let noPW = BatchRunner.run([a], steps: [.protect(Protection.Settings())], output: BatchOutput(), context: context)
        XCTAssertEqual(noPW.entries.first?.status, .failed)
        // Removing protection with the permissions password.
        var q = context; q.password = { _ in "owner" }
        let open = BatchRunner.run([try XCTUnwrap(locked.outputs.first, locked.text)], steps: [.removeProtection], output: BatchOutput(), context: q)
        XCTAssertEqual(open.count(.done), 1, open.text)
        XCTAssertFalse(PDFDocument(url: try XCTUnwrap(open.outputs.first, open.text))!.isEncrypted)
    }

    func testAutomationFiles() throws {
        var a = Automation(name: "Mail", steps: [.compress(PDFOptimizer.Options(preset: .low)), .export(BatchExport(.docx))])
        a.steps[0].askWhenRun = true
        a.inputs = .saved; a.savedPaths = ["/Users/someone/Docs"]; a.output.folder = .chosen; a.output.chosenPath = "/Users/someone/Out"; a.runCount = 4
        XCTAssertTrue(a.problems.isEmpty)
        let data = try Automation.export([a])
        let text = String(decoding: data, as: UTF8.self)
        XCTAssertFalse(text.contains("/Users/someone"), "paths from this Mac aren't shared")
        let back = try Automation.import(data)
        XCTAssertEqual(back.unmapped, 0)
        XCTAssertEqual(back.automations.first?.steps, a.steps)
        XCTAssertEqual(back.automations.first?.inputs, .choose)
        XCTAssertNotEqual(back.automations.first?.id, a.id)
        // Unknown steps are left out and counted.
        let foreign = Data(#"{"name": "Theirs", "steps": [{"step": {"kind": "reversePages"}}, {"step": {"kind": "teleport", "settings": {}}}]}"#.utf8)
        let f = try Automation.import(foreign)
        XCTAssertEqual(f.unmapped, 1)
        XCTAssertEqual(f.automations.first?.steps.map(\.step), [.reversePages])
        // Problems.
        var bad = Automation(name: "Bad", steps: [.export(BatchExport(.txt)), .reversePages])
        XCTAssertTrue(bad.problems.contains(L("Export must be the last step.")))
        bad.steps = []
        XCTAssertTrue(bad.problems.contains(L("It has no steps.")))
        // Library file round trip keeps ids and history.
        let url = dir.appendingPathComponent("lib/automations.json")
        var lib = AutomationLibrary(url: url)
        lib.automations = [a] + Automation.suggested
        try lib.save()
        let again = AutomationLibrary(url: url)
        XCTAssertEqual(again.automations.first?.id, a.id)
        XCTAssertEqual(again.automations.first?.runCount, 4)
        XCTAssertEqual(again.freeName("Mail"), "Mail 2")
        XCTAssertEqual(Automation.suggested.count, 6)
        XCTAssertTrue(Automation.suggested.allSatisfy { $0.problems.isEmpty })
    }

    func testSuggestedAutomationsRun() throws {
        let a = try sample("a.pdf")
        for auto in Automation.suggested where !auto.steps.contains(where: { if case .makeSearchable = $0.step { return true }; return false }) {
            let r = BatchRunner.run([a], steps: auto.steps.map(\.step), output: auto.output, context: context, title: auto.name)
            XCTAssertEqual(r.count(.done), 1, "\(auto.name): \(r.text)")
        }
    }

    func testWatchScanner() throws {
        var w = WatchFolder(folderPath: dir.path)
        w.settleSeconds = 2
        var s = WatchScanner()
        let t0 = Date()
        let a = try sample("a.pdf")
        try Data("x".utf8).write(to: dir.appendingPathComponent("b.pdf.part"))
        XCTAssertEqual(s.scan(w, now: t0), [], "first look only notes the file")
        XCTAssertEqual(s.scan(w, now: t0.addingTimeInterval(1)), [], "not settled yet")
        XCTAssertEqual(s.scan(w, now: t0.addingTimeInterval(2.5)).map(\.lastPathComponent), ["a.pdf"])
        XCTAssertEqual(s.scan(w, now: t0.addingTimeInterval(5)), [], "taken once")
        // A file still growing waits.
        let g = dir.appendingPathComponent("grow.pdf")
        try Data("%PDF-1.4".utf8).write(to: g)
        _ = s.scan(w, now: t0.addingTimeInterval(6))
        try Data("%PDF-1.4 more bytes".utf8).write(to: g)
        XCTAssertEqual(s.scan(w, now: t0.addingTimeInterval(9)), [], "it changed, so the wait starts again")
        XCTAssertEqual(s.scan(w, now: t0.addingTimeInterval(12)).map(\.lastPathComponent), ["grow.pdf"])
        // Once moved away and back, it's taken again.
        try FileManager.default.removeItem(at: a)
        _ = s.scan(w, now: t0.addingTimeInterval(13))
        _ = try sample("a.pdf")
        _ = s.scan(w, now: t0.addingTimeInterval(14))
        XCTAssertEqual(s.scan(w, now: t0.addingTimeInterval(17)).map(\.lastPathComponent), ["a.pdf"])
        // Settings checks and the output a watch folder uses.
        XCTAssertNil(w.problem(automationExists: true))
        XCTAssertEqual(w.problem(automationExists: false), L("Choose what to do with the files."))
        var bad = w; bad.outputPath = dir.path
        XCTAssertNotNil(bad.problem(automationExists: true))
        let o = WatchScanner.output(w, automation: Automation.suggested[0])
        XCTAssertEqual(o.chosenPath, w.outputFolder.path)
        XCTAssertEqual(o.sourceAfter, .move)
        // End to end: the scanner's files run through the automation, originals move to Originals.
        var ctx = context; ctx.lenientRetry = false
        let r = BatchRunner.run([dir.appendingPathComponent("a.pdf")], steps: Automation.suggested[0].steps.map(\.step), output: o, context: ctx)
        XCTAssertEqual(r.count(.done), 1, r.text)
        XCTAssertTrue(FileManager.default.fileExists(atPath: w.originalsFolder.appendingPathComponent("a.pdf").path))
        XCTAssertEqual(r.outputs.first?.deletingLastPathComponent().standardizedFileURL, w.outputFolder.standardizedFileURL)
    }
}

/// Batch details: asking on name clashes, pause steps, stopping at the first failure, steps turned off,
/// refusing to start, and settings saved before these options existed.
extension BatchTests {
    func testAskOnConflict() throws {
        let a = try sample("a.pdf"), b = try sample("b.pdf"), c = try sample("c.pdf")
        var o = BatchOutput(); o.folder = .subfolder; o.name = NameTemplate("{name}")
        _ = BatchRunner.run([a, b, c], steps: [.reversePages], output: o, context: context)
        o.conflict = .ask
        var asked: [String] = []
        var ctx = context
        var answers: [(ConflictAnswer, Bool)] = [(.replace, false), (.keepBoth, true)]
        ctx.askConflict = { u in asked.append(u.lastPathComponent); return answers.removeFirst() }
        var r = BatchRunner.run([a, b, c], steps: [.reversePages], output: o, context: ctx)
        XCTAssertEqual(asked, ["a.pdf", "b.pdf"], "the third clash takes the answer given “for the rest”")
        XCTAssertEqual(r.outputs.map(\.lastPathComponent), ["a.pdf", "b 2.pdf", "c 2.pdf"])
        asked = []; answers = [(.skip, false), (.stop, false)]
        r = BatchRunner.run([a, b, c], steps: [.reversePages], output: o, context: ctx)
        XCTAssertEqual(r.entries.map(\.status), [.skipped, .stopped, .stopped], "Stop ends the run; the rest is left for Resume")
        XCTAssertTrue(r.stopped)
        // With no one to ask (watch folders, command line), asking keeps both.
        r = BatchRunner.run([a], steps: [.reversePages], output: o, context: context)
        XCTAssertEqual(r.outputs.first?.lastPathComponent, "a 2.pdf")
    }

    func testPauseStopOnFailureAndDisabledSteps() throws {
        let a = try sample("a.pdf"), b = try sample("b.pdf")
        var ctx = context
        var paused: [String] = []
        ctx.pause = { text, name, _ in paused.append(name); return name != "b.pdf" }
        var r = BatchRunner.run([a, b], steps: [.pause("Look"), .reversePages], output: BatchOutput(), context: ctx)
        XCTAssertEqual(paused, ["a.pdf", "b.pdf"], "a pause stops before each file")
        XCTAssertEqual(r.entries.map(\.status), [.done, .stopped])
        r = BatchRunner.run([a], steps: [.pause("Look"), .reversePages], output: BatchOutput(), context: context)
        XCTAssertEqual(r.count(.done), 1, "with no one to ask a pause goes on")
        // The first failure stops the run when asked to.
        let bad = dir.appendingPathComponent("bad.pdf"); try Data("%PDF-1.4 broken".utf8).write(to: bad)
        var o = BatchOutput(); o.stopOnFailure = true
        var c2 = context; c2.lenientRetry = false
        r = BatchRunner.run([bad, a, b], steps: [.reversePages], output: o, context: c2)
        XCTAssertEqual(r.entries.map(\.status), [.failed, .stopped, .stopped], r.text)
        o.stopOnFailure = false
        r = BatchRunner.run([bad, a, b], steps: [.reversePages], output: o, context: c2)
        XCTAssertEqual(r.entries.map(\.status), [.failed, .done, .done], "by default the run carries on")
        // A step turned off stays in the automation and its file.
        var auto = Automation(name: "x", steps: [.reversePages, .removeComments])
        auto.steps[1].enabled = false
        let back = try Automation.import(try Automation.export([auto]))
        XCTAssertEqual(back.automations.first?.steps.map(\.enabled), [true, false])
        auto.steps[0].enabled = false
        XCTAssertTrue(auto.problems.contains(L("All its steps are turned off.")))
    }

    func testPreflight() throws {
        let a = try sample("a.pdf")
        let gone = dir.appendingPathComponent("gone.pdf")
        var o = BatchOutput()
        XCTAssertEqual(BatchRunner.preflight([a], steps: [.reversePages], output: o), [])
        XCTAssertTrue(BatchRunner.preflight([a, gone], steps: [.reversePages], output: o).first?.contains("gone.pdf") == true, "missing files stop it")
        o.folder = .chosen; o.chosenPath = dir.appendingPathComponent("nowhere").path
        XCTAssertTrue(BatchRunner.preflight([a], steps: [.reversePages], output: o).first?.contains("nowhere") == true, "a missing output folder stops it")
        o = BatchOutput(); o.sourceAfter = .move
        XCTAssertEqual(BatchRunner.preflight([a], steps: [.reversePages], output: o), [L("Choose the folder the originals are moved to.")])
        // Results that would be saved on their own originals.
        o = BatchOutput(); o.name = NameTemplate("{name}"); o.conflict = .overwrite
        XCTAssertEqual(BatchRunner.preflight([a], steps: [.reversePages], output: o).count, 1, "overwriting the originals is refused outside Replace originals")
        o.conflict = .skip
        XCTAssertEqual(BatchRunner.preflight([a], steps: [.reversePages], output: o).count, 1, "skipping every file is refused too")
        o.conflict = .keepBoth
        XCTAssertEqual(BatchRunner.preflight([a], steps: [.reversePages], output: o), [], "keep both makes a new name")
        o.conflict = .overwrite
        XCTAssertEqual(BatchRunner.preflight([a], steps: [.export(BatchExport(.txt))], output: o), [], "a different kind of file never lands on the original")
        o.folder = .replaceOriginal
        XCTAssertEqual(BatchRunner.preflight([a], steps: [.reversePages], output: o), [])
    }

    func testOlderSettingsStillRead() throws {
        let old = #"{"folder":"subfolder","chosenPath":"","subfolderName":"Done","name":{"pattern":"{name}","start":1,"step":1,"continueNumbering":true},"conflict":"skip","folderPerRun":false,"sourceAfter":"keep","movePath":""}"#
        let o = try JSONDecoder().decode(BatchOutput.self, from: Data(old.utf8))
        XCTAssertEqual(o.subfolderName, "Done"); XCTAssertEqual(o.conflict, .skip); XCTAssertFalse(o.stopOnFailure)
        let step = try JSONDecoder().decode(Automation.Step.self, from: Data(#"{"step":{"kind":"reversePages"},"askWhenRun":false}"#.utf8))
        XCTAssertTrue(step.enabled)
        let pause = try JSONDecoder().decode(BatchStep.self, from: try JSONEncoder().encode(BatchStep.pause("Hi")))
        XCTAssertEqual(pause, .pause("Hi"))
    }
}

final class BatchCommandLineTests: XCTestCase {
    func testParse() throws {
        XCTAssertTrue(BatchCommandLine.wanted(["app", "--batch", "a.pdf"]))
        XCTAssertFalse(BatchCommandLine.wanted(["app", "--selftest"]))
        XCTAssertEqual(try BatchCommandLine.parse(["--batch-help"]), .help)
        XCTAssertEqual(try BatchCommandLine.parse(["--list-automations"]), .listAutomations)
        guard case .run(let c) = try BatchCommandLine.parse(["--batch", "--step", "compress:low", "--step", "rotate:-90:1-2", "--output", "/tmp/out",
                                                             "--name", "{name}-{n:3}", "--subfolders", "--skip-existing", "--password-env", "PW",
                                                             "--parallel", "4", "-NSDocumentRevisionsDebugMode", "YES", "a.pdf", "folder"]) else { return XCTFail() }
        XCTAssertEqual(c.steps, [.compress(PDFOptimizer.Options(preset: .low)), .rotate(degrees: 270, pages: "1-2")])
        XCTAssertEqual(c.inputs, ["a.pdf", "folder"])
        XCTAssertEqual(c.output.folder, .chosen)
        XCTAssertEqual(c.output.chosenPath, "/tmp/out")
        XCTAssertEqual(c.output.name.pattern, "{name}-{n:3}")
        XCTAssertEqual(c.output.conflict, .skip)
        XCTAssertTrue(c.includeSubfolders)
        XCTAssertEqual(c.passwordVariable, "PW")
        XCTAssertEqual(c.parallel, 4)
        guard case .run(let d) = try BatchCommandLine.parse(["--batch", "--automation", "Prepare for E-mail", "x.pdf"]) else { return XCTFail() }
        XCTAssertEqual(d.automation, "Prepare for E-mail")
    }
    func testProblems() {
        func problem(_ a: [String]) -> String? { do { _ = try BatchCommandLine.parse(a); return nil } catch { return String(describing: error) } }
        XCTAssertNotNil(problem(["--batch", "a.pdf"]), "needs steps or an automation")
        XCTAssertNotNil(problem(["--batch", "--step", "reverse"]), "needs inputs")
        XCTAssertNotNil(problem(["--batch", "--step", "teleport", "a.pdf"]))
        XCTAssertNotNil(problem(["--batch", "--step", "rotate:45", "a.pdf"]))
        XCTAssertNotNil(problem(["--batch", "--parallel", "99", "--step", "reverse", "a.pdf"]))
        XCTAssertNotNil(problem(["--batch", "--frobnicate", "a.pdf"]))
        XCTAssertNotNil(problem(["--batch", "--automation", "X", "--step", "reverse", "a.pdf"]))
    }
    func testStepSpecs() throws {
        let specs = ["compress", "ocr:en-US,de-DE", "delete:1", "keep:2-3", "reverse", "number:{page} of {pages}", "watermark:DRAFT: do not copy",
                     "unmark", "title:Q4: report", "clear-metadata", "sanitize", "flatten", "remove-comments", "pdfa:pdfa2b", "unlock", "split:3",
                     "export:jpg:72", "repair"]
        let steps = try specs.map(BatchCommandLine.step)
        XCTAssertEqual(steps.count, specs.count)
        if case .pageMark(.watermark(let w)) = steps[6], case .text(let t) = w.source { XCTAssertEqual(t, "DRAFT: do not copy") } else { XCTFail() }
        if case .metadata(let m) = steps[8] { XCTAssertEqual(m.title, "Q4: report") } else { XCTFail() }
        if case .export(let e) = steps[16] { XCTAssertEqual(e.format, .jpeg); XCTAssertEqual(e.dpi, 72) } else { XCTFail() }
        if case .makeSearchable(let o) = steps[1] { XCTAssertEqual(o.languages, ["en-US", "de-DE"]) } else { XCTFail() }
        XCTAssertFalse(BatchCommandLine.help.isEmpty)
    }
}
