import AppKit
import PDFToolboxCore

/// The menu bar (T-A15.13, T-A15.48). Document commands go to the front document window through the responder chain.
enum MainMenu {
    /// Items shown only when AI is on and available.
    static let aiTag = 1414
    /// Shows or hides every AI item in the menu bar.
    static func updateAI(_ menu: NSMenu?) {
        let a = AppModel.shared.aiAvailability
        let on = a.isAvailable || a.isFixable
        ToolCatalog.hidden = on ? [] : ["ai"]
        func walk(_ m: NSMenu) {
            for i in m.items {
                if i.tag == aiTag { i.isHidden = !on }
                if let s = i.submenu { walk(s) }
            }
        }
        if let m = menu { walk(m) }
    }
    static func build(target app: AppDelegate) -> NSMenu {
        let main = NSMenu()
        func menu(_ title: String, _ items: [NSMenuItem]) -> NSMenuItem {
            let m = NSMenu(title: title); items.forEach(m.addItem)
            let i = NSMenuItem(title: title, action: nil, keyEquivalent: ""); i.submenu = m
            return i
        }
        /// AppKit fills this item with the nearby iPhones and iPads (Take Photo, Scan Documents, Add Sketch).
        func importFromDevice() -> NSMenuItem {
            let m = NSMenuItem(title: L("Import from iPhone or iPad"), action: nil, keyEquivalent: "")
            m.identifier = NSMenuItem.importFromDeviceIdentifier
            return m
        }
        func item(_ title: String, _ sel: Selector?, _ key: String = "", _ mods: NSEvent.ModifierFlags = [.command], target: AnyObject? = nil, tag: Int = 0) -> NSMenuItem {
            let i = NSMenuItem(title: title, action: sel, keyEquivalent: key)
            i.keyEquivalentModifierMask = key.isEmpty ? [] : mods
            i.target = target; i.tag = tag
            return i
        }
        let sep = { NSMenuItem.separator() }
        /// Tools › AI (M14). Hidden, not greyed, when AI is off or this Mac has no on-device model.
        func aiMenu() -> NSMenuItem {
            let W = DocumentWindowController.self
            func kinds<T: RawRepresentable>(_ all: [T], _ title: (T) -> String, _ sel: Selector) -> [NSMenuItem] where T.RawValue == String {
                all.map { k in let i = item(title(k), sel); i.representedObject = k.rawValue; return i }
            }
            let m = menu(L("AI"), [
                item(L("AI Assistant"), #selector(W.showAIAssistant(_:)), "a", [.command, .control]),
                menu(L("Summarise"), kinds(SummaryKind.allCases, \.title, #selector(W.aiSummarise(_:)))),
                item(L("Explain Selection"), #selector(W.aiExplainSelection(_:))),
                menu(L("Rewrite Selection"), kinds(RewriteStyle.allCases, \.title, #selector(W.aiRewriteSelection(_:)))),
                item(L("Translate…"), #selector(W.showTranslate(_:)), "t", [.command, .control]),
                sep(),
                item(L("Highlight Key Sentences"), #selector(W.aiHighlightKeySentences(_:))),
                item(L("Remove Key-Sentence Highlights"), #selector(W.aiRemoveKeyHighlights(_:))),
                item(L("Suggest Bookmarks"), #selector(W.aiSuggestBookmarks(_:))),
                item(L("Redact by Description…"), #selector(W.aiRedactByDescription(_:))),
                item(L("Split by Meaning…"), #selector(W.aiSplitByMeaning(_:))),
            ])
            m.tag = MainMenu.aiTag
            return m
        }
        let name = AppInfo.name

        let services = NSMenu(title: "Services")
        let servicesItem = NSMenuItem(title: L("Services"), action: nil, keyEquivalent: ""); servicesItem.submenu = services
        NSApp.servicesMenu = services
        main.addItem(menu(name, [
            item(String(format: L("About %@"), name), #selector(AppDelegate.showAbout(_:)), target: app),
            item(L("Check for Updates…"), #selector(AppDelegate.checkForUpdatesMenu(_:)), target: app),
            sep(),
            item(L("Settings…"), #selector(AppDelegate.showSettings(_:)), ",", target: app),
            sep(), servicesItem, sep(),
            item(String(format: L("Hide %@"), name), #selector(NSApplication.hide(_:)), "h"),
            item(L("Hide Others"), #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option]),
            item(L("Show All"), #selector(NSApplication.unhideAllApplications(_:))),
            sep(),
            item(String(format: L("Quit %@"), name), #selector(NSApplication.terminate(_:)), "q"),
        ]))

        // No Open Recent of our own: AppKit adds its working one right after Open… (ours was a second, empty copy).
        let sessionsMenu = NSMenu(title: L("Sessions"))
        sessionsMenu.identifier = NSUserInterfaceItemIdentifier("sessions")
        sessionsMenu.delegate = app
        [item(L("Save Session…"), #selector(AppDelegate.saveSession(_:)), target: app),
         item(L("Save Session to File…"), #selector(AppDelegate.saveSessionToFile(_:)), target: app),
         item(L("Open Session File…"), #selector(AppDelegate.openSessionFile(_:)), target: app),
         sep()].forEach(sessionsMenu.addItem)
        let sessions = NSMenuItem(title: L("Sessions"), action: nil, keyEquivalent: ""); sessions.submenu = sessionsMenu
        let openWithMenu = NSMenu(title: L("Open With"))
        openWithMenu.identifier = NSUserInterfaceItemIdentifier("openwith")
        openWithMenu.delegate = app
        let openWith = NSMenuItem(title: L("Open With"), action: nil, keyEquivalent: ""); openWith.submenu = openWithMenu
        let securityMenu = NSMenu(title: L("Security"))
        [item(L("Protect with Password…"), #selector(DocumentWindowController.protectDocument(_:))),
         item(L("Change Protection…"), #selector(DocumentWindowController.changeProtection(_:))),
         item(L("Remove Protection…"), #selector(DocumentWindowController.removeProtection(_:))),
         sep(),
         item(L("Enter Permissions Password…"), #selector(DocumentWindowController.enterPermissionsPassword(_:)))].forEach(securityMenu.addItem)
        let securityItem = NSMenuItem(title: L("Security"), action: nil, keyEquivalent: ""); securityItem.submenu = securityMenu
        let exportMenu = NSMenu(title: L("Export To"))
        for f in ExportFormat.allCases {
            let i = item(f.title, #selector(DocumentWindowController.exportDocument(_:)))
            i.representedObject = f.rawValue
            exportMenu.addItem(i)
        }
        let exportItem = NSMenuItem(title: L("Export To"), action: nil, keyEquivalent: ""); exportItem.submenu = exportMenu
        main.addItem(menu(L("File"), [
            item(L("New Blank Document…"), #selector(AppDelegate.newBlankDocument(_:)), "n", [.command, .option, .shift], target: app),
            item(L("New PDF from Files…"), #selector(AppDelegate.newFromFiles(_:)), target: app),
            item(L("New PDF from Clipboard"), #selector(AppDelegate.newFromClipboard(_:)), "n", [.command, .control], target: app),
            sep(),
            item(L("Open…"), #selector(NSDocumentController.openDocument(_:)), "o"),
            item(L("Open from Web Address…"), #selector(AppDelegate.openFromWebAddress(_:)), "o", [.command, .shift], target: app),
            sessions,
            item(L("Start Window"), #selector(AppDelegate.showStartWindow(_:)), "n", [.command, .shift], target: app),
            item(L("New from Scanner…"), #selector(AppDelegate.newFromScanner(_:)), target: app),
            item(L("Print Assistant…"), #selector(AppDelegate.showPrintAssistant(_:)), target: app),
            sep(),
            item(L("Close"), #selector(NSWindow.performClose(_:)), "w"),
            item(L("Save"), #selector(NSDocument.save(_:)), "s"),
            item(L("Save As…"), #selector(NSDocument.saveAs(_:)), "s", [.command, .shift]),
            item(L("Revert to Saved"), #selector(NSDocument.revertToSaved(_:))),
            item(L("Open Next File in Folder"), #selector(DocumentWindowController.openNeighbourFile(_:)), tag: 0),
            item(L("Open Previous File in Folder"), #selector(DocumentWindowController.openNeighbourFile(_:)), tag: 1),
            item(L("Duplicate"), #selector(NSDocument.duplicate(_:))),
            item(L("Rename…"), #selector(NSDocument.rename(_:))),
            item(L("Move To…"), #selector(NSDocument.move(_:))),
            sep(),
            item(L("Show in Finder"), #selector(DocumentWindowController.showInFinder(_:)), "r", [.command, .option]),
            item(L("Copy File Path"), #selector(DocumentWindowController.copyFilePath(_:))),
            openWith,
            sep(),
            exportItem,
            item(L("Append Files to This PDF…"), #selector(DocumentWindowController.appendFilesToDocument(_:))),
            item(L("Compare With…"), #selector(DocumentWindowController.compareWithThis(_:))),
            sep(),
            item(L("Document Properties…"), #selector(DocumentWindowController.showProperties(_:)), "i"),
            securityItem,
            sep(),
            item(L("Page Setup…"), #selector(NSDocument.runPageLayout(_:)), "p", [.command, .shift]),
            item(L("Print…"), #selector(NSDocument.printDocument(_:)), "p"),
        ]))

        let speech = NSMenu(title: L("Speech"))
        [item(L("Start Speaking"), #selector(DocumentWindowController.toggleSpeaking(_:))),
         item(L("Pause or Resume"), #selector(DocumentWindowController.pauseSpeaking(_:))),
         item(L("Stop Speaking"), #selector(DocumentWindowController.stopSpeaking(_:))),
         item(L("Save as Audio File…"), #selector(DocumentWindowController.saveSpeechAsAudio(_:)))].forEach(speech.addItem)
        let speechItem = NSMenuItem(title: L("Speech"), action: nil, keyEquivalent: ""); speechItem.submenu = speech
        main.addItem(menu(L("Edit"), [
            item(L("Undo"), Selector(("undo:")), "z"), item(L("Redo"), Selector(("redo:")), "z", [.command, .shift]), sep(),
            item(L("Cut"), #selector(DocumentWindowController.cut(_:)), "x"),
            item(L("Copy"), #selector(NSText.copy(_:)), "c"),
            item(L("Paste"), #selector(DocumentWindowController.paste(_:)), "v"),
            item(L("Delete"), #selector(DocumentWindowController.delete(_:))),
            item(L("Duplicate Comments"), #selector(DocumentWindowController.duplicateComments(_:))),
            item(L("Select All"), #selector(NSText.selectAll(_:)), "a"),
            item(L("Copy Page as Picture"), #selector(DocumentWindowController.copyPageAsImage(_:)), "c", [.command, .option]),
            item(L("Save Page as Picture…"), #selector(DocumentWindowController.savePageAsImage(_:))),
            item(L("Save Snapshot…"), #selector(DocumentWindowController.saveSnapshot(_:))),
            item(L("Copy Snapshot Area as Text"), #selector(DocumentWindowController.copyAreaText(_:))),
            item(L("Search the Web for Selection"), #selector(DocumentWindowController.searchWebForSelection(_:)), "l", [.command, .shift]),
            sep(),
            item(L("Find…"), #selector(DocumentWindowController.performFindPanelAction(_:)), "f"),
            item(L("Find Next"), #selector(DocumentWindowController.findNext(_:)), "g"),
            item(L("Find Previous"), #selector(DocumentWindowController.findPrevious(_:)), "g", [.command, .shift]),
            item(L("Use Selection for Find"), #selector(DocumentWindowController.useSelectionForFind(_:)), "e"),
            item(L("Search in Many PDFs…"), #selector(AppDelegate.showFolderSearch(_:)), "f", [.command, .option], target: app),
            sep(), speechItem,
        ]))

        let layouts = NSMenu(title: L("Page Layout"))
        for l in PageLayout.allCases { let i = item(l.title, #selector(DocumentWindowController.chooseLayout(_:))); i.representedObject = l.rawValue; layouts.addItem(i) }
        layouts.addItem(sep())
        layouts.addItem(item(L("Right to Left"), #selector(DocumentWindowController.toggleRightToLeft(_:))))
        let layoutItem = NSMenuItem(title: L("Page Layout"), action: nil, keyEquivalent: ""); layoutItem.submenu = layouts
        let themes = NSMenu(title: L("Page Colours"))
        for t in ReadingTheme.allCases { let i = item(t.title, #selector(DocumentWindowController.chooseTheme(_:))); i.representedObject = t.rawValue; themes.addItem(i) }
        let themeItem = NSMenuItem(title: L("Page Colours"), action: nil, keyEquivalent: ""); themeItem.submenu = themes
        var paneItems: [NSMenuItem] = []
        for (n, p) in SidebarController.Pane.allCases.enumerated() {
            paneItems.append(item(p.title, #selector(DocumentWindowController.toggleSidebarPane(_:)), "\(n + 1)", [.command, .option], tag: p.rawValue))
        }
        main.addItem(menu(L("View"), paneItems + [
            item(L("Show or Hide Sidebar"), #selector(NSSplitViewController.toggleSidebar(_:)), "s", [.command, .control]),
            item(L("Status Bar"), #selector(DocumentWindowController.toggleStatusBar(_:))),
            sep(),
            item(L("Actual Size"), #selector(DocumentWindowController.actualSize(_:)), "0"),
            item(L("Fit Page"), #selector(DocumentWindowController.fitPage(_:)), "9"),
            item(L("Fit Width"), #selector(DocumentWindowController.fitWidth(_:)), "8"),
            item(L("Fit Height"), #selector(DocumentWindowController.fitHeight(_:)), "7"),
            item(L("Zoom In"), #selector(DocumentWindowController.zoomIn(_:)), "+"),
            item(L("Zoom Out"), #selector(DocumentWindowController.zoomOut(_:)), "-"),
            sep(), layoutItem,
            item(L("Rotate View Right"), #selector(DocumentWindowController.rotateViewRight(_:)), "r"),
            item(L("Rotate View Left"), #selector(DocumentWindowController.rotateViewLeft(_:)), "l"),
            themeItem,
            sep(),
            item(L("Select Text Tool"), #selector(DocumentWindowController.useSelectTool(_:))),
            item(L("Hand Tool"), #selector(DocumentWindowController.useHandTool(_:))),
            item(L("Zoom Tool"), #selector(DocumentWindowController.useZoomTool(_:))),
            item(L("Snapshot Tool"), #selector(DocumentWindowController.useSnapshotTool(_:))),
            item(L("Read Text in Area"), #selector(DocumentWindowController.useReadTextTool(_:))),
            sep(),
            item(L("Loupe (press `)"), #selector(DocumentWindowController.toggleLoupe(_:))),
            item(L("Pan and Zoom Window"), #selector(DocumentWindowController.toggleNavigator(_:))),
            item(L("Split Window"), #selector(DocumentWindowController.toggleSplit(_:))),
            item(L("Page Boxes"), #selector(DocumentWindowController.togglePageBoxes(_:))),
            item(L("Dimmer"), #selector(DocumentWindowController.toggleDimmer(_:))),
            item(L("Crosshair"), #selector(DocumentWindowController.toggleCrosshair(_:))),
            item(L("Reading Ruler"), #selector(DocumentWindowController.toggleReadingRuler(_:))),
            item(L("Text View"), #selector(DocumentWindowController.showTextView(_:))),
            item(L("Scroll Automatically"), #selector(DocumentWindowController.toggleAutoscroll(_:)), "j", [.command, .shift]),
            sep(),
            item(L("Slideshow"), #selector(DocumentWindowController.startSlideshow(_:)), "f", [.command, .shift]),
            item(L("Slideshow from Beginning"), #selector(DocumentWindowController.startSlideshowFromBeginning(_:)), "f", [.command, .shift, .option]),
            item(L("Enter Full Screen"), #selector(NSWindow.toggleFullScreen(_:)), "f", [.command, .control]),
            sep(),
            item(L("Command Search…"), #selector(AppDelegate.showCommandPalette(_:)), "k", target: app),
        ]))

        main.addItem(menu(L("Go"), [
            item(L("Previous Page"), #selector(DocumentWindowController.previousPage(_:)), String(UnicodeScalar(NSUpArrowFunctionKey)!), [.command, .option]),
            item(L("Next Page"), #selector(DocumentWindowController.nextPage(_:)), String(UnicodeScalar(NSDownArrowFunctionKey)!), [.command, .option]),
            item(L("First Page"), #selector(DocumentWindowController.firstPage(_:)), String(UnicodeScalar(NSHomeFunctionKey)!), []),
            item(L("Last Page"), #selector(DocumentWindowController.lastPage(_:)), String(UnicodeScalar(NSEndFunctionKey)!), []),
            item(L("Go to Page…"), #selector(DocumentWindowController.goToPageDialog(_:)), "g", [.command, .option]),
            sep(),
            item(L("Back"), #selector(DocumentWindowController.goBack(_:)), "["),
            item(L("Forward"), #selector(DocumentWindowController.goForward(_:)), "]"),
            sep(),
            item(L("Add Bookmark"), #selector(DocumentWindowController.addBookmark(_:)), "d"),
        ]))

        let D = DocumentWindowController.self
        main.addItem(menu(L("Pages"), [
            item(L("Page Grid"), #selector(D.togglePageGrid(_:)), "p", [.command, .option]),
            item(L("Select Pages…"), #selector(D.selectPagesDialog(_:)), "a", [.command, .option]),
            sep(),
            item(L("Rotate Right"), #selector(D.rotatePagesRight(_:)), "r", [.command, .control]),
            item(L("Rotate Left"), #selector(D.rotatePagesLeft(_:)), "l", [.command, .control]),
            item(L("Rotate 180°"), #selector(D.rotatePages180(_:))),
            item(L("Flip Horizontally"), #selector(D.flipPagesHorizontally(_:))),
            item(L("Flip Vertically"), #selector(D.flipPagesVertically(_:))),
            sep(),
            item(L("Insert Blank Page…"), #selector(D.insertBlankDialog(_:)), "n", [.command, .option]),
            item(L("Insert Pages from File…"), #selector(D.insertFromFile(_:)), "i", [.command, .option]),
            item(L("Insert Pictures…"), #selector(D.insertImages(_:))),
            item(L("Insert from Scanner…"), #selector(D.importFromScanner(_:))),
            importFromDevice(),
            sep(),
            menu(L("Page Marks"), [
                item(L("Add Watermark…"), #selector(D.addWatermark(_:))),
                item(L("Add Header & Footer…"), #selector(D.addHeaderFooter(_:))),
                item(L("Add Page Numbers…"), #selector(D.addPageNumbers(_:))),
                item(L("Add Bates Numbers…"), #selector(D.addBatesNumbers(_:))),
                item(L("Add Background…"), #selector(D.addBackground(_:))),
                item(L("Add Line Numbers…"), #selector(D.addLineNumbers(_:))),
                sep(),
                item(L("Edit or Remove Page Marks…"), #selector(D.managePageMarks(_:))),
                item(L("Refresh Page Marks"), #selector(D.refreshPageMarks(_:))),
                item(L("Remove All Page Marks"), #selector(D.removeAllPageMarks(_:))),
            ]),
            item(L("Copy Pages"), #selector(D.copySelectedPages(_:))),
            item(L("Paste Pages"), #selector(D.pasteSelectedPages(_:))),
            item(L("Duplicate Pages…"), #selector(D.duplicatePagesDialog(_:))),
            item(L("Replace Pages…"), #selector(D.replacePages(_:))),
            item(L("Delete Pages"), #selector(D.deleteSelectedPages(_:))),
            item(L("Delete Pages by Number…"), #selector(D.deletePagesDialog(_:))),
            item(L("Extract Pages…"), #selector(D.extractPagesDialog(_:)), "e", [.command, .option]),
            sep(),
            item(L("Move or Swap Pages…"), #selector(D.movePagesDialog(_:))),
            item(L("Reverse Pages"), #selector(D.reversePages(_:))),
            item(L("Reorganise Pages…"), #selector(D.reorganiseDialog(_:))),
            sep(),
            item(L("Crop and Margins…"), #selector(D.cropDialog(_:)), "k", [.command, .option]),
            item(L("Crop to Selected Area"), #selector(D.cropToSelectedArea(_:))),
            item(L("Change Page Size…"), #selector(D.pageSizeDialog(_:))),
            item(L("Normalise Pages"), #selector(D.normalisePages(_:))),
            item(L("Split Pages into Parts…"), #selector(D.halvePagesDialog(_:))),
            item(L("Pages per Sheet, Booklet and Poster…"), #selector(D.sheetLayoutDialog(_:))),
            item(L("Join into One Tall Page"), #selector(D.oneTallPage(_:))),
            sep(),
            item(L("Page Labels…"), #selector(D.pageLabelsDialog(_:))),
            item(L("Contents Page from Bookmarks…"), #selector(D.contentsPageDialog(_:))),
            item(L("Overlay Pages…"), #selector(D.overlayDialog(_:))),
            item(L("Remove Blank Pages…"), #selector(D.removeBlankPagesDialog(_:))),
            item(L("Find Duplicate Pages…"), #selector(D.findDuplicatePagesDialog(_:))),
        ]))
        // Comment menu (M4: T-A8.1–T-A8.103)
        let C = DocumentWindowController.self
        let toolsItem = NSMenuItem(title: L("Comment Tools"), action: nil, keyEquivalent: ""); toolsItem.submenu = CommentMenus.toolMenu()
        let stampsItem = NSMenuItem(title: L("Stamps"), action: nil, keyEquivalent: ""); stampsItem.submenu = CommentMenus.stampMenu()
        func sub(_ title: String, _ items: [NSMenuItem]) -> NSMenuItem { menu(title, items) }
        let alignItems = [L("Left"), L("Centre"), L("Right"), L("Top"), L("Middle"), L("Bottom")].enumerated().map { n, t in
            item(t, #selector(C.alignComments(_:)), tag: n) }
        main.addItem(menu(L("Comment"), [
            toolsItem, stampsItem,
            item(L("No Comment Tool"), #selector(C.noCommentTool(_:)), "0", [.command, .control]),
            item(L("Keep Tool Selected"), #selector(C.keepCommentTool(_:))),
            item(L("Exclusive Mode"), #selector(C.toggleExclusiveMode(_:))),
            sub(L("Colour Presets"), (0..<4).map { n in item(String(format: L("Preset %d"), n + 1), #selector(C.applyColourPreset(_:)), String(n + 1), [.command, .option, .shift], tag: n) }
                + [item(L("Custom Colour…"), #selector(C.commentProperties(_:)), "5", [.command, .option, .shift])]),
            sub(L("Mark All Search Results"), [L("Highlight"), L("Underline"), L("Squiggly Underline"), L("Strikethrough")].enumerated().map { n, t in
                item(t, #selector(C.markAllResults(_:)), tag: n) }),
            sep(),
            item(L("Show Comment List"), #selector(C.showCommentList(_:)), "l", [.command, .option]),
            item(L("Hide Comments"), #selector(C.toggleCommentsShown(_:))),
            item(L("Open All Pop-ups"), #selector(C.openAllPopups(_:))),
            item(L("Open Pop-ups with Text"), #selector(C.openNonEmptyPopups(_:))),
            item(L("Close All Pop-ups"), #selector(C.closeAllPopups(_:))),
            item(L("Reset Pop-up Location"), #selector(C.resetPopupLocation(_:))),
            item(L("Show Lines as Thin Outlines"), #selector(C.toggleThinLines(_:))),
            item(L("Replace Colour…"), #selector(C.replaceCommentColour(_:))),
            item(L("Group"), #selector(C.groupComments(_:)), "g", [.command, .control]),
            item(L("Ungroup"), #selector(C.ungroupComments(_:)), "g", [.command, .control, .shift]),
            item(L("Copy to Pages…"), #selector(C.copyCommentsToPages(_:))),
            sep(),
            item(L("Properties…"), #selector(C.commentProperties(_:)), "i", [.command, .control]),
            item(L("Copy Style"), #selector(C.copyCommentStyle(_:))),
            item(L("Paste Style"), #selector(C.pasteCommentStyle(_:))),
            item(L("Use as Default Style"), #selector(C.makeCommentStyleDefault(_:))),
            item(L("Lock"), #selector(C.lockComments(_:))),
            sub(L("Arrange"), [
                item(L("Bring to Front"), #selector(C.bringCommentToFront(_:))),
                item(L("Bring Forward"), #selector(C.bringCommentForward(_:))),
                item(L("Send Backward"), #selector(C.sendCommentBackward(_:))),
                item(L("Send to Back"), #selector(C.sendCommentToBack(_:))),
                sep()] + alignItems + [sep(),
                item(L("Same Width"), #selector(C.makeSameSize(_:)), tag: 1),
                item(L("Same Height"), #selector(C.makeSameSize(_:)), tag: 2),
                item(L("Same Width and Height"), #selector(C.makeSameSize(_:)), tag: 3), sep(),
                item(L("Distribute Horizontally"), #selector(C.distributeComments(_:)), tag: 0),
                item(L("Distribute Vertically"), #selector(C.distributeComments(_:)), tag: 1)]),
            item(L("Flatten Selected Comments"), #selector(C.flattenSelectedComments(_:))),
            item(L("New Stamp from Comment…"), #selector(C.newStampFromCommentMenu(_:))),
            sep(),
            item(L("Import Comments…"), #selector(C.importCommentsMenu(_:))),
            item(L("Export Comments…"), #selector(C.exportCommentsMenu(_:))),
            item(L("Summarize Comments…"), #selector(C.summarizeCommentsMenu(_:))),
            item(L("New Document from Commented Pages"), #selector(C.newDocumentFromCommentsMenu(_:))),
            item(L("Flatten Comments…"), #selector(C.flattenCommentsMenu(_:))),
            item(L("Delete All Comments…"), #selector(C.deleteAllCommentsMenu(_:))),
            sep(),
            sub(L("Grid, Rulers and Guides"), [
                item(L("Show Grid"), #selector(C.toggleGrid(_:)), "'", [.command]),
                item(L("Show Rulers"), #selector(C.toggleRulers(_:)), "r", [.command, .shift]),
                item(L("Snap to Grid"), #selector(C.toggleSnapToGrid(_:)), "'", [.command, .shift]),
                item(L("Snap to Guides"), #selector(C.toggleSnapToGuides(_:))),
                item(L("Snap to Other Comments"), #selector(C.toggleSnapToObjects(_:))),
                sep(),
                item(L("Add Horizontal Guide…"), #selector(C.addGuide(_:)), tag: 0),
                item(L("Add Vertical Guide…"), #selector(C.addGuide(_:)), tag: 1),
                item(L("Clear Guides"), #selector(C.clearGuides(_:))),
            ]),
            sub(L("Measure"), [
                item(L("Measurements"), #selector(C.showMeasurements(_:)), "m", [.command, .control]),
                sep(),
                item(L("Calibrate Scale…"), #selector(C.calibrateMenu(_:))),
                item(L("Scales…"), #selector(C.measurementScales(_:))),
                item(L("Find Scale on Page…"), #selector(C.findScaleOnPage(_:))),
                item(L("Store Scale in This Page"), #selector(C.storeScaleInPage(_:)), tag: 0),
                item(L("Store Scale in All Pages"), #selector(C.storeScaleInPage(_:)), tag: 1),
                sep(),
                item(L("Export Measurements…"), #selector(C.exportMeasurements(_:))),
                item(L("Adding Machine"), #selector(C.addingMachine(_:))),
            ]),
        ]))
        // Forms menu (M5: T-A5.1–T-A5.99)
        let F = DocumentWindowController.self
        let fieldTools = NSMenuItem(title: L("Add Field"), action: nil, keyEquivalent: ""); fieldTools.submenu = FormMenus.toolMenu()
        let fillSign = NSMenuItem(title: L("Fill & Sign"), action: nil, keyEquivalent: "")
        fillSign.submenu = NSMenu(title: L("Fill & Sign")); fillSign.submenu?.delegate = FillSignMenuDelegate.shared
        let fAlign = [L("Left"), L("Centre"), L("Right"), L("Top"), L("Middle"), L("Bottom")].enumerated().map { n, t in item(t, #selector(F.alignFields(_:)), tag: n) }
        let selectKinds = NSMenuItem(title: L("Select Fields"), action: nil, keyEquivalent: ""); selectKinds.submenu = NSMenu(title: L("Select Fields"))
        selectKinds.submenu?.addItem(item(L("All Fields"), #selector(F.selectFieldsOfKind(_:))))
        selectKinds.submenu?.addItem(.separator())
        for (k, t) in [(FieldKind.text, L("Text Fields")), (.checkBox, L("Check Boxes")), (.radio, L("Radio Buttons")), (.comboBox, L("Dropdowns")),
                       (.listBox, L("List Boxes")), (.pushButton, L("Buttons")), (.signature, L("Signature Fields"))] {
            let i = item(t, #selector(F.selectFieldsOfKind(_:))); i.representedObject = k.rawValue; selectKinds.submenu?.addItem(i)
        }
        main.addItem(menu(L("Forms"), [
            item(L("Highlight Fields"), #selector(F.toggleFormHighlight(_:))),
            item(L("Next Field"), #selector(F.nextField(_:))),
            item(L("Clear Form…"), #selector(F.clearForm(_:))),
            item(L("Reset Selected Fields…"), #selector(F.resetSelectedFields(_:))),
            sep(),
            item(L("Import Data…"), #selector(F.importFormData(_:))),
            item(L("Export Data…"), #selector(F.exportFormData(_:))),
            item(L("E-mail Data…"), #selector(F.emailFormData(_:))),
            item(L("Print Form Fields Only…"), #selector(F.printFormFieldsOnly(_:))),
            item(L("Populate Forms from a Table…"), #selector(AppDelegate.populateForms(_:))),
            item(L("Collect Data from Forms…"), #selector(AppDelegate.collectFormData(_:))),
            sep(),
            fillSign,
            item(L("Prepare Form"), #selector(F.togglePrepareForm(_:)), "e", [.command, .option]),
            fieldTools,
            item(L("Detect Form Fields…"), #selector(F.detectFormFields(_:))),
            item(L("Page Templates…"), #selector(F.showPageTemplates(_:))),
            item(L("Designer Assistant"), #selector(F.toggleDesignerAssistant(_:))),
            item(L("Field Properties…"), #selector(F.fieldProperties(_:)), "i", [.command, .option]),
            item(L("Use Current Properties as Default"), #selector(F.makeFieldDefault(_:))),
            item(L("Inherit Properties"), #selector(F.inheritFieldProperties(_:))),
            selectKinds,
            sub(L("Arrange Fields"), fAlign + [sep(),
                item(L("Distribute Horizontally"), #selector(F.distributeFields(_:)), tag: 0),
                item(L("Distribute Vertically"), #selector(F.distributeFields(_:)), tag: 1), sep(),
                item(L("Same Width"), #selector(F.sameSizeFields(_:)), tag: 1),
                item(L("Same Height"), #selector(F.sameSizeFields(_:)), tag: 2),
                item(L("Same Width and Height"), #selector(F.sameSizeFields(_:)), tag: 3), sep(),
                item(L("Centre Horizontally on Page"), #selector(F.centreFields(_:)), tag: 1),
                item(L("Centre Vertically on Page"), #selector(F.centreFields(_:)), tag: 2),
                item(L("Centre on Page"), #selector(F.centreFields(_:)), tag: 3)]),
            item(L("Duplicate Fields"), #selector(F.duplicateFields(_:))),
            item(L("Create Multiple Copies…"), #selector(F.multipleCopies(_:))),
            item(L("Duplicate on Pages…"), #selector(F.duplicateFieldsOnPages(_:))),
            item(L("Copy Fields"), #selector(F.copyFields(_:))),
            item(L("Paste Fields"), #selector(F.pasteFields(_:))),
            item(L("Paste as Linked Copy"), #selector(F.pasteLinkedFields(_:))),
            sub(L("Tab Order"), [
                item(L("By Rows"), #selector(F.setTabOrderMenu(_:)), tag: 0),
                item(L("By Columns"), #selector(F.setTabOrderMenu(_:)), tag: 1),
                item(L("By Document Structure"), #selector(F.setTabOrderMenu(_:)), tag: 2),
                item(L("Unspecified"), #selector(F.setTabOrderMenu(_:)), tag: 3), sep(),
                item(L("Order by Clicking…"), #selector(F.orderTabsByClicking(_:))),
                item(L("Show Tab Numbers"), #selector(F.toggleTabNumbers(_:)))]),
            item(L("Calculation Order…"), #selector(F.calculationOrderDialog(_:))),
            item(L("Add Tooltips from Names"), #selector(F.addTooltips(_:))),
            item(L("Migrate Typewritten Text…"), #selector(F.migrateTypewriterText(_:))),
            sep(),
            item(L("Flatten Form Fields…"), #selector(F.flattenFormFields(_:))),
            item(L("Remove Read-Only Flags"), #selector(F.unlockFormFields(_:))),
            sep(),
            item(L("JavaScript Console"), #selector(F.javaScriptConsole(_:)), "j", [.command, .option]),
        ]))
        main.addItem(menu(L("Sign"), [
            item(L("Add My Signature"), #selector(F.placeHandSignature(_:))),
            item(L("Add My Initials"), #selector(F.placeHandInitials(_:))),
            item(L("Add Company Stamp"), #selector(F.placeCompanyStamp(_:))),
            item(L("Manage Hand Signatures…"), #selector(F.manageHandSignatures(_:))),
            sep(),
            item(L("Sign with Certificate…"), #selector(F.signWithCertificate(_:))),
            item(L("Certify Document…"), #selector(F.certifyDocument(_:))),
            item(L("Add Document Timestamp"), #selector(DocumentWindowController.timestampDocument(_:) as (DocumentWindowController) -> (Any?) -> Void)),
            sep(),
            item(L("Validate All Signatures"), #selector(F.validateAllSignatures(_:))),
            item(L("Add Long-Term Validation Info"), #selector(DocumentWindowController.addLTVInfo(_:) as (DocumentWindowController) -> (Any?) -> Void)),
            item(L("Show Signatures"), #selector(F.showSignaturesPane(_:))),
            item(L("Clear All Signatures…"), #selector(F.clearAllSignatures(_:))),
            sep(),
            item(L("Digital IDs…"), #selector(F.manageDigitalIDs(_:))),
            item(L("Create Digital ID…"), #selector(F.createDigitalIDMenu(_:))),
            item(L("Add ID File…"), #selector(F.addIDFileMenu(_:))),
        ]))
        let W = DocumentWindowController.self
        main.addItem(menu(L("Tools"), [
            item(L("Merge…"), #selector(AppDelegate.showMergeTool(_:)), "m", [.command, .option], target: app),
            item(L("Split…"), #selector(AppDelegate.showSplitTool(_:)), target: app),
            item(L("Compare Documents…"), #selector(AppDelegate.showCompareTool(_:)), target: app),
            item(L("Batch Compare…"), #selector(AppDelegate.showBatchCompare(_:)), target: app),
            item(L("Batch Actions…"), #selector(AppDelegate.showBatchTool(_:)), "b", [.command, .option, .shift], target: app),
            item(L("Watch Folders…"), #selector(AppDelegate.showWatchFolders(_:)), target: app),
            sep(),
            menu(L("Edit Content"), [
                item(L("Edit Page Content"), #selector(W.toggleContentEditing(_:)), "e", [.command, .shift]),
                item(L("Add Text to Page"), #selector(W.addTextToPage(_:))),
                item(L("Add Image to Page…"), #selector(W.addImageToPage(_:))),
                item(L("Erase Objects"), #selector(W.eraseObjects(_:))),
                item(L("Content Properties"), #selector(W.showContentProperties(_:))),
                item(L("Edit Text in Dialog…"), #selector(W.editSelectedTextInDialog(_:))),
                menu(L("Text Style"), [
                    item(L("Copy Style"), #selector(W.copyTextStyle(_:))),
                    item(L("Apply Copied Style"), #selector(W.applyTextStyle(_:))),
                    item(L("Apply Default Style"), #selector(W.applyDefaultTextStyle(_:))),
                    sep(),
                    item(L("Make Default"), #selector(W.makeDefaultTextStyle(_:))),
                    item(L("Clear Default"), #selector(W.clearDefaultTextStyle(_:))),
                ]),
                item(L("Edit Text on the Page"), #selector(W.toggleEditTextInPlace(_:))),
                item(L("Double-Click Edits One Line"), #selector(W.toggleEditLines(_:))),
                sep(),
                item(L("Find and Replace in Page Text…"), #selector(W.findReplacePageText(_:)), "h", [.command, .shift, .option]),
                sep(),
                item(L("Edit Bookmarks…"), #selector(W.editBookmarks(_:))),
                item(L("Links…"), #selector(W.editLinks(_:))),
                item(L("Named Destinations…"), #selector(W.editDestinations(_:))),
                item(L("Layers…"), #selector(W.editLayers(_:))),
                item(L("Attachments…"), #selector(W.editAttachments(_:))),
                sep(),
                item(L("Flatten Layers…"), #selector(W.flattenLayers(_:))),
                item(L("Flatten Portfolio"), #selector(W.flattenPortfolio(_:))),
            ]),
            item(L("Create Portfolio…"), #selector(AppDelegate.createPortfolio(_:)), target: app),
            sep(),
            aiMenu(),
            sep(),
            item(L("Make Searchable (OCR)…"), #selector(DocumentWindowController.makeSearchable(_:))),
            item(L("Review Recognised Text…"), #selector(DocumentWindowController.reviewRecognisedText(_:))),
            item(L("Open in OCR Workspace"), #selector(DocumentWindowController.openInOCRWorkspace(_:))),
            item(L("OCR Workspace…"), #selector(AppDelegate.showOCRWorkspace(_:)), target: app),
            item(L("Reduce File Size…"), #selector(DocumentWindowController.reduceFileSize(_:))),
            item(L("Optimize Scanned Pages…"), #selector(DocumentWindowController.optimizeScannedPages(_:))),
            item(L("Enhance Camera Pictures…"), #selector(DocumentWindowController.enhanceCameraPictures(_:))),
            sep(),
            menu(L("Redact"), [
                item(L("Mark Text for Redaction"), #selector(W.markTextForRedaction(_:))),
                item(L("Mark Area for Redaction"), #selector(W.markAreaForRedaction(_:))),
                item(L("Mark Pages for Redaction…"), #selector(W.markPagesForRedaction(_:))),
                item(L("Whiteout"), #selector(W.whiteoutTool(_:))),
                item(L("Search and Redact…"), #selector(W.searchAndRedact(_:)), "f", [.command, .shift, .option]),
                sep(),
                item(L("Next Redaction Mark"), #selector(W.nextRedactionMark(_:))),
                item(L("Previous Redaction Mark"), #selector(W.nextRedactionMark(_:)), tag: -1),
                item(L("Redaction Properties…"), #selector(W.redactionProperties(_:))),
                sep(),
                item(L("Apply Redactions…"), #selector(W.applyRedactions(_:))),
                item(L("Remove Hidden Information…"), #selector(W.removeHiddenInformation(_:))),
            ]),
            menu(L("Standards"), [
                item(L("Check Standards…"), #selector(W.checkStandards(_:))),
                item(L("Convert to PDF/A…"), #selector(W.convertToStandard(_:)), tag: 0),
                item(L("Convert to PDF/X…"), #selector(W.convertToStandard(_:)), tag: 1),
                item(L("Convert to PDF/UA…"), #selector(W.convertToStandard(_:)), tag: 2),
                sep(),
                item(L("Remove Standard Claims"), #selector(W.removeStandardClaims(_:))),
                item(L("PDF Version…"), #selector(W.changePDFVersion(_:))),
            ]),
            menu(L("Print Production"), PrintTool.allCases.map { t in
                let i = item(t.title + "…", #selector(W.printProductionTool(_:))); i.representedObject = t.rawValue; return i
            } + [sep(), item(L("Combine as Layers…"), #selector(W.makeLayeredPDF(_:)))]),
            item(L("Structure Browser"), #selector(W.showStructureBrowser(_:))),
            item(L("Recreate by Redrawing…"), #selector(W.recreateByRedrawing(_:))),
            sep(),
            item(L("Protect or Unlock Files…"), #selector(AppDelegate.showFileSecurityTool(_:)), target: app),
            item(L("Metadata of Many Files…"), #selector(AppDelegate.showMetadataTable(_:)), target: app),
        ]))

        let window = menu(L("Window"), [
            item(L("Minimize"), #selector(NSWindow.performMiniaturize(_:)), "m"),
            item(L("Zoom"), #selector(NSWindow.performZoom(_:))),
            sep(),
            item(L("Bring All to Front"), #selector(NSApplication.arrangeInFront(_:))),
            item(L("Float on Top"), #selector(DocumentWindowController.toggleFloatOnTop(_:))),
            sep(),
            item(L("Cascade"), #selector(AppDelegate.arrangeDocumentWindows(_:)), tag: 0),
            item(L("Tile Horizontally"), #selector(AppDelegate.arrangeDocumentWindows(_:)), tag: 1),
            item(L("Tile Vertically"), #selector(AppDelegate.arrangeDocumentWindows(_:)), tag: 2),
            item(L("Close All Documents"), #selector(AppDelegate.closeAllDocumentWindows(_:))),
        ])
        NSApp.windowsMenu = window.submenu
        main.addItem(window)
        let help = menu(L("Help"), [
            item(L("{app} Help"), #selector(AppDelegate.showHelp(_:)), "?", target: app),
            { let i = item(L("Ask Help with AI…"), #selector(AppDelegate.showAIHelp(_:)), target: app); i.tag = MainMenu.aiTag; return i }(),
            item(L("Website"), #selector(AppDelegate.openWebsite(_:)), target: app),
            item(L("Report a Problem…"), #selector(AppDelegate.reportProblem(_:)), target: app),
        ])
        NSApp.helpMenu = help.submenu
        main.addItem(help)
        return main
    }
}
