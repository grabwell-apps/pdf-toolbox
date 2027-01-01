import SwiftUI
import AppKit
import AVFoundation
import UniformTypeIdentifiers
import PDFToolboxCore

/// Settings window (T-A15.17): one tab per area. Every change applies at once.
final class SettingsModel: ObservableObject {
    @Published var s: AppSettings { didSet { if s != oldValue { AppModel.shared.settings.update { [s] in $0 = s } } } }
    var checkNow: () -> Void = {}
    @Published var defaultPDFAppName = ""
    @Published var isDefaultPDFApp = false
    init() { s = AppModel.shared.settings.settings; refreshDefaultApp() }
    func reload() { s = AppModel.shared.settings.settings; refreshDefaultApp() }
    /// Shows which app macOS uses for PDFs (T-A15.70). Making this app the default goes through macOS, which asks.
    func refreshDefaultApp() {
        let u = AppModel.shared.gateway.defaultPDFApp()
        defaultPDFAppName = u.map { FileManager.default.displayName(atPath: $0.path) } ?? L("none")
        isDefaultPDFApp = u?.standardizedFileURL == Bundle.main.bundleURL.standardizedFileURL
    }
}

struct SettingsView: View {
    @ObservedObject var model: SettingsModel
    var body: some View {
        TabView {
            general.tabItem { Label(L("General"), systemImage: "gearshape") }
            viewing.tabItem { Label(L("Viewing"), systemImage: "eye") }
            output.tabItem { Label(L("Tools"), systemImage: "square.and.arrow.down.on.square") }
            commenting.tabItem { Label(L("Commenting"), systemImage: "text.bubble") }
            forms.tabItem { Label(L("Forms"), systemImage: "list.bullet.rectangle") }
            signing.tabItem { Label(L("Signatures"), systemImage: "signature") }
            ocrPage.tabItem { Label(L("OCR"), systemImage: "text.viewfinder") }
            speech.tabItem { Label(L("Read Aloud"), systemImage: "speaker.wave.2") }
            aiPage.tabItem { Label(L("AI"), systemImage: "sparkles") }
            updates.tabItem { Label(L("Updates"), systemImage: "arrow.down.circle") }
            advanced.tabItem { Label(L("Advanced"), systemImage: "slider.horizontal.3") }
        }
        // Wide enough for all eleven tab names; long pages scroll.
        .frame(minWidth: 860, idealWidth: 880, minHeight: 380, idealHeight: 640)
    }

    func page<C: View>(@ViewBuilder _ c: () -> C) -> some View {
        ScrollView { Form { c() }.formStyle(.grouped) }   // scrolls when the screen is too small
    }

    var general: some View {
        page {
            Picker(L("Open documents in"), selection: $model.s.openIn) {
                Text(L("Tabs")).tag(AppSettings.OpenIn.tab); Text(L("Separate windows")).tag(AppSettings.OpenIn.window)
            }
            Toggle(L("Show the start window when no document is open"), isOn: $model.s.showStartWindowAtLaunch)
            Toggle(L("Reopen documents at the page, zoom and layout they had when closed"), isOn: $model.s.restoreLastPage)
            HStack {
                Text(L("Open at every start:"))
                Text(model.s.startupFile.isEmpty ? L("No document") : (model.s.startupFile as NSString).lastPathComponent).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                Spacer()
                Button(L("Choose…")) {
                    if let u = AppModel.shared.gateway.chooseItems(folders: false, types: [.pdf], multiple: false)?.first { model.s.startupFile = u.path }
                }
                Button(L("Clear")) { model.s.startupFile = "" }.disabled(model.s.startupFile.isEmpty)
            }
            TextField(L("Your name (for comments and signatures)"), text: $model.s.authorName)
            Toggle(L("Single-key shortcuts for tools (V select, H hand, Z zoom, G snapshot, S note, U highlight, T typewriter, R rectangle, P pen)"), isOn: $model.s.singleKeyTools)
            HStack {
                Text(String(format: L("Default app for PDFs: %@"), model.defaultPDFAppName))
                Spacer()
                Button(L("Make {app} the Default")) {
                    AppModel.shared.gateway.makeDefaultPDFApp { _ in model.refreshDefaultApp() }
                }.disabled(model.isDefaultPDFApp)
            }
        }
    }

