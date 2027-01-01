import AppKit
import SwiftUI
import PDFKit
import UniformTypeIdentifiers
import PDFToolboxCore

/// A utility window that belongs to one document window.
enum DocumentPanel {
    static var panels: [String: NSPanel] = [:]
    /// Ids of panels shown (for the self-test, which never puts windows on screen).
    static var shown: [String] = []
    static func show<V: View>(_ id: String, for wc: DocumentWindowController, title: String, size: NSSize, view: () -> V) {
        let key = id + "-\(ObjectIdentifier(wc).hashValue)"
        shown.append(id)
        if let p = panels[key] { if !AppModel.shared.isSelfTest { p.makeKeyAndOrderFront(nil) }; return }
        let p = NSPanel(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled, .closable, .resizable, .utilityWindow], backing: .buffered, defer: true)
        p.title = title + " — " + (wc.pdfDoc?.displayName ?? "")
        p.isReleasedWhenClosed = false; p.hidesOnDeactivate = true
        p.contentMinSize = NSSize(width: min(size.width, 360), height: min(size.height, 260))
        p.contentView = NSHostingView(rootView: view())
        p.setFrameAutosaveName(id)
        // Back where the user last put it; centred the first time.
        if !AppModel.shared.isSelfTest { if !p.setFrameUsingName(id) { p.center() }; p.makeKeyAndOrderFront(nil) }
        panels[key] = p
    }
    static func closeAll(for wc: DocumentWindowController) {
        let suffix = "-\(ObjectIdentifier(wc).hashValue)"
        for (k, p) in panels where k.hasSuffix(suffix) { p.close(); panels[k] = nil }
    }
}

/// Shared by the structure windows: the document, its file, and writing a change as one undo step.
class DocumentToolModel: ObservableObject {
    weak var wc: DocumentWindowController?
    @Published var message = ""
    init(_ wc: DocumentWindowController) { self.wc = wc }
    var doc: PDFFileDocument? { wc?.pdfDoc }
    var file: PDFFile? { try? doc?.pdfFile() }
    var gateway: SystemGateway { AppModel.shared.gateway }
    var currentPage: Int { wc?.viewer.currentPageIndex ?? 0 }
    @discardableResult
    func change(_ name: String, _ make: (PDFFile) throws -> Data) -> Bool {
        guard let d = doc else { return false }
        let ok = d.changeDocument(name, make)
        reload()
        return ok
    }
    func reload() {}
    /// The top of the visible part of the current page, for "current view" targets.
    var currentTop: Double? {
        guard let pv = wc?.viewer.pdfView, let page = pv.currentPage else { return nil }
        let r = pv.convert(pv.bounds, to: page)
        return Double(min(r.maxY, page.bounds(for: .mediaBox).maxY))
    }
}

// MARK: bookmarks (T-A1.40, T-A1.42, T-A8.170–T-A8.193)

final class BookmarkEditorModel: DocumentToolModel {
    struct Node: Identifiable, Hashable {
        var id: String { path.map(String.init).joined(separator: ".") }
        var path: [Int]
        var title: String
        var page: Int?
        var children: [Node]?
    }
    @Published var items: [PDFOutlineItem] = []
    @Published var nodes: [Node] = []
    @Published var selected: String?
    @Published var problems: [OutlineTools.Problem] = []

    override func reload() {
        items = file?.outline ?? []
        func build(_ l: [PDFOutlineItem], _ path: [Int]) -> [Node] {
            l.enumerated().map { k, it in
                Node(path: path + [k], title: it.title, page: OutlineTools.page(it), children: it.children.isEmpty ? nil : build(it.children, path + [k]))
            }
        }
        nodes = build(items, [])
    }
    var selectedPath: [Int]? { selected.map { $0.split(separator: ".").compactMap { Int($0) } } }
    func write(_ name: String, _ new: [PDFOutlineItem], select: [Int]? = nil) {
        change(name) { f in try OutlineTools.write(f, outline: new, producer: AppInfo.producer) }
        selected = select.map { $0.map(String.init).joined(separator: ".") }
    }
    func target() -> PDFTarget { .page(currentPage, view: OutlineTools.Zoom.inherit.view(top: currentTop)) }

