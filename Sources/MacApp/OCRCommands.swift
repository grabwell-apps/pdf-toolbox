import AppKit
import SwiftUI
import PDFKit
import PDFToolboxCore

// MARK: languages

/// OCR languages on this Mac: Vision's, plus Tesseract's downloaded data (T-A4.3).
final class OCRLanguageManager: ObservableObject {
    let store: TessdataStore
    @Published private(set) var installed: Set<String>
    @Published private(set) var downloading: Set<String> = []
    let visionSupported: Set<String>

    init(folder: URL, visionSupported: Set<String> = OCRLanguages.availableVision()) {
        store = TessdataStore(directory: folder)
        installed = store.installed()
        self.visionSupported = visionSupported
    }

    func refresh() { installed = store.installed() }

    /// Where a language is read: "Vision", "Tesseract", "Tesseract (download)" or "not available".
    func engineLabel(_ l: OCRLanguage) -> String {
        if let v = l.vision, visionSupported.contains(v) { return L("Built in") }
        guard TesseractBuild.available else { return L("Not available") }
        return installed.contains(l.id) ? L("Downloaded") : L("Download")
    }

    func choice(_ ids: [String]) -> OCRLanguages.Choice {
        OCRLanguages.choose(ids, visionSupported: visionSupported, tesseractBuilt: TesseractBuild.available, tesseractInstalled: installed)
    }

    /// The engine that reads `ids`, or nil when something is missing.
    func engine(_ ids: [String], ppi: Int) -> (OCREngine, [String])? {
        switch choice(ids) {
        case .vision(let codes): return (VisionOCREngine(), codes)
        case .needsTesseract: return nil
        case .tesseract(let codes):
            #if canImport(CTesseract)
            let tess = TesseractOCREngine(store: store, ppi: ppi)
            // Arabic-script languages also go through Vision's Arabic model; the more confident reading wins.
            if codes.contains(where: OCRLanguages.arabicScript.contains), visionSupported.contains("ar-SA"),
               let lang = codes.first(where: OCRLanguages.arabicScript.contains) {
                return (BestOfEngine([tess, VisionArabicScriptEngine(language: lang)]), codes)
            }
            return (tess, codes)
            #else
            return nil
            #endif
        }
    }

    /// Downloads language data through the gateway (the self-test answers from its script).
    func download(_ ids: [String], pack: TessdataStore.Pack, done: @escaping ([String]) -> Void) {
        var failed: [String] = []
        var left = ids.count
        guard left > 0 else { done([]); return }
        for id in ids {
            downloading.insert(id)
            AppModel.shared.gateway.post(TessdataStore.downloadURL(id, pack: pack), body: Data(), contentType: "") { [weak self] r in
                guard let self else { return }
                self.downloading.remove(id)
                switch r {
                case .success(let d): do { try self.store.install(id, data: d) } catch { failed.append(id) }
                case .failure: failed.append(id)
                }
                left -= 1
                if left == 0 { self.refresh(); done(failed) }
            }
        }
    }

    func remove(_ id: String) { try? store.remove(id); refresh() }
}

// MARK: spelling

/// macOS's spelling dictionaries (NSSpellChecker), for checking recognised words; only looked up, never taught.
final class SpellingDictionary: OCRDictionary {
    private var cache: [String: String?] = [:]

    /// The spell checker's language for a Tesseract or Vision code ("eng", "en-US"), or nil when it has none.
    func spellLanguage(_ code: String) -> String? {
        if let c = cache[code] { return c }
        let available = onMain { NSSpellChecker.shared.availableLanguages }
        var wanted = [code.replacingOccurrences(of: "-", with: "_")]
        if let l = OCRLanguages.language(code), let v = l.vision { wanted.append(v.replacingOccurrences(of: "-", with: "_")) }
        wanted.append(contentsOf: wanted.map { String($0.prefix { $0 != "_" }) })
        var found: String?
        for w in wanted where found == nil {
            found = available.first { $0 == w } ?? available.first { $0.hasPrefix(w + "_") && w.count == 2 }
        }
        cache[code] = found
        return found
    }

    func knows(_ word: String, language: String) -> Bool? {
        guard let lang = spellLanguage(language) else { return nil }
        return onMain {
            NSSpellChecker.shared.checkSpelling(of: word, startingAt: 0, language: lang, wrap: false, inSpellDocumentWithTag: 0, wordCount: nil).location == NSNotFound
        }
    }

    func guesses(for word: String, language: String) -> [String] {
        guard let lang = spellLanguage(language) else { return [] }
        return onMain {
            NSSpellChecker.shared.guesses(forWordRange: NSRange(location: 0, length: (word as NSString).length), in: word, language: lang, inSpellDocumentWithTag: 0) ?? []
        }
    }

    /// The spell checker belongs to the main thread.
    private func onMain<T>(_ f: () -> T) -> T { Thread.isMainThread ? f() : DispatchQueue.main.sync(execute: f) }
}

/// The self-test's dictionary: a fixed word list, so results never depend on the Mac's dictionaries.
struct SelfTestDictionary: OCRDictionary {
    var words: Set<String> = ["scanned", "letter", "letters", "invoice"]
    func knows(_ word: String, language: String) -> Bool? { words.contains(word.lowercased()) }
    func guesses(for word: String, language: String) -> [String] { words.filter { $0.hasPrefix(String(word.lowercased().prefix(3))) }.sorted() }
}

// MARK: Make Searchable

final class OCRModel: ObservableObject {
    enum Pages: String, CaseIterable { case all, current, range }
    @Published var languages: [String]
    @Published var pages: Pages = .all
    @Published var rangeText = ""
    @Published var mode: OCRProcessor.PageMode
    @Published var dpi: Double
    @Published var cleanup: ScanCleanup.Options
    @Published var straighten: Bool
    @Published var running = false
    @Published var progress = 0.0
    @Published var result: String?
    @Published var languageFilter = ""
    @Published var saveTextFile = AppModel.shared.settings.settings.ocr.saveTextFile
    @Published var reviewAfter = AppModel.shared.settings.settings.ocr.reviewAfterOCR
    /// Opens the review of doubtful words (the self-test records it instead).
    var openReview: (() -> Void)?
    /// Optimize Scanned Pages (T-A3.45): the same pass, then the scan compression; text recognition optional.
    let optimizeScans: Bool
    @Published var scanSettings: ScanOptimizeSettings
    var cancelled = false
    /// The self-test sets an engine of its own.
    var engineOverride: OCREngine?
    /// The spelling dictionary (the self-test's word list there).
    lazy var dictionary: OCRDictionary = AppModel.shared.isSelfTest ? SelfTestDictionary() : SpellingDictionary()
    let doc: PDFFileDocument
    weak var window: NSWindow?
    let languagesManager: OCRLanguageManager