    /// Commenting (T-A8.91–T-A8.98).
    func rgb(_ kp: WritableKeyPath<FormSettings, [Double]>) -> Binding<Color> {
        Binding(get: { let c = model.s.forms[keyPath: kp] + [0, 0, 0]; return Color(red: c[0], green: c[1], blue: c[2]) },
                set: { let n = NSColor($0).usingColorSpace(.deviceRGB) ?? .black
                       model.s.forms[keyPath: kp] = [Double(n.redComponent), Double(n.greenComponent), Double(n.blueComponent)] })
    }

    /// Settings › OCR (T-A4.3, T-A4.23, T-A4.39): the scanned-document bar, language data and the default cleanup.
    var ocrPage: some View {
        page {
            Section(L("Scanned documents")) {
                Toggle(L("Offer to make scanned documents searchable"), isOn: $model.s.ocr.offerOnScans)
                Toggle(L("Straighten askew pages"), isOn: $model.s.ocr.options.cleanup.deskew)
                Toggle(L("Turn sideways and upside-down pages upright"), isOn: $model.s.ocr.options.cleanup.autoRotate)
                Toggle(L("Fix the pages themselves"), isOn: $model.s.ocr.options.straightenPages)
                Toggle(L("Check recognised words against the spelling dictionary"), isOn: $model.s.ocr.options.checkSpelling)
                    .help(L("Words the dictionary doesn’t know are listed for review, with its suggestions."))
            }
            Section(L("Languages")) {
                Text(L("Most languages are read on this Mac by macOS. Others (such as Urdu, Persian, Hebrew, Greek and Hindi) use the Tesseract engine, whose language data is downloaded the first time it’s needed.")).font(.caption).foregroundStyle(.secondary)
                Picker(L("Language data to download"), selection: $model.s.ocr.pack) {
                    Text(L("Standard (small and quick)")).tag(TessdataStore.Pack.fast)
                    Text(L("Best accuracy (larger, slower)")).tag(TessdataStore.Pack.best)
                }.disabled(!TesseractBuild.available)
                OCRLanguagesList(langs: AppModel.shared.ocrLanguages)
            }
        }
    }

    /// Settings › Signatures (T-A6.43–T-A6.47, T-A16.31).
    var signing: some View {
        page {
            Section(L("Checking")) {
                Toggle(L("Check signatures when a document opens"), isOn: $model.s.signatures.verifyOnOpen)
                Picker(L("Check certificates at"), selection: $model.s.signatures.verifyAtSigningTime) {
                    Text(L("The signing time (timestamp, else the signer’s clock)")).tag(true); Text(L("The present time")).tag(false)
                }
                Toggle(L("Trust the certificates this Mac trusts (Keychain), as well as my trusted certificates"), isOn: $model.s.signatures.useSystemRoots)
                Button(L("Digital IDs and Trusted Certificates…")) { DigitalIDsWindow.show() }
            }
            Section(L("Signing")) {
                Picker(L("Remember a digital ID’s password for"), selection: $model.s.signatures.passwordSeconds) {
                    ForEach(SignatureSettings.passwordChoices, id: \.self) { v in Text(Self.duration(v)).tag(v) }
                }
                Picker(L("Signature format"), selection: $model.s.signatures.format) { ForEach(CMS.Format.allCases, id: \.self) { Text($0.title).tag($0) } }
                Picker(L("Timestamp server"), selection: $model.s.signatures.timestampURL) {
                    Text(L("None (this Mac’s clock)")).tag("")
                    ForEach(model.s.signatures.timestampServers) { t in Text("\(t.name) — \(t.url)").tag(t.url) }
                }
                HStack {
                    Text(String(format: L("%d timestamp and certificate servers allowed"), model.s.signatures.allowedTimestampHosts.count)).foregroundStyle(.secondary)
                    Spacer()
                    Button(L("Ask Again")) { model.s.signatures.allowedTimestampHosts = [] }.disabled(model.s.signatures.allowedTimestampHosts.isEmpty)
                }
                Toggle(L("Add long-term validation info when signing with a certificate from an authority"), isOn: $model.s.signatures.embedRevocation)
                Toggle(L("Ask for a reason with every signature"), isOn: $model.s.signatures.requireReason)
                Toggle(L("List content that could change what a document shows before signing (always before certifying)"), isOn: $model.s.signatures.reviewBeforeSigning)
                Toggle(L("Show location and contact in the sign dialog"), isOn: $model.s.signatures.showLocationAndContact)
                Toggle(L("Warn when a signature box is very small"), isOn: $model.s.signatures.warnSmallBox)
                Toggle(L("Save signed documents as a new file (keeps the unsigned original)"), isOn: $model.s.signatures.saveSignedAsCopy)
            }
            Section(L("Appearance")) {
                Picker(L("Layout"), selection: $model.s.signatures.layout) { ForEach(SignatureLook.Layout.allCases, id: \.self) { Text($0.title).tag($0) } }
                HStack {
                    Toggle(L("Name"), isOn: $model.s.signatures.showName); Toggle(L("Date"), isOn: $model.s.signatures.showDate)
                    Toggle(L("Reason"), isOn: $model.s.signatures.showReason); Toggle(L("Location"), isOn: $model.s.signatures.showLocation)
                    Toggle(L("Distinguished name"), isOn: $model.s.signatures.showDN)
                }
                TextField(L("Date format"), text: $model.s.signatures.dateFormat)
                Picker(L("Picture"), selection: $model.s.signatures.appearanceSignature) {
                    Text(L("None")).tag("")
                    ForEach(AppModel.shared.handSignatures.signatures) { e in Text(e.title).tag(e.id) }
                }
            }
        }
    }