    /// A bookmark for the current view after the selected one (or at the end); title from the selected text (T-A8.170).
    func add(child: Bool = false, title: String? = nil) {
        let t = title ?? wc?.viewer.pdfView.currentSelection?.string?.trimmingCharacters(in: .whitespacesAndNewlines).prefix(120).description
        let name = (t?.isEmpty == false ? t! : String(format: L("Page %d"), currentPage + 1))
        var new = items
        let it = PDFOutlineItem(title: name, target: target())
        var path: [Int]
        if let p = selectedPath {
            path = child ? p + [OutlineTools.item(items, at: p)?.children.count ?? 0] : Array(p.dropLast()) + [p.last! + 1]
        } else { path = [items.count] }
        OutlineTools.insert(it, at: path, into: &new)
        write(L("Add Bookmark"), new, select: path)
    }
    func rename(_ title: String) {
        guard let p = selectedPath, !title.isEmpty else { return }
        var new = items; OutlineTools.update(at: p, in: &new) { $0.title = title }
        write(L("Rename Bookmark"), new, select: p)
    }
    func delete(keepChildren: Bool = false) {
        guard let p = selectedPath else { return }
        var new = items; OutlineTools.remove(at: p, from: &new, keepChildren: keepChildren)
        write(L("Delete Bookmark"), new)
    }
    func deleteAll() { write(L("Delete All Bookmarks"), []) }
    func move(_ step: Int) {
        guard let p = selectedPath, let last = p.last else { return }
        let siblings = p.count == 1 ? items.count : (OutlineTools.item(items, at: Array(p.dropLast()))?.children.count ?? 0)
        let to = last + step
        guard to >= 0, to < siblings else { return }
        var new = items
        OutlineTools.move(from: p, to: Array(p.dropLast()) + [step > 0 ? to + 1 : to], in: &new)
        write(L("Move Bookmark"), new, select: Array(p.dropLast()) + [to])
    }
    func promote() { guard let p = selectedPath else { return }; var new = items; if let np = OutlineTools.promote(p, in: &new) { write(L("Move Bookmark"), new, select: np) } }
    func demote() { guard let p = selectedPath else { return }; var new = items; if let np = OutlineTools.demote(p, in: &new) { write(L("Move Bookmark"), new, select: np) } }
    func setDestinationToCurrentView() {
        guard let p = selectedPath else { return }
        var new = items; let t = target(); OutlineTools.update(at: p, in: &new) { $0.target = t }
        write(L("Set Bookmark Destination"), new, select: p)
    }
    func setStyle(colour: String?, bold: Bool, italic: Bool, all: Bool = false) {
        let c = colour.flatMap { AnnotColor(hex: $0) }.map { [$0.r, $0.g, $0.b] }
        var new = items
        if all { new = OutlineTools.setStyle(new, color: c, bold: bold, italic: italic) }
        else if let p = selectedPath { OutlineTools.update(at: p, in: &new) { $0.color = c; $0.flags = (italic ? 1 : 0) | (bold ? 2 : 0) } }
        write(L("Bookmark Style"), new, select: selectedPath)
    }
    func go() {
        guard let p = selectedPath, let it = OutlineTools.item(items, at: p), let page = OutlineTools.page(it) else { return }
        wc?.viewer.go(toPage: page)
    }
    /// Acting on the pages under a bookmark: from its page up to the next bookmark's (T-A8.291).
    func pagesUnderSelected() -> [Int] {
        guard let p = selectedPath, let it = OutlineTools.item(items, at: p), let start = OutlineTools.page(it), let f = file else { return [] }
        var all: [Int] = []
        func walk(_ l: [PDFOutlineItem]) { for i in l { if let pg = OutlineTools.page(i) { all.append(pg) }; walk(i.children) } }
        walk(items)
        let next = all.filter { $0 > start }.min() ?? f.pageCount
        return Array(start..<max(start + 1, next))
    }
    func extractPagesUnderSelected() {
        let pages = pagesUnderSelected()
        guard !pages.isEmpty, let d = doc, let f = file else { return }
        guard let url = gateway.saveLocation(suggestedName: (d.displayName as NSString).deletingPathExtension + " extract.pdf", types: [.pdf]) else { return }
        do { try PageTools.extract(PageInput(file: f, name: d.displayName, pages: pages), producer: AppInfo.producer).write(to: url) }
        catch { message = errorText(error) }
    }
    func deletePagesUnderSelected() {
        let pages = pagesUnderSelected()
        guard !pages.isEmpty, let d = doc, pages.count < d.pageCount else { message = L("These are all the pages; a document needs at least one."); return }
        d.delete(pages)
        reload()
    }