    init(doc: PDFFileDocument, window: NSWindow?, optimizeScans: Bool = false) {
        self.doc = doc; self.window = window; self.optimizeScans = optimizeScans
        languagesManager = AppModel.shared.ocrLanguages
        let o = AppModel.shared.settings.settings.ocr.options
        scanSettings = AppModel.shared.settings.settings.scanOptimize
        languages = o.languages.isEmpty ? ["eng"] : o.languages
        mode = o.mode; dpi = o.dpi; cleanup = o.cleanup; straighten = o.straightenPages
        if optimizeScans { mode = .skipText; cleanup = scanSettings.cleanup; straighten = true }
    }

    var readsText: Bool { !optimizeScans || scanSettings.recognizeText }

    var options: OCRProcessor.Options {
        var o = OCRProcessor.Options()
        o.languages = languages; o.mode = mode; o.dpi = dpi; o.cleanup = cleanup; o.straightenPages = straighten
        o.addTextLayer = readsText
        o.checkSpelling = AppModel.shared.settings.settings.ocr.options.checkSpelling
        return o
    }

    func save() {
        AppModel.shared.settings.update { s in
            if self.optimizeScans {
                var ss = self.scanSettings
                ss.cleanup = self.cleanup
                s.scanOptimize = ss
                if self.readsText { s.ocr.options.languages = self.languages }
            } else {
                s.ocr.options = self.options
                s.ocr.saveTextFile = self.saveTextFile
                s.ocr.reviewAfterOCR = self.reviewAfter
            }
        }
    }

    func pageList(count: Int) throws -> [Int]? {
        switch pages {
        case .all: return nil
        case .current: return [doc.viewer?.currentPageIndex ?? 0]
        case .range: return try PageRange.parse(rangeText, pageCount: count).pages
        }
    }

    /// Checks, downloads what's missing, then reads the pages (in the background, or at once in the self-test).
    func start(close: @escaping () -> Void) {
        guard doc.editingAllowed(), doc.allow(L("changing the document"), { $0.canModify }), let f = try? doc.pdfFile() else { return }
        if PDFOptimizer.isSigned(f) {
            guard AppModel.shared.gateway.alert(String(format: L("“%@” is digitally signed"), doc.displayName),
                optimizeScans ? L("Optimizing scanned pages rewrites the file, so its signatures will no longer be valid. Optimize anyway?")
                    : L("Adding a text layer changes the pages, so its signatures will no longer be valid. Make it searchable anyway?"),
                buttons: [optimizeScans ? L("Optimize") : L("Make Searchable"), L("Cancel")], style: .warning, suppressionID: nil, window: window) == 0 else { return }
        }
        if engineOverride == nil, readsText, case .needsTesseract(let missing) = languagesManager.choice(languages) {
            let names = missing.compactMap { OCRLanguages.language($0)?.name }.joined(separator: ", ")
            guard TesseractBuild.available else {
                AppModel.shared.gateway.alert(L("These languages can’t be read in this version"), names, buttons: [L("OK")], style: .warning, suppressionID: nil, window: window)
                return
            }
            let pack = AppModel.shared.settings.settings.ocr.pack
            guard AppModel.shared.gateway.alert(String(format: L("Download %@?"), names),
                String(format: L("Reading these languages needs their language data from the Tesseract project (about %@ each). It is kept on this Mac for next time."), pack == .best ? "10–20 MB" : "1–5 MB"),
                buttons: [L("Download"), L("Cancel")], style: .informational, suppressionID: nil, window: window) == 0 else { return }
            running = true
            languagesManager.download(missing, pack: pack) { [weak self] failed in
                guard let self else { return }
                self.running = false
                if !failed.isEmpty {
                    AppModel.shared.gateway.alert(L("The language data couldn’t be downloaded"),
                        L("Check the internet connection and try again.") + " (" + failed.joined(separator: ", ") + ")", buttons: [L("OK")], style: .warning, suppressionID: nil, window: self.window)
                    return
                }
                self.start(close: close)
            }
            return
        }
        guard let data = doc.currentData else { return }
        let chosen: [Int]?
        do { chosen = try pageList(count: f.pageCount) } catch {
            AppModel.shared.gateway.alert(L("Check the page range"), "\(error)", buttons: [L("OK")], style: .warning, suppressionID: nil, window: window); return
        }
        var o = options
        o.pages = chosen
        let ppi = Int(dpi)
        let picked: (OCREngine, [String])? = !readsText ? (NoTextEngine(), languages)
            : engineOverride.map({ ($0, languages) }) ?? languagesManager.engine(languages, ppi: ppi)
        guard let (engine, codes) = picked else { return }
        o.languages = codes
        save()
        let password = doc.password
        let name = doc.displayName ?? ""
        let compression = optimizeScans ? scanSettings.compression : nil
        let dictionary = self.dictionary
        let window = self.window
        // A page that can't be read asks what to do (with "Ignore future errors").
        let ask: (Int, Error) -> OCRProcessor.PageErrorChoice = { page, error in
            let show = { () -> Int in
                AppModel.shared.gateway.alert(String(format: L("Page %d couldn’t be read"), page + 1), "\(error)",
                                              buttons: [L("Skip Page"), L("Ignore Future Errors"), L("Stop")], style: .warning, suppressionID: nil, window: window)
            }
            let a = Thread.isMainThread ? show() : DispatchQueue.main.sync(execute: show)
            return a == 1 ? .skipAll : a == 2 ? .stop : .skip
        }
        // Without reading or straightening there is nothing to render: go straight to the compression.
        let renderPass = readsText || cleanup.deskew || cleanup.autoRotate || cleanup.despeckle || cleanup.removeBackground
        running = true; progress = 0; result = nil; cancelled = false
        let work: () -> Result<(Data, OCRProcessor.Report, PDFOptimizer.Report?), Error> = { [weak self] in
            Result {
                let file = try PDFFile(data: data)
                if file.needsPassword, let pw = password { file.authenticate(password: pw) }
                var out = data
                var report = OCRProcessor.Report()
                if renderPass {
                    (out, report) = try OCRProcessor.makeSearchable(file, data: data, password: password, options: o, engine: engine, dictionary: dictionary, onPageError: ask,
                                                                   producer: AppInfo.producer, name: name) { done, total in
                        DispatchQueue.main.async { self?.progress = total == 0 ? 1 : Double(done) / Double(total) * (compression == nil ? 1 : 0.8) }
                        return !(self?.cancelled ?? true)
                    }
                }
                guard let c = compression else { return (out, report, nil) }
                let g = try PDFFile(data: out)
                if g.needsPassword, let pw = password { g.authenticate(password: pw) }
                let (smaller, cr) = try PDFOptimizer.optimize(g, data: out, options: c, producer: AppInfo.producer, name: name)
                return cr.newSize < out.count ? (smaller, report, cr) : (out, report, cr)
            }
        }
        if AppModel.shared.isSelfTest { finish(work(), close: close); return }
        DispatchQueue.global(qos: .userInitiated).async {
            let r = work()
            DispatchQueue.main.async { self.finish(r, close: close) }
        }
    }

