import AppKit
import SwiftUI
import PDFKit
import PDFToolboxCore

/// Search across many PDFs (T-A1.56): all open documents, or every PDF in a folder (with its subfolders if asked).
/// Protected PDFs are skipped and counted: their text is never read without the password.
final class FolderSearchModel: ObservableObject {
    enum Scope: String, CaseIterable { case open, folder }
    struct Hit: Identifiable, Equatable { let id = UUID(); let url: URL; let page: Int; let context: String }

    @Published var scope: Scope = .open
    @Published var folder: URL?
    @Published var subfolders = true
    @Published var text = ""
    @Published var matchCase = false
    @Published var wholeWords = false
    @Published var hits: [Hit] = []
    @Published var status = ""
    @Published var running = false
    private var cancelled = false
    var openDocumentURLs: () -> [URL] = { NSDocumentController.shared.documents.compactMap(\.fileURL) }
    var openHit: (Hit, String) -> Void = { _, _ in }

    func files() -> [URL] {
        switch scope {
        case .open: return openDocumentURLs()
        case .folder:
            guard let f = folder else { return [] }
            return Self.pdfs(in: f, subfolders: subfolders)
        }
    }

    static func pdfs(in folder: URL, subfolders: Bool) -> [URL] {
        let opts: FileManager.DirectoryEnumerationOptions = subfolders ? [.skipsHiddenFiles, .skipsPackageDescendants]
            : [.skipsHiddenFiles, .skipsSubdirectoryDescendants, .skipsPackageDescendants]
        guard let e = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil, options: opts) else { return [] }
        return e.compactMap { $0 as? URL }.filter { $0.pathExtension.lowercased() == "pdf" }
            .sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
    }

    /// The search itself, without the window (also used by the self-test).
    static func search(_ urls: [URL], text: String, matchCase: Bool, wholeWords: Bool,
                       isCancelled: () -> Bool = { false }) -> (hits: [Hit], searched: Int, skipped: Int) {
        var hits: [Hit] = [], searched = 0, skipped = 0
        for u in urls {
            if isCancelled() { break }
            guard let doc = PDFDocument(url: u) else { skipped += 1; continue }
            if doc.isLocked { skipped += 1; continue }
            searched += 1
            for sel in doc.findString(text, withOptions: matchCase ? [] : [.caseInsensitive]) {
                if wholeWords && !DocumentWindowController.isWholeWord(sel) { continue }
                guard let page = sel.pages.first else { continue }
                let ctx = sel.copy() as! PDFSelection
                ctx.extendForLineBoundaries()
                hits.append(Hit(url: u, page: doc.index(for: page),
                                context: (ctx.string ?? "").replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespaces)))
            }
        }
        return (hits, searched, skipped)
    }

    func run() {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty, !running else { return }
        let urls = files()
        if urls.isEmpty { status = scope == .open ? L("No documents are open.") : L("Choose a folder with PDFs."); return }
        hits = []; running = true; cancelled = false
        status = String(format: L("Searching %d files…"), urls.count)
        let mc = matchCase, ww = wholeWords
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let r = Self.search(urls, text: t, matchCase: mc, wholeWords: ww) { self?.cancelled ?? true }
            DispatchQueue.main.async {
                guard let self else { return }
                self.hits = r.hits; self.running = false
                self.status = Self.summary(hits: r.hits.count, files: Set(r.hits.map(\.url)).count, searched: r.searched, skipped: r.skipped)
            }
        }
    }
    func cancel() { cancelled = true }

    static func summary(hits: Int, files: Int, searched: Int, skipped: Int) -> String {
        var s = String(format: L("%d matches in %d of %d files."), hits, files, searched)
        if skipped > 0 { s += " " + String(format: L("%d protected or unreadable files were skipped."), skipped) }
        return s
    }
}

struct FolderSearchView: View {
    @ObservedObject var model: FolderSearchModel
    @State private var selection: FolderSearchModel.Hit.ID?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                TextField(L("Text to find"), text: $model.text).onSubmit { model.run() }
                if model.running { Button(L("Stop")) { model.cancel() } } else { Button(L("Search")) { model.run() }.keyboardShortcut(.defaultAction) }
            }
            HStack(spacing: 16) {
                Picker(L("Look in"), selection: $model.scope) {
                    Text(L("Open documents")).tag(FolderSearchModel.Scope.open)
                    Text(L("A folder")).tag(FolderSearchModel.Scope.folder)
                }.fixedSize()
                if model.scope == .folder {
                    Button(model.folder?.lastPathComponent ?? L("Choose Folder…")) {
                        if let u = AppModel.shared.gateway.chooseItems(folders: true, types: [], multiple: false)?.first { model.folder = u }
                    }
                    Toggle(L("Include subfolders"), isOn: $model.subfolders)
                }
            }
            HStack(spacing: 16) {
                Toggle(L("Match case"), isOn: $model.matchCase)
                Toggle(L("Whole words"), isOn: $model.wholeWords)
            }
            List(model.hits, selection: $selection) { h in
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(h.url.lastPathComponent) — " + String(format: L("page %d"), h.page + 1)).font(.headline)
                    Text(h.context).lineLimit(2).foregroundColor(.secondary)
                }
                .contentShape(Rectangle())
                .onTapGesture(count: 2) { model.openHit(h, model.text) }
            }
            .frame(minHeight: 160)
            Text(model.status).font(.caption).foregroundColor(.secondary)
        }
        .padding(16)
        .frame(minWidth: 480, minHeight: 360)
    }
}