    // Bulk tools.
    func bulk(_ name: String, _ f: ([PDFOutlineItem]) -> [PDFOutlineItem]) { write(name, f(items)) }
    func addText(prefix: String, suffix: String, trim: Bool) { bulk(L("Add Text to Bookmarks")) { OutlineTools.addText($0, prefix: prefix, suffix: suffix, trimSpaces: trim, labels: doc?.pageLabels) } }
    func everyNth(_ n: Int, template: String) { bulk(L("Bookmark Every Nth Page")) { $0 + OutlineTools.everyNthPage(pageCount: doc?.pageCount ?? 0, every: n, template: template, labels: doc?.pageLabels) } }
    func changeCase(_ c: OutlineTools.TitleCase, keep: String) { bulk(L("Change Bookmark Case")) { OutlineTools.changeCase($0, to: c, keep: keep.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }) } }
    func sort(_ k: OutlineTools.SortKey, ascending: Bool) { bulk(L("Sort Bookmarks")) { OutlineTools.sort($0, by: k, ascending: ascending) } }
    func mergeDuplicates() {
        let r = OutlineTools.mergeDuplicates(items)
        message = String(format: L("%d duplicate bookmarks merged."), r.merged)
        if r.merged > 0 { write(L("Merge Duplicate Bookmarks"), r.items) }
    }
    func replace(find: String, with: String, options: TextMatchOptions) {
        let r = OutlineTools.replace(items, find: find, with: with, options: options)
        message = String(format: L("%d replaced."), r.count)
        if r.count > 0 { write(L("Replace in Bookmarks"), r.items) }
    }
    func setZoom(_ z: OutlineTools.Zoom) { bulk(L("Set Bookmark Zoom")) { OutlineTools.setZoom($0, z) } }
    func removeActions(_ kinds: Set<OutlineTools.ActionKind>, deleteBookmarks: Bool) {
        let r = OutlineTools.removeActions(items, kinds: kinds, deleteBookmarks: deleteBookmarks)
        message = String(format: L("%d bookmarks changed."), r.count)
        if r.count > 0 { write(L("Remove Bookmark Actions"), r.items) }
    }
    func validate() {
        problems = OutlineTools.validate(items, pageCount: doc?.pageCount ?? 0)
        message = problems.isEmpty ? L("Every bookmark is fine.") : String(format: L("%d bookmarks have a problem."), problems.count)
    }
    /// Bookmarks from the text's look; `replace` = instead of the existing ones, else added after them (T-A8.187).
    func generate(_ rules: [OutlineTools.StyleRule], replace: Bool) {
        guard let f = file else { return }
        let made = OutlineTools.generate(f, rules: rules)
        message = String(format: L("%d bookmarks found."), OutlineTools.count(made))
        guard !made.isEmpty else { return }
        write(L("Generate Bookmarks"), replace ? made : items + made)
    }
    func suggestedRules() -> [OutlineTools.StyleRule] {
        guard let f = file else { return [] }
        let sizes = OutlineTools.textSizes(f, pages: Array(0..<min(f.pageCount, 30)))
        guard let body = sizes.max(by: { $0.characters < $1.characters })?.size else { return [] }
        let bigger = Array(Set(sizes.filter { $0.size >= body + 1.5 }.map(\.size))).sorted(by: >).prefix(3)
        return bigger.enumerated().map { OutlineTools.StyleRule(minSize: $0.element - 0.25, maxSize: $0.element + 0.25, level: $0.offset) }
    }
    /// From a printed contents page: the lines of the current page (T-A8.188).
    func fromContentsPage(offset: Int) {
        guard let s = wc?.viewer.pdfView.currentPage?.string else { return }
        let made = OutlineTools.fromContents(s.components(separatedBy: .newlines), pageOffset: offset, pageCount: doc?.pageCount ?? 0)
        message = String(format: L("%d bookmarks found."), made.count)
        if !made.isEmpty { write(L("Bookmarks from Contents"), items + made) }
    }
    func exportText() {
        guard let url = gateway.saveLocation(suggestedName: ((doc?.displayName ?? "") as NSString).deletingPathExtension + " bookmarks.txt", types: [.plainText]) else { return }
        try? OutlineTools.exportText(items).write(to: url, atomically: true, encoding: .utf8)
    }
    func exportHTML() {
        guard let url = gateway.saveLocation(suggestedName: ((doc?.displayName ?? "") as NSString).deletingPathExtension + " bookmarks.html", types: [.html]) else { return }
        try? OutlineTools.exportHTML(items, title: doc?.displayName ?? "", fileName: doc?.fileURL?.lastPathComponent).write(to: url, atomically: true, encoding: .utf8)
    }
    func importText(replace: Bool) {
        guard let url = gateway.chooseItems(folders: false, types: [.plainText], multiple: false)?.first, let s = try? String(contentsOf: url, encoding: .utf8) else { return }
        let made = OutlineTools.importText(s, pageCount: doc?.pageCount ?? 0)
        message = String(format: L("%d bookmarks read."), OutlineTools.count(made))
        if !made.isEmpty { write(L("Import Bookmarks"), replace ? made : items + made) }
    }
    func toDestinations() {
        guard let f = file else { return }
        let (outline, dests) = LinkTools.bookmarksToDestinations(items, existing: LinkTools.destinations(f))
        change(L("Bookmarks to Named Destinations")) { f in try OutlineTools.write(f, outline: outline, destinations: dests, producer: AppInfo.producer) }
    }
}

struct BookmarkEditorView: View {
    @ObservedObject var model: BookmarkEditorModel
    @State private var title = ""
    @State private var prefix = ""
    @State private var suffix = ""
    @State private var find = ""
    @State private var replaceWith = ""
    @State private var regex = false
    @State private var nth = 10
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            List(selection: $model.selected) {
                OutlineGroup(model.nodes, children: \.children) { n in
                    HStack { Text(n.title.isEmpty ? L("(no title)") : n.title); Spacer(); if let p = n.page { Text("\(p + 1)").foregroundStyle(.secondary) } }.tag(n.id)
                }
            }.frame(minHeight: 200)
            .onChange(of: model.selected) { _, _ in
                if let p = model.selectedPath, let it = OutlineTools.item(model.items, at: p) { title = it.title; model.go() }
            }
            HStack {
                Button(L("Add")) { model.add() }.help(L("A bookmark for the current view, after the selected one"))
                Button(L("Add Child")) { model.add(child: true) }.disabled(model.selected == nil)
                Button(L("Delete")) { model.delete() }.disabled(model.selected == nil)
                Spacer()
                Button { model.move(-1) } label: { Image(systemName: "arrow.up") }.disabled(model.selected == nil)
                Button { model.move(1) } label: { Image(systemName: "arrow.down") }.disabled(model.selected == nil)
                Button { model.promote() } label: { Image(systemName: "arrow.left") }.disabled(model.selected == nil).help(L("Up a level"))
                Button { model.demote() } label: { Image(systemName: "arrow.right") }.disabled(model.selected == nil).help(L("Down a level"))
            }
            HStack {
                TextField(L("Title"), text: $title).onSubmit { model.rename(title) }
                Button(L("Rename")) { model.rename(title) }.disabled(model.selected == nil)
                Button(L("Set to Current View")) { model.setDestinationToCurrentView() }.disabled(model.selected == nil)
            }
            DisclosureGroup(L("Tools for many bookmarks")) {
                Form {
                    HStack { TextField(L("Before titles"), text: $prefix); TextField(L("After titles"), text: $suffix); Button(L("Add Text")) { model.addText(prefix: prefix, suffix: suffix, trim: true) } }
                    Text(L("Macros: ") + OutlineTools.macros.joined(separator: " ")).font(.caption).foregroundStyle(.secondary)
                    HStack {
                        TextField(L("Find"), text: $find); TextField(L("Replace with"), text: $replaceWith)
                        Toggle(L("Regular expression"), isOn: $regex)
                        Button(L("Replace All")) { model.replace(find: find, with: replaceWith, options: TextMatchOptions(regex: regex)) }
                    }
                    HStack {
                        Menu(L("Change Case")) { ForEach(OutlineTools.TitleCase.allCases, id: \.self) { c in Button(c.label) { model.changeCase(c, keep: "") } } }
                        Menu(L("Sort")) { Button(L("By Page")) { model.sort(.page, ascending: true) }; Button(L("By Title")) { model.sort(.title, ascending: true) } }
                        Menu(L("Zoom")) { ForEach(OutlineTools.Zoom.allCases, id: \.self) { z in Button(z.label) { model.setZoom(z) } } }
                        Button(L("Merge Duplicates")) { model.mergeDuplicates() }
                        Button(L("Check")) { model.validate() }
                    }
                    HStack {
                        Stepper(String(format: L("Every %d pages"), nth), value: $nth, in: 1...1000)
                        Button(L("Add Bookmarks")) { model.everyNth(nth, template: L("Page %[Page]")) }
                    }
                    HStack {
                        Button(L("Generate from Headings")) { model.generate(model.suggestedRules(), replace: model.items.isEmpty) }
                        Button(L("From Contents Page")) { model.fromContentsPage(offset: 0) }
                        Button(L("To Named Destinations")) { model.toDestinations() }
                    }
                    HStack {
                        Button(L("Import…")) { model.importText(replace: false) }
                        Button(L("Export Text…")) { model.exportText() }
                        Button(L("Export HTML…")) { model.exportHTML() }
                        Spacer()
                        Button(L("Extract Pages…")) { model.extractPagesUnderSelected() }.disabled(model.selected == nil)
                        Button(L("Delete All"), role: .destructive) { model.deleteAll() }
                    }
                }.formStyle(.columns)
            }
            if !model.problems.isEmpty {
                List(model.problems, id: \.path) { p in Text("\(p.title): \(p.reason)").font(.callout) }.frame(height: 90)
            }
            if !model.message.isEmpty { Text(model.message).font(.callout).foregroundStyle(.secondary) }
        }.padding(12).onAppear { model.reload() }
    }
}

