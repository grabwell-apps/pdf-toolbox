import AppKit
import SwiftUI
import PDFToolboxCore

/// Forms > Page Templates… (T-A5.72): name pages as templates, hide and show them, make new pages from them.
final class PageTemplatesModel: ObservableObject {
    @Published var templates: [PageTemplates.Template] = []
    @Published var selection: String?
    weak var wc: DocumentWindowController?
    var gateway: SystemGateway { AppModel.shared.gateway }
    init(_ wc: DocumentWindowController) { self.wc = wc; reload() }

    func reload() { templates = (try? wc?.pdfDoc?.pdfFile()).map { PageTemplates.list($0) } ?? [] }
    var current: Int { wc?.viewer.currentPageIndex ?? 0 }

    @discardableResult
    func change(_ action: String, _ make: @escaping (PDFFile) throws -> Data?) -> Bool {
        guard let d = wc?.pdfDoc else { return false }
        var nothing = false
        let ok = d.changeDocument(action) { f in
            guard let data = try make(f) else { nothing = true; return Data(f.bytes) }
            return data
        }
        reload()
        return ok && !nothing
    }

    func add() {
        guard let name = gateway.ask(L("Add Template"), String(format: L("Name for a template made from page %d:"), current + 1), placeholder: L("Template name"),
                                     secure: false, initial: "", okTitle: L("Add")) else { return }
        let page = current
        if change(L("Add Template"), { try PageTemplates.add($0, name: name, page: page, producer: AppInfo.producer) }) { selection = name.trimmingCharacters(in: .whitespaces) }
    }
    func rename() {
        guard let old = selection, let new = gateway.ask(L("Rename Template"), String(format: L("New name for “%@”:"), old), placeholder: "", secure: false, initial: old, okTitle: L("Rename")) else { return }
        if change(L("Rename Template"), { try PageTemplates.rename($0, old, to: new, producer: AppInfo.producer) }) { selection = new }
    }
    func replace() {
        guard let n = selection else { return }
        let page = current
        guard gateway.alert(String(format: L("Replace “%@” with page %d?"), n, page + 1), L("The template will make copies of this page from now on."),
                            buttons: [L("Replace"), L("Cancel")], style: .warning, suppressionID: nil, window: wc?.window) == 0 else { return }
        change(L("Replace Template"), { try PageTemplates.replace($0, n, withPage: page, producer: AppInfo.producer) })
    }
    func delete() {
        guard let n = selection else { return }
        guard gateway.alert(String(format: L("Delete the template “%@”?"), n), L("The page stays in the document; only its template name goes."),
                            buttons: [L("Delete"), L("Cancel")], style: .warning, suppressionID: nil, window: wc?.window) == 0 else { return }
        if change(L("Delete Template"), { try PageTemplates.delete($0, n, producer: AppInfo.producer) }) { selection = nil }
    }
    func goTo() {
        guard let t = templates.first(where: { $0.name == selection }), let p = t.page else { return }
        wc?.viewer.go(toPage: p)
    }
    func setHidden(_ name: String, _ hidden: Bool) {
        change(hidden ? L("Hide Template") : L("Show Template"), { try PageTemplates.setHidden($0, name, hidden, producer: AppInfo.producer) })
    }
    func spawn(renameFields: Bool) {
        guard let n = selection else { return }
        let after = current
        if change(L("Add Page from Template"), { try PageTemplates.spawn($0, n, after: after, renameFields: renameFields, producer: AppInfo.producer) }) {
            wc?.viewer.go(toPage: after + 1)
        }
    }
}

struct PageTemplatesView: View {
    @ObservedObject var model: PageTemplatesModel
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(L("A template is a page with a name. Hidden templates leave the document until shown again; new pages can be made from any template."))
                .font(.caption).foregroundColor(.secondary)
            List(model.templates, id: \.name, selection: $model.selection) { t in
                HStack {
                    Toggle("", isOn: Binding(get: { !t.isHidden }, set: { model.setHidden(t.name, !$0) })).labelsHidden()
                        .help(L("Shown in the document"))
                    Text(t.name)
                    Spacer()
                    Text(t.page.map { String(format: L("page %d"), $0 + 1) } ?? L("hidden")).foregroundColor(.secondary)
                }.tag(t.name)
            }
            .overlay(model.templates.isEmpty ? Text(L("No templates yet. Go to a page and click Add.")).foregroundColor(.secondary) : nil)
            .frame(minHeight: 160)
            HStack {
                Button(L("Add…")) { model.add() }
                Button(L("Go To")) { model.goTo() }.disabled(model.templates.first { $0.name == model.selection }?.page == nil)
                Button(L("Rename…")) { model.rename() }.disabled(model.selection == nil)
                Button(L("Replace")) { model.replace() }.disabled(model.selection == nil)
                Button(L("Delete")) { model.delete() }.disabled(model.selection == nil)
            }
            HStack {
                Button(L("Add Page from Template")) { model.spawn(renameFields: true) }.disabled(model.selection == nil)
                    .help(L("A new page after the current one; its fields get names of their own"))
                Button(L("Add Page Sharing Fields")) { model.spawn(renameFields: false) }.disabled(model.selection == nil)
                    .help(L("A new page whose fields show the same values as the template’s"))
            }
        }.padding(14).frame(minWidth: 460, minHeight: 320)
    }
}

extension DocumentWindowController {
    @objc func showPageTemplates(_ s: Any?) {
        let model = PageTemplatesModel(self)
        objc_setAssociatedObject(self, &PageTemplatesKey.model, model, .OBJC_ASSOCIATION_RETAIN)
        guard !AppModel.shared.isSelfTest else { return }
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 480, height: 360), styleMask: [.titled, .closable, .resizable, .utilityWindow], backing: .buffered, defer: false)
        panel.title = String(format: L("Page Templates — %@"), pdfDoc?.displayName ?? "")
        panel.contentView = NSHostingView(rootView: PageTemplatesView(model: model))
        panel.contentMinSize = NSSize(width: 460, height: 320)
        panel.isReleasedWhenClosed = false
        panel.center()
        panel.makeKeyAndOrderFront(nil)
        objc_setAssociatedObject(self, &PageTemplatesKey.panel, panel, .OBJC_ASSOCIATION_RETAIN)
    }
    var pageTemplatesModel: PageTemplatesModel? { objc_getAssociatedObject(self, &PageTemplatesKey.model) as? PageTemplatesModel }
}
enum PageTemplatesKey { nonisolated(unsafe) static var model = 0; nonisolated(unsafe) static var panel = 0 }

extension FormController {
    /// A script's spawn request: a new page from the template (overlaying an existing page isn't done: the page
    /// is added after it instead, and the console says so).
    func spawnFromScript(_ json: String) {
        guard let o = (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String: Any], let name = o["name"] as? String,
              let d = doc, let count = d.pdf?.pageCount else { return }
        let page = (o["page"] as? NSNumber)?.intValue ?? 0
        let rename = (o["rename"] as? Bool) ?? true
        let overlay = (o["overlay"] as? Bool) ?? true
        // Overlaying adds the page after the one named; past the end it is appended.
        let after = max(-1, min(page, count - 1))
        if overlay && page < count { viewer?.showTip(String(format: L("Template “%@”: overlaying a page isn’t supported; a new page was added after page %d."), name, page + 1)) }
        _ = d.changeDocument(L("Add Page from Template")) { f in
            try PageTemplates.spawn(f, name, after: after, renameFields: rename, producer: AppInfo.producer)
        }
        afterChange()
    }
}
