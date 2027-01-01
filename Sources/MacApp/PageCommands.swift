import AppKit
import PDFKit
import SwiftUI
import UniformTypeIdentifiers
import PDFToolboxCore

/// The Pages menu and page grid of a document window (M2).
extension DocumentWindowController {
    // MARK: grid

    var isGridShown: Bool { pageGrid.isViewLoaded && pageGrid.view.superview != nil && !pageGrid.view.isHidden }

    @objc func togglePageGrid(_ s: Any?) { showGrid(!isGridShown) }

    func showGrid(_ show: Bool) {
        if show {
            if pageGrid.view.superview == nil {
                let v = pageGrid.view
                v.translatesAutoresizingMaskIntoConstraints = false
                viewer.view.addSubview(v)
                NSLayoutConstraint.activate([v.topAnchor.constraint(equalTo: viewer.view.topAnchor), v.bottomAnchor.constraint(equalTo: viewer.view.bottomAnchor),
                                             v.leadingAnchor.constraint(equalTo: viewer.view.leadingAnchor), v.trailingAnchor.constraint(equalTo: viewer.view.trailingAnchor)])
                wireGrid()
            }
            pageGrid.view.isHidden = false
            reloadGrid()
            pageGrid.select([viewer.currentPageIndex])
            window?.makeFirstResponder(pageGrid.collection)
        } else if pageGrid.isViewLoaded {
            pageGrid.view.isHidden = true
            window?.makeFirstResponder(viewer.pdfView)
        }
    }

    func reloadGrid() {
        guard isGridShown else { return }
        let sel = pageGrid.selectedPages
        pageGrid.show(pdfDoc?.pdf, labels: pdfDoc?.pageLabels ?? [])
        pageGrid.select(sel)
    }

    func wireGrid() {
        pageGrid.onMove = { [weak self] pages, to in self?.pdfDoc?.move(pages, to: to); self?.selectAfterMove(pages, to: to) }
        pageGrid.onDelete = { [weak self] pages in self?.deletePages(pages) }
        pageGrid.onRotate = { [weak self] page, degrees in self?.pdfDoc?.rotate([page], by: degrees) }
        pageGrid.onCopy = { [weak self] pages in self?.copyPages(pages) }
        pageGrid.onPaste = { [weak self] at in self?.pastePages(at: at) }
        pageGrid.onDropFiles = { [weak self] urls, at in self?.insertFiles(urls, at: at) }
        pageGrid.onOpen = { [weak self] i in self?.showGrid(false); self?.viewer.go(toPage: i) }
        pageGrid.menuBuilder = { [weak self] in self?.pageMenu() ?? NSMenu() }
    }

    func selectAfterMove(_ pages: [Int], to: Int) {
        let n = pages.count
        let start = to - pages.filter { $0 < to }.count
        pageGrid.select(Array(start..<(start + n)))
    }

    /// After any page change: refresh the grid, the sidebar and the page field.
    func pagesChanged() {
        reloadGrid()
        sidebar.attach(viewer, url: pdfDoc?.fileURL)
        updatePageField()
        refreshNotices()
        propertiesWindow?.reload()
        comments.afterChange()
    }

    /// The pages page commands work on: the grid's selection, else the sidebar's selected thumbnails, else the current page.
    var selectedPageIndices: [Int] {
        if isGridShown, !pageGrid.selectedPages.isEmpty { return pageGrid.selectedPages }
        if let d = viewer.pdfView.document {
            let s = sidebar.thumbnails.selectedPages?.map { d.index(for: $0) }.filter { $0 != NSNotFound } ?? []
            if s.count > 1 { return s.sorted() }
        }
        return [viewer.currentPageIndex]
    }

    var pageContext: PageContext? {
        guard let d = pdfDoc else { return nil }
        let sel = selectedPageIndices
        return PageContext(doc: d, current: viewer.currentPageIndex, selected: sel.count > 1 || isGridShown ? sel : [])
    }

    func present<V: View>(_ make: (PageContext, @escaping () -> Void) -> V) {
        guard let ctx = pageContext else { return }
        DialogPresenter.present(on: window) { close in make(ctx, close) }
    }

