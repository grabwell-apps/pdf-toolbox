import AppKit
import SwiftUI
import PDFKit
import UniformTypeIdentifiers
import PDFToolboxCore

/// The window's comment commands (Comment menu, toolbar, Edit menu items for comments).
extension DocumentWindowController {
    /// Attaches the comment layer once the document is shown.
    func setupComments() {
        let c = comments
        viewer.comments = c
        viewer.pdfView.comments = c
        viewer.pdfView.onToolKey = { [weak self] k in self?.toolKey(k) ?? false }
        let host = NSHostingView(rootView: CommentListView(model: c.list))
        sidebar.installCommentsPane(host)
        c.onToolChange = { [weak self] t in self?.commentToolChanged(t) }
        c.afterChange()
        viewer.applyPageBoxes()
    }

    func commentToolChanged(_ t: CommentTool?) {
        if let t { setTool(.select); viewer.showTip(String(format: L("%@: %@"), L(t.title), CommentController.tip(for: t))) }
        else { viewer.showTip("") }
        annotateItem?.image = NSImage(systemSymbolName: t?.symbol ?? "pencil.tip.crop.circle", accessibilityDescription: L("Comment"))
    }

    var annotateItem: NSMenuToolbarItem? { window?.toolbar?.items.first { $0.itemIdentifier.rawValue == "annotate" } as? NSMenuToolbarItem }

    /// The toolbar's comment tool menu (T-A8.1).
    func annotateToolbarItem(_ id: NSToolbarItem.Identifier) -> NSToolbarItem {
        let i = NSMenuToolbarItem(itemIdentifier: id)
        i.label = L("Comment"); i.paletteLabel = L("Comment Tools"); i.toolTip = L("Choose a comment tool")
        i.image = NSImage(systemSymbolName: "pencil.tip.crop.circle", accessibilityDescription: L("Comment"))
        i.menu = CommentMenus.toolMenu()
        i.showsIndicator = true
        i.action = #selector(showCommentList(_:)); i.target = self
        return i
    }

    // MARK: actions

