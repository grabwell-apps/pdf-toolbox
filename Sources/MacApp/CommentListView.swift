import AppKit
import SwiftUI
import PDFToolboxCore

/// The comment list in the sidebar (T-A8.84–T-A8.90): grouped, filtered and searchable, with replies, status and
/// check marks, and the list actions.
final class CommentListModel: ObservableObject {
    weak var controller: CommentController?
    @Published var groups: [CommentList.Group] = []
    @Published var filter = CommentList.Filter() { didSet { reload(); controller?.applyVisibility() } }
    @Published var grouping: CommentList.Grouping = AppModel.shared.settings.settings.comments.listGrouping {
        didSet { AppModel.shared.settings.update { $0.comments.listGrouping = grouping }; reload() }
    }
    @Published var selection: Set<String> = []
    @Published var collapsed: Set<String> = []
    @Published var total = 0
    @Published var shown = 0
    /// Comments the filter leaves out are hidden on the page too.
    var filterHidesOnPage: Bool { filter.isActive }
    private(set) var list = CommentList([])

    func reload() {
        guard let c = controller else { return }
        list = c.commentList
        let pageLabel: (Int) -> String = { i in
            if let l = c.pdfView?.document?.page(at: i)?.label, !l.isEmpty, l != String(i + 1) { return String(format: L("Page %@ (%d)"), l, i + 1) }
            return String(format: L("Page %d"), i + 1)
        }
        groups = list.groups(by: grouping, filter: filter, pageLabel: pageLabel)
        total = list.topLevel.count
        shown = groups.reduce(0) { $0 + $1.items.count }
    }

    func click(_ a: Annotation, extend: Bool) {
        guard let c = controller else { return }
        if extend { c.select(selection.contains(a.id) ? c.selection.filter { $0 != a.id } : c.selection + [a.id]) }
        else { c.select([a.id], scrollTo: true) }
    }

    var selectedAnnotations: [Annotation] { list.all.filter { selection.contains($0.id) } }

    /// Selects the pages that hold the selected comments in the thumbnails (T-A8.90).
    func selectPagesOfComments() {
        guard let c = controller, let d = c.pdfView?.document else { return }
        let pages = Set(selectedAnnotations.map(\.page)).compactMap { d.page(at: $0) }
        c.wc?.sidebar.thumbnails.pdfView = c.pdfView
        c.wc?.sidebar.show(.thumbnails)
        if let first = pages.first { c.pdfView?.go(to: first) }
    }
}

struct CommentListView: View {
    @ObservedObject var model: CommentListModel
    @State private var search = ""
    @State private var replyText: [String: String] = [:]

