import AppKit
import SwiftUI
import PDFKit
import UniformTypeIdentifiers
import PDFToolboxCore

/// Tools > Edit Content (M12): the content editing mode and the structure windows.
extension DocumentWindowController {
    func setupContentEditing() {
        viewer.content = content
        viewer.pdfView.content = content
    }

    @objc func toggleContentEditing(_ s: Any?) {
        if content.active {
            content.stop()
            ContentPropertiesPanel.close(content)
        } else if content.start() {
            ContentPropertiesPanel.show(content)
        }
    }
    /// Turns the mode on when needed; false when it was refused.
    func ensureContentEditing() -> Bool {
        if content.active { return true }
        guard content.start() else { return false }
        ContentPropertiesPanel.show(content)
        return true
    }
    @objc func addTextToPage(_ s: Any?) {
        guard ensureContentEditing() else { return }
        content.tool = .addText
        content.tip(L("Click where the text should start."))
    }
    @objc func addImageToPage(_ s: Any?) {
        guard ensureContentEditing() else { return }
        content.tip(L("Drag a box for the picture."))
        viewer.pdfView.requestArea { [weak self] r in
            guard let self, let (page, rect) = r, let d = self.viewer.pdfView.document else { return }
            self.content.addImageAsk(page: d.index(for: page), rect: rect)
        }
    }
    @objc func eraseObjects(_ s: Any?) {
        guard ensureContentEditing() else { return }
        content.tool = .erase
        content.tip(L("Click items to delete them; Esc stops."))
    }
    @objc func showContentProperties(_ s: Any?) {
        guard ensureContentEditing() else { return }
        ContentPropertiesPanel.show(content)
    }
    @objc func duplicateContentToPages(_ s: Any?) {
        guard content.selection != nil, let d = pdfDoc else { return }
        guard let text = AppModel.shared.gateway.ask(L("Duplicate to Pages"), L("Copy the selected items, in the same place, onto these pages (for example 2-5, 8 or “all”):"),
                                                      placeholder: L("all"), secure: false, initial: L("all"), okTitle: L("Duplicate")) else { return }
        let t = text.trimmingCharacters(in: .whitespaces).lowercased()
        let pages: [Int]
        if t.isEmpty || t == L("all").lowercased() { pages = Array(0..<d.pageCount) }
        else {
            guard let r = try? PageRange.parse(text, pageCount: d.pageCount) else {
                AppModel.shared.gateway.alert(L("These pages can’t be read"), L("Write page numbers and ranges such as 2-5, 8."), buttons: [L("OK")], style: .warning, suppressionID: nil, window: window)
                return
            }
            pages = r.pages
        }
        content.duplicate(to: pages)
    }
    @objc func moveContentToLayer(_ s: Any?) {
        guard content.selection != nil, let f = try? pdfDoc?.pdfFile() else { return }
        let layers = LayerTools.list(f)
        let hint = layers.isEmpty ? L("A new layer is made with this name.") : String(format: L("Existing layers: %@. Another name makes a new layer."), layers.map(\.name).joined(separator: ", "))
        guard let name = AppModel.shared.gateway.ask(L("Move to Layer"), hint, placeholder: L("Layer"), secure: false, initial: layers.first?.name ?? "", okTitle: L("Move")),
              !name.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        if let l = layers.first(where: { $0.name == name }) { content.moveToLayer(l.id) } else { content.moveToLayer(nil, newName: name) }
    }

    // MARK: structure windows

    var bookmarkModel: BookmarkEditorModel { structureModel("bookmarks") { BookmarkEditorModel($0) } }
    var linksModel: LinksModel { structureModel("links") { LinksModel($0) } }
    var destinationsModel: DestinationsModel { structureModel("destinations") { DestinationsModel($0) } }
    var layersModel: LayersModel { structureModel("layers") { LayersModel($0) } }
    var attachmentsModel: AttachmentsModel { structureModel("attachments") { AttachmentsModel($0) } }
    var pageTextReplaceModel: PageTextReplaceModel { structureModel("pagetext") { PageTextReplaceModel($0) } }
    func structureModel<M: DocumentToolModel>(_ id: String, _ make: (DocumentWindowController) -> M) -> M {
        if let m = StructureModels.models[ObjectIdentifier(self)]?[id] as? M { return m }
        let m = make(self)
        StructureModels.models[ObjectIdentifier(self), default: [:]][id] = m
        return m
    }