    @objc func chooseCommentTool(_ i: NSMenuItem) {
        guard let r = i.representedObject as? String, let t = CommentTool(rawValue: r) else { return }
        comments.setTool(comments.tool == t ? nil : t)
    }
    @objc func noCommentTool(_ s: Any?) { comments.setTool(nil) }
    @objc func showCommentList(_ s: Any?) {
        if sidebarItem.isCollapsed { split.toggleSidebar(nil) }
        sidebar.show(.comments)
    }
    @objc func toggleCommentsShown(_ s: Any?) { comments.setCommentsShown(!comments.commentsShown) }
    @objc func openAllPopups(_ s: Any?) { comments.setPopups(open: true) }
    @objc func closeAllPopups(_ s: Any?) { comments.setPopups(open: false) }
    @objc func resetPopupLocation(_ s: Any?) { comments.resetPopupLocation() }
    @objc func importCommentsMenu(_ s: Any?) { comments.importComments() }
    @objc func exportCommentsMenu(_ s: Any?) { comments.exportDialog() }
    @objc func summarizeCommentsMenu(_ s: Any?) { comments.summarizeDialog() }
    @objc func flattenCommentsMenu(_ s: Any?) { comments.flattenDialog() }
    @objc func deleteAllCommentsMenu(_ s: Any?) { comments.removeAllComments() }
    @objc func commentProperties(_ s: Any?) { InspectorPanel.show(comments) }
    @objc func keepCommentTool(_ s: Any?) { comments.updateSettings { $0.keepToolSelected.toggle() } }
    @objc func toggleThinLines(_ s: Any?) { comments.updateSettings { $0.thinLines.toggle() }; comments.applyVisibility() }
    @objc func toggleGrid(_ s: Any?) { comments.updateSettings { $0.showGrid.toggle() }; comments.refreshOverlays() }
    @objc func toggleSnapToGrid(_ s: Any?) { comments.updateSettings { $0.snapToGrid.toggle() } }
    @objc func toggleSnapToGuides(_ s: Any?) { comments.updateSettings { $0.snapToGuides.toggle() } }
    @objc func toggleSnapToObjects(_ s: Any?) { comments.updateSettings { $0.snapToObjects.toggle() } }
    @objc func toggleRulers(_ s: Any?) { comments.updateSettings { $0.showRulers.toggle() }; applyRulers() }
    @objc func addGuide(_ i: NSMenuItem) {
        let vertical = i.tag == 1
        let unit = comments.settings.units
        guard let t = AppModel.shared.gateway.ask(vertical ? L("Add Vertical Guide") : L("Add Horizontal Guide"),
                                                  String(format: L("Distance from the %@ edge of the page, in %@."), vertical ? L("left") : L("bottom"), unit),
                                                  placeholder: "1", secure: false, initial: "", okTitle: L("Add")),
              let v = Double(t.replacingOccurrences(of: ",", with: ".")) else { return }
        let pts = v * Measurement.pointsPerUnit(unit)
        if vertical { comments.guides.xs.append(pts) } else { comments.guides.ys.append(pts) }
        comments.refreshOverlays()
    }
    @objc func clearGuides(_ s: Any?) { comments.guides = ([], []); comments.refreshOverlays() }
    @objc func calibrateMenu(_ s: Any?) { comments.startCalibration() }
    @objc func measurementScales(_ s: Any?) { comments.scalesDialog() }
    @objc func exportMeasurements(_ s: Any?) { comments.export(.measurements) }
    @objc func addingMachine(_ s: Any?) { comments.showAddingMachine() }
    @objc func findScaleOnPage(_ s: Any?) { comments.offerScaleFromPage(viewer.currentPageIndex) }
    @objc func storeScaleInPage(_ i: NSMenuItem) { comments.storeScale(allPages: i.tag == 1) }
    @objc func chooseStamp(_ i: NSMenuItem) {
        guard let r = i.representedObject as? String else { return }
        comments.stamp = r.hasPrefix("custom:") ? .custom(String(r.dropFirst(7))) : .standard(r)
        comments.setTool(.stamp)
    }
    @objc func newStampFromFile(_ s: Any?) {
        let types: [UTType] = [.pdf, .png, .jpeg, .tiff, .heic, .gif, .bmp]
        guard let url = AppModel.shared.gateway.chooseItems(folders: false, types: types, multiple: false)?.first else { return }
        CommentMenus.addCustomStamp(from: url, controller: comments)
    }
    @objc func newStampFromClipboard(_ s: Any?) {
        let c = AppModel.shared.gateway.clipboardContents()
        var data = c.pdf
        if data == nil, let img = c.image { data = StampImage.pdf(from: img) }
        guard let d = data else {
            AppModel.shared.gateway.alert(L("Nothing to make a stamp from"), L("Copy a picture or a PDF first."), buttons: [L("OK")], style: .informational, suppressionID: nil, window: window)
            return
        }
        CommentMenus.saveStamp(d, suggested: L("Pasted Stamp"), controller: comments)
    }
    @objc func newTextStamp(_ s: Any?) {
        guard let t = AppModel.shared.gateway.ask(L("New Text Stamp"), L("Type the stamp’s text. %name%, %date%, %time% and %counter% are filled in when you stamp."),
                                                  placeholder: L("REVIEWED"), secure: false, initial: "", okTitle: L("Next")), !t.isEmpty else { return }
        let colour = comments.settings.style(.stamp).color ?? AnnotColor(0.8, 0.1, 0.1)
        guard let title = AppModel.shared.gateway.ask(L("New Stamp"), L("Name the stamp."), placeholder: L("Stamp name"), secure: false,
                                                      initial: t, okTitle: L("Save")), !title.isEmpty else { return }
        do {
            let e = try AppModel.shared.stampLibrary.addText(t, color: colour, title: title, category: L("Text Stamps"))
            comments.stamp = .custom(e.id); comments.setTool(.stamp)
        } catch { CommentMenus.failed(error, comments) }
    }
    @objc func groupComments(_ s: Any?) {
        if comments.groupSelection() { viewer.showTip(L("Grouped: the first comment’s note, status and replies stand for the group.")) }
    }
    @objc func ungroupComments(_ s: Any?) { comments.ungroupSelection() }
    @objc func copyCommentsToPages(_ s: Any?) {
        guard !comments.selected.isEmpty, let n = pdfDoc?.pdf?.pageCount,
              let text = AppModel.shared.gateway.ask(L("Copy to Pages"), String(format: L("Pages to copy the selected comments to (1–%d), for example 2-5, 8 or all."), n),
                                                     placeholder: L("Pages"), initial: "all", okTitle: L("Copy")) else { return }
        do {
            let pages = text.trimmingCharacters(in: .whitespaces).lowercased() == "all" ? Array(0..<n) : try PageSelection.evaluate(text, pageCount: n)
            let k = comments.copySelection(toPages: pages)
            viewer.showTip(String(format: L("%d comments copied."), k))
        } catch { AppModel.shared.gateway.alert(L("Those pages can’t be used"), errorText(error), window: window) }
    }
    @objc func replaceCommentColour(_ s: Any?) { DialogPresenter.present(on: window) { close in ReplaceColourDialog(controller: self.comments, close: close) } }
    @objc func manageStamps(_ s: Any?) { DialogPresenter.present(on: window) { close in StampManagerView(controller: self.comments, close: close) } }
    @objc func newStampFromCommentMenu(_ s: Any?) { comments.newStampFromComment() }
    @objc func newDocumentFromCommentsMenu(_ s: Any?) { comments.newDocumentFromComments() }
    @objc func copyCommentStyle(_ s: Any?) { comments.copyStyle() }
    @objc func pasteCommentStyle(_ s: Any?) { comments.applyCopiedStyle() }
    @objc func makeCommentStyleDefault(_ s: Any?) { comments.makeDefault() }
    @objc func lockComments(_ s: Any?) { comments.setLocked(!(comments.selected.first?.isLocked ?? false)) }
    @objc func bringCommentToFront(_ s: Any?) { comments.arrange(.front) }
    @objc func sendCommentToBack(_ s: Any?) { comments.arrange(.back) }
    @objc func alignComments(_ i: NSMenuItem) {
        let all: [Arrange.Align] = [.left, .centre, .right, .top, .middle, .bottom]
        guard all.indices.contains(i.tag) else { return }
        comments.align(all[i.tag], to: .selection)
    }
    @objc func distributeComments(_ i: NSMenuItem) { comments.distribute(horizontally: i.tag == 0) }
    @objc func flattenSelectedComments(_ s: Any?) { comments.flattenSelected() }
    @objc func useCommentStyle(_ i: NSMenuItem) {
        guard let id = i.representedObject as? String, let cs = comments.savedStyles.first(where: { $0.id == id }) else { return }
        comments.use(cs)
    }
    @objc func manageCommentStyles(_ s: Any?) { DialogPresenter.present(on: window) { close in StyleManagerView(close: close) } }
    @objc func toggleExclusiveMode(_ s: Any?) { comments.updateSettings { $0.exclusiveMode.toggle() } }
    @objc func openNonEmptyPopups(_ s: Any?) { comments.setPopups(open: true, onlyNonEmpty: true) }
    @objc func applyColourPreset(_ i: NSMenuItem) { comments.applyPreset(i.tag) }
    @objc func markAllResults(_ i: NSMenuItem) {
        let tools: [CommentTool] = [.highlight, .underline, .squiggly, .strikeOut]
        guard tools.indices.contains(i.tag) else { return }
        _ = comments.markAll(results, with: tools[i.tag])
    }
    @objc func bringCommentForward(_ s: Any?) { comments.arrange(.forward) }
    @objc func sendCommentBackward(_ s: Any?) { comments.arrange(.backward) }
    @objc func makeSameSize(_ i: NSMenuItem) { comments.sameSize(width: i.tag != 2, height: i.tag != 1) }
    // Edit menu items for comments (PDFKit's view doesn't handle these, so they reach the window).
    @objc func cut(_ s: Any?) { if forms.mode == .design { forms.cutSelected() } else { comments.cutSelected() } }
    @objc func paste(_ s: Any?) { if forms.mode == .design { forms.paste(linked: false) } else { comments.paste() } }
    @objc func delete(_ s: Any?) { if forms.mode == .design { forms.deleteSelected() } else { comments.deleteSelected() } }
    @objc func duplicateComments(_ s: Any?) { comments.duplicateSelected() }