// MARK: links (T-A8.150–T-A8.160, T-A8.183, T-A8.289, T-A8.290)

final class LinksModel: DocumentToolModel {
    @Published var links: [LinkTools.Link] = []
    @Published var selected: String?
    @Published var look = LinkTools.Look()
    override func reload() { links = file.map { LinkTools.list($0) } ?? [] }
    var selectedLink: LinkTools.Link? { links.first { $0.id == selected } }

    /// "12" = page 12, a web address, or the name of a named destination.
    func action(from text: String) -> LinkTools.Action? {
        let t = text.trimmingCharacters(in: .whitespaces)
        if let n = Int(t), n >= 1, n <= (doc?.pageCount ?? 0) { return .page(n - 1, zoom: .inherit, top: nil) }
        if let u = LinkTools.webAddress(t) { return .web(u) }
        if let f = file, LinkTools.destinations(f).contains(where: { $0.name == t }) { return .named(t) }
        return nil
    }
    func askAction(initial: String = "") -> LinkTools.Action? {
        guard let t = gateway.ask(L("Link To"), L("A page number, a web address (http, https or mailto) or the name of a named destination:"),
                                  placeholder: "https://", secure: false, initial: initial, okTitle: L("OK")) else { return nil }
        guard let a = action(from: t) else {
            message = L("That isn’t a page of this document, a web address starting with http://, https:// or mailto:, or a named destination.")
            return nil
        }
        return a
    }
    /// Drag a box on the page, then say where it goes (T-A8.150).
    func create() {
        guard let pv = wc?.viewer.pdfView else { return }
        message = L("Drag a box on the page for the link.")
        pv.requestArea { [weak self] r in
            guard let self, let (page, rect) = r, let d = pv.document, let a = self.askAction() else { return }
            self.add(page: d.index(for: page), rect: rect, action: a)
        }
    }
    func add(page: Int, rect: CGRect, action: LinkTools.Action) {
        let l = look
        change(L("Insert Link")) { f in try LinkTools.apply(f, add: [LinkTools.NewLink(page: page, rect: rect, action: action, look: l)], producer: AppInfo.producer) }
        message = ""
    }
    func editSelected() {
        guard var l = selectedLink, let a = askAction(initial: l.action.label) else { return }
        l.action = a
        change(L("Edit Link")) { f in try LinkTools.apply(f, change: [l], producer: AppInfo.producer) }
    }
    func applyLookToSelected() {
        guard var l = selectedLink else { return }
        l.look = look
        change(L("Link Look")) { f in try LinkTools.apply(f, change: [l], producer: AppInfo.producer) }
    }
    func deleteSelected() {
        guard let l = selectedLink else { return }
        change(L("Delete Link")) { f in try LinkTools.apply(f, delete: [l], producer: AppInfo.producer) }
    }
    func go() {
        guard let l = selectedLink else { return }
        wc?.viewer.go(toPage: l.page)
    }
    func bulk(_ name: String, _ run: (PDFFile) throws -> (data: Data, count: Int)) {
        var n = 0
        change(name) { f in let r = try run(f); n = r.count; return r.data }
        message = String(format: L("%d links."), n)
    }
    func linkWebAddresses() { let l = look; bulk(L("Create Links from URLs")) { try LinkTools.linkWebAddresses($0, look: l, producer: AppInfo.producer) } }
    func removeWebLinks() {
        guard gateway.alert(L("Remove all web links?"), L("Every link to a web address in the document is removed (Edit > Undo brings them back)."),
                            buttons: [L("Remove"), L("Cancel")], style: .warning, suppressionID: nil, window: wc?.window) == 0 else { return }
        bulk(L("Remove Web Links")) { try LinkTools.removeWebLinks($0, producer: AppInfo.producer) }
    }
    func linkPhrase(_ phrase: String) {
        guard !phrase.isEmpty, let a = askAction() else { return }
        let l = look
        bulk(L("Link a Phrase")) { try LinkTools.linkPhrase($0, phrase: phrase, options: TextMatchOptions(), action: a, look: l, producer: AppInfo.producer) }
    }
    func linkPageNumbers(offset: Int) {
        let p = currentPage, l = look
        bulk(L("Link Page Numbers")) { try LinkTools.linkPageNumbers($0, page: p, area: nil, offset: offset, look: l, producer: AppInfo.producer) }
    }
    func linkBookmarkTitles() { let l = look; bulk(L("Links from Bookmarks")) { try LinkTools.linkBookmarkTitles($0, look: l, producer: AppInfo.producer) } }
    func exportCSV() {
        guard let url = gateway.saveLocation(suggestedName: ((doc?.displayName ?? "") as NSString).deletingPathExtension + " links.csv", types: [.commaSeparatedText]) else { return }
        try? LinkTools.csv(links).write(to: url, atomically: true, encoding: .utf8)
    }
}