    static func duration(_ s: Int) -> String {
        switch s {
        case 0: return L("Don’t remember (ask every time)")
        case -1: return L("Until the app quits")
        case ..<60: return String(format: L("%d seconds"), s)
        case ..<3600: return String(format: L("%d minutes"), s / 60)
        case ..<86400: return s == 3600 ? L("1 hour") : String(format: L("%d hours"), s / 3600)
        default: return L("1 day")
        }
    }

    var forms: some View {
        page {
            Section(L("Filling")) {
                Toggle(L("Calculate field values automatically"), isOn: $model.s.forms.autoCalculate)
                Toggle(L("Show the forms bar above forms"), isOn: $model.s.forms.showFormBar)
                Toggle(L("Show a focus rectangle around the field being filled"), isOn: $model.s.forms.showFocusRectangle)
                Toggle(L("Mark text that doesn't fit its field"), isOn: $model.s.forms.showOverflowMarker)
                Toggle(L("Frame the field under the pointer"), isOn: $model.s.forms.hoverBorder)
                Toggle(L("Offer fill-in places on forms without fields"), isOn: $model.s.forms.recognizeFields)
            }
            Section(L("Highlighting")) {
                Toggle(L("Highlight fields"), isOn: $model.s.forms.highlightFields)
                Toggle(L("Highlight required fields only"), isOn: $model.s.forms.highlightRequiredOnly).disabled(!model.s.forms.highlightFields)
                ColorPicker(L("Field highlight colour"), selection: rgb(\.highlightColor), supportsOpacity: false)
                ColorPicker(L("Required field outline"), selection: rgb(\.requiredColor), supportsOpacity: false)
            }
            Section(L("Auto-Complete")) {
                Picker(L("Auto-Complete"), selection: $model.s.forms.autoComplete) {
                    Text(L("Off")).tag(FormSettings.AutoComplete.off)
                    Text(L("Basic (entries that start with what you type)")).tag(FormSettings.AutoComplete.basic)
                    Text(L("Advanced (also entries that contain it)")).tag(FormSettings.AutoComplete.advanced)
                }
                Toggle(L("Remember numbers"), isOn: $model.s.forms.rememberNumbers).disabled(model.s.forms.autoComplete == .off)
                HStack {
                    Text(String(format: L("%d entries remembered"), model.s.forms.autoCompleteEntries.count)).foregroundStyle(.secondary)
                    Spacer()
                    Button(L("Delete Entries")) { model.s.forms.autoCompleteEntries = [] }.disabled(model.s.forms.autoCompleteEntries.isEmpty)
                }
            }
            Section(L("Scripts")) {
                Toggle(L("Run the scripts forms carry"), isOn: $model.s.forms.enableJavaScript)
                Toggle(L("Ask before running a document's scripts"), isOn: $model.s.forms.askBeforeRunningScripts).disabled(!model.s.forms.enableJavaScript)
                Stepper(String(format: L("Stop a script after %.0f seconds"), model.s.forms.scriptTimeLimit), value: $model.s.forms.scriptTimeLimit, in: 1...60)
                HStack {
                    Text(String(format: L("%d trusted documents"), model.s.forms.trustedScriptDocuments.count)).foregroundStyle(.secondary)
                    Spacer()
                    Button(L("Forget Trusted Documents")) { model.s.forms.trustedScriptDocuments = [] }.disabled(model.s.forms.trustedScriptDocuments.isEmpty)
                }
                Text(L("Without scripts, number, date and other built-in formats and calculations still work.")).font(.caption).foregroundStyle(.secondary)
            }
            Section(L("Designing")) {
                Toggle(L("Keep the field tool selected after placing a field"), isOn: $model.s.forms.keepToolSelected)
                Toggle(L("Open all properties after placing a field"), isOn: $model.s.forms.openPropertiesAfterPlacing)
                Toggle(L("Order fields for Tab automatically"), isOn: $model.s.forms.automaticTabOrder)
                Toggle(L("Show hidden fields while designing"), isOn: $model.s.forms.showHiddenFieldsWhileDesigning)
            }
        }
    }