    func finish(_ r: Result<(Data, OCRProcessor.Report, PDFOptimizer.Report?), Error>, close: () -> Void) {
        running = false
        if optimizeScans { finishOptimize(r); return }
        switch r {
        case .failure(let e):
            if let fail = e as? OCRProcessor.Failure, fail == .cancelled || { if case .stoppedAfterError = fail { return true }; return false }() {
                result = L("Stopped. Nothing was changed."); return
            }
            AppModel.shared.gateway.alert(String(format: L("“%@” couldn’t be made searchable"), doc.displayName), "\(e)", buttons: [L("OK")], style: .warning, suppressionID: nil, window: window)
        case .success(let (out, report, _)):
            if report.stoppedBecauseOfText {
                AppModel.shared.gateway.alert(L("This document already has text"),
                    String(format: L("%d of the chosen pages have text, so nothing was done. Choose “Skip pages with text” or “Read all pages again” to go on."), report.pagesWithText.count),
                    buttons: [L("OK")], style: .informational, suppressionID: nil, window: window)
                return
            }
            if report.pagesRead.isEmpty {
                AppModel.shared.gateway.alert(L("Every chosen page already has text"),
                    L("Nothing needed reading. To replace earlier recognised text, choose “Read all pages again”."),
                    buttons: [L("OK")], style: .informational, suppressionID: nil, window: window)
                return
            }
            doc.replaceData(out, actionName: L("Make Searchable"), keepView: true)
            var parts = [String(format: L("Read %d pages: %d words."), report.pagesRead.count, report.words)]
            if !report.suspects.isEmpty {
                parts.append(report.notInDictionary > 0
                    ? String(format: L("%d words may be wrong (%d not in the dictionary)."), report.suspects.count, report.notInDictionary)
                    : String(format: L("%d words may be wrong."), report.suspects.count))
            }
            if !report.pagesWithText.isEmpty, mode == .skipText { parts.append(String(format: L("%d pages already had text and were skipped."), report.pagesWithText.count)) }
            if !report.straightenedPages.isEmpty { parts.append(String(format: L("%d pages straightened."), report.straightenedPages.count)) }
            if !report.turnedPages.isEmpty { parts.append(String(format: L("%d pages turned upright."), report.turnedPages.count)) }
            if saveTextFile { parts.append(writeTextFile(report.lines)) }
            result = parts.joined(separator: " ")
            AppModel.shared.lastOCRReport = report
            for (k, v) in report.lines { doc.ocrLines[k] = v }
            // The review of doubtful words opens on its own when asked (T-A4.92).
            if reviewAfter, !report.suspects.isEmpty {
                close()
                if let o = openReview { o() }
                else if let wc = window?.windowController as? DocumentWindowController { DispatchQueue.main.async { wc.reviewRecognisedText(nil) } }
                return
            }
            if !report.failedPages.isEmpty {
                let list = report.failedPages.map { String($0.page + 1) }.joined(separator: ", ")
                result = (result ?? "") + " " + String(format: L("Not read: page %@ (the other pages are searchable)."), list)
            }
            if !report.readAtLowerResolution.isEmpty {
                result = (result ?? "") + " " + String(format: L("%d very large pages were read at a lower resolution."), report.readAtLowerResolution.count)
            }
        }
    }
}

extension OCRModel {
    /// Saves the recognised text next to the document (T-A4 sidecar text); returns the line for the result.
    func writeTextFile(_ lines: [Int: [OCRLine]]) -> String {
        guard let url = doc.fileURL else { return L("The text wasn’t saved as a file: save the document first.") }
        let target = OCRSettings.freeURL(next: url, ext: "txt")
        do {
            try OCRSettings.plainText(lines).write(to: target, atomically: true, encoding: .utf8)
            return String(format: L("Text saved as “%@”."), target.lastPathComponent)
        } catch {
            return String(format: L("The text couldn’t be saved: %@"), error.localizedDescription)
        }
    }

