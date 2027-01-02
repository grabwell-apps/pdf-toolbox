import AppKit
import PDFKit
import PDFToolboxCore

/// Self-tests for M19: the print menu entry (written into a scratch folder, never ~/Library), the inbox, the Print
/// Assistant's list, saving with names, clashes, joining, automations, control codes and the command after saving.
extension SelfTest {
    static func printTests(_ dir: URL, _ gw: RecordingGateway) throws {
        let root = dir.appendingPathComponent("print", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let m = PrintAssistantModel()
        m.servicesFolder = root.appendingPathComponent("PDF Services")
        m.staging = root.appendingPathComponent("staging")
        var shown = 0, opened: [String] = []
        m.showWindow = { shown += 1 }
        m.openDocument = { j, d in opened.append("\(j.name):\(PDFDocument(data: d)?.pageCount ?? 0)") }
        try? FileManager.default.removeItem(at: m.inbox)

        // The entry in the print dialog (T-A9.75).
        m.installService()
        let script = m.servicesFolder.appendingPathComponent(PrintJobs.serviceName(appName: AppInfo.name))
        check(m.serviceInstalled && FileManager.default.isExecutableFile(atPath: script.path), "Add to Print Dialog writes an executable PDF Services entry")
        check(((try? String(contentsOf: script, encoding: .utf8)) ?? "").contains(m.staging.path), "the entry hands printed PDFs to the app's hand-over folder")
        check(PrintJobs.isPrivateFolder(m.staging), "the hand-over folder is private to this user")
        // A job the entry left there moves into the inbox and shows up (the print sandbox can't write the inbox).
        let staged = "staged-\(UUID().uuidString.prefix(6))"
        try samplePDF(pages: 1).write(to: m.staging.appendingPathComponent(staged + ".pdf"))
        try "Staged\nSafari\n".write(to: m.staging.appendingPathComponent(staged + ".info"), atomically: true, encoding: .utf8)
        m.checkInbox()
        check(m.jobs.contains { $0.title == "Staged" && $0.app == "Safari" } && ((try? FileManager.default.contentsOfDirectory(atPath: m.staging.path)) ?? ["x"]).isEmpty,
              "a job left in the hand-over folder moves into the inbox with its title and app")
        m.jobs.filter { $0.title == "Staged" }.forEach(PrintJobs.discard)
        m.jobs.removeAll { $0.title == "Staged" }
        shown = 0
        m.removeService()
        check(!m.serviceInstalled && !FileManager.default.fileExists(atPath: script.path), "Remove takes the entry out")

        // A job arrives: it goes to the assistant.
        func arrive(_ pages: Int, title: String, app: String = "TextEdit", extra: String? = nil) throws {
            try FileManager.default.createDirectory(at: m.inbox, withIntermediateDirectories: true)
            let id = "job-\(UUID().uuidString.prefix(6))"
            var data = samplePDF(pages: pages)
            if let extra {
                let f = try PDFFile(data: data)
                let codes = SelfTest.codePage(extra)
                data = try PageTools.merge([PageInput(file: f, name: "a"), PageInput(file: try PDFFile(data: codes), name: "b")], producer: "T")
            }
            try data.write(to: m.inbox.appendingPathComponent(id + ".pdf"))
            try "\(title)\n\(app)\n".write(to: m.inbox.appendingPathComponent(id + ".info"), atomically: true, encoding: .utf8)
        }
        m.settings = PrintSettings()
        m.settings.folder = root.path
        m.settings.nameTemplate = "{title} {date:yyyy}"
        try arrive(2, title: "Notes.txt - TextEdit")
        m.checkInbox()
        let year = Calendar.current.component(.year, from: Date())
        check(m.jobs.count == 1 && m.jobs[0].name == "Notes \(year)" && m.jobs[0].app == "TextEdit" && shown == 1,
              "a printed document appears in the assistant, named from the template, and the window comes forward")
        m.checkInbox()
        check(m.jobs.count == 1, "a job already listed isn't added twice")

        // Rename, order, sort (T-A9.79).
        try arrive(1, title: "Agenda")
        m.checkInbox()
        m.rename(m.jobs[1].id, to: "Agenda: final")
        check(m.jobs[1].name == "Agenda- final", "renaming keeps the name valid for a file")
        m.selection = [m.jobs[1].id]
        m.move(-1)
        check(m.jobs[0].name == "Agenda- final", "Move Up changes the order")
        m.sortByName()
        check(m.jobs.map(\.name) == ["Agenda- final", "Notes \(year)"], "Sort by name")
        check(m.example().hasSuffix(".pdf") && m.preview(m.jobs[0]) != nil, "the settings show an example name and the list a preview")

        // Join and save (T-A9.80), then the clash choice numbers the second file (T-A9.76).
        m.selection = []
        m.saveCombined()
        let joined = root.appendingPathComponent("Agenda- final.pdf")
        check(PDFDocument(url: joined)?.pageCount == 3 && m.jobs.isEmpty, "Join and Save puts every job into one PDF, named after the first")
        check(((try? FileManager.default.contentsOfDirectory(atPath: m.inbox.path)) ?? []).isEmpty, "saved jobs leave the inbox")
        try arrive(1, title: "Agenda: final")
        m.checkInbox()
        m.settings.clash = .number
        m.saveSelected(askWhere: false)
        check(FileManager.default.fileExists(atPath: root.appendingPathComponent("Agenda- final \(year).pdf").path),
              "Save writes into the chosen folder under the template's name")
        try arrive(1, title: "Agenda: final")
        m.checkInbox()
        m.settings.clash = .append
        m.saveSelected(askWhere: false)
        check(PDFDocument(url: root.appendingPathComponent("Agenda- final \(year).pdf"))?.pageCount == 2, "“Add the pages at its end” appends to the existing file")
        try arrive(1, title: "Agenda: final")
        m.checkInbox()
        m.settings.clash = .ask
        gw.saveAnswers = [root.appendingPathComponent("Other.pdf")]
        let b = gw.log.count
        m.saveSelected(askWhere: false)
        check(gw.log.dropFirst(b).contains { $0.hasPrefix("save-panel") } && FileManager.default.fileExists(atPath: root.appendingPathComponent("Other.pdf").path),
              "“Ask for another name” asks when the file exists")

        // Automatic saving, open afterwards, the command after saving (T-A9.75, T-A14.30).
        m.settings.after = .saveAutomatically
        m.settings.clash = .number
        m.settings.openAfterSaving = true
        m.settings.commandAfterSaving = "cp \"$1\" ~/Backup"
        let b2 = gw.log.count
        try arrive(1, title: "Receipt")
        m.checkInbox()
        check(FileManager.default.fileExists(atPath: root.appendingPathComponent("Receipt \(year).pdf").path) && m.jobs.isEmpty, "with “Save it automatically”, the job is saved without the assistant")
        check(gw.log.dropFirst(b2).contains("after-saving open Receipt \(year).pdf") && gw.log.dropFirst(b2).contains("process zsh"),
              "the saved file opens, and the command after saving runs")
        m.settings.openAfterSaving = false; m.settings.commandAfterSaving = ""

        // Open as a new document.
        m.settings.after = .openInApp
        try arrive(2, title: "Letter")
        m.checkInbox()
        check(opened == ["Letter \(year):2"], "with “Open it as a new document”, the job opens and leaves the inbox")

        // Control codes and an automation (T-A9.78, T-A10.25).
        let lib = AutomationLibrary(url: AppModel.shared.dataFolder.appendingPathComponent("Automations.json"))
        var l2 = lib; l2.automations.append(Automation(name: "Print reverse", steps: [.reversePages])); try l2.save()
        m.settings.after = .assistant
        m.settings.controlCodes = true
        m.settings.automation = "Print reverse"
        try arrive(2, title: "Invoice", extra: "@@filename:Invoice 42@@ @@action:save@@ @@title:Invoice for March@@")
        m.checkInbox()
        let inv = root.appendingPathComponent("Invoice 42.pdf")
        let d = PDFDocument(url: inv)
        check(d?.pageCount == 2, "codes name and save the job, and the page of codes is left out")
        check(d?.page(at: 0)?.string?.contains("Page 2") == true, "the automation runs on the printed PDF before it is saved")
        check(d?.documentAttributes?[PDFDocumentAttribute.titleAttribute] as? String == "Invoice for March", "codes set the document's properties")
        try lib.save()
        m.settings.automation = ""; m.settings.controlCodes = false

        // Added by hand; removed after asking.
        let extra = root.appendingPathComponent("hand.pdf")
        try samplePDF(pages: 1).write(to: extra)
        m.addFiles([extra])
        check(m.jobs.count == 1 && m.jobs[0].name.hasPrefix("hand") && FileManager.default.fileExists(atPath: extra.path), "PDFs added by hand join the list; the original stays")
        m.selection = [m.jobs[0].id]
        gw.buttonAnswers = [0]
        m.removeSelected()
        check(m.jobs.isEmpty && gw.log.last == "alert Remove this printed document?", "Remove asks first")

        m.remember()
        check(AppModel.shared.settings.settings.printing.after == .assistant, "the settings are kept")
        let bar = MainMenu.build(target: AppDelegate())
        check(bar.items.first { $0.title == L("File") }?.submenu?.items.contains { $0.title == L("Print Assistant…") } == true, "File › Print Assistant…")
        AppModel.shared.settings.update { $0.printing = PrintSettings() }
    }

    /// A page with only control codes on it.
    static func codePage(_ text: String) -> Data {
        let data = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: 595, height: 842)
        let ctx = CGContext(consumer: CGDataConsumer(data: data)!, mediaBox: &box, nil)!
        ctx.beginPDFPage(nil)
        let s = NSAttributedString(string: text, attributes: [.font: CTFontCreateWithName("Helvetica" as CFString, 9, nil)])
        ctx.textPosition = CGPoint(x: 20, y: 800)
        CTLineDraw(CTLineCreateWithAttributedString(s), ctx)
        ctx.endPDFPage(); ctx.closePDF()
        return data as Data
    }
}