    var commenting: some View {
        page {
            Section(L("Printing")) {
                Picker(L("Print with the pages"), selection: $model.s.printComments) {
                    Text(L("The document and its comments")).tag("all")
                    Text(L("The document only")).tag("none")
                    Text(L("The document and its stamps")).tag("stamps")
                }
            }
            Section(L("Making comments")) {
                Toggle(L("Keep the tool selected after making a comment"), isOn: $model.s.comments.keepToolSelected)
                Toggle(L("Select a new comment after making it"), isOn: $model.s.comments.autoSelectNewComment)
                Toggle(L("Open the pop-up note when a comment is made"), isOn: $model.s.comments.openPopupOnCreate)
                Toggle(L("Copy selected text into highlight, strikethrough and underline notes"), isOn: $model.s.comments.copyMarkedText)
                Toggle(L("Copy the text inside drawn shapes into their notes"), isOn: $model.s.comments.copyEncircledText)
                Toggle(L("Paste comments at the pointer"), isOn: $model.s.comments.pasteAtPointer)
                Toggle(L("A pen or stylus switches to the Pen tool"), isOn: $model.s.comments.stylusSwitchesToPen)
            }
            Section(L("Showing comments")) {
                Toggle(L("Show tooltips over comments"), isOn: $model.s.comments.showTooltips)
                Toggle(L("Show author and date in pop-up notes"), isOn: $model.s.comments.popupShowsMeta)
                Picker(L("Pop-up text size"), selection: $model.s.comments.popupFontSize) {
                    ForEach([10.0, 12, 14, 16, 18], id: \.self) { Text(String(format: L("%.0f pt"), $0)).tag($0) }
                }
                Toggle(L("Show lines and shapes as thin outlines"), isOn: $model.s.comments.thinLines)
                Stepper(String(format: L("Lines of text per comment in the list: %d"), model.s.comments.listLines), value: $model.s.comments.listLines, in: 1...10)
            }
            Section(L("Your identity")) {
                Toggle(L("Always use my Mac login name as the author"), isOn: $model.s.comments.alwaysUseLoginName)
                TextField(L("Author name"), text: $model.s.authorName).disabled(model.s.comments.alwaysUseLoginName)
                TextField(L("Email (for %email% in stamps)"), text: $model.s.comments.identityEmail)
                TextField(L("Organisation (for %organisation% in stamps)"), text: $model.s.comments.identityOrganisation)
                TextField(L("Stamp counter format"), text: $model.s.comments.stampCounterFormat)
            }
            Section(L("Measuring")) {
                Toggle(L("Make comments from measurements (off: measurements show on screen until the next click)"), isOn: $model.s.comments.measurementsAsComments)
                TextField(L("Count series for new marks"), text: $model.s.comments.countSeries)
                TextField(L("Depth for new areas and lengths (empty: none)"), value: $model.s.comments.defaultDepth, format: .number)
            }
            Section(L("Grid, snapping and nudging")) {
                Picker(L("Units"), selection: $model.s.comments.units) {
                    ForEach(Measurement.units.map(\.name), id: \.self) { Text($0).tag($0) }
                }
                TextField(L("Grid spacing (points)"), value: $model.s.comments.gridSpacing, format: .number)
                Stepper(String(format: L("Grid subdivisions: %d"), model.s.comments.gridSubdivisions), value: $model.s.comments.gridSubdivisions, in: 1...10)
                ColorPicker(L("Grid colour"), selection: Binding(get: { Color(cgColor: model.s.comments.gridColour.cg) },
                                                                set: { model.s.comments.gridColour = AnnotColor(color: $0) }), supportsOpacity: false)
                Toggle(L("Snap to grid"), isOn: $model.s.comments.snapToGrid)
                Toggle(L("Snap to guides"), isOn: $model.s.comments.snapToGuides)
                Toggle(L("Snap to other comments"), isOn: $model.s.comments.snapToObjects)
                TextField(L("Arrow keys move by (points)"), value: $model.s.comments.nudge, format: .number)
                TextField(L("Shift-arrow moves by (points)"), value: $model.s.comments.nudgeSuper, format: .number)
                TextField(L("Option-arrow moves by (points)"), value: $model.s.comments.nudgeMicro, format: .number)
            }
            Section {
                Button(L("Reset All Tool Styles")) { model.s.comments.styles = [:] }
            }
        }
    }