struct LinksView: View {
    @ObservedObject var model: LinksModel
    @State private var phrase = ""
    @State private var offset = 0
    @State private var colour = Color.blue
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Table(model.links, selection: $model.selected) {
                TableColumn(L("Page")) { l in Text("\(l.page + 1)") }.width(44)
                TableColumn(L("Goes to")) { l in Text(l.action.label).lineLimit(1) }
            }.frame(minHeight: 180)
            .onChange(of: model.selected) { _, _ in if let l = model.selectedLink { model.look = l.look; model.go() } }
            HStack {
                Button(L("New Link…")) { model.create() }
                Button(L("Edit…")) { model.editSelected() }.disabled(model.selected == nil)
                Button(L("Delete")) { model.deleteSelected() }.disabled(model.selected == nil)
            }
            GroupBox(L("Look")) {
                HStack {
                    Toggle(L("Visible border"), isOn: $model.look.visible)
                    ColorPicker(L("Colour"), selection: $colour).onChange(of: colour) { _, c in model.look.colour = c.hexString }
                    Picker(L("Style"), selection: $model.look.style) { ForEach(LinkTools.BorderStyle.allCases, id: \.self) { Text($0.label).tag($0) } }.frame(width: 160)
                    Picker(L("When clicked"), selection: $model.look.highlight) { ForEach(LinkTools.Highlight.allCases, id: \.self) { Text($0.label).tag($0) } }.frame(width: 190)
                    Button(L("Apply")) { model.applyLookToSelected() }.disabled(model.selected == nil)
                }
            }
            GroupBox(L("Many links at once")) {
                VStack(alignment: .leading) {
                    HStack { Button(L("Link Web Addresses")) { model.linkWebAddresses() }; Button(L("Remove Web Links…")) { model.removeWebLinks() }; Button(L("Links from Bookmarks")) { model.linkBookmarkTitles() } }
                    HStack { TextField(L("Word or phrase"), text: $phrase); Button(L("Link Every Instance…")) { model.linkPhrase(phrase) } }
                    HStack {
                        Stepper(String(format: L("Printed page numbers differ by %d"), offset), value: $offset, in: -500...500)
                        Button(L("Link Page Numbers on This Page")) { model.linkPageNumbers(offset: offset) }
                    }
                    Button(L("Export List…")) { model.exportCSV() }
                }
            }
            if !model.message.isEmpty { Text(model.message).font(.callout).foregroundStyle(.secondary) }
        }.padding(12).onAppear { model.reload() }
    }
}

// MARK: named destinations (T-A8.196)

final class DestinationsModel: DocumentToolModel {
    @Published var list: [LinkTools.Destination] = []
    @Published var selected: String?
    override func reload() { list = file.map { LinkTools.destinations($0) } ?? [] }
    func add(name: String) {
        let n = name.trimmingCharacters(in: .whitespaces)
        guard !n.isEmpty else { return }
        guard !list.contains(where: { $0.name == n }) else { message = L("A destination with this name exists already."); return }
        let new = list + [LinkTools.Destination(name: n, page: currentPage, view: OutlineTools.Zoom.inherit.view(top: currentTop))]
        change(L("New Destination")) { f in try LinkTools.setDestinations(f, new, producer: AppInfo.producer) }
        selected = n
    }
    func addAsk() {
        let suggested = wc?.viewer.pdfView.currentSelection?.string?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard let n = gateway.ask(L("New Destination"), L("A name for the current view:"), placeholder: "", secure: false, initial: String(suggested.prefix(60)), okTitle: L("Add")) else { return }
        add(name: n)
    }
    func rename(to name: String) {
        guard let s = selected, !name.isEmpty, !list.contains(where: { $0.name == name }) else { return }
        let new = list.map { var d = $0; if d.name == s { d.name = name }; return d }
        change(L("Rename Destination")) { f in try LinkTools.setDestinations(f, new, producer: AppInfo.producer) }
        selected = name
    }
    func setToCurrentView() {
        guard let s = selected else { return }
        let p = currentPage, v = OutlineTools.Zoom.inherit.view(top: currentTop)
        let new = list.map { var d = $0; if d.name == s { d.page = p; d.view = v }; return d }
        change(L("Set Destination")) { f in try LinkTools.setDestinations(f, new, producer: AppInfo.producer) }
    }
    func delete() {
        guard let s = selected else { return }
        let new = list.filter { $0.name != s }
        change(L("Delete Destination")) { f in try LinkTools.setDestinations(f, new, producer: AppInfo.producer) }
        selected = nil
    }
    func go() { if let d = list.first(where: { $0.name == selected }) { wc?.viewer.go(toPage: d.page) } }
}

