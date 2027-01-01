import SwiftUI
import UniformTypeIdentifiers
import PDFToolboxCore

/// What the start window shows and does; the app delegate supplies the actions.
final class StartModel: ObservableObject {
    enum ListKind: String, CaseIterable { case recent, favourites, history }
    @Published var list: ListKind = .recent
    @Published var filter = ""
    @Published var query = ""
    @Published var revision = 0
    var openPanel: () -> Void = {}
    var openURLPrompt: () -> Void = {}
    var openFiles: ([URL]) -> Void = { _ in }
    var runTool: (String) -> Void = { _ in }
    var runCommand: (CommandItem) -> Void = { _ in }
    var commandItems: () -> [CommandItem] = { [] }

    init() {
        AppModel.shared.library.onChange = { [weak self] in DispatchQueue.main.async { self?.revision += 1 } }
    }
    var library: FileLibrary { AppModel.shared.library }
    var recent: [LibraryEntry] { _ = revision; return library.recent(filter: filter) }
    var favourites: [LibraryEntry] { _ = revision; return library.favourites.filter { filter.isEmpty || $0.name.lowercased().contains(filter.lowercased()) } }
    var history: [(FileLibrary.Period, [LibraryEntry])] { _ = revision; return library.history() }
    var results: [CommandItem] { query.isEmpty ? [] : CommandSearch.search(commandItems(), query: query, limit: 8) }

    func open(_ e: LibraryEntry) {
        if let u = library.resolve(e) { openFiles([u]) }
        else if AppModel.shared.gateway.alert(String(format: L("“%@” can’t be found"), e.name),
                                              L("It may have been moved, renamed or deleted, or its disk isn’t connected."),
                                              buttons: [L("Remove from List"), L("Keep")], style: .warning, suppressionID: nil, window: nil) == 0 {
            library.remove(e.path)
        }
    }
}

struct StartView: View {
    @ObservedObject var model: StartModel
    @State private var dropping = false

    var body: some View {
        HSplitView {
            filesColumn.frame(minWidth: 300, idealWidth: 360)
            toolsColumn.frame(minWidth: 340, idealWidth: 480)
        }
        .frame(minWidth: 680, minHeight: 460)
    }

    // MARK: left: open, drop zone, recent / favourites / history (T-A15.1, T-A15.5–7)

