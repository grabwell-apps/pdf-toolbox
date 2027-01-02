import AppKit
import PDFKit
import PDFToolboxCore

/// Self-tests for M18: the review of doubtful words starting on its own, and the OCR workspace (areas, reading
/// order, corrected text, templates, language groups, setups, projects, results, adding pages). Recognition uses
/// the fixed self-test engine; panels are answered by the recording gateway.
extension SelfTest {
    static func ocrWorkspaceTests(_ dir: URL, _ gw: RecordingGateway) throws {
        let url = dir.appendingPathComponent("workspace-scan.pdf")
        try scannedSample(pages: 2).write(to: url)
        let (doc, wc) = try makeController(url)
        defer { doc.close() }

        // Make Searchable can start the review afterwards (T-A4.92).
        let m = OCRModel(doc: doc, window: wc.window)
        m.engineOverride = SelfTestEngine()
        m.cleanup.autoRotate = false; m.cleanup.deskew = false
        m.reviewAfter = true
        var reviewed = false
        m.openReview = { reviewed = true }
        m.start(close: {})
        check(reviewed && AppModel.shared.settings.settings.ocr.reviewAfterOCR, "with “Review doubtful words afterwards”, the review starts on its own, and the choice is kept")
        doc.undoManager?.undo()
        AppModel.shared.settings.update { $0.ocr.reviewAfterOCR = false }

        AppModel.shared.readTextEngineOverride = SelfTestEngine()
        defer { AppModel.shared.readTextEngineOverride = nil }
        let w = OCRWorkspaceModel()
        w.start(with: doc)
        check(w.project.pages.count == 2 && w.project.pages.allSatisfy { $0.analysed && $0.recognised }, "the document's pages come in and are analysed and read at once")
        let found = w.project.pages[0].areas
        check(found.contains { $0.kind == .text && $0.text.contains("Scanned") }, "layout analysis finds the text area and its text is read")
        check(w.project.pages[0].warnings.contains { $0.contains("doubtful") }, "the warnings name doubtful words")

        // Areas: draw, change, move, delete (T-A4.70, T-A4.73).
        let before = w.project.pages[0].areas.count
        w.addArea(.table, rect: CGRect(x: 0.1, y: 0.1, width: 0.3, height: 0.2))
        check(w.project.pages[0].areas.count == before + 1 && w.area?.kind == .table, "an area drawn with the table tool is added and selected")
        w.updateArea { $0.kind = .barcode; $0.rotation = 90; $0.inverted = true; $0.languages = ["deu"] }
        check(w.area?.kind == .barcode && w.area?.rotation == 90 && w.area?.inverted == true && w.area?.languages == ["deu"], "an area's type, direction, light-on-dark and languages can be set")
        w.moveArea(w.selectedArea!, to: CGRect(x: 0.9, y: 0.9, width: 0.3, height: 0.2))
        check(w.area.map { $0.rect.maxX <= 1.0001 && $0.rect.maxY <= 1.0001 } == true, "a moved area stays on the page")
        w.deleteArea()
        check(w.project.pages[0].areas.count == before && w.selectedArea == nil, "Delete Area removes it")

        // Reading order by clicks (T-A4.71).
        w.clearAreas()
        w.addArea(.text, rect: CGRect(x: 0.05, y: 0.6, width: 0.4, height: 0.3))
        let a1 = w.selectedArea!
        w.addArea(.text, rect: CGRect(x: 0.55, y: 0.6, width: 0.4, height: 0.3))
        let a2 = w.selectedArea!
        w.tool = .order
        w.orderClick(a2); w.orderClick(a1)
        check(w.project.pages[0].areas.map(\.id) == [a2, a1] && w.tool == .select, "clicking every area with the order tool sets the reading order")
        w.automaticOrder()
        check(w.project.pages[0].areas.map(\.id) == [a1, a2], "Automatic Order puts the left column first")

        // Read, correct, and the text goes into the PDF (T-A4.63, T-A4.64).
        w.process(pages: [0], analyse: false)
        w.selectedArea = a1
        check(w.area?.text.contains("Scanned") == true && !w.words.isEmpty, "Read Page reads the areas drawn by hand")
        w.pickedWord = (0, 1)
        check(w.wordQuad() != nil && w.magnified() != nil, "a word picked in the text is found on the page and magnified")
        w.editText("Corrected words")
        check(w.area?.edited == true && w.area?.text == "Corrected words", "corrected text is kept and marked")
        w.process(pages: [0], analyse: false)
        check(w.project.pages[0].areas.first { $0.id == a1 }?.text == "Corrected words", "reading again keeps text corrected by hand")
        let out = try w.searchable()
        let pdfText = out.flatMap { PDFDocument(data: $0)?.page(at: 0)?.string } ?? ""
        check(pdfText.contains("Corrected") && pdfText.contains("words"), "the searchable PDF carries the corrected text")

        // Templates (T-A4.72).
        w.saveTemplate(name: "Two columns")
        check(AppModel.shared.settings.settings.ocr.areaTemplates.contains { $0.name == "Two columns" && $0.areas.count == 2 && $0.areas.allSatisfy { $0.text.isEmpty } },
              "a page's areas are saved as a template, without their text")
        w.applyTemplate(w.settings.areaTemplates.first { $0.name == "Two columns" }!, allPages: true)
        check(w.project.pages.allSatisfy { $0.areas.count == 2 && !$0.recognised }, "a template puts its areas on every page")

        // Language groups and setup files (T-A4.79, T-A4.87).
        w.settings.languageGroups = [OCRLanguageGroup(name: "Letters", languages: ["eng", "deu"])]
        w.remember()
        let setupURL = dir.appendingPathComponent("setup." + OCRSetupFile.fileExtension)
        gw.saveAnswers = [setupURL]
        w.exportSetup()
        check(FileManager.default.fileExists(atPath: setupURL.path), "Save OCR Setup writes the groups and templates to a file")
        w.settings.languageGroups = []; w.settings.areaTemplates = []
        gw.chooseAnswers = [[setupURL]]
        w.importSetup()
        check(w.settings.languageGroups.first?.languages == ["eng", "deu"] && w.settings.areaTemplates.count == 1, "Load OCR Setup brings them back")
        w.useGroup(w.settings.languageGroups[0])
        check(w.project.languages == ["eng", "deu"], "a language group sets the project's languages")

        // Projects (T-A4.67).
        w.recogniseAll()
        let projURL = dir.appendingPathComponent("letters." + OCRProject.fileExtension)
        gw.saveAnswers = [projURL]
        w.saveProject()
        let saved = w.project
        let w2 = OCRWorkspaceModel()
        w2.openProject(projURL)
        check(w2.project == saved && w2.pdf != nil, "a project keeps the pages, areas, text and languages")
        gw.chooseAnswers = [[dir]]
        w2.openProjectAsk()
        check(w2.message == L("This isn’t an OCR project, or a part of it is missing."), "a folder that isn't a project is refused")

        // Results.
        let pdfURL = dir.appendingPathComponent("recognised.pdf")
        gw.saveAnswers = [pdfURL]
        let b = gw.log.count
        w.saveSearchablePDF()
        check((PDFDocument(url: pdfURL)?.page(at: 1)?.string ?? "").contains("Scanned") && gw.log.dropFirst(b).contains("after-saving open recognised.pdf"),
              "Save › Searchable PDF writes the pages with their text and opens it")
        let txtURL = dir.appendingPathComponent("recognised.txt")
        gw.saveAnswers = [txtURL]
        w.exportText()
        check(((try? String(contentsOf: txtURL, encoding: .utf8)) ?? "").contains("\u{0C}"), "Save › Text writes the text, pages apart")
        w.applyToDocument()
        check((doc.pdf?.page(at: 0)?.string ?? "").contains("Scanned") && doc.undoManager?.undoActionName == L("OCR Workspace"),
              "Put Text in the Document adds the text layer as one undo step")

        // Adding pages reads them at once (T-A4.66, T-A4.68).
        let png = dir.appendingPathComponent("extra.png")
        if let img = PDFDocument(data: scannedSample())?.page(at: 0)?.thumbnail(of: NSSize(width: 600, height: 800), for: .cropBox),
           let tiff = img.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff), let d = rep.representation(using: .png, properties: [:]) {
            try d.write(to: png)
        }
        w.addPages([png, url])
        check(w.project.pages.count == 5 && w.project.pages[2...].allSatisfy(\.recognised), "pictures and PDFs added to the project are read at once")

        // Menus.
        let bar = MainMenu.build(target: AppDelegate())
        let tools = bar.items.first { $0.title == L("Tools") }?.submenu
        check(tools?.items.contains { $0.title == L("OCR Workspace…") } == true && tools?.items.contains { $0.title == L("Open in OCR Workspace") } == true,
              "Tools holds the OCR workspace commands")
        AppModel.shared.settings.update { $0.ocr.areaTemplates = []; $0.ocr.languageGroups = [] }
    }
}
