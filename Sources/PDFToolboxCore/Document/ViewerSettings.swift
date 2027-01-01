import Foundation

/// How the document asks to be shown and printed (T-A11.16–T-A11.22): page layout, the side pane, the page and
/// zoom it opens at, window options, print presets, reading direction and language. Stored in the catalogue.
public struct ViewerSettings: Equatable, Sendable {
    public enum Layout: String, CaseIterable, Sendable {
        case viewerDefault = "", singlePage = "SinglePage", oneColumn = "OneColumn", twoColumnLeft = "TwoColumnLeft",
             twoColumnRight = "TwoColumnRight", twoPageLeft = "TwoPageLeft", twoPageRight = "TwoPageRight"
        public var title: String {
            switch self {
            case .viewerDefault: return "Default"
            case .singlePage: return "Single page"
            case .oneColumn: return "Single page continuous"
            case .twoColumnLeft: return "Two pages continuous"
            case .twoColumnRight: return "Two pages continuous, cover page"
            case .twoPageLeft: return "Two pages"
            case .twoPageRight: return "Two pages, cover page"
            }
        }
    }
    public enum Pane: String, CaseIterable, Sendable {
        case viewerDefault = "", none = "UseNone", bookmarks = "UseOutlines", thumbnails = "UseThumbs", layers = "UseOC",
             attachments = "UseAttachments", fullScreen = "FullScreen"
        public var title: String {
            switch self {
            case .viewerDefault: return "Default"
            case .none: return "Page only"
            case .bookmarks: return "Bookmarks pane and page"
            case .thumbnails: return "Pages pane and page"
            case .layers: return "Layers pane and page"
            case .attachments: return "Attachments pane and page"
            case .fullScreen: return "Full screen"
            }
        }
    }
    public enum Zoom: Equatable, Sendable {
        case viewerDefault, actualSize, fitPage, fitWidth, fitHeight, fitVisible, percent(Double)
        public static let choices: [Zoom] = [.viewerDefault, .actualSize, .fitPage, .fitWidth, .fitHeight, .fitVisible]
        public var title: String {
            switch self {
            case .viewerDefault: return "Default"
            case .actualSize: return "Actual size"
            case .fitPage: return "Fit page"
            case .fitWidth: return "Fit width"
            case .fitHeight: return "Fit height"
            case .fitVisible: return "Fit visible"
            case .percent(let p): return "\(PDFSerializer.number(p))%"
            }
        }
    }
    public enum Box: String, CaseIterable, Sendable { case viewerDefault = "", media = "MediaBox", crop = "CropBox", bleed = "BleedBox", trim = "TrimBox", art = "ArtBox" }
    public enum Duplex: String, CaseIterable, Sendable {
        case viewerDefault = "", simplex = "Simplex", shortEdge = "DuplexFlipShortEdge", longEdge = "DuplexFlipLongEdge"
    }

    public var layout: Layout = .viewerDefault
    public var pane: Pane = .viewerDefault
    /// The pane after leaving full screen.
    public var paneAfterFullScreen: Pane = .viewerDefault
    /// 0-based page it opens at; nil = first page with no explicit open action.
    public var openPage: Int?
    public var zoom: Zoom = .viewerDefault
    public var hideToolbar = false, hideMenuBar = false, hideWindowControls = false
    public var fitWindow = false, centerWindow = false, showTitle = false
    public var rightToLeft = false
    public var viewArea: Box = .viewerDefault, viewClip: Box = .viewerDefault, printArea: Box = .viewerDefault, printClip: Box = .viewerDefault
    public var printScalingNone = false
    public var duplex: Duplex = .viewerDefault
    public var paperByPageSize = false
    /// Pairs of 0-based first and last pages.
    public var printRanges: [ClosedRange<Int>] = []
    public var copies: Int?
    public var language = ""
    public var baseURL = ""

    public init() {}