    func finishOptimize(_ r: Result<(Data, OCRProcessor.Report, PDFOptimizer.Report?), Error>) {
        switch r {
        case .failure(let e):
            if let fail = e as? OCRProcessor.Failure, fail == .cancelled || { if case .stoppedAfterError = fail { return true }; return false }() {
                result = L("Stopped. Nothing was changed."); return
            }
            AppModel.shared.gateway.alert(String(format: L("“%@” couldn’t be optimized"), doc.displayName), "\(e)", buttons: [L("OK")], style: .warning, suppressionID: nil, window: window)
        case .success(let (out, report, cr)):
            let original = doc.currentData?.count ?? 0
            let compressed = (cr?.scansLayered ?? 0) + (cr?.scansToBlackAndWhite ?? 0)
            let changed = compressed > 0 || (cr?.imagesToJBIG2 ?? 0) + (cr?.imagesToCCITT ?? 0) > 0 || !report.straightenedPages.isEmpty
                || !report.turnedPages.isEmpty || (readsText && report.words > 0)
            guard changed else {
                result = report.pagesWithText.isEmpty ? L("No scanned pages needed optimizing. The document was left as it is.")
                    : String(format: L("No scanned pages needed optimizing: %d pages have text and were skipped. The document was left as it is."), report.pagesWithText.count)
                return
            }
            doc.replaceData(out, actionName: L("Optimize Scanned Pages"), keepView: true)
            var parts: [String] = []
            if original > 0 {
                let pct = max(0, Double(original - out.count) / Double(original) * 100)
                parts.append(String(format: L("From %@ to %@ (%.0f%% smaller)."), CompressModel.size(original), CompressModel.size(out.count), pct))
            }
            if compressed > 0 { parts.append(String(format: L("%d scanned pages compressed (%d black and white, %d layered)."), compressed, cr?.scansToBlackAndWhite ?? 0, cr?.scansLayered ?? 0)) }
            if !report.pagesWithText.isEmpty { parts.append(String(format: L("%d pages have text and were skipped."), report.pagesWithText.count)) }
            if readsText, !report.pagesRead.isEmpty { parts.append(String(format: L("Text recognised on %d pages: %d words."), report.pagesRead.count, report.words)) }
            if !report.straightenedPages.isEmpty { parts.append(String(format: L("%d pages straightened."), report.straightenedPages.count)) }
            if !report.turnedPages.isEmpty { parts.append(String(format: L("%d pages turned upright."), report.turnedPages.count)) }
            result = parts.joined(separator: " ")
            if readsText {
                AppModel.shared.lastOCRReport = report
                for (k, v) in report.lines { doc.ocrLines[k] = v }
            }
            if !report.failedPages.isEmpty {
                let list = report.failedPages.map { String($0.page + 1) }.joined(separator: ", ")
                result = (result ?? "") + " " + String(format: L("Text in some of the pages couldn’t be recognised: page %@."), list)
            }
        }
    }
}

/// Optimize Scanned Pages (T-A3.45, T-A3.16): clean-up, optional text recognition and scan compression in one go.
struct OptimizeScannedDialog: View {
    @ObservedObject var model: OCRModel
    @ObservedObject var langs: OCRLanguageManager
    let close: () -> Void

    init(model: OCRModel, close: @escaping () -> Void) { self.model = model; self.langs = model.languagesManager; self.close = close }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(L("Optimize Scanned Pages")).font(.headline)
            Text(L("Makes scanned pages smaller and cleaner, and can make them searchable. Pages that have real text are skipped.")).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    Picker(L("Pages"), selection: $model.pages) {
                        Text(L("All")).tag(OCRModel.Pages.all)
                        Text(L("Current page")).tag(OCRModel.Pages.current)
                        Text(L("Range")).tag(OCRModel.Pages.range)
                    }.pickerStyle(.segmented)
                    if model.pages == .range { TextField(L("For example 1-3, 7"), text: $model.rangeText).textFieldStyle(.roundedBorder) }
                    GroupBox(L("Compression")) {
                        VStack(alignment: .leading, spacing: 4) {
                            Picker(L("Scanned pages"), selection: $model.scanSettings.scans) {
                                ForEach(PDFOptimizer.ScanMode.allCases, id: \.self) { m in Text(CompressDialog.scanText(m)).tag(m) }
                            }
                            Text(CompressDialog.scanHelp(model.scanSettings.scans)).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                            Picker(L("Black-and-white pictures"), selection: $model.scanSettings.monochrome) {
                                ForEach(PDFOptimizer.Monochrome.allCases.filter { JBIG2.available || $0 != .symbols }, id: \.self) { m in Text(CompressDialog.monoText(m)).tag(m) }
                            }
                            if model.scanSettings.monochrome == .symbols {
                                Text(L("Smallest, but characters that look alike may be stored once and shown as each other. Not for contracts, figures or forms."))
                                    .font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                            }
                            HStack {
                                Text(L("Small size")).font(.caption)
                                Slider(value: $model.scanSettings.quality, in: 0...1).frame(minWidth: 180)
                                Text(L("High quality")).font(.caption)
                            }
                        }.frame(maxWidth: .infinity, alignment: .leading)
                    }
                    GroupBox(L("Clean-up")) {
                        VStack(alignment: .leading, spacing: 4) {
                            Toggle(L("Straighten askew pages"), isOn: $model.cleanup.deskew)
                            Toggle(L("Turn sideways and upside-down pages upright"), isOn: $model.cleanup.autoRotate)
                            Toggle(L("Remove shadows and tinted paper (for reading the text)"), isOn: $model.cleanup.removeBackground)
                            Toggle(L("Remove specks (for reading the text)"), isOn: $model.cleanup.despeckle)
                        }.frame(maxWidth: .infinity, alignment: .leading)
                    }
                    Toggle(L("Recognise text (make searchable)"), isOn: $model.scanSettings.recognizeText)
                    if model.scanSettings.recognizeText {
                        let names = model.languages.compactMap { OCRLanguages.language($0)?.name }.joined(separator: ", ")
                        Text(String(format: L("Languages: %@ (change them in Make Searchable or in Settings)."), names.isEmpty ? "—" : names))
                            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                }
            }.frame(minHeight: 200, maxHeight: 460)
            if model.running { ProgressView(value: model.progress) }
            if let r = model.result { Text(r).font(.callout).fixedSize(horizontal: false, vertical: true) }
            HStack {
                Button(L("Defaults")) {
                    model.scanSettings = ScanOptimizeSettings()
                    model.cleanup = ScanOptimizeSettings().cleanup
                }
                Spacer()
                if model.running {
                    Button(L("Stop")) { model.cancelled = true }
                } else {
                    Button(model.result == nil ? L("Cancel") : L("Done")) { close() }.keyboardShortcut(.cancelAction)
                    Button(L("Optimize")) { model.start(close: close) }.keyboardShortcut(.defaultAction)
                }
            }
        }.padding(16).frame(minWidth: 480)
    }
}

struct OCRDialog: View {
    @ObservedObject var model: OCRModel
    @ObservedObject var langs: OCRLanguageManager
    let close: () -> Void

    init(model: OCRModel, close: @escaping () -> Void) { self.model = model; self.langs = model.languagesManager; self.close = close }