struct DestinationsView: View {
    @ObservedObject var model: DestinationsModel
    @State private var name = ""
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Table(model.list, selection: $model.selected) {
                TableColumn(L("Name")) { d in Text(d.name) }
                TableColumn(L("Page")) { d in Text("\(d.page + 1)") }.width(50)
            }.frame(minHeight: 160)
            .onChange(of: model.selected) { _, n in name = n ?? ""; model.go() }
            HStack {
                Button(L("New from Current View…")) { model.addAsk() }
                Button(L("Set to Current View")) { model.setToCurrentView() }.disabled(model.selected == nil)
                Button(L("Delete")) { model.delete() }.disabled(model.selected == nil)
            }
            HStack { TextField(L("Name"), text: $name); Button(L("Rename")) { model.rename(to: name) }.disabled(model.selected == nil) }
            if !model.message.isEmpty { Text(model.message).font(.callout).foregroundStyle(.secondary) }
        }.padding(12).onAppear { model.reload() }
    }
}

extension LinkTools.Destination: Identifiable { public var id: String { name } }

// MARK: layers (T-A1.48, T-A1.49, T-A8.200–T-A8.203)

final class LayersModel: DocumentToolModel {
    @Published var layers: [LayerTools.Layer] = []
    @Published var selected: Int?
    override func reload() { layers = file.map { LayerTools.list($0) } ?? [] }
    func update(_ id: Int, _ f: (inout LayerTools.Settings) -> Void) {
        guard let l = layers.first(where: { $0.id == id }) else { return }
        var s = LayerTools.Settings(l); f(&s)
        change(L("Layer Properties")) { file in try LayerTools.update(file, changes: [id: s], producer: AppInfo.producer) }
    }
    func add(name: String) {
        let n = name.trimmingCharacters(in: .whitespaces)
        guard !n.isEmpty else { return }
        change(L("New Layer")) { f in try LayerTools.update(f, adding: [LayerTools.Settings(name: n)], producer: AppInfo.producer) }
    }
    func addAsk() { if let n = gateway.ask(L("New Layer"), L("Name:"), placeholder: L("Layer"), secure: false, initial: "", okTitle: L("Add")) { add(name: n) } }
    func delete(removeContent: Bool) {
        guard let id = selected else { return }
        change(L("Delete Layer")) { f in try LayerTools.update(f, removing: [id], removeContent: removeContent, producer: AppInfo.producer) }
        selected = nil
    }
    func deleteAsk() {
        let r = gateway.alert(L("Delete this layer?"), L("Its content can stay on the page (always shown) or go with it."),
                              buttons: [L("Keep Content"), L("Delete Content Too"), L("Cancel")], style: .warning, suppressionID: nil, window: wc?.window)
        if r < 2 { delete(removeContent: r == 1) }
    }
    func flatten() {
        guard gateway.alert(L("Flatten layers?"), L("Content of layers that are shown stays on the page; content of hidden layers is removed. The document then has no layers."),
                            buttons: [L("Flatten"), L("Cancel")], style: .warning, suppressionID: nil, window: wc?.window) == 0 else { return }
        change(L("Flatten Layers")) { f in try LayerTools.flatten(f, producer: AppInfo.producer) }
    }
    /// Another PDF's first page placed on every page (or the current one) as a new layer (T-A1.49).
    func importAsLayer(allPages: Bool, opacity: Double) {
        guard let url = gateway.chooseItems(folders: false, types: [.pdf], multiple: false)?.first, let data = try? Data(contentsOf: url) else { return }
        do {
            let other = try PDFFile(data: data)
            if other.needsPassword { message = L("That file is protected; open it and save an unprotected copy first."); return }
            var o = LayerTools.Import()
            o.pages = allPages ? [] : [currentPage]
            o.layer = LayerTools.Settings(name: url.deletingPathExtension().lastPathComponent)
            o.opacity = opacity
            change(L("Import as Layer")) { f in try LayerTools.importLayer(f, from: other, options: o, producer: AppInfo.producer) }
        } catch { message = errorText(error) }
    }
}

struct LayersView: View {
    @ObservedObject var model: LayersModel
    @State private var name = ""
    @State private var opacity = 1.0
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Table(model.layers, selection: $model.selected) {
                TableColumn(L("Shown")) { l in Toggle("", isOn: Binding(get: { l.on }, set: { v in model.update(l.id) { $0.on = v } })).labelsHidden() }.width(50)
                TableColumn(L("Name")) { l in Text(l.name) }
                TableColumn(L("Prints")) { l in
                    Picker("", selection: Binding(get: { l.print.map { $0 ? 1 : 2 } ?? 0 }, set: { v in model.update(l.id) { $0.print = v == 0 ? nil : v == 1 } })) {
                        Text(L("When shown")).tag(0); Text(L("Always")).tag(1); Text(L("Never")).tag(2)
                    }.labelsHidden()
                }.width(120)
                TableColumn(L("Locked")) { l in Toggle("", isOn: Binding(get: { l.locked }, set: { v in model.update(l.id) { $0.locked = v } })).labelsHidden() }.width(54)
            }.frame(minHeight: 160)
            .onChange(of: model.selected) { _, id in name = model.layers.first { $0.id == id }?.name ?? "" }
            HStack {
                Button(L("New Layer…")) { model.addAsk() }
                Button(L("Delete…")) { model.deleteAsk() }.disabled(model.selected == nil)
                TextField(L("Name"), text: $name)
                Button(L("Rename")) { if let id = model.selected, !name.isEmpty { model.update(id) { $0.name = name } } }.disabled(model.selected == nil)
            }
            HStack {
                Slider(value: $opacity, in: 0.1...1) { Text(L("Opacity")) }.frame(width: 180)
                Button(L("Import PDF as Layer on All Pages…")) { model.importAsLayer(allPages: true, opacity: opacity) }
                Button(L("On This Page…")) { model.importAsLayer(allPages: false, opacity: opacity) }
            }
            HStack { Button(L("Flatten Layers…")) { model.flatten() }.disabled(model.layers.isEmpty); Spacer() }
            if !model.message.isEmpty { Text(model.message).font(.callout).foregroundStyle(.secondary) }
        }.padding(12).onAppear { model.reload() }
    }
}