    var viewing: some View {
        page {
            Picker(L("Page layout"), selection: $model.s.defaultLayout) { ForEach(PageLayout.allCases, id: \.self) { Text($0.title).tag($0) } }
            Picker(L("Zoom"), selection: $model.s.defaultZoom) { ForEach(ZoomMode.allCases.filter { $0 != .custom }, id: \.self) { Text($0.title).tag($0) } }
            Toggle(L("Use the layout a document asks for, when it has one"), isOn: $model.s.respectDocumentView)
            Picker(L("Page number over the page"), selection: $model.s.pageIndicator) { ForEach(PageIndicator.allCases, id: \.self) { Text($0.title).tag($0) } }
            Toggle(L("Show the status bar"), isOn: $model.s.showStatusBar)
            Picker(L("Page colours"), selection: $model.s.readingTheme) { ForEach(ReadingTheme.allCases, id: \.self) { Text($0.title).tag($0) } }
            if model.s.readingTheme == .custom {
                ColorPicker(L("Text colour"), selection: colour(\.customText), supportsOpacity: false)
                ColorPicker(L("Paper colour"), selection: colour(\.customPaper), supportsOpacity: false)
            }
            HStack {
                Text(L("Preview"))
                Spacer()
                swatch
            }
            Toggle(L("Ask before links in documents open web addresses"), isOn: $model.s.confirmWebLinks)
            if !model.s.trustedLinkHosts.isEmpty {
                HStack {
                    Text(String(format: L("Always allowed: %@"), model.s.trustedLinkHosts.joined(separator: ", "))).lineLimit(2)
                    Spacer()
                    Button(L("Clear")) { model.s.trustedLinkHosts = [] }
                }
            }
            Stepper(value: $model.s.slideshowSeconds, in: 0...120, step: 1) {
                Text(model.s.slideshowSeconds == 0 ? L("Slideshow: next page by key or click")
                                                   : String(format: L("Slideshow: next page every %.0f s"), model.s.slideshowSeconds))
            }
            Toggle(L("Slideshow starts again after the last page"), isOn: $model.s.slideshowLoop)
            Picker(L("Slideshow transition"), selection: $model.s.slideshowTransition) {
                ForEach(SlideshowController.transitions, id: \.self) { Text(SlideshowController.transitionTitle($0)).tag($0) }
            }
            Toggle(L("Actual Size shows pages at their size on paper"), isOn: $model.s.actualSizeIsPhysical)
            Text(L("Off: one point of the page is one point on screen.")).font(.caption).foregroundColor(.secondary)
            Toggle(L("Briefly mark where links and outline entries land"), isOn: $model.s.highlightLinkTargets)
            Toggle(L("Outline page boxes (crop, trim, bleed, art)"), isOn: $model.s.showPageBoxes)
            Slider(value: $model.s.autoscrollSpeed, in: 10...400) { Text(String(format: L("Automatic scrolling: %.0f points a second"), model.s.autoscrollSpeed)) }
            Slider(value: $model.s.loupeMagnification, in: 1.5...8) { Text(String(format: L("Loupe magnification: %.1f×"), model.s.loupeMagnification)) }
            Slider(value: $model.s.dimmerAmount, in: 0.1...0.95) { Text(String(format: L("Dimmer: page content faded %.0f%%"), model.s.dimmerAmount * 100)) }
        }
    }