    var shownLanguages: [OCRLanguage] {
        let q = model.languageFilter.lowercased()
        let all = OCRLanguages.all.filter { q.isEmpty || $0.name.lowercased().contains(q) || model.languages.contains($0.id) }
        return all.sorted { (model.languages.contains($0.id) ? 0 : 1, $0.name) < (model.languages.contains($1.id) ? 0 : 1, $1.name) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(L("Make Searchable")).font(.headline)
            Text(L("Reads the text in scanned pages and adds it as an invisible layer, so the document can be searched and copied. The pictures stay as they are.")).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            GroupBox(L("Languages")) {
                VStack(alignment: .leading, spacing: 4) {
                    TextField(L("Find a language"), text: $model.languageFilter).textFieldStyle(.roundedBorder)
                    ScrollView {
                        VStack(alignment: .leading, spacing: 2) {
                            ForEach(shownLanguages) { l in
                                HStack {
                                    Toggle(l.name, isOn: Binding(get: { model.languages.contains(l.id) }, set: { on in
                                        if on { model.languages.append(l.id) } else { model.languages.removeAll { $0 == l.id } }
                                    }))
                                    Spacer()
                                    Text(langs.downloading.contains(l.id) ? L("Downloading…") : langs.engineLabel(l)).font(.caption).foregroundStyle(.secondary)
                                }
                            }
                        }
                    }.frame(minHeight: 120, maxHeight: 180)
                }
            }
            Picker(L("Pages"), selection: $model.pages) {
                Text(L("All")).tag(OCRModel.Pages.all)
                Text(L("Current page")).tag(OCRModel.Pages.current)
                Text(L("Range")).tag(OCRModel.Pages.range)
            }.pickerStyle(.segmented)
            if model.pages == .range { TextField(L("For example 1-3, 7"), text: $model.rangeText).textFieldStyle(.roundedBorder) }
            Picker(L("Pages that have text"), selection: $model.mode) {
                Text(L("Skip them")).tag(OCRProcessor.PageMode.skipText)
                Text(L("Read all pages again")).tag(OCRProcessor.PageMode.redoAll)
                Text(L("Stop if any page has text")).tag(OCRProcessor.PageMode.stopIfText)
            }
            Picker(L("Resolution"), selection: $model.dpi) {
                ForEach([150.0, 200, 300, 400, 600], id: \.self) { Text("\(Int($0)) ppi").tag($0) }
            }
            GroupBox(L("Before reading")) {
                VStack(alignment: .leading, spacing: 4) {
                    Toggle(L("Straighten askew pages"), isOn: $model.cleanup.deskew)
                    Toggle(L("Turn sideways and upside-down pages upright"), isOn: $model.cleanup.autoRotate)
                    Toggle(L("Remove shadows and tinted paper"), isOn: $model.cleanup.removeBackground)
                    Toggle(L("Remove specks"), isOn: $model.cleanup.despeckle)
                    Toggle(L("Fix the pages themselves (otherwise only the reading uses the cleaned copy)"), isOn: $model.straighten)
                        .help(L("Straightened and turned pages are shown level. Off keeps every page exactly as scanned."))
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
            Toggle(L("Also save the text as a text file next to the document"), isOn: $model.saveTextFile)
            Toggle(L("Review doubtful words afterwards"), isOn: $model.reviewAfter)
            if model.running { ProgressView(value: model.progress) }
            if let r = model.result { Text(r).font(.callout).fixedSize(horizontal: false, vertical: true) }
            HStack {
                Spacer()
                if model.running {
                    Button(L("Stop")) { model.cancelled = true }
                } else {
                    Button(model.result == nil ? L("Cancel") : L("Done")) { close() }.keyboardShortcut(.cancelAction)
                    Button(L("Make Searchable")) { model.start(close: close) }.keyboardShortcut(.defaultAction).disabled(model.languages.isEmpty)
                }
            }
        }.padding(16).frame(minWidth: 460)
    }
}

// MARK: Review recognised text

/// Doubtful words of the last OCR run, to correct, accept or mark as not text (T-A4.2, T-A4.46).
final class OCRReviewModel: ObservableObject {
    struct Item: Identifiable, Equatable { let id = UUID(); let page: Int; let line: Int; let word: Int }
    @Published var lines: [Int: [OCRLine]]
    @Published var items: [Item] = []
    @Published var index = 0
    @Published var edit = ""
    @Published private(set) var changedPages = Set<Int>()
    let doc: PDFFileDocument
    let threshold: Float
    let dictionary: OCRDictionary
    let languages: [String]

    init(doc: PDFFileDocument, threshold: Float = AppModel.shared.settings.settings.ocr.options.suspectBelow, dictionary: OCRDictionary? = nil) {
        self.doc = doc; self.threshold = threshold
        self.dictionary = dictionary ?? (AppModel.shared.isSelfTest ? SelfTestDictionary() : SpellingDictionary())
        let langs = AppModel.shared.settings.settings.ocr.options.languages
        languages = langs.isEmpty ? ["eng"] : langs
        lines = doc.ocrLines
        rebuild()
    }

    /// The dictionary's suggestions for the current word (up to five).
    var suggestions: [String] {
        guard let i = current, word(i).notInDictionary, let form = OCRSpelling.lookupForm(word(i).text) else { return [] }
        var seen = Set<String>()
        let all = languages.flatMap { dictionary.guesses(for: form, language: $0) }.filter { seen.insert($0).inserted }
        // Keep the punctuation around the word: "Letterr," → "Letter,".
        let text = word(i).text
        return all.prefix(5).map { text.replacingOccurrences(of: form, with: $0) }
    }

    func rebuild() {
        items = lines.keys.sorted().flatMap { p in
            (lines[p] ?? []).enumerated().flatMap { (li, l) in
                l.words.enumerated().compactMap { (wi, w) in w.confidence < threshold || w.notInDictionary ? Item(page: p, line: li, word: wi) : nil }
            }
        }
        index = min(index, max(0, items.count - 1))
        edit = current.map { word($0).text } ?? ""
    }

    var current: Item? { items.indices.contains(index) ? items[index] : nil }
    func word(_ i: Item) -> OCRWord { lines[i.page]![i.line].words[i.word] }

    /// A picture of the word from its page, a little larger than the word.
    func picture(_ i: Item) -> NSImage? {
        guard let page = doc.pdf?.page(at: i.page) else { return nil }
        let b = page.bounds(for: .cropBox)
        let turned = page.rotation % 180 != 0
        let shown = NSSize(width: turned ? b.height : b.width, height: turned ? b.width : b.height)
        let scale = 3.0
        let img = page.thumbnail(of: NSSize(width: shown.width * scale, height: shown.height * scale), for: .cropBox)
        let q = word(i).quad
        let xs = q.map { $0.x * img.size.width }, ys = q.map { $0.y * img.size.height }
        let pad = (ys.max()! - ys.min()!) * 0.4
        let r = NSRect(x: xs.min()! - pad, y: ys.min()! - pad, width: xs.max()! - xs.min()! + 2 * pad, height: ys.max()! - ys.min()! + 2 * pad)
        let out = NSImage(size: r.size)
        out.lockFocus()
        img.draw(in: NSRect(origin: .zero, size: r.size), from: r, operation: .copy, fraction: 1)
        out.unlockFocus()
        return out
    }

    func step(_ d: Int) { guard !items.isEmpty else { return }; index = (index + d + items.count) % items.count; edit = word(items[index]).text }

    /// Takes the typed text (or accepts the word as it is) and moves on.
    func accept() {
        guard let i = current else { return }
        var l = lines[i.page]!
        let t = edit.trimmingCharacters(in: .whitespaces)
        if t.isEmpty { notText(); return }
        l[i.line].words[i.word].text = t
        l[i.line].words[i.word].confidence = 1
        l[i.line].words[i.word].notInDictionary = false
        lines[i.page] = l
        changedPages.insert(i.page)
        rebuild()
    }

    /// The word isn't text (a smudge, a picture): it leaves the text layer.
    func notText() {
        guard let i = current else { return }
        var l = lines[i.page]!
        l[i.line].words.remove(at: i.word)
        if l[i.line].words.isEmpty { l.remove(at: i.line) }
        lines[i.page] = l
        changedPages.insert(i.page)
        rebuild()
    }

    /// Writes the corrected text layer for the changed pages (one undo step).
    @discardableResult
    func apply() -> Bool {
        guard !changedPages.isEmpty else { return true }
        var o = OCRProcessor.Options()
        o.mode = .redoAll
        o.pages = changedPages.sorted()
        o.replacementLines = lines.filter { changedPages.contains($0.key) }
        let pages = changedPages
        let ok = doc.changeDocument(L("Correct Recognised Text")) { f in
            try OCRProcessor.makeSearchable(f, data: self.doc.currentData ?? Data(), password: self.doc.password, options: o,
                                            engine: SelfTestEngineNone(), producer: AppInfo.producer, name: self.doc.displayName ?? "").data
        }
        if ok { for p in pages { doc.ocrLines[p] = lines[p] }; changedPages = [] }
        return ok
    }
}

/// Never asked to read: corrections bring their own words.
struct SelfTestEngineNone: OCREngine {
    var name: String { "None" }
    func recognize(_ image: CGImage, languages: [String]) throws -> [OCRLine] { [] }
}

struct OCRReviewView: View {
    @ObservedObject var model: OCRReviewModel
    let close: () -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(L("Review Recognised Text")).font(.headline)
            if let i = model.current {
                Text(String(format: L("Word %d of %d to check · page %d · %.0f%% sure"), model.index + 1, model.items.count, i.page + 1, model.word(i).confidence * 100)
                     + (model.word(i).notInDictionary ? " · " + L("not in the dictionary") : ""))
                    .font(.caption).foregroundStyle(.secondary)
                if let img = model.picture(i) {
                    Image(nsImage: img).resizable().interpolation(.high).aspectRatio(contentMode: .fit).frame(maxWidth: .infinity, maxHeight: 90)
                        .background(Color.white).border(Color.secondary.opacity(0.4))
                }
                TextField(L("Recognised as"), text: $model.edit).textFieldStyle(.roundedBorder).onSubmit { model.accept() }
                let guesses = model.suggestions
                if !guesses.isEmpty {
                    HStack {
                        Text(L("Suggestions:")).font(.caption).foregroundStyle(.secondary)
                        ForEach(guesses, id: \.self) { g in Button(g) { model.edit = g }.controlSize(.small) }
                    }
                }
                HStack {
                    Button(L("Previous")) { model.step(-1) }
                    Button(L("Next")) { model.step(1) }
                    Spacer()
                    Button(L("Not Text")) { model.notText() }
                    Button(L("Accept")) { model.accept() }.keyboardShortcut(.defaultAction)
                }
            } else {
                Text(L("No doubtful words left.")).foregroundStyle(.secondary)
            }
            HStack {
                Text(model.changedPages.isEmpty ? "" : String(format: L("%d pages changed"), model.changedPages.count)).font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button(L("Cancel")) { close() }.keyboardShortcut(.cancelAction)
                Button(L("Apply")) { if model.apply() { close() } }.disabled(model.changedPages.isEmpty)
            }
        }.padding(16).frame(minWidth: 440)
    }
}