// MARK: attachments (T-A8.197, T-A8.198, T-A8.288)

final class AttachmentsModel: DocumentToolModel {
    @Published var items: [AttachmentTools.Item] = []
    @Published var selected: String?
    override func reload() { items = file.map { AttachmentTools.list($0) } ?? [] }
    /// Files added; folders are refused, names that differ only in case count as the same (T-A8.197).
    func add(_ urls: [URL]) {
        var new: [PDFComposer.NewAttachment] = []
        var refused: [String] = []
        let taken = Set(items.map { $0.name.lowercased() })
        for u in urls {
            var isDir: ObjCBool = false
            if FileManager.default.fileExists(atPath: u.path, isDirectory: &isDir), isDir.boolValue { refused.append(u.lastPathComponent); continue }
            guard let d = try? Data(contentsOf: u) else { refused.append(u.lastPathComponent); continue }
            if taken.contains(u.lastPathComponent.lowercased()) {
                let r = gateway.alert(String(format: L("“%@” is attached already"), u.lastPathComponent), L("Replace the attached file with this one?"),
                                      buttons: [L("Replace"), L("Keep Both"), L("Skip")], style: .warning, suppressionID: nil, window: wc?.window)
                if r == 2 { continue }
                if r == 0 { replaceNames.insert(items.first { $0.name.lowercased() == u.lastPathComponent.lowercased() }!.name) }
            }
            let mod = (try? u.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
            new.append(PDFComposer.NewAttachment(name: u.lastPathComponent, data: d, modified: mod))
        }
        if !refused.isEmpty { message = String(format: L("Not attached (folders and unreadable files): %@"), refused.joined(separator: ", ")) }
        guard !new.isEmpty else { return }
        let drop = replaceNames
        replaceNames = []
        change(L("Attach Files")) { f in try AttachmentTools.apply(f, add: new, remove: drop, producer: AppInfo.producer) }
    }
    private var replaceNames = Set<String>()
    func addAsk() { if let urls = gateway.chooseItems(folders: false, types: [.item], multiple: true) { add(urls) } }
    /// The clipboard's text or picture as a new attached file (T-A8.198).
    func pasteAsAttachment() {
        let c = gateway.clipboardContents()
        var new: PDFComposer.NewAttachment?
        if let t = c.text { new = PDFComposer.NewAttachment(name: L("Pasted text") + ".txt", data: Data(t.utf8), mimeType: "text/plain", modified: Date()) }
        else if let img = c.image, let tiff = img.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff), let png = rep.representation(using: .png, properties: [:]) {
            new = PDFComposer.NewAttachment(name: L("Pasted picture") + ".png", data: png, mimeType: "image/png", modified: Date())
        } else if let pdf = c.pdf { new = PDFComposer.NewAttachment(name: L("Pasted") + ".pdf", data: pdf, mimeType: "application/pdf", modified: Date()) }
        guard let a = new else { message = L("The clipboard has no text or picture."); return }
        change(L("Paste as Attachment")) { f in try AttachmentTools.apply(f, add: [a], producer: AppInfo.producer) }
    }
    func delete() {
        guard let s = selected else { return }
        change(L("Delete Attachment")) { f in try AttachmentTools.apply(f, remove: [s], producer: AppInfo.producer) }
        selected = nil
    }
    func describe(_ text: String) {
        guard let s = selected else { return }
        change(L("Attachment Description")) { f in try AttachmentTools.apply(f, descriptions: [s: text], producer: AppInfo.producer) }
    }
    func save() {
        guard let s = selected, let f = file, let it = AttachmentTools.list(f, withData: true).first(where: { $0.name == s }), let d = it.data else { return }
        guard let url = gateway.saveLocation(suggestedName: it.name, types: [UTType(filenameExtension: (it.name as NSString).pathExtension) ?? .data]) else { return }
        try? d.write(to: url)
    }
    /// Opens a copy in its app after asking; types that can run programs are only saved (T-A8.288).
    func open() {
        guard let s = selected, let f = file, let it = AttachmentTools.list(f, withData: true).first(where: { $0.name == s }), let d = it.data else { return }
        guard it.mayOpen else {
            gateway.alert(L("This attachment isn’t opened"), L("Files of this type can run programs. Save it and check it before opening it."), buttons: [L("OK")], style: .warning, suppressionID: nil, window: wc?.window)
            return
        }
        guard gateway.alert(String(format: L("Open “%@”?"), it.name), L("Only open attached files you trust."), buttons: [L("Open"), L("Cancel")], style: .informational,
                            suppressionID: "open-attachment", window: wc?.window) == 0 else { return }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent(it.name)
        try? d.write(to: url)
        // Marked as downloaded, so macOS checks it before it runs anything (T-A8.288).
        var marked = url, rv = URLResourceValues()
        rv.quarantineProperties = [kLSQuarantineTypeKey as String: kLSQuarantineTypeOtherDownload as String, kLSQuarantineAgentNameKey as String: AppInfo.name]
        try? marked.setResourceValues(rv)
        gateway.openWithDefaultApp(url)
    }
}