    public static func read(_ file: PDFFile) -> ViewerSettings {
        var s = ViewerSettings()
        let c = file.catalog
        s.layout = Layout(rawValue: c.name("PageLayout") ?? "") ?? .viewerDefault
        s.pane = Pane(rawValue: c.name("PageMode") ?? "") ?? .viewerDefault
        let vp = file.dict(c["ViewerPreferences"]) ?? PDFDict()
        func flag(_ k: String) -> Bool { file.resolve(vp[k]).boolValue ?? false }
        s.hideToolbar = flag("HideToolbar"); s.hideMenuBar = flag("HideMenubar"); s.hideWindowControls = flag("HideWindowUI")
        s.fitWindow = flag("FitWindow"); s.centerWindow = flag("CenterWindow"); s.showTitle = flag("DisplayDocTitle")
        s.paneAfterFullScreen = Pane(rawValue: vp.name("NonFullScreenPageMode") ?? "") ?? .viewerDefault
        s.rightToLeft = vp.name("Direction") == "R2L"
        s.viewArea = Box(rawValue: vp.name("ViewArea") ?? "") ?? .viewerDefault
        s.viewClip = Box(rawValue: vp.name("ViewClip") ?? "") ?? .viewerDefault
        s.printArea = Box(rawValue: vp.name("PrintArea") ?? "") ?? .viewerDefault
        s.printClip = Box(rawValue: vp.name("PrintClip") ?? "") ?? .viewerDefault
        s.printScalingNone = vp.name("PrintScaling") == "None"
        s.duplex = Duplex(rawValue: vp.name("Duplex") ?? "") ?? .viewerDefault
        s.paperByPageSize = flag("PickTrayByPDFSize")
        if let r = file.array(vp["PrintPageRange"])?.compactMap({ file.resolve($0).intValue }) {
            s.printRanges = stride(from: 0, to: r.count - 1, by: 2).compactMap { r[$0] <= r[$0 + 1] ? r[$0]...r[$0 + 1] : nil }
        }
        s.copies = file.resolve(vp["NumCopies"]).intValue
        s.language = file.resolve(c["Lang"]).textValue ?? ""
        s.baseURL = file.resolve(file.dict(c["URI"])?["Base"]).textValue ?? ""
        // The open action: a destination, or a go-to action holding one.
        if let oa = c["OpenAction"] {
            let d = file.resolve(oa)
            if d.arrayValue != nil || d.dictValue?.name("S") == "GoTo" {
                if case .page(let p, let view) = file.resolveDestination(d.dictValue?["D"] ?? d) {
                    s.openPage = p
                    s.zoom = zoom(from: view.map { file.resolve($0) })
                }
            }
        }
        return s
    }

    static func zoom(from view: [PDFObject]) -> Zoom {
        switch view.first?.nameValue {
        case "Fit": return .fitPage
        case "FitH": return .fitWidth
        case "FitV": return .fitHeight
        case "FitB", "FitBH", "FitBV": return .fitVisible
        case "XYZ":
            if view.count >= 4, let z = view[3].numberValue, z > 0 { return z == 1 ? .actualSize : .percent(z * 100) }
            return .viewerDefault
        default: return .viewerDefault
        }
    }

    /// Whether the document holds an open action that is not a page destination (a script, a link…), which
    /// setting a page here replaces.
    public static func hasOtherOpenAction(_ file: PDFFile) -> Bool {
        guard let oa = file.catalog["OpenAction"] else { return false }
        let d = file.resolve(oa)
        return d.arrayValue == nil && d.dictValue?.name("S") != "GoTo"
    }

    /// The catalogue with these settings applied (other entries untouched).
    public func apply(to catalog: PDFDict, file: PDFFile) -> PDFDict {
        var c = catalog
        c["PageLayout"] = layout == .viewerDefault ? nil : .name(layout.rawValue)
        c["PageMode"] = pane == .viewerDefault ? nil : .name(pane.rawValue)
        var vp = file.dict(catalog["ViewerPreferences"]) ?? PDFDict()
        func flag(_ k: String, _ v: Bool) { vp[k] = v ? .bool(true) : nil }
        flag("HideToolbar", hideToolbar); flag("HideMenubar", hideMenuBar); flag("HideWindowUI", hideWindowControls)
        flag("FitWindow", fitWindow); flag("CenterWindow", centerWindow); flag("DisplayDocTitle", showTitle)
        vp["NonFullScreenPageMode"] = pane == .fullScreen && paneAfterFullScreen != .viewerDefault && paneAfterFullScreen != .fullScreen
            ? .name(paneAfterFullScreen.rawValue) : nil
        vp["Direction"] = rightToLeft ? .name("R2L") : nil
        func box(_ k: String, _ b: Box) { vp[k] = b == .viewerDefault ? nil : .name(b.rawValue) }
        box("ViewArea", viewArea); box("ViewClip", viewClip); box("PrintArea", printArea); box("PrintClip", printClip)
        vp["PrintScaling"] = printScalingNone ? .name("None") : nil
        vp["Duplex"] = duplex == .viewerDefault ? nil : .name(duplex.rawValue)
        flag("PickTrayByPDFSize", paperByPageSize)
        vp["PrintPageRange"] = printRanges.isEmpty ? nil : .array(printRanges.flatMap { [PDFObject.int($0.lowerBound), .int($0.upperBound)] })
        vp["NumCopies"] = copies.flatMap { $0 > 1 ? .int(min($0, 5)) : nil }
        c["ViewerPreferences"] = vp.isEmpty ? nil : .dict(vp)
        c["Lang"] = language.isEmpty ? nil : .text(language)
        var uri = file.dict(catalog["URI"]) ?? PDFDict()
        uri["Base"] = baseURL.isEmpty ? nil : .text(baseURL)
        c["URI"] = uri.isEmpty ? nil : .dict(uri)
        if let p = openPage, p >= 0, p < file.pageCount, let ref = file.pages[p].ref {
            var view: [PDFObject]
            switch zoom {
            case .viewerDefault: view = [.name("XYZ"), .null, .null, .null]
            case .actualSize: view = [.name("XYZ"), .null, .null, .int(1)]
            case .percent(let z): view = [.name("XYZ"), .null, .null, .real(z / 100)]
            case .fitPage: view = [.name("Fit")]
            case .fitWidth: view = [.name("FitH"), .null]
            case .fitHeight: view = [.name("FitV"), .null]
            case .fitVisible: view = [.name("FitB")]
            }
            c["OpenAction"] = .array([.ref(ref)] + view)
        } else if openPage == nil, !Self.hasOtherOpenAction(file) {
            c["OpenAction"] = nil
        }
        return c
    }
}