// MARK: Reduce File Size

final class CompressModel: ObservableObject {
    @Published var settings: CompressSettings
    @Published var useTarget = false
    @Published var targetText = ""
    @Published var running = false
    @Published var result: String?
    @Published var estimate: String?
    @Published var progress = 0.0
    var cancelled = false
    let doc: PDFFileDocument
    weak var window: NSWindow?

    init(doc: PDFFileDocument, window: NSWindow?) {
        self.doc = doc; self.window = window
        settings = AppModel.shared.settings.settings.compress
        useTarget = settings.targetMB != nil
        targetText = settings.targetMB.map { String(format: "%g", $0) } ?? ""
    }

    var originalSize: Int { doc.currentData?.count ?? 0 }

    func compute() throws -> (Data, PDFOptimizer.Report, Bool) {
        guard let data = doc.currentData else { throw PageToolError.noPages }
        let f = try PDFFile(data: data)
        if f.needsPassword, let pw = doc.password { f.authenticate(password: pw) }
        if useTarget, let mb = Double(targetText.replacingOccurrences(of: ",", with: ".")), mb > 0 {
            let r = try PDFOptimizer.optimize(f, data: data, toTarget: Int(mb * 1_000_000), producer: AppInfo.producer, name: doc.displayName, progress: tick)
            return (r.data, r.report, r.met)
        }
        let r = try PDFOptimizer.optimize(f, data: data, options: settings.effectiveOptions, producer: AppInfo.producer, name: doc.displayName, progress: tick)
        return (r.data, r.report, true)
    }

    /// Runs with the current settings at once (the self-test checks Stop with it).
    func tickForTest() { running = true; finish(Result { try self.compute() }) }

    /// Progress from the worker thread; false asks the optimiser to stop.
    func tick(_ v: Double) -> Bool {
        if Thread.isMainThread { progress = v } else { DispatchQueue.main.async { self.progress = v } }
        return !cancelled
    }