    /// Rulers along the view (T-A8.63), in the units chosen in Settings.
    func applyRulers() {
        guard let scroll = viewer.pdfView.documentView?.enclosingScrollView else { return }
        let on = comments.settings.showRulers
        if on {
            let name = NSRulerView.UnitName("GPDF-\(comments.settings.units)")
            let step = Measurement.pointsPerUnit(comments.settings.units) * Double(viewer.pdfView.scaleFactor)
            NSRulerView.registerUnit(withName: name, abbreviation: comments.settings.units, unitToPointsConversionFactor: CGFloat(step),
                                     stepUpCycle: [2], stepDownCycle: [0.5, 0.2])
            scroll.hasHorizontalRuler = true; scroll.hasVerticalRuler = true
            scroll.horizontalRulerView?.measurementUnits = name
            scroll.verticalRulerView?.measurementUnits = name
        }
        scroll.rulersVisible = on
    }

    func validateCommentItem(_ item: NSMenuItem) -> Bool? {
        if item.action == #selector(groupComments(_:)) { return comments.canGroup }
        if item.action == #selector(ungroupComments(_:)) { return comments.canUngroup }
        if item.action == #selector(copyCommentsToPages(_:)) { return !comments.selected.isEmpty }
        let c = comments, s = c.settings
        let hasSel = !c.selected.isEmpty
        switch item.action {
        case #selector(chooseCommentTool(_:)): item.state = (item.representedObject as? String) == c.tool?.rawValue ? .on : .off; return pdfDoc != nil
        case #selector(noCommentTool(_:)): item.state = c.tool == nil ? .on : .off; return true
        case #selector(chooseStamp(_:)):
            let r = item.representedObject as? String
            switch c.stamp { case .standard(let id): item.state = r == id ? .on : .off; case .custom(let id): item.state = r == "custom:" + id ? .on : .off; case .hand: item.state = .off }
            return true
        case #selector(toggleCommentsShown(_:)): item.title = c.commentsShown ? L("Hide Comments") : L("Show Comments"); return true
        case #selector(keepCommentTool(_:)): item.state = s.keepToolSelected ? .on : .off; return true
        case #selector(toggleThinLines(_:)): item.state = s.thinLines ? .on : .off; return true
        case #selector(toggleGrid(_:)): item.state = s.showGrid ? .on : .off; return true
        case #selector(toggleSnapToGrid(_:)): item.state = s.snapToGrid ? .on : .off; return true
        case #selector(toggleSnapToGuides(_:)): item.state = s.snapToGuides ? .on : .off; return true
        case #selector(toggleSnapToObjects(_:)): item.state = s.snapToObjects ? .on : .off; return true
        case #selector(toggleRulers(_:)): item.state = s.showRulers ? .on : .off; return true
        case #selector(clearGuides(_:)): return !(c.guides.xs.isEmpty && c.guides.ys.isEmpty)
        case #selector(exportCommentsMenu(_:)), #selector(summarizeCommentsMenu(_:)), #selector(flattenCommentsMenu(_:)),
             #selector(deleteAllCommentsMenu(_:)), #selector(openAllPopups(_:)), #selector(closeAllPopups(_:)), #selector(newDocumentFromCommentsMenu(_:)):
            return c.all.contains(where: \.isComment)
        case #selector(exportMeasurements(_:)): return c.all.contains { Measurement.value($0) != nil }
        case #selector(storeScaleInPage(_:)): return pdfDoc != nil
        case #selector(newStampFromCommentMenu(_:)), #selector(copyCommentStyle(_:)), #selector(makeCommentStyleDefault(_:)),
             #selector(bringCommentToFront(_:)), #selector(sendCommentToBack(_:)), #selector(flattenSelectedComments(_:)), #selector(resetPopupLocation(_:)):
            return hasSel
        case #selector(lockComments(_:)):
            item.title = c.selected.first?.isLocked == true ? L("Unlock") : L("Lock"); return hasSel
        case #selector(pasteCommentStyle(_:)): return hasSel && c.copiedStyle != nil
        case #selector(cut(_:)), #selector(delete(_:)) where forms.mode == .design: return !forms.selection.isEmpty
        case #selector(paste(_:)) where forms.mode == .design: return !FormController.clipboard.isEmpty
        case #selector(cut(_:)), #selector(delete(_:)), #selector(duplicateComments(_:)): return hasSel
        case #selector(paste(_:)): return c.canPaste
        case #selector(alignComments(_:)), #selector(distributeComments(_:)), #selector(makeSameSize(_:)): return c.selected.count > 1
        case #selector(toggleExclusiveMode(_:)): item.state = s.exclusiveMode ? .on : .off; return true
        case #selector(markAllResults(_:)): return !results.isEmpty
        case #selector(bringCommentForward(_:)), #selector(sendCommentBackward(_:)): return hasSel
        case #selector(applyColourPreset(_:)): return hasSel || c.tool != nil
        case #selector(openNonEmptyPopups(_:)): return c.all.contains { $0.isComment && !$0.contents.isEmpty }
        default: return nil
        }
    }
}