    var filesColumn: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(AppInfo.name).font(.title.bold())
            dropZone
            HStack {
                Button(L("Open…")) { model.openPanel() }.keyboardShortcut("o")
                Button(L("Open from Web Address…")) { model.openURLPrompt() }
            }
            Picker("", selection: $model.list) {
                Text(L("Recent")).tag(StartModel.ListKind.recent)
                Text(L("Favourites")).tag(StartModel.ListKind.favourites)
                Text(L("History")).tag(StartModel.ListKind.history)
            }.pickerStyle(.segmented).labelsHidden()
            TextField(L("Filter by name"), text: $model.filter).textFieldStyle(.roundedBorder)
            fileList
        }
        .padding(16)
    }

    var dropZone: some View {
        RoundedRectangle(cornerRadius: 12)
            .strokeBorder(style: StrokeStyle(lineWidth: 2, dash: [6]))
            .foregroundColor(dropping ? .accentColor : .secondary.opacity(0.5))
            .background(RoundedRectangle(cornerRadius: 12).fill(dropping ? Color.accentColor.opacity(0.08) : .clear))
            .overlay(VStack(spacing: 6) {
                Image(systemName: "doc.badge.plus").font(.system(size: 28))
                Text(L("Drop PDF files here")).foregroundColor(.secondary)
            })
            .frame(height: 110)
            .onDrop(of: [.fileURL], isTargeted: $dropping) { providers in
                var urls: [URL] = []
                let group = DispatchGroup()
                for p in providers {
                    group.enter()
                    _ = p.loadObject(ofClass: URL.self) { u, _ in if let u { urls.append(u) }; group.leave() }
                }
                group.notify(queue: .main) { model.openFiles(urls) }
                return true
            }
    }

    @ViewBuilder var fileList: some View {
        switch model.list {
        case .recent: entries(model.recent, empty: L("Files you open appear here."))
        case .favourites: entries(model.favourites, empty: L("Right-click a recent file and choose Add to Favourites."))
        case .history:
            List {
                ForEach(model.history, id: \.0) { period, items in
                    Section(period.title) { ForEach(items) { row($0) } }
                }
            }.overlay(model.history.isEmpty ? Text(L("No history yet.")).foregroundColor(.secondary) : nil)
        }
    }

    func entries(_ e: [LibraryEntry], empty: String) -> some View {
        List(e) { row($0) }.overlay(e.isEmpty ? Text(empty).foregroundColor(.secondary).multilineTextAlignment(.center).padding() : nil)
    }

    func row(_ e: LibraryEntry) -> some View {
        HStack {
            Image(systemName: e.pinned ? "pin.fill" : "doc.richtext").foregroundColor(e.pinned ? .orange : .secondary)
            VStack(alignment: .leading) {
                Text(e.name).lineLimit(1).truncationMode(.middle)
                Text(e.url.deletingLastPathComponent().path).font(.caption).foregroundColor(.secondary).lineLimit(1).truncationMode(.head)
            }
            Spacer()
            if e.favourite { Image(systemName: "star.fill").foregroundColor(.yellow) }
        }
        .contentShape(Rectangle())
        .onTapGesture(count: 2) { model.open(e) }
        .help(e.path)
        .contextMenu {
            Button(L("Open")) { model.open(e) }
            Button(e.pinned ? L("Unpin") : L("Pin to Top")) { model.library.setPinned(e.path, !e.pinned) }
            Button(e.favourite ? L("Remove from Favourites") : L("Add to Favourites")) { model.library.setFavourite(e.path, !e.favourite) }
            Button(L("Show in Finder")) { AppModel.shared.gateway.reveal([e.url]) }
            Divider()
            Button(L("Remove from List")) { model.library.remove(e.path) }
        }
    }

    // MARK: right: command search and tools (T-A15.2, T-A15.3)

    var toolsColumn: some View {
        VStack(alignment: .leading, spacing: 12) {
            TextField(L("Search commands, tools, settings and files (⌘K)"), text: $model.query)
                .textFieldStyle(.roundedBorder)
                .onSubmit { if let f = model.results.first { model.runCommand(f) } }
            if !model.results.isEmpty {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(model.results) { r in
                        Button { model.runCommand(r) } label: {
                            HStack { Text(r.title); Spacer(); Text(kindTitle(r.kind)).font(.caption).foregroundColor(.secondary) }
                        }.buttonStyle(.plain).padding(.vertical, 3)
                    }
                }.padding(8).background(RoundedRectangle(cornerRadius: 8).fill(Color.secondary.opacity(0.08)))
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    ForEach(ToolCatalog.grouped(), id: \.0) { cat, tools in
                        Text(cat.title).font(.headline)
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 190), spacing: 10)], spacing: 10) {
                            ForEach(tools) { tile($0) }
                        }
                    }
                    Text(L("More tools are added with each version: page tools, security, annotations, forms, signatures, OCR, compression, conversion, redaction and comparison."))
                        .font(.footnote).foregroundColor(.secondary)
                }
            }
        }
        .padding(16)
    }

    func tile(_ t: ToolInfo) -> some View {
        Button { model.runTool(t.id) } label: {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: t.symbol).font(.system(size: 22)).frame(width: 30).foregroundColor(.accentColor)
                VStack(alignment: .leading, spacing: 3) {
                    Text(t.title).font(.body.weight(.semibold)).multilineTextAlignment(.leading)
                    Text(t.summary).font(.caption).foregroundColor(.secondary).multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            .padding(10)
            .frame(maxWidth: .infinity, minHeight: 64, alignment: .topLeading)
            .background(RoundedRectangle(cornerRadius: 10).fill(Color.secondary.opacity(0.08)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(t.title)
        .accessibilityHint(t.summary)
    }

    func kindTitle(_ k: CommandItem.Kind) -> String {
        switch k { case .tool: return L("Tool"); case .command: return L("Command"); case .setting: return L("Setting"); case .file: return L("Recent file") }
    }
}