/// Document-level scripts and document actions (T-A11.23, T-A11.24).
public struct DocumentScripts: Equatable, Sendable {
    public struct Script: Equatable, Sendable, Identifiable {
        public var id = UUID()
        public var name: String
        public var code: String
        public init(name: String, code: String) { self.name = name; self.code = code }
        public static func == (a: Self, b: Self) -> Bool { a.name == b.name && a.code == b.code }
    }
    public enum Event: String, CaseIterable, Sendable {
        case willClose = "WC", willSave = "WS", didSave = "DS", willPrint = "WP", didPrint = "DP"
        public var title: String {
            switch self {
            case .willClose: return "Document will close"
            case .willSave: return "Document will save"
            case .didSave: return "Document did save"
            case .willPrint: return "Document will print"
            case .didPrint: return "Document did print"
            }
        }
    }

    public var scripts: [Script] = []
    public var actions: [Event: String] = [:]
    /// Other actions found (not scripts) on document events, kept as they are.
    public var openActionIsScript = false
    public var openScript = ""

    public init() {}
    public var isEmpty: Bool { scripts.isEmpty && actions.isEmpty && openScript.isEmpty }

    static func code(_ file: PDFFile, _ action: PDFObject?) -> String? {
        guard let a = file.dict(action), a.name("S") == "JavaScript" else { return nil }
        let js = file.resolve(a["JS"])
        if let t = js.textValue { return t }
        if case .stream = js, let d = try? file.streamData(js) { return PDFText.decode(d) }
        return nil
    }

    public static func read(_ file: PDFFile) -> DocumentScripts {
        var s = DocumentScripts()
        let names = file.dict(file.catalog["Names"])
        for (n, v) in file.nameTreeEntries(file.dict(names?["JavaScript"])) {
            if let c = code(file, v) { s.scripts.append(Script(name: n, code: c)) }
        }
        let aa = file.dict(file.catalog["AA"]) ?? PDFDict()
        for e in Event.allCases { if let c = code(file, aa[e.rawValue]) { s.actions[e] = c } }
        if let c = code(file, file.catalog["OpenAction"]) { s.openActionIsScript = true; s.openScript = c }
        return s
    }

    /// The catalogue with these scripts; new objects go through `add`.
    public func apply(to catalog: PDFDict, file: PDFFile, add: (PDFObject) -> PDFRef) -> PDFDict {
        var c = catalog
        func action(_ js: String) -> PDFObject { .dict(PDFDict([("S", .name("JavaScript")), ("JS", .text(js))])) }
        var names = file.dict(catalog["Names"]) ?? PDFDict()
        if scripts.isEmpty { names["JavaScript"] = nil }
        else {
            let sorted = scripts.filter { !$0.name.isEmpty }.sorted { $0.name < $1.name }
            var arr: [PDFObject] = []
            for sc in sorted { arr += [.text(sc.name), .ref(add(action(sc.code)))] }
            names["JavaScript"] = .ref(add(.dict(PDFDict([("Names", .array(arr))]))))
        }
        c["Names"] = names.isEmpty ? nil : .dict(names)
        var aa = file.dict(catalog["AA"]) ?? PDFDict()
        for e in Event.allCases {
            if let js = actions[e], !js.isEmpty { aa[e.rawValue] = action(js) }
            else if Self.code(file, aa[e.rawValue]) != nil || actions[e] != nil { aa[e.rawValue] = nil }
        }
        c["AA"] = aa.isEmpty ? nil : .dict(aa)
        if openActionIsScript || !openScript.isEmpty {
            if openScript.isEmpty { if Self.code(file, catalog["OpenAction"]) != nil { c["OpenAction"] = nil } }
            else { c["OpenAction"] = action(openScript) }
        }
        return c
    }
}