extension AttachmentTools.Item: @retroactive Hashable {
    public func hash(into h: inout Hasher) { h.combine(name) }
}

struct AttachmentsView: View {
    @ObservedObject var model: AttachmentsModel
    @State private var desc = ""
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Table(model.items, selection: $model.selected) {
                TableColumn(L("Name")) { a in Text(a.name) }
                TableColumn(L("Size")) { a in Text(a.size.map { ByteCountFormatter.string(fromByteCount: Int64($0), countStyle: .file) } ?? "") }.width(80)
                TableColumn(L("Modified")) { a in Text(a.modified.map { $0.formatted(date: .abbreviated, time: .shortened) } ?? "") }.width(140)
                TableColumn(L("Description")) { a in Text(a.description) }
            }.frame(minHeight: 160)
            .onChange(of: model.selected) { _, s in desc = model.items.first { $0.name == s }?.description ?? "" }
            HStack {
                Button(L("Add Files…")) { model.addAsk() }
                Button(L("Paste as Attachment")) { model.pasteAsAttachment() }
                Button(L("Open")) { model.open() }.disabled(model.selected == nil)
                Button(L("Save As…")) { model.save() }.disabled(model.selected == nil)
                Button(L("Delete")) { model.delete() }.disabled(model.selected == nil)
            }
            HStack { TextField(L("Description"), text: $desc); Button(L("Set")) { model.describe(desc) }.disabled(model.selected == nil) }
            if !model.message.isEmpty { Text(model.message).font(.callout).foregroundStyle(.secondary) }
        }.padding(12).onAppear { model.reload() }
        .onDrop(of: [.fileURL], isTargeted: nil) { providers in
            for p in providers { _ = p.loadObject(ofClass: URL.self) { u, _ in if let u { DispatchQueue.main.async { model.add([u]) } } } }
            return true
        }
    }
}

// MARK: find and replace in page text (T-A1.58, T-A8.112)

final class PageTextReplaceModel: DocumentToolModel {
    @Published var find = ""
    @Published var replaceWith = ""
    @Published var options = TextMatchOptions()
    @Published var hits: [PageTextReplace.Hit] = []
    @Published var selected: String?
    @Published var current = 0
    func findAll() {
        guard let f = file else { return }
        hits = PageTextReplace.find(f, find: find, replaceWith: replaceWith, options: options)
        current = 0
        selected = hits.first?.id
        message = hits.isEmpty ? L("Not found in the page text.") : String(format: L("%d found."), hits.count)
        show()
    }
    func show() {
        guard let h = hits.first(where: { $0.id == selected }) else { return }
        wc?.viewer.go(toPage: h.page)
        if let page = wc?.viewer.pdfView.document?.page(at: h.page) {
            let sel = page.selection(for: h.bounds.insetBy(dx: -0.5, dy: -0.5))
            wc?.viewer.pdfView.setCurrentSelection(sel, animate: false)
        }
    }
    func replace(_ chosen: [PageTextReplace.Hit], name: String) {
        guard !chosen.isEmpty else { return }
        var subs: [String] = []
        change(name) { f in let r = try PageTextReplace.replace(f, hits: chosen, producer: AppInfo.producer); subs = r.substitutions; return r.data }
        message = String(format: L("%d replaced."), chosen.count) + (subs.isEmpty ? "" : " " + String(format: L("Font replaced: %@."), subs.joined(separator: ", ")))
        let before = message
        if let f = file { hits = PageTextReplace.find(f, find: find, replaceWith: replaceWith, options: options); selected = hits.first?.id }
        message = before
    }
    func replaceSelected() { if let h = hits.first(where: { $0.id == selected }) { replace([h], name: L("Replace")) } }
    func replaceAll() { if hits.isEmpty { findAll() }; replace(hits, name: L("Replace All")) }
}

struct PageTextReplaceView: View {
    @ObservedObject var model: PageTextReplaceModel
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Form {
                TextField(L("Find"), text: $model.find).onSubmit { model.findAll() }
                TextField(L("Replace with"), text: $model.replaceWith)
                HStack {
                    Toggle(L("Match case"), isOn: $model.options.matchCase)
                    Toggle(L("Whole words"), isOn: $model.options.wholeWord)
                    Toggle(L("Ignore accents"), isOn: $model.options.ignoreAccents)
                    Toggle(L("Regular expression ($1–$9)"), isOn: $model.options.regex)
                }
            }.formStyle(.columns)
            List(model.hits, selection: $model.selected) { h in
                VStack(alignment: .leading) {
                    Text(String(format: L("Page %d"), h.page + 1)).font(.caption).foregroundStyle(.secondary)
                    Text(h.lineText).lineLimit(1)
                    Text("→ " + h.preview).lineLimit(1).foregroundStyle(.secondary)
                }.tag(h.id)
            }.frame(minHeight: 160)
            .onChange(of: model.selected) { _, _ in model.show() }
            HStack {
                Button(L("Find All")) { model.findAll() }.keyboardShortcut(.defaultAction)
                Button(L("Replace")) { model.replaceSelected() }.disabled(model.selected == nil)
                Button(L("Replace All")) { model.replaceAll() }.disabled(model.find.isEmpty)
            }
            Text(L("Each changed line is written again in its own font when it has the characters; otherwise in an installed font.")).font(.caption).foregroundStyle(.secondary)
            if !model.message.isEmpty { Text(model.message).font(.callout).foregroundStyle(.secondary) }
        }.padding(12)
    }
}