    /// The size the current settings give, computed only when asked.
    func calculate() {
        estimate = L("Calculating…")
        let run = { [self] in Result { try self.compute() } }
        let show: (Result<(Data, PDFOptimizer.Report, Bool), Error>) -> Void = { [weak self] r in
            guard let self else { return }
            switch r {
            case .success(let (d, _, _)): self.estimate = String(format: L("About %@ (now %@)"), Self.size(d.count), Self.size(self.originalSize))
            case .failure(let e): self.estimate = "\(e)"
            }
        }
        if AppModel.shared.isSelfTest { show(run()); return }
        DispatchQueue.global(qos: .userInitiated).async { let r = run(); DispatchQueue.main.async { show(r) } }
    }

    static func size(_ n: Int) -> String { ByteCountFormatter.string(fromByteCount: Int64(n), countStyle: .file) }

    /// After a large file was reduced, offers to reduce large files on every save (T-A3.59; asked once).
    func offerReduceOnSave(originalSize: Int) {
        let s = AppModel.shared.settings.settings.compress
        let mb = CompressSettings.reduceOnSaveThresholdMB
        guard s.reduceOnSaveAboveMB == nil, !s.reduceOnSaveDeclined, Double(originalSize) > mb * 1_000_000 else { return }
        let answer = AppModel.shared.gateway.alert(String(format: L("Always reduce size while saving files larger than %.0f MB?"), mb),
            L("Files larger than that are reduced with the settings you just used each time they are saved. Signed files are never reduced this way. You can turn this off in Settings › Advanced."),
            buttons: [L("Always Reduce"), L("Not Now")], style: .informational, suppressionID: nil, window: window)
        AppModel.shared.settings.update { $0.compress.reduceOnSaveAboveMB = answer == 0 ? mb : nil; $0.compress.reduceOnSaveDeclined = answer != 0 }
    }

    func start() {
        guard doc.editingAllowed(), doc.allow(L("changing the document"), { $0.canModify }), let f = try? doc.pdfFile() else { return }
        if PDFOptimizer.isSigned(f) {
            guard AppModel.shared.gateway.alert(String(format: L("“%@” is digitally signed"), doc.displayName),
                L("Reducing the file size rewrites the file, so its signatures will no longer be valid. Reduce it anyway?"),
                buttons: [L("Reduce Size"), L("Cancel")], style: .warning, suppressionID: nil, window: window) == 0 else { return }
        }
        var s = settings
        s.targetMB = useTarget ? Double(targetText.replacingOccurrences(of: ",", with: ".")) : nil
        AppModel.shared.settings.update { $0.compress = s }
        running = true; result = nil; progress = 0; cancelled = false
        let run = { [self] in Result { try self.compute() } }
        if AppModel.shared.isSelfTest { finish(run()); return }
        DispatchQueue.global(qos: .userInitiated).async { let r = run(); DispatchQueue.main.async { self.finish(r) } }
    }

    func finish(_ r: Result<(Data, PDFOptimizer.Report, Bool), Error>) {
        running = false
        switch r {
        case .failure(PDFOptimizer.Stopped.byUser):
            result = L("Stopped. Nothing was changed.")
        case .failure(let e):
            AppModel.shared.gateway.alert(String(format: L("“%@” couldn’t be made smaller"), doc.displayName), "\(e)", buttons: [L("OK")], style: .warning, suppressionID: nil, window: window)
        case .success(let (out, report, met)):
            // Not smaller: keep the document as it is.
            if report.notSmaller {
                result = L("This document can’t be made smaller with these settings. It was left as it is.")
                return
            }
            doc.replaceData(out, actionName: L("Reduce File Size"), keepView: true)
            var text = String(format: L("From %@ to %@ (%.0f%% smaller)."), Self.size(report.originalSize), Self.size(report.newSize), report.savedPercent)
            if report.imagesDownsampled + report.imagesReencoded > 0 {
                text += " " + String(format: L("%d pictures made smaller."), report.imagesDownsampled + report.imagesReencoded)
            }
            if report.fontsSubset > 0 {
                text += " " + String(format: L("%d embedded fonts cut down to the characters used."), report.fontsSubset)
            }
            if report.scansToBlackAndWhite + report.scansLayered > 0 {
                text += " " + String(format: L("%d scanned pages compressed (%d black and white, %d layered)."),
                                     report.scansToBlackAndWhite + report.scansLayered, report.scansToBlackAndWhite, report.scansLayered)
            }
            if report.imagesToJBIG2 + report.imagesToCCITT - report.scansToBlackAndWhite > 0 {
                text += " " + String(format: L("%d black-and-white pictures recompressed."), report.imagesToJBIG2 + report.imagesToCCITT - report.scansToBlackAndWhite)
            }
            if !met { text += " " + L("It couldn’t be brought down to the size you asked for; this is the smallest it gets.") }
            result = text
            offerReduceOnSave(originalSize: report.originalSize)
        }
    }
}

struct CompressDialog: View {
    @ObservedObject var model: CompressModel
    let close: () -> Void

    static func scanText(_ m: PDFOptimizer.ScanMode) -> String {
        switch m {
        case .keep: return L("Treat like other pictures")
        case .blackAndWhite: return L("Black and white")
        case .layered: return L("Layered (sharp text, small background)")
        case .automatic: return L("Automatic")
        }
    }
    static func scanHelp(_ m: PDFOptimizer.ScanMode) -> String {
        switch m {
        case .keep: return L("Pages that are one big picture are downsampled and compressed like any picture.")
        case .blackAndWhite: return L("Scanned pages become black and white: much smaller; greys and colours are lost.")
        case .layered: return L("Text stays sharp at full resolution over a low-resolution background, so colour is kept.")
        case .automatic: return L("Black and white for scans that already are; layered for scans with colour or greys. Pages with real text are never changed this way.")
        }
    }
    static func monoText(_ m: PDFOptimizer.Monochrome) -> String {
        switch m {
        case .keep: return L("Leave as they are")
        case .lossless: return JBIG2.available ? L("JBIG2, lossless") : L("Group 4, lossless")
        case .symbols: return L("JBIG2, shared shapes (smallest)")
        case .ccitt: return L("CCITT Group 4 (opens everywhere)")
        }
    }