    var body: some View {
        VStack(spacing: 6) {
            HStack(spacing: 6) {
                TextField(L("Search comments"), text: $search)
                    .textFieldStyle(.roundedBorder)
                    .onChange(of: search) { _, v in model.filter.text = v }
                Menu {
                    Picker(L("Group by"), selection: $model.grouping) {
                        ForEach(CommentList.Grouping.allCases, id: \.self) { Text(L($0.title)).tag($0) }
                    }
                    Divider()
                    filterMenu
                } label: { Image(systemName: model.filter.isActive ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle") }
                    .menuStyle(.borderlessButton).fixedSize()
                    .help(L("Group and filter comments"))
                Menu {
                    Button(L("Show All Comments")) { model.controller?.setCommentsShown(true) }
                    Button(L("Hide All Comments")) { model.controller?.setCommentsShown(false) }
                    Divider()
                    Button(L("Open All Pop-ups")) { model.controller?.setPopups(open: true) }
                    Button(L("Open Pop-ups with Text")) { model.controller?.setPopups(open: true, onlyNonEmpty: true) }
                    Button(L("Close All Pop-ups")) { model.controller?.setPopups(open: false) }
                    Divider()
                    Button(L("Expand All")) { model.collapsed = [] }
                    Button(L("Collapse All")) { model.collapsed = Set(model.groups.map(\.title)) }
                    Divider()
                    Button(L("Summarize Comments…")) { model.controller?.summarizeDialog() }
                    Button(L("Export Comments…")) { model.controller?.exportDialog() }
                    Button(L("Import Comments…")) { model.controller?.importComments() }
                    Divider()
                    Button(L("Flatten Comments…")) { model.controller?.flattenDialog() }
                    Button(L("Delete All Comments…")) { model.controller?.removeAllComments() }
                } label: { Image(systemName: "ellipsis.circle") }
                    .menuStyle(.borderlessButton).fixedSize()
            }
            .padding(.horizontal, 8)
            if model.total == 0 {
                Spacer()
                Text(L("No comments yet. Choose a tool from the Comment menu or the toolbar to add one."))
                    .foregroundColor(.secondary).multilineTextAlignment(.center).padding()
                Spacer()
            } else {
                List(selection: $model.selection) {
                    ForEach(model.groups) { g in
                        Section {
                            if !model.collapsed.contains(g.title) {
                                ForEach(g.items) { a in row(a).tag(a.id) }
                            }
                        } header: {
                            HStack {
                                Button { toggle(g.title) } label: {
                                    Image(systemName: model.collapsed.contains(g.title) ? "chevron.right" : "chevron.down")
                                }.buttonStyle(.plain)
                                Text(g.title).font(.caption.bold())
                                Spacer()
                                Text("\(g.items.count)").font(.caption).foregroundColor(.secondary)
                            }
                        }
                    }
                }
                .listStyle(.sidebar)
                .onChange(of: model.selection) { old, new in
                    guard let c = model.controller, Set(c.selection) != new else { return }
                    let added = new.subtracting(old)
                    if added.count == 1, new.count == 1, let a = model.list.all.first(where: { $0.id == added.first }) { model.click(a, extend: false) }
                    else { c.select(Array(new)) }
                }
                .contextMenu(forSelectionType: String.self) { ids in listMenu(ids) } primaryAction: { ids in
                    if let id = ids.first, let a = model.list.all.first(where: { $0.id == id }) { model.controller?.open(a) }
                }
            }
            HStack {
                Button { step(false) } label: { Image(systemName: "chevron.up") }.help(L("Previous Comment"))
                Button { step(true) } label: { Image(systemName: "chevron.down") }.help(L("Next Comment"))
                Spacer()
                Text(model.shown == model.total ? String(format: L("%d comments"), model.total)
                     : String(format: L("%d of %d comments"), model.shown, model.total)).font(.caption).foregroundColor(.secondary)
            }
            .buttonStyle(.borderless)
            .padding(.horizontal, 8).padding(.bottom, 6)
        }
    }

    @ViewBuilder var filterMenu: some View {
        Menu(L("Type")) { ForEach(model.list.kinds, id: \.self) { k in toggleItem(L(k), model.filter.kinds.contains(k)) { model.filter.kinds.formSymmetricDifference([k]) } } }
        Menu(L("Author")) { ForEach(model.list.authors, id: \.self) { a in toggleItem(a.isEmpty ? L("No Author") : a, model.filter.authors.contains(a)) { model.filter.authors.formSymmetricDifference([a]) } } }
        Menu(L("Status")) { ForEach(CommentList.reviewStates, id: \.self) { s in toggleItem(L(s), model.filter.statuses.contains(s)) { model.filter.statuses.formSymmetricDifference([s]) } } }
        Menu(L("Color")) { ForEach(model.list.colours, id: \.self) { c in toggleItem(AnnotColor(hex: c)?.name.capitalized ?? c, model.filter.colours.contains(c)) { model.filter.colours.formSymmetricDifference([c]) } } }
        Menu(L("Checkmark")) {
            toggleItem(L("Checked"), model.filter.checked == true) { model.filter.checked = model.filter.checked == true ? nil : true }
            toggleItem(L("Unchecked"), model.filter.checked == false) { model.filter.checked = model.filter.checked == false ? nil : false }
        }
        toggleItem(L("Show Hidden Comments"), model.filter.showHidden) { model.filter.showHidden.toggle() }
        Button(L("Clear Filters")) { model.filter = CommentList.Filter(); search = "" }.disabled(!model.filter.isActive)
    }

    func toggleItem(_ title: String, _ on: Bool, _ act: @escaping () -> Void) -> some View {
        Button { act() } label: { if on { Label(title, systemImage: "checkmark") } else { Text(title) } }
    }

    func toggle(_ g: String) { if model.collapsed.contains(g) { model.collapsed.remove(g) } else { model.collapsed.insert(g) } }

    func step(_ forward: Bool) {
        guard let c = model.controller, let n = model.list.neighbour(of: c.selection.first, forward: forward, filter: model.filter) else { return }
        c.select([n.id], scrollTo: true)
    }

    @ViewBuilder func row(_ a: Annotation) -> some View {
        let replies = model.list.replies(to: a)
        let status = model.list.status(a)
        let checked = model.list.isChecked(a)
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Button { model.controller?.toggleChecked(a) } label: { Image(systemName: checked ? "checkmark.square.fill" : "square") }
                    .buttonStyle(.plain).help(L("Mark with Checkmark"))
                Image(systemName: Self.symbol(a)).foregroundColor(Color(cgColor: (a.color ?? a.interior ?? a.textColor).cg))
                Text(L(a.kindName)).font(.caption.bold())
                Spacer()
                if let s = status { Text(L(s)).font(.caption2).padding(.horizontal, 4).background(Color.secondary.opacity(0.15)).cornerRadius(3) }
                if a.isLocked { Image(systemName: "lock.fill").font(.caption2) }
            }
            HStack(spacing: 4) {
                Text(a.author.isEmpty ? L("No Author") : a.author).font(.caption2).foregroundColor(.secondary)
                if let d = a.modified ?? a.created { Text(d, style: .date).font(.caption2).foregroundColor(.secondary) }
                if model.grouping != .page { Text(String(format: L("p. %d"), a.page + 1)).font(.caption2).foregroundColor(.secondary) }
            }
            if !a.contents.isEmpty {
                Text(a.contents).font(.callout).lineLimit(AppModel.shared.settings.settings.comments.listLines)
            }
            ForEach(replies) { r in
                HStack(alignment: .top, spacing: 4) {
                    Image(systemName: "arrowshape.turn.up.left").font(.caption2).foregroundColor(.secondary)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(r.author).font(.caption2.bold())
                        Text(r.contents).font(.caption).lineLimit(3)
                    }
                }.padding(.leading, 14)
            }
        }
        .padding(.vertical, 2)
        .help(a.contents)
    }

    static func symbol(_ a: Annotation) -> String {
        CommentController.tool(for: a)?.symbol ?? "text.bubble"
    }

    @ViewBuilder func listMenu(_ ids: Set<String>) -> some View {
        let c = model.controller
        Button(L("Open")) { if let id = ids.first, let a = model.list.all.first(where: { $0.id == id }) { c?.open(a) } }
        Button(L("Reply…")) { if let id = ids.first, let a = model.list.all.first(where: { $0.id == id }) { NoteEditor.show(for: a, controller: c!, focusReply: true) } }
        Menu(L("Set Status")) { ForEach(CommentList.reviewStates, id: \.self) { s in Button(L(s)) { c?.select(Array(ids)); c?.setStatus(s) } } }
        Divider()
        Button(L("Cut")) { c?.select(Array(ids)); c?.cutSelected() }
        Button(L("Copy")) { c?.select(Array(ids)); c?.copySelected() }
        Button(L("Delete")) { c?.select(Array(ids)); c?.deleteSelected() }
        Button(L("Flatten")) { c?.select(Array(ids)); c?.flattenSelected() }
        Divider()
        Button(L("Select Pages in Thumbnails")) { c?.select(Array(ids)); model.selectPagesOfComments() }
        Button(L("New Document from Comments…")) { c?.select(Array(ids)); c?.newDocumentFromComments() }
        Button(L("New Stamp from Comment…")) { c?.select(Array(ids)); c?.newStampFromComment() }
        Divider()
        Button(L("Properties…")) { c?.select(Array(ids)); if let c { InspectorPanel.show(c) } }
    }
}
