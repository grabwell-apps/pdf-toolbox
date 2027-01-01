import AppKit
import PDFKit
import PDFToolboxCore

/// Self-tests for M9: export, create from files, Office through the (recorded) installed apps, standards and print
/// production. Save panels are answered with paths in the self-test's folder; Office apps are pretended by the gateway.
extension SelfTest {
    static func convertTests(_ dir: URL, _ gw: RecordingGateway) throws {
        let url = dir.appendingPathComponent("convert.pdf")
        try samplePDF(pages: 3).write(to: url)
        let (doc, wc) = try makeController(url)
        doc.undoManager?.groupsByEvent = false
        guard let ctx = wc.pageContext else { check(false, "the document has a page context"); return }
        func f() -> PDFFile? { try? doc.pdfFile() }

        // Export: Word, text and page pictures go where the save panel says.
        let out = dir.appendingPathComponent("export", isDirectory: true)
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        let word = ExportModel(doc: doc, ctx: ctx, format: .word, window: wc.window)
        gw.saveAnswers = [out.appendingPathComponent("convert.docx")]
        var b = gw.log.count
        check(word.run() && FileManager.default.fileExists(atPath: out.appendingPathComponent("convert.docx").path), "Export to Word writes a .docx")
        check(gw.log.dropFirst(b).contains("save-panel convert.docx") && gw.log.dropFirst(b).contains("after-saving reveal convert.docx"),
              "export asks where to save and shows the file afterwards")
        if let d = try? Data(contentsOf: out.appendingPathComponent("convert.docx")) { check(d.prefix(2) == Data("PK".utf8), "the .docx is a zip package") }
        let txt = ExportModel(doc: doc, ctx: ctx, format: .text, window: wc.window)
        txt.target = PageTarget(choice: .typed, text: "2")
        gw.saveAnswers = [out.appendingPathComponent("page2.txt")]
        check(txt.run(), "Export to text runs on chosen pages")
        let t = (try? String(contentsOf: out.appendingPathComponent("page2.txt"), encoding: .utf8)) ?? ""
        check(t.contains("bravo") && !t.contains("alpha"), "the text holds only the chosen page")
        let pics = ExportModel(doc: doc, ctx: ctx, format: .images, window: wc.window)
        gw.saveAnswers = [out.appendingPathComponent("pages.png")]
        check(pics.run() && pics.result.contains("3"), "page pictures are one file per page")
        gw.saveAnswers = []
        check(!ExportModel(doc: doc, ctx: ctx, format: .html, window: wc.window).run(), "cancelling the save panel writes nothing")

        // Create PDF from files: text and a PDF combine into one new document with a bookmark per file.
        let note = dir.appendingPathComponent("note.txt"); try "Self-test note for create".write(to: note, atomically: true, encoding: .utf8)
        let other = dir.appendingPathComponent("other.pdf"); try samplePDF(pages: 2).write(to: other)
        let c = CreateFromFilesModel()
        var opened: [PDFFile] = []
        c.openNew = { opened.append($0); return nil }
        gw.chooseAnswers = [[note, other]]
        c.choose()
        check(c.files == [note, other], "Add Files takes the chosen files in order")
        c.run()
        check(opened.count == 1 && opened.first?.pageCount == 3, "combining makes one PDF from all the files")
        if let o = opened.first, let pd = PDFDocument(data: Data(o.bytes)) {
            check(pd.outlineRoot?.numberOfChildren == 2 && (pd.page(at: 0)?.string ?? "").contains("Self-test note"), "each file gets a bookmark; text becomes real text")
        }
        c.combine = false; opened = []; c.run()
        check(opened.count == 2, "without combining each file becomes its own document")

        // Picture layout from the window: two pictures on one paper page, labelled, with bookmarks.
        func png(_ name: String) throws -> URL {
            let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 40, pixelsHigh: 30, bitsPerSample: 8, samplesPerPixel: 3, hasAlpha: false,
                                       isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
            let u = dir.appendingPathComponent(name); try rep.representation(using: .png, properties: [:])!.write(to: u); return u
        }
        let pc = CreateFromFilesModel(); var pg: [PDFFile] = []
        pc.openNew = { pg.append($0); return nil }
        pc.add([try png("one.png"), try png("two.png")])
        check(pc.kinds == [.image], "the window knows the list holds pictures")
        pc.images.sizing = .paper; pc.images.rows = 2; pc.imageLabels = true; pc.images.bookmarks = true
        pc.run()
        if let p = pg.first, let pd = PDFDocument(data: Data(p.bytes)) {
            check(pd.pageCount == 1 && (pd.page(at: 0)?.string ?? "").contains("two.png") && pd.outlineRoot?.numberOfChildren == 2,
                  "pictures share a page as set, with labels and a bookmark each")
        } else { check(false, "pictures share a page as set, with labels and a bookmark each") }

        // New Blank Document with a size and page count.
        var bs = PageSetup(); bs.paper = PaperSize("Custom", 300, 400)
        if let bd = AppDelegate.makeBlank(bs, pages: 3) {
            check(bd.pdf?.pageCount == 3 && Int(bd.pdf?.page(at: 0)?.bounds(for: .mediaBox).width ?? 0) == 300, "a blank document has the chosen size and pages")
            bd.close()
        } else { check(false, "a blank document has the chosen size and pages") }

        // Office: pretend Word is installed; its PDF comes back. Denied automation asks, then can be skipped.
        let docx = dir.appendingPathComponent("letter.docx"); try Data("not really Word".utf8).write(to: docx)
        gw.officeApps = ["com.microsoft.Word"]; gw.officePDF = samplePDF(pages: 1)
        let o = CreateFromFilesModel(); var got: [PDFFile] = []
        o.openNew = { got.append($0); return nil }
        o.add([docx]); b = gw.log.count; o.run()
        check(got.count == 1 && gw.log.dropFirst(b).contains("applescript com.microsoft.Word"), "a Word file is converted by the installed Word")
        gw.officeErrors = ["com.microsoft.Word": -1743]
        gw.buttonAnswers = [0, 2]; got = []; b = gw.log.count; o.run()
        let l = Array(gw.log.dropFirst(b))
        check(l.contains("alert Allow access to the office app") && l.contains("automation-settings") && got.isEmpty && o.report.contains { $0.contains("skipped") },
              "denied automation asks to open System Settings, then Skip leaves the file out")
        gw.officeErrors = [:]; gw.officeApps = []; gw.officePDF = nil

        // Append files to the open document.
        let ap = CreateFromFilesModel(); ap.appendTo = doc; ap.add([other]); ap.run()
        check(doc.pdf?.pageCount == 5 && doc.undoManager?.undoActionName == "Append Files", "Append Files adds the pages at the end, in one undo step")
        doc.undoManager?.undo()
        check(doc.pdf?.pageCount == 3, "appending can be undone")

        // New from clipboard: text on the clipboard becomes a new PDF (never the real clipboard).
        gw.clipboard = "Clipboard words for the self-test"
        let before = NSDocumentController.shared.documents.count
        (NSApp.delegate as? AppDelegate ?? AppDelegate()).newFromClipboard(nil)
        let made = NSDocumentController.shared.documents.last as? PDFFileDocument
        check(NSDocumentController.shared.documents.count == before + 1 && (made?.pdf?.page(at: 0)?.string ?? "").contains("Clipboard words"),
              "New from Clipboard makes a PDF from copied text")
        made?.close()
        gw.clipboard = nil; b = gw.log.count
        (NSApp.delegate as? AppDelegate ?? AppDelegate()).newFromClipboard(nil)
        check(gw.log.dropFirst(b).contains("alert The clipboard has nothing to make a PDF from"), "an empty clipboard says so")

        // Standards: check, convert to PDF/A-2b (fonts embedded), report saved; one undo step.
        let s = StandardsModel(doc: doc, mode: .check, standard: .pdfa2b, window: wc.window)
        s.check()
        check(s.report?.meets == false, "an ordinary PDF doesn't meet PDF/A-2b")
        let conv = StandardsModel(doc: doc, mode: .convert, standard: .pdfa2b, window: wc.window)
        conv.convert()
        check(conv.report?.meets == true && conv.pending == nil && conv.error.isEmpty, "converting to PDF/A-2b meets the standard")
        check(f().map { StandardClaims.read($0).summary.contains("PDF/A-2b") } == true && doc.undoManager?.undoActionName == "Convert to PDF/A-2b",
              "the document claims PDF/A-2b, in one undo step")
        gw.saveAnswers = [dir.appendingPathComponent("report.html")]
        conv.saveReport("html")
        check(((try? String(contentsOf: dir.appendingPathComponent("report.html"), encoding: .utf8)) ?? "").contains("PDF/A-2b"), "the report saves as a web page")
        wc.removeStandardClaims(nil)
        check(f().map { StandardClaims.read($0).isEmpty } == true, "Remove Standard Claims takes the claim away")

        // Print production: greyscale, printer marks, rasterise, recolour, scanner effect.
        let grey = PrintToolModel(tool: .convertColours, doc: doc, ctx: ctx, window: wc.window)
        check(grey.apply() && doc.undoManager?.undoActionName == "Convert Colours", "Convert Colours runs as one undo step")
        let marks = PrintToolModel(tool: .printerMarks, doc: doc, ctx: ctx, window: wc.window)
        let w0 = doc.pdf?.page(at: 0)?.bounds(for: .mediaBox).width ?? 0
        check(marks.apply() && (doc.pdf?.page(at: 0)?.bounds(for: .mediaBox).width ?? 0) > w0, "printer marks enlarge the page around the trim box")
        doc.undoManager?.undo()
        let r = PrintToolModel(tool: .rasterise, doc: doc, ctx: ctx, window: wc.window)
        r.target = PageTarget(choice: .typed, text: "1"); r.raster.dpi = 72
        check(r.apply() && (doc.pdf?.page(at: 0)?.string ?? "").isEmpty && (doc.pdf?.page(at: 1)?.string ?? "").contains("bravo"),
              "rasterising page 1 turns only that page into a picture")
        let rc = PrintToolModel(tool: .recolour, doc: doc, ctx: ctx, window: wc.window)
        rc.target = PageTarget(choice: .typed, text: "2")
        check(rc.apply() && (doc.pdf?.page(at: 1)?.string ?? "").contains("bravo"), "recolouring keeps the text as text")
        let sc = PrintToolModel(tool: .scannerEffect, doc: doc, ctx: ctx, window: wc.window)
        sc.target = PageTarget(choice: .typed, text: "3"); sc.scanner.quality = .low
        check(sc.apply() && (doc.pdf?.page(at: 2)?.string ?? "").isEmpty, "the scanner effect turns the page into a picture")
        let ef = PrintToolModel(tool: .embedFonts, doc: doc, ctx: ctx, window: wc.window)
        check(ef.missingFonts.allSatisfy { $0.name != "" }, "Embed Fonts lists the fonts that aren't embedded")

        // Structure browser: read only, shows the catalog and the fonts.
        if let file = f() {
            let sb = StructureBrowserModel(file: file, name: doc.displayName)
            check(!sb.rows.isEmpty && sb.rows.contains { $0.node.key.contains("Root") || $0.node.summary.contains("Catalog") }, "the structure browser starts at the trailer and catalog")
        }

        // PDF version.
        if let file = f(), let (d, _) = try? StandardsConvert.setVersion(file, to: "1.4", producer: AppInfo.producer) {
            check((try? PDFFile(data: d))?.version == "1.4", "the PDF version can be set")
        }

        // A file that forbids copying isn't exported without its permissions password.
        var ps = Protection.Settings(level: .aes256)
        ps.permissions = PDFPermissions(printing: .highResolution, changes: .none, copying: false)
        let locked = try Protection.protect(try PDFFile(data: samplePDF(pages: 1)), name: "p", settings: ps, userPassword: "", ownerPassword: "boss", producer: AppInfo.producer)
        let lurl = dir.appendingPathComponent("nocopy.pdf"); try locked.write(to: lurl)
        let (ld, lwc) = try makeController(lurl)
        gw.answers = [nil]; b = gw.log.count
        lwc.exportDocument(ExportFormat.text)
        check(gw.log.dropFirst(b).contains { $0.hasPrefix("ask ") } && !gw.log.dropFirst(b).contains { $0.hasPrefix("save-panel") },
              "export of a file that forbids copying asks for the permissions password; without it nothing is exported")
        ld.close()

        // The Tools window opens the M8 and M9 tools.
        check(["watermark", "pageNumbers", "toImages", "fromImages", "toOffice", "fromOffice", "pdfa"].allSatisfy { id in ToolCatalog.available.contains { $0.id == id } },
              "the M8 and M9 tools are in the Tools window")
        doc.close()
    }
}