    var swatch: some View {
        let t = model.s.readingTheme
        let paper = t.apply(.white, text: model.s.customText, paper: model.s.customPaper)
        let ink = t.apply(.black, text: model.s.customText, paper: model.s.customPaper)
        return Text("Aa").font(.title2.bold()).padding(.horizontal, 14).padding(.vertical, 4)
            .foregroundColor(Color(red: ink.r, green: ink.g, blue: ink.b))
            .background(RoundedRectangle(cornerRadius: 6).fill(Color(red: paper.r, green: paper.g, blue: paper.b)))
            .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.secondary.opacity(0.4)))
    }

    func colour(_ kp: WritableKeyPath<AppSettings, RGB>) -> Binding<Color> {
        Binding(get: { let c = model.s[keyPath: kp]; return Color(red: c.r, green: c.g, blue: c.b) },
                set: { c in
                    let n = NSColor(c).usingColorSpace(.sRGB) ?? .black
                    model.s[keyPath: kp] = RGB(r: Double(n.redComponent), g: Double(n.greenComponent), b: Double(n.blueComponent))
                })
    }

    var output: some View {
        page {
            Picker(L("Save results"), selection: $model.s.output.folder) {
                Text(L("Next to the original")).tag(OutputNaming.Folder.besideOriginal)
                Text(L("In a chosen folder")).tag(OutputNaming.Folder.fixed)
                Text(L("Ask each time")).tag(OutputNaming.Folder.ask)
            }
            if model.s.output.folder == .fixed {
                HStack {
                    Text(model.s.output.fixedFolderPath.isEmpty ? L("No folder chosen") : model.s.output.fixedFolderPath).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    Button(L("Choose…")) {
                        let p = NSOpenPanel(); p.canChooseDirectories = true; p.canChooseFiles = false
                        if p.runModal() == .OK, let u = p.url { model.s.output.fixedFolderPath = u.path }
                    }
                }
            }
            TextField(L("Between the name and the tool’s word"), text: $model.s.output.separator)
            Text(String(format: L("Example: report%@merged.pdf. Originals are never overwritten unless you choose Replace Original in a tool."), model.s.output.separator))
                .font(.caption).foregroundColor(.secondary)
            Section(L("Copying text")) {
                Toggle(L("Join the lines of a paragraph"), isOn: $model.s.copyJoinLines)
                Toggle(L("Split ligatures (ﬁ becomes fi)"), isOn: $model.s.copySplitLigatures)
                Toggle(L("Collapse runs of spaces to one"), isOn: $model.s.copySingleSpaces)
            }
            Section(L("Snapshots and page pictures")) {
                Picker(L("Resolution"), selection: $model.s.snapshotDPI) {
                    ForEach([72.0, 144, 300, 600], id: \.self) { Text(String(format: L("%.0f pixels per inch"), $0)).tag($0) }
                }
            }
            Section(L("Search the web for selected text")) {
                ForEach(model.s.webSearchProviders.indices, id: \.self) { i in
                    HStack {
                        TextField(L("Name"), text: $model.s.webSearchProviders[i].name).frame(maxWidth: 120)
                        TextField(L("Address with {q}"), text: $model.s.webSearchProviders[i].template)
                        Button { model.s.webSearchProviders.remove(at: i) } label: { Image(systemName: "minus.circle") }.buttonStyle(.borderless)
                    }
                }
                HStack {
                    Button(L("Add")) { model.s.webSearchProviders.append(WebSearchProvider(name: L("New"), template: "https://example.com/search?q={q}")) }
                    Button(L("Restore Defaults")) { model.s.webSearchProviders = WebSearchProvider.defaults }
                }
                Text(L("{q} stands for the selected text. The address opens in your browser only when you choose it.")).font(.caption).foregroundColor(.secondary)
            }
        }
    }

    var speech: some View {
        page {
            Picker(L("Voice"), selection: $model.s.speechVoice) {
                Text(L("Automatic (the text’s language)")).tag("")
                ForEach(AVSpeechSynthesisVoice.speechVoices().sorted { $0.language < $1.language }, id: \.identifier) { v in
                    Text("\(v.name) (\(v.language))").tag(v.identifier)
                }
            }
            Slider(value: $model.s.speechRate, in: 0.2...0.8) { Text(L("Speed")) }
        }
    }

    /// Settings › AI (T-A15.62, M14). Everything runs on this Mac; there is no provider, model or key to choose.
    var aiPage: some View {
        page {
            let a = AppModel.shared.aiEngine?.availability ?? .unsupportedSystem
            if !a.isAvailable { Text(a.message).foregroundColor(.secondary) }
            Toggle(L("Show AI tools"), isOn: $model.s.ai.enabled)
            Text(L("Off hides the AI menu, the assistant and Ask Help with AI.")).font(.caption).foregroundColor(.secondary)
            Picker(L("Answer in"), selection: $model.s.ai.answerLanguage) {
                Text(L("The language of the question")).tag("")
                ForEach(["en", "de", "es", "fr", "it", "ja", "ko", "pt", "zh-Hans", "zh-Hant", "nl", "da", "nb", "sv", "tr", "vi"], id: \.self) {
                    Text(Locale.current.localizedString(forIdentifier: $0) ?? $0).tag($0)
                }
            }.disabled(!model.s.ai.enabled)
            Toggle(L("Read scanned pages with text recognition first"), isOn: $model.s.ai.readScannedPages).disabled(!model.s.ai.enabled)
            Toggle(L("Let the assistant change documents (rotate, delete or insert pages)"), isOn: $model.s.ai.allowChanges).disabled(!model.s.ai.enabled)
            Toggle(L("Ask before the assistant changes a document"), isOn: $model.s.ai.confirmChanges).disabled(!model.s.ai.enabled || !model.s.ai.allowChanges)
            Text(L("Deleting pages always asks. Every change can be undone.")).font(.caption).foregroundColor(.secondary)
            Divider()
            Text(L("Your prompts")).font(.headline)
            AIPromptsEditor(prompts: $model.s.ai.customPrompts).disabled(!model.s.ai.enabled)
            Text(L("Answers come from Apple’s language model on this Mac. Nothing is sent to any server, and chats are forgotten when the window closes.")).font(.caption).foregroundColor(.secondary)
        }
    }

    var updates: some View {
        page {
            Picker(L("Check for updates"), selection: $model.s.updateFrequency) {
                Text(L("Daily")).tag(AppSettings.UpdateFrequency.daily); Text(L("Weekly")).tag(AppSettings.UpdateFrequency.weekly)
                Text(L("Monthly")).tag(AppSettings.UpdateFrequency.monthly); Text(L("Never")).tag(AppSettings.UpdateFrequency.never)
            }
            if let d = model.s.lastUpdateCheck { Text(String(format: L("Last checked: %@"), d.formatted())).foregroundColor(.secondary) }
            Button(L("Check Now")) { model.checkNow() }
            Text(L("The check asks GitHub for the newest release. Nothing about you or your files is sent.")).font(.caption).foregroundColor(.secondary)
        }
    }

    var advanced: some View {
        page {
            HStack {
                Button(L("Export Settings…")) {
                    let p = NSSavePanel(); p.nameFieldStringValue = "\(AppInfo.name) settings.json"; p.allowedContentTypes = [.json]
                    if p.runModal() == .OK, let u = p.url, let d = try? AppModel.shared.settings.exportData() { try? d.write(to: u) }
                }
                Button(L("Import Settings…")) {
                    let p = NSOpenPanel(); p.allowedContentTypes = [.json]
                    if p.runModal() == .OK, let u = p.url, let d = try? Data(contentsOf: u) {
                        do { try AppModel.shared.settings.importData(d); model.reload() }
                        catch { AppModel.shared.gateway.alert(L("These settings can’t be imported"), L("The file isn’t a settings file from {app}.")) }
                    }
                }
            }
            Section(L("Saving and passwords")) {
                Picker(L("Save a recovery copy of changed documents"), selection: $model.s.autosaveMinutes) {
                    Text(L("Never")).tag(0)
                    ForEach([1, 2, 5, 10, 15, 30], id: \.self) { Text(String(format: L("Every %d minutes"), $0)).tag($0) }
                }
                Text(L("If the app quits unexpectedly, it reopens changed documents from their recovery copies. Your files are only changed when you save.")).font(.caption).foregroundColor(.secondary)
                Toggle(L("Try passwords typed earlier in this session on other protected files"), isOn: $model.s.trySessionPasswords)
                Text(L("Passwords are kept in memory only, until you quit. They are never saved, not even in session files.")).font(.caption).foregroundColor(.secondary)
                Toggle(L("Show notices above documents (signed, protected, forms, repaired)"), isOn: $model.s.showDocumentNotices)
                Toggle(String(format: L("Reduce files larger than %.0f MB when saving"), CompressSettings.reduceOnSaveThresholdMB),
                       isOn: Binding(get: { model.s.compress.reduceOnSaveAboveMB != nil },
                                     set: { model.s.compress.reduceOnSaveAboveMB = $0 ? CompressSettings.reduceOnSaveThresholdMB : nil }))
                Text(L("Uses the last Reduce File Size settings. Signed files are never reduced this way.")).font(.caption).foregroundColor(.secondary)
            }
            Section(L("Security")) {
                Toggle(L("Open files from the internet in Protected View (editing off until you enable it)"), isOn: $model.s.protectedView)
                Toggle(L("FIPS mode: use only FIPS-approved encryption (AES)"), isOn: $model.s.fipsMode)
                Toggle(L("Open PDF/A documents read-only until editing is enabled"), isOn: $model.s.pdfaReadOnly)
                Text(L("In FIPS mode, files protected with RC4 don’t open, and new protection always uses AES.")).font(.caption).foregroundColor(.secondary)
            }
            Section(L("Messages with “Don’t ask again”")) {
                ForEach(PromptCatalog.all, id: \.id) { p in
                    Toggle(L(p.title), isOn: Binding(get: { !model.s.silencedPrompts.contains(p.id) },
                                                    set: { on in
                                                        model.s.silencedPrompts.removeAll { $0 == p.id }
                                                        if !on { model.s.silencedPrompts.append(p.id) }
                                                    }))
                }
                Button(L("Show All Messages Again")) { model.s.silencedPrompts = [] }.disabled(model.s.silencedPrompts.isEmpty)
            }
            Button(L("Reset All Settings…"), role: .destructive) {
                if AppModel.shared.gateway.alert(L("Reset all settings?"), L("Every setting goes back to its default. Recent files and bookmarks are kept."),
                                                 buttons: [L("Reset"), L("Cancel")], style: .warning, suppressionID: nil, window: nil) == 0 {
                    AppModel.shared.settings.resetAll(); model.reload()
                }
            }
        }
    }
}