    func presetText(_ p: PDFOptimizer.Preset) -> (String, String) {
        switch p {
        case .low: return (L("Smallest"), L("72 ppi pictures, strong compression: for the screen and e-mail."))
        case .medium: return (L("Balanced"), L("150 ppi pictures, medium compression: good on screen, fine for office printers."))
        case .high: return (L("High quality"), L("300 ppi pictures, light compression: for printing."))
        case .lossless: return (L("Lossless"), L("Pictures keep every pixel; only compression that loses nothing."))
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(L("Reduce File Size")).font(.headline)
            Text(String(format: L("Now %@."), CompressModel.size(model.originalSize))).font(.caption).foregroundStyle(.secondary)
            Toggle(L("Aim for a size"), isOn: $model.useTarget)
            if model.useTarget {
                HStack { TextField(L("Size"), text: $model.targetText).frame(width: 80); Text("MB") }
            } else {
                Picker(L("Quality"), selection: $model.settings.preset) {
                    ForEach(PDFOptimizer.Preset.allCases, id: \.self) { p in Text(presetText(p).0).tag(p) }
                }.pickerStyle(.segmented).disabled(model.settings.custom)
                Text(presetText(model.settings.preset).1).font(.caption).foregroundStyle(.secondary)
                Toggle(L("Custom settings"), isOn: $model.settings.custom)
                if model.settings.custom {
                    GroupBox {
                        VStack(alignment: .leading, spacing: 4) {
                            Toggle(L("Downsample pictures"), isOn: $model.settings.options.downsample)
                            HStack {
                                Text(L("to"))
                                TextField("", value: $model.settings.options.targetPPI, format: .number).frame(width: 60)
                                Text(L("ppi, when above"))
                                TextField("", value: $model.settings.options.downsampleAbove, format: .number).frame(width: 50)
                                Text("×")
                            }.disabled(!model.settings.options.downsample)
                            Toggle(L("JPEG compression"), isOn: Binding(get: { model.settings.options.jpegQuality != nil },
                                                                     set: { model.settings.options.jpegQuality = $0 ? 0.6 : nil }))
                            if let q = model.settings.options.jpegQuality {
                                Slider(value: Binding(get: { q }, set: { model.settings.options.jpegQuality = $0 }), in: 0.1...1) { Text(L("Quality")) }
                            }
                            Toggle(L("Compress uncompressed data"), isOn: $model.settings.options.compressStreams)
                            Toggle(L("Subset embedded fonts (keep only the characters used)"), isOn: $model.settings.options.subsetFonts)
                        }.frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
            GroupBox(L("Scanned pages and black-and-white pictures")) {
                VStack(alignment: .leading, spacing: 4) {
                    Picker(L("Scanned pages"), selection: $model.settings.options.scans) {
                        ForEach(PDFOptimizer.ScanMode.allCases, id: \.self) { m in Text(Self.scanText(m)).tag(m) }
                    }.disabled(!model.settings.custom && model.settings.preset == .lossless)
                    Text(Self.scanHelp(model.settings.options.scans)).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    Picker(L("Black-and-white pictures"), selection: $model.settings.options.monochrome) {
                        ForEach(PDFOptimizer.Monochrome.allCases.filter { JBIG2.available || $0 != .symbols }, id: \.self) { m in Text(Self.monoText(m)).tag(m) }
                    }
                    if model.settings.options.monochrome == .symbols {
                        Text(L("Smallest, but characters that look alike may be stored once and shown as each other. Not for contracts, figures or forms."))
                            .font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
            GroupBox(L("Also remove")) {
                VStack(alignment: .leading, spacing: 4) {
                    Toggle(L("Page thumbnails"), isOn: $model.settings.options.removeThumbnails)
                    Toggle(L("Application data (private data of other editors)"), isOn: $model.settings.options.removePrivateData)
                    Toggle(L("Alternate pictures"), isOn: $model.settings.options.removeAlternateImages)
                    Toggle(L("Document information and metadata"), isOn: $model.settings.options.removeMetadata)
                    Toggle(L("JavaScript"), isOn: $model.settings.options.removeJavaScript)
                    Toggle(L("Attached files"), isOn: $model.settings.options.removeAttachments)
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
            HStack {
                Button(L("Audit Space Usage…")) { (model.doc.windowControllers.first as? DocumentWindowController)?.showProperties(nil, tab: .advanced) }
                Button(L("Calculate Size")) { model.calculate() }
                if let e = model.estimate { Text(e).font(.caption).foregroundStyle(.secondary) }
            }
            if model.running { ProgressView(value: model.progress) }
            if let r = model.result { Text(r).font(.callout).fixedSize(horizontal: false, vertical: true) }
            HStack {
                Spacer()
                if model.running {
                    Button(L("Stop")) { model.cancelled = true }
                } else {
                    Button(model.result == nil ? L("Cancel") : L("Done")) { close() }.keyboardShortcut(.cancelAction)
                    Button(L("Reduce Size")) { model.start() }.keyboardShortcut(.defaultAction)
                }
            }
        }.padding(16).frame(minWidth: 460)
    }
}

// MARK: commands

extension DocumentWindowController {
    @objc func makeSearchable(_ s: Any?) {
        guard let d = pdfDoc else { return }
        let m = OCRModel(doc: d, window: window)
        DialogPresenter.present(on: window) { close in OCRDialog(model: m, close: close) }
    }

    @objc func reviewRecognisedText(_ s: Any?) {
        guard let d = pdfDoc else { return }
        guard !d.ocrLines.isEmpty else {
            AppModel.shared.gateway.alert(L("Nothing to review"), L("Make the document searchable first; its doubtful words can then be checked here."),
                                          buttons: [L("OK")], style: .informational, suppressionID: nil, window: window)
            return
        }
        let m = OCRReviewModel(doc: d)
        DialogPresenter.present(on: window) { close in OCRReviewView(model: m, close: close) }
    }

    @objc func optimizeScannedPages(_ s: Any?) {
        guard let d = pdfDoc else { return }
        let m = OCRModel(doc: d, window: window, optimizeScans: true)
        DialogPresenter.present(on: window) { close in OptimizeScannedDialog(model: m, close: close) }
    }

    @objc func reduceFileSize(_ s: Any?) {
        guard let d = pdfDoc else { return }
        let m = CompressModel(doc: d, window: window)
        DialogPresenter.present(on: window) { close in CompressDialog(model: m, close: close) }
    }
}

extension DocumentWindowController {
    /// The Tools window's Sign tile: the Signatures pane, which offers drawn and certificate signatures.
    func signToolFromCatalog() { showSignaturesPane(nil) }
}