extension CommentController {
    /// What to do with a tool, shown over the page when it is chosen.
    static func tip(for t: CommentTool) -> String {
        switch t {
        case .highlight, .underline, .squiggly, .strikeOut, .replaceText: return L("select text to mark it.")
        case .insertText, .textCorrection: return L("click in the text where something should go in.")
        case .note, .attachment, .sound: return L("click where the comment should go.")
        case .typewriter: return L("click and type.")
        case .textBox, .callout, .rectangle, .oval, .cloud, .star, .triangle, .heart, .areaHighlight: return L("drag to draw it. Shift keeps it square.")
        case .line, .arrow, .doubleArrow, .distance: return L("drag from one end to the other. Shift keeps angles to 45°.")
        case .polygon, .polyline, .perimeter, .area, .volume: return L("click each corner; double-click or press Return to finish.")
        case .count: return L("click each item to count it; numbers follow the series in the Measurements panel.")
        case .angle: return L("click the first arm, the corner, then the second arm.")
        case .radius, .diameter: return L("drag across the circle. Option-click three points on its edge instead.")
        case .pen, .freehandHighlight: return L("draw with the mouse or a pen.")
        case .sketch: return L("draw a shape roughly; it becomes a neat one.")
        case .eraser: return L("drag over pen drawings to erase them.")
        case .stamp: return L("click to stamp, or drag to choose the size.")
        case .redactText: return L("select text to mark it; the marks are applied with Apply Redactions.")
        case .redactArea: return L("drag over text, pictures or drawings, or click a picture or word; the marks are applied with Apply Redactions.")
        case .whiteout: return L("drag over what should go, or click a picture or word: it is removed at once and the area takes the colour around it.")
        }
    }
}