    func pageMenu() -> NSMenu {
        let m = NSMenu()
        func add(_ t: String, _ sel: Selector) { m.addItem(withTitle: t, action: sel, keyEquivalent: "").target = self }
        add(L("Rotate Right"), #selector(rotatePagesRight(_:))); add(L("Rotate Left"), #selector(rotatePagesLeft(_:)))
        m.addItem(.separator())
        add(L("Copy Pages"), #selector(copySelectedPages(_:))); add(L("Paste Pages"), #selector(pasteSelectedPages(_:)))
        add(L("Duplicate"), #selector(duplicateSelectedPages(_:))); add(L("Delete"), #selector(deleteSelectedPages(_:)))
        add(L("Rename Page Label…"), #selector(renamePageLabel(_:)))
        m.addItem(.separator())
        add(L("Extract Pages…"), #selector(extractPagesDialog(_:))); add(L("Insert Blank Page…"), #selector(insertBlankDialog(_:)))
        add(L("Insert Pages from File…"), #selector(insertFromFile(_:)))
        return m
    }

    // MARK: commands

    @objc func rotatePagesRight(_ s: Any?) { pdfDoc?.rotate(selectedPageIndices, by: 90) }
    @objc func rotatePagesLeft(_ s: Any?) { pdfDoc?.rotate(selectedPageIndices, by: -90) }
    @objc func rotatePages180(_ s: Any?) { pdfDoc?.rotate(selectedPageIndices, by: 180) }
    @objc func flipPagesHorizontally(_ s: Any?) { pdfDoc?.flip(selectedPageIndices, horizontally: true) }
    @objc func flipPagesVertically(_ s: Any?) { pdfDoc?.flip(selectedPageIndices, horizontally: false) }
    @objc func deleteSelectedPages(_ s: Any?) { deletePages(selectedPageIndices) }
    @objc func duplicateSelectedPages(_ s: Any?) { pdfDoc?.duplicate(selectedPageIndices) }
    @objc func reversePages(_ s: Any?) {
        let sel = selectedPageIndices
        guard let d = pdfDoc else { return }
        if sel.count > 1 {
            // Reverse only the selected pages, in their places.
            var order = Array(0..<d.pageCount)
            for (a, b) in zip(sel, sel.reversed()) { order[a] = b }
            d.reorder(order, name: L("Reverse Pages"))
        } else { d.reorder(PageOrder.reversed(d.pageCount), name: L("Reverse Pages")) }
    }
    @objc func normalisePages(_ s: Any?) {
        pdfDoc?.transform(Array(0..<(pdfDoc?.pageCount ?? 0)), name: L("Normalise Pages")) { _, p in
            let (w, h) = p.displayedSize
            return p.resized(to: w, h, mode: .center)
        }
    }
    @objc func oneTallPage(_ s: Any?) {
        pdfDoc?.rebuildWithJob(L("One Tall Page")) { _, cur, job in [try job.stack(cur)] }
    }
    @objc func cropToSelectedArea(_ s: Any?) {
        guard let area = viewer.lastSnapshotArea, let d = pdfDoc else {
            AppModel.shared.gateway.alert(L("Draw the area first"), L("Choose the Snapshot tool, drag a box over the part of the page to keep, then choose Crop to Selected Area."))
            return
        }
        let r = area.rect
        let all = AppModel.shared.gateway.alert(L("Crop which pages?"), L("Keep only the area you drew."), buttons: [L("This Page"), L("All Pages"), L("Cancel")])
        guard all < 2 else { return }
        let pages = all == 1 ? Array(0..<d.pageCount) : [area.page]
        d.transform(pages, name: L("Crop Pages")) { _, p in
            var o = p
            let m = p.mediaBox
            o.page.boxes["CropBox"] = [max(m[0], r.minX), max(m[1], r.minY), min(m[2], r.maxX), min(m[3], r.maxY)]
            return o
        }
    }

    func deletePages(_ pages: [Int]) {
        guard let d = pdfDoc, !pages.isEmpty else { return }
        if pages.count >= d.pageCount {
            AppModel.shared.gateway.alert(L("A PDF needs at least one page"), L("Leave at least one page, or close the document instead."))
            return
        }
        d.delete(pages)
    }

    func copyPages(_ pages: [Int]) {
        guard let d = pdfDoc else { return }
        do { AppModel.shared.gateway.copy(pdf: try d.extractData(pages)) }
        catch { AppModel.shared.gateway.alert(L("The pages couldn’t be copied"), errorText(error)) }
    }
    @objc func copySelectedPages(_ s: Any?) { copyPages(selectedPageIndices) }
    @objc func pasteSelectedPages(_ s: Any?) { pastePages(at: (selectedPageIndices.last ?? viewer.currentPageIndex) + 1) }

    /// Pastes what the clipboard holds as pages (T-A2.42, T-A2.45): PDF pages, a picture (one page the picture's
    /// size) or text (pages of text).
    func pastePages(at index: Int) {
        guard let d = pdfDoc else { return }
        let c = AppModel.shared.gateway.clipboardContents()
        var data: Data?
        var label = L("Paste Pages")
        if let pdf = c.pdf { data = pdf }
        else if let img = c.image, let cg = img.cgImage(forProposedRect: nil, context: nil, hints: nil) {
            let dpi = Double(cg.width) / max(1, Double(img.size.width)) * 72
            data = PageGenerator.imagePages([cg], dpi: [dpi], page: .zero, fit: .pageFromImage)
            label = L("Paste Picture")
        } else if let t = c.text, !t.isEmpty {
            let size = OutPage(try! d.pdfFile(), min(index, d.pageCount) - (index > 0 ? 1 : 0)).displayedSize
            data = PageGenerator.textPages(t, style: .init(size: 12), size: CGSize(width: size.w, height: size.h))
            label = L("Paste Text")
        }
        guard let data, let f = try? PDFFile(data: data) else {
            AppModel.shared.gateway.alert(L("Nothing to paste"), L("Copy pages, a picture or text first."))
            return
        }
        if f.security != nil {
            // Pages copied from this same protected document keep its protection here: its password is enough.
            let same = (try? d.pdfFile())?.trailerID.first == f.trailerID.first && d.password.map { f.authenticate(password: $0) } ?? f.authenticate(password: "")
            if same { d.insertSameProtection(f, at: index, name: label) }
            else if InputOpener.open(fromData: data, file: f) != nil { d.insert(f, otherName: L("Clipboard"), at: index, name: label) }
            if isGridShown { pageGrid.select(Array(index..<(index + f.pageCount))) }
            return
        }
        d.insert(f, otherName: L("Clipboard"), at: index, name: label)
        if isGridShown { pageGrid.select(Array(index..<(index + f.pageCount))) }
    }

    /// Files dropped on the grid or chosen with Insert: PDFs insert their pages, pictures become pages.
    func insertFiles(_ urls: [URL], at index: Int) {
        guard let d = pdfDoc else { return }
        var at = index
        for u in urls {
            guard let f = InputOpener.open(u, needOwner: true) else { continue }
            d.insert(f, otherName: u.lastPathComponent, at: at, name: L("Insert Pages"))
            at += f.pageCount
        }
    }

    @objc func insertFromFile(_ s: Any?) {
        guard let u = AppModel.shared.gateway.chooseItems(folders: false, types: [.pdf], multiple: false)?.first,
              let f = InputOpener.open(u, needOwner: true) else { return }
        present { ctx, close in InsertFileDialog(ctx: ctx, file: f, fileName: u.lastPathComponent, close: close) }
    }
    @objc func insertImages(_ s: Any?) {
        guard let urls = AppModel.shared.gateway.chooseItems(folders: false, types: [.image], multiple: true), let d = pdfDoc else { return }
        let at = (selectedPageIndices.last ?? viewer.currentPageIndex) + 1
        let size = (try? OutPage(d.pdfFile(), max(0, at - 1)).displayedSize) ?? (PaperSize.a4.width, PaperSize.a4.height)
        var frames: [(image: CGImage, dpi: Double)] = []
        for u in urls { frames += PageGenerator.loadImages(u) }
        guard !frames.isEmpty, let f = try? PDFFile(data: PageGenerator.imagePages(frames.map(\.image), dpi: frames.map(\.dpi),
                                                                                       page: CGSize(width: size.0, height: size.1), fit: .fit, margin: 0)) else {
            AppModel.shared.gateway.alert(L("No pictures could be read"), L("Choose PNG, JPEG, TIFF, HEIC or other picture files."))
            return
        }
        d.insert(f, otherName: L("Pictures"), at: at, name: L("Insert Pictures"))
    }

    @objc func insertBlankDialog(_ s: Any?) { present { InsertBlankDialog(ctx: $0, close: $1) } }
    @objc func deletePagesDialog(_ s: Any?) { present { DeletePagesDialog(ctx: $0, close: $1) } }
    @objc func extractPagesDialog(_ s: Any?) { present { ExtractPagesDialog(ctx: $0, close: $1) } }
    @objc func duplicatePagesDialog(_ s: Any?) { present { DuplicatePagesDialog(ctx: $0, close: $1) } }
    @objc func movePagesDialog(_ s: Any?) { present { MovePagesDialog(ctx: $0, close: $1) } }
    @objc func reorganiseDialog(_ s: Any?) { present { ReorganiseDialog(ctx: $0, close: $1) } }
    @objc func pageSizeDialog(_ s: Any?) { present { PageSizeDialog(ctx: $0, close: $1) } }
    @objc func cropDialog(_ s: Any?) { present { CropDialog(ctx: $0, close: $1) } }
    @objc func pageLabelsDialog(_ s: Any?) { present { PageLabelsDialog(ctx: $0, close: $1) } }
    @objc func removeBlankPagesDialog(_ s: Any?) { present { FindPagesDialog(ctx: $0, kind: .blank, close: $1) } }
    @objc func findDuplicatePagesDialog(_ s: Any?) { present { FindPagesDialog(ctx: $0, kind: .duplicates, close: $1) } }
    @objc func contentsPageDialog(_ s: Any?) { present { ContentsDialog(ctx: $0, close: $1) } }
    @objc func overlayDialog(_ s: Any?) { present { OverlayDialog(ctx: $0, close: $1) } }
    @objc func halvePagesDialog(_ s: Any?) { present { HalveDialog(ctx: $0, close: $1) } }
    @objc func sheetLayoutDialog(_ s: Any?) { present { SheetLayoutDialog(ctx: $0, close: $1) } }
    @objc func selectPagesDialog(_ s: Any?) {
        present { ctx, close in
            SelectPagesDialog(ctx: ctx, close: close) { [weak self] pages in
                guard let self else { return }
                self.showGrid(true)
                self.pageGrid.select(pages)
            }
        }
    }
    @objc func replacePages(_ s: Any?) {
        guard let d = pdfDoc, let u = AppModel.shared.gateway.chooseItems(folders: false, types: [.pdf], multiple: false)?.first,
              let f = InputOpener.open(u, needOwner: true) else { return }
        let pages = selectedPageIndices
        let detail = String(format: L("Pages %@ of this document are replaced by pages 1–%d of “%@”. Comments and links on the old pages go with them."),
                            PageRange.describe(pages), min(pages.count, f.pageCount), u.lastPathComponent)
        guard AppModel.shared.gateway.alert(L("Replace Pages"), detail, buttons: [L("Replace"), L("Cancel")]) == 0 else { return }
        d.replace(pages, with: f, otherName: u.lastPathComponent, from: Array(0..<min(pages.count, f.pageCount)))
    }

    func validatePageItem(_ item: NSMenuItem) -> Bool? {
        switch item.action {
        case #selector(togglePageGrid(_:)): item.state = isGridShown ? .on : .off; return true
        case #selector(deleteSelectedPages(_:)): return (pdfDoc?.pageCount ?? 0) > selectedPageIndices.count
        case #selector(cropToSelectedArea(_:)): return true
        default: return nil
        }
    }
}

extension InputOpener {
    /// Pasted PDF data that is protected: its password (owner, as its pages land in another file).
    static func open(fromData data: Data, file f: PDFFile) -> PDFFile? {
        if let sec = f.security, sec.isOwner { return f }
        for _ in 0..<3 {
            guard let pw = AppModel.shared.gateway.ask(L("Password Required"), L("The copied pages are protected. Type their owner password to paste them."),
                                                       placeholder: L("Password"), secure: true, initial: "", okTitle: L("Paste")) else { return nil }
            if f.authenticate(password: pw), f.security?.isOwner == true { return f }
        }
        return nil
    }
}

extension DocumentWindowController {
    /// Rename Page Label… (T-A2.98): one page gets its own label; the pages after it keep theirs.
    @objc func renamePageLabel(_ s: Any?) {
        guard let d = pdfDoc, let f = try? d.pdfFile() else { return }
        let page = (isGridShown ? pageGrid.selectedPages.first : nil) ?? viewer.currentPageIndex
        let current = d.pageLabels.indices.contains(page) ? d.pageLabels[page] : String(page + 1)
        guard let text = AppModel.shared.gateway.ask(String(format: L("Label for page %d"), page + 1),
                                                     L("Type the page’s label, or leave it empty for its plain number."),
                                                     placeholder: L("Label"), initial: current, okTitle: L("Rename")) else { return }
        let t = text.trimmingCharacters(in: .whitespaces)
        guard t != current else { return }
        d.setLabels(PDFPageLabelRange.setting(f.pageLabelRanges, page: page, to: t, pageCount: f.pageCount))
    }
}