/// Downloaded OCR languages, each with Remove.
struct OCRLanguagesList: View {
    @ObservedObject var langs: OCRLanguageManager
    var body: some View {
        let ids = langs.installed.sorted()
        if ids.isEmpty {
            Text(L("No languages downloaded.")).foregroundStyle(.secondary)
        } else {
            ForEach(ids, id: \.self) { id in
                HStack {
                    Text(OCRLanguages.language(id)?.name ?? id)
                    Spacer()
                    Button(L("Remove")) { langs.remove(id) }
                }
            }
        }
    }
}


/// Add, edit, remove and reorder saved prompts (T-A2.92: Name / Prompt / Description).
struct AIPromptsEditor: View {
    @Binding var prompts: [AICustomPrompt]
    @State private var selected: UUID?
    @State private var editing: AICustomPrompt?
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            List(selection: $selected) {
                ForEach(prompts) { p in
                    VStack(alignment: .leading) {
                        Text(p.name)
                        if !p.description.isEmpty { Text(p.description).font(.caption).foregroundColor(.secondary) }
                    }.tag(p.id)
                }
            }.frame(minHeight: 90, maxHeight: 150)
            HStack {
                Button { editing = AICustomPrompt(name: "", prompt: "") } label: { Image(systemName: "plus") }.help(L("Add"))
                Button { if let p = prompts.first(where: { $0.id == selected }) { editing = p } } label: { Image(systemName: "pencil") }.help(L("Edit")).disabled(selected == nil)
                Button { prompts.removeAll { $0.id == selected }; selected = nil } label: { Image(systemName: "minus") }.help(L("Remove")).disabled(selected == nil)
                Button { move(-1) } label: { Image(systemName: "arrow.up") }.help(L("Move Up")).disabled(selected == nil)
                Button { move(1) } label: { Image(systemName: "arrow.down") }.help(L("Move Down")).disabled(selected == nil)
            }.buttonStyle(.borderless)
        }
        .sheet(item: $editing) { p in AIPromptSheet(prompt: p) { saved in
            if let i = prompts.firstIndex(where: { $0.id == saved.id }) { prompts[i] = saved } else { prompts.append(saved) }
            editing = nil
        } cancel: { editing = nil } }
    }
    func move(_ by: Int) {
        guard let i = prompts.firstIndex(where: { $0.id == selected }), prompts.indices.contains(i + by) else { return }
        prompts.swapAt(i, i + by)
    }
}

struct AIPromptSheet: View {
    @State var prompt: AICustomPrompt
    var save: (AICustomPrompt) -> Void
    var cancel: () -> Void
    var body: some View {
        Form {
            TextField(L("Name"), text: $prompt.name)
            TextField(L("Prompt"), text: $prompt.prompt, prompt: Text(L("e.g. List every deadline with its page")), axis: .vertical).lineLimit(3...8)
            TextField(L("Description"), text: $prompt.description)
            HStack {
                Spacer()
                Button(L("Cancel"), action: cancel).keyboardShortcut(.cancelAction)
                Button(L("Save")) { save(prompt) }.keyboardShortcut(.defaultAction)
                    .disabled(prompt.name.trimmingCharacters(in: .whitespaces).isEmpty || prompt.prompt.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }.padding(16).frame(width: 420)
    }
}