/// Builds the comment menus (tools, stamps); the stamp menu is rebuilt each time it opens.
enum CommentMenus {
    static func toolMenu() -> NSMenu {
        let m = NSMenu(title: L("Comment Tools"))
        let none = m.addItem(withTitle: L("No Comment Tool"), action: #selector(DocumentWindowController.noCommentTool(_:)), keyEquivalent: "")
        none.image = NSImage(systemSymbolName: "cursorarrow", accessibilityDescription: nil)
        for g in CommentTool.groups {
            m.addItem(.separator())
            m.addItem(NSMenuItem.sectionHeader(title: L(g.title)))
            for t in g.tools {
                let i = m.addItem(withTitle: L(t.title), action: #selector(DocumentWindowController.chooseCommentTool(_:)), keyEquivalent: "")
                i.representedObject = t.rawValue
                i.image = NSImage(systemSymbolName: t.symbol, accessibilityDescription: nil)
                if t == .stamp { i.submenu = stampMenu() }
            }
        }
        m.addItem(.separator())
        let styles = NSMenu(title: L("Favourites and Styles")); styles.delegate = StyleMenuDelegate.shared
        m.addItem(withTitle: L("Favourites and Styles"), action: nil, keyEquivalent: "").submenu = styles
        m.addItem(withTitle: L("Keep Tool Selected"), action: #selector(DocumentWindowController.keepCommentTool(_:)), keyEquivalent: "")
        m.addItem(withTitle: L("Exclusive Mode"), action: #selector(DocumentWindowController.toggleExclusiveMode(_:)), keyEquivalent: "")
        m.addItem(withTitle: L("Show Comment List"), action: #selector(DocumentWindowController.showCommentList(_:)), keyEquivalent: "")
        return m
    }

    static let stampDelegate = StampMenuDelegate()
    static func stampMenu() -> NSMenu {
        let m = NSMenu(title: L("Stamps"))
        m.delegate = stampDelegate
        stampDelegate.menuNeedsUpdate(m)
        return m
    }

    final class StampMenuDelegate: NSObject, NSMenuDelegate {
        func menuNeedsUpdate(_ m: NSMenu) {
            m.removeAllItems()
            let lib = AppModel.shared.stampLibrary
            let favs = lib.entries.filter(\.favourite)
            func custom(_ e: StampLibrary.Entry) {
                let i = m.addItem(withTitle: e.title, action: #selector(DocumentWindowController.chooseStamp(_:)), keyEquivalent: "")
                i.representedObject = "custom:" + e.id
            }
            if !favs.isEmpty { m.addItem(NSMenuItem.sectionHeader(title: L("Favourites"))); favs.forEach(custom); m.addItem(.separator()) }
            for cat in Stamps.categories {
                let sub = NSMenu(title: L(cat))
                for s in Stamps.all where s.category == cat {
                    let i = sub.addItem(withTitle: L(s.title), action: #selector(DocumentWindowController.chooseStamp(_:)), keyEquivalent: "")
                    i.representedObject = s.id
                }
                m.addItem(withTitle: L(cat), action: nil, keyEquivalent: "").submenu = sub
            }
            let cats = Array(Set(lib.entries.map(\.category))).sorted()
            for cat in cats {
                let sub = NSMenu(title: cat)
                for e in lib.entries where e.category == cat {
                    let i = sub.addItem(withTitle: e.title, action: #selector(DocumentWindowController.chooseStamp(_:)), keyEquivalent: "")
                    i.representedObject = "custom:" + e.id
                }
                m.addItem(withTitle: cat, action: nil, keyEquivalent: "").submenu = sub
            }
            m.addItem(.separator())
            m.addItem(withTitle: L("Custom Stamp from File…"), action: #selector(DocumentWindowController.newStampFromFile(_:)), keyEquivalent: "")
            m.addItem(withTitle: L("Custom Stamp from Clipboard"), action: #selector(DocumentWindowController.newStampFromClipboard(_:)), keyEquivalent: "")
            m.addItem(withTitle: L("Text Stamp…"), action: #selector(DocumentWindowController.newTextStamp(_:)), keyEquivalent: "")
            m.addItem(withTitle: L("Manage Custom Stamps…"), action: #selector(DocumentWindowController.manageStamps(_:)), keyEquivalent: "")
        }
    }

    /// A stamp from a PDF (each page becomes a stamp) or a picture.
    static func addCustomStamp(from url: URL, controller c: CommentController) {
        guard let d = try? Data(contentsOf: url) else { return }
        let title = url.deletingPathExtension().lastPathComponent
        if url.pathExtension.lowercased() == "pdf" {
            do {
                let added = try AppModel.shared.stampLibrary.addPages(of: d, title: title, category: L("My Stamps"))
                if let first = added.first { c.stamp = .custom(first.id); c.setTool(.stamp) }
            } catch { failed(error, c) }
        } else if let img = NSImage(data: d), let pdf = StampImage.pdf(from: img) {
            saveStamp(pdf, suggested: title, controller: c)
        }
    }

    static func saveStamp(_ pdf: Data, suggested: String, controller c: CommentController) {
        guard let title = AppModel.shared.gateway.ask(L("New Stamp"), L("Name the stamp."), placeholder: L("Stamp name"), secure: false,
                                                      initial: suggested, okTitle: L("Save")), !title.isEmpty else { return }
        do {
            let e = try AppModel.shared.stampLibrary.add(title: title, category: L("My Stamps"), content: pdf)
            c.stamp = .custom(e.id); c.setTool(.stamp)
        } catch { failed(error, c) }
    }

    static func failed(_ e: Error, _ c: CommentController) {
        AppModel.shared.gateway.alert(L("The stamp couldn’t be saved"), errorText(e), buttons: [L("OK")], style: .warning, suppressionID: nil, window: c.parentWindow)
    }
}

/// A picture as a one-page PDF (for stamps).
enum StampImage {
    static func pdf(from img: NSImage) -> Data? {
        guard let cg = img.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        var w = img.size.width, h = img.size.height
        if w <= 0 || h <= 0 { w = CGFloat(cg.width); h = CGFloat(cg.height) }
        let s = min(1, 400 / max(w, h))
        let size = CGSize(width: w * s, height: h * s)
        return PageGenerator.pdf([(size, { ctx, sz in ctx.draw(cg, in: CGRect(origin: .zero, size: sz)) })])
    }
}

/// Custom stamps: rename, put in a category, mark favourite, delete (T-A8.66–T-A8.72).
struct StampManagerView: View {
    let controller: CommentController
    let close: () -> Void
    @State var entries = AppModel.shared.stampLibrary.entries
    @State var error = ""
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(L("Custom Stamps")).font(.headline)
            if entries.isEmpty {
                Text(L("No custom stamps yet. Make one from a file, the clipboard, text or a comment.")).foregroundColor(.secondary)
            }
            List {
                ForEach($entries) { $e in
                    HStack {
                        if let d = AppModel.shared.stampLibrary.data(e), let img = NSImage(data: d) {
                            Image(nsImage: img).resizable().aspectRatio(contentMode: .fit).frame(width: 60, height: 30)
                        }
                        TextField(L("Name"), text: $e.title).onSubmit { save(e) }
                        TextField(L("Category"), text: $e.category).frame(width: 110).onSubmit { save(e) }
                        Button { e.favourite.toggle(); fav(e) } label: { Image(systemName: e.favourite ? "star.fill" : "star") }.buttonStyle(.borderless)
                        Button(role: .destructive) { remove(e) } label: { Image(systemName: "trash") }.buttonStyle(.borderless)
                    }
                }
            }.frame(minHeight: 220)
            if !error.isEmpty { Text(error).foregroundColor(.red).font(.callout) }
            HStack {
                Button(L("Reset Stamp Counters")) { for k in AppModel.shared.stampLibrary.counters.keys { AppModel.shared.stampLibrary.resetCounter(k) } }
                Spacer()
                Button(L("Done")) { entries.forEach(save); close() }.keyboardShortcut(.defaultAction)
            }
        }.padding(16).frame(minWidth: 520)
    }
    func save(_ e: StampLibrary.Entry) {
        do { try AppModel.shared.stampLibrary.rename(e.id, title: e.title, category: e.category) } catch { self.error = errorText(error) }
    }
    func fav(_ e: StampLibrary.Entry) {
        do { try AppModel.shared.stampLibrary.setFavourite(e.id, e.favourite) } catch { self.error = errorText(error) }
    }
    func remove(_ e: StampLibrary.Entry) {
        do { try AppModel.shared.stampLibrary.remove(e.id); entries = AppModel.shared.stampLibrary.entries } catch { self.error = errorText(error) }
    }
}