    @objc func findReplacePageText(_ s: Any?) {
        let m = pageTextReplaceModel
        if let sel = viewer.pdfView.currentSelection?.string, !sel.isEmpty, sel.count < 80 { m.find = sel }
        DocumentPanel.show("pagetext", for: self, title: L("Find and Replace in Page Text"), size: NSSize(width: 520, height: 460)) { PageTextReplaceView(model: m) }
    }
    @objc func editBookmarks(_ s: Any?) {
        let m = bookmarkModel; m.reload()
        DocumentPanel.show("bookmarks", for: self, title: L("Bookmarks"), size: NSSize(width: 560, height: 560)) { BookmarkEditorView(model: m) }
    }
    @objc func editLinks(_ s: Any?) {
        let m = linksModel; m.reload()
        DocumentPanel.show("links", for: self, title: L("Links"), size: NSSize(width: 620, height: 520)) { LinksView(model: m) }
    }
    @objc func editDestinations(_ s: Any?) {
        let m = destinationsModel; m.reload()
        DocumentPanel.show("destinations", for: self, title: L("Named Destinations"), size: NSSize(width: 440, height: 380)) { DestinationsView(model: m) }
    }
    @objc func editLayers(_ s: Any?) {
        let m = layersModel; m.reload()
        DocumentPanel.show("layers", for: self, title: L("Layers"), size: NSSize(width: 560, height: 400)) { LayersView(model: m) }
    }
    @objc func editAttachments(_ s: Any?) {
        let m = attachmentsModel; m.reload()
        DocumentPanel.show("attachments", for: self, title: L("Attachments"), size: NSSize(width: 600, height: 380)) { AttachmentsView(model: m) }
    }
    @objc func flattenLayers(_ s: Any?) { let m = layersModel; m.reload(); m.flatten() }
    /// The PDF files of a portfolio joined into one new document (T-A8.199).
    @objc func flattenPortfolio(_ s: Any?) {
        guard let d = pdfDoc, let f = try? d.pdfFile() else { return }
        guard AttachmentTools.isPortfolio(f) || !AttachmentTools.list(f).isEmpty else {
            AppModel.shared.gateway.alert(L("Nothing to flatten"), L("This document isn’t a portfolio and has no attached PDF files."), buttons: [L("OK")], style: .informational, suppressionID: nil, window: window)
            return
        }
        do {
            let r = try AttachmentTools.flatten(f, producer: AppInfo.producer)
            let base = (d.displayName as NSString).deletingPathExtension
            guard let url = AppModel.shared.gateway.saveLocation(suggestedName: base + " (flattened).pdf", types: [.pdf]) else { return }
            try r.data.write(to: url)
            if !r.leftOut.isEmpty {
                AppModel.shared.gateway.alert(L("Some files were left out"), String(format: L("Only PDF files can be joined. Not included: %@"), r.leftOut.joined(separator: ", ")),
                                              buttons: [L("OK")], style: .informational, suppressionID: nil, window: window)
            }
            AppModel.shared.gateway.afterSaving([url], open: true)
        } catch {
            AppModel.shared.gateway.alert(L("The portfolio couldn’t be flattened"), errorText(error), buttons: [L("OK")], style: .warning, suppressionID: nil, window: window)
        }
    }
}

/// The structure windows' models, one set per document window.
enum StructureModels {
    static var models: [ObjectIdentifier: [String: DocumentToolModel]] = [:]
}

extension AppDelegate {
    /// A portfolio from chosen files: a cover page listing them, the files attached (T-A8.199).
    @objc func createPortfolio(_ s: Any?) {
        let g = AppModel.shared.gateway
        guard let urls = g.chooseItems(folders: false, types: [.item], multiple: true), !urls.isEmpty else { return }
        guard urls.count >= 2 else {
            g.alert(L("Choose two or more files"), L("A portfolio holds several files. Choose at least two."), buttons: [L("OK")], style: .informational, suppressionID: nil, window: nil)
            return
        }
        let files = urls.compactMap { u in (try? Data(contentsOf: u)).map { (name: u.lastPathComponent, data: $0) } }
        guard !files.isEmpty else { return }
        do {
            let data = try AttachmentTools.portfolio(files: files, title: L("Portfolio"), producer: AppInfo.producer)
            guard let url = g.saveLocation(suggestedName: L("Portfolio") + ".pdf", types: [.pdf]) else { return }
            try data.write(to: url)
            g.afterSaving([url], open: true)
        } catch {
            g.alert(L("The portfolio couldn’t be made"), errorText(error), buttons: [L("OK")], style: .warning, suppressionID: nil, window: nil)
        }
    }
}
