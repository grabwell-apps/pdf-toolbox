import Foundation
import CoreGraphics
import PDFKit

/// The standards a document can be checked against or converted to.
public enum PDFStandard: String, Codable, CaseIterable, Sendable {
    case pdfa1b, pdfa1a, pdfa2b, pdfa2u, pdfa2a, pdfa3b, pdfa3u, pdfa3a, pdfa4, pdfa4e, pdfa4f
    case pdfx1a, pdfx3, pdfx4
    case pdfua1

    public var title: String {
        switch self {
        case .pdfa1b: "PDF/A-1b"; case .pdfa1a: "PDF/A-1a"; case .pdfa2b: "PDF/A-2b"; case .pdfa2u: "PDF/A-2u"; case .pdfa2a: "PDF/A-2a"
        case .pdfa3b: "PDF/A-3b"; case .pdfa3u: "PDF/A-3u"; case .pdfa3a: "PDF/A-3a"; case .pdfa4: "PDF/A-4"; case .pdfa4e: "PDF/A-4e"; case .pdfa4f: "PDF/A-4f"
        case .pdfx1a: "PDF/X-1a"; case .pdfx3: "PDF/X-3"; case .pdfx4: "PDF/X-4"; case .pdfua1: "PDF/UA-1"
        }
    }
    /// One line on what the standard is for.
    public var purpose: String {
        switch self {
        case .pdfa1b, .pdfa2b, .pdfa3b, .pdfa4: L("Long-term archiving: looks the same in years to come.")
        case .pdfa2u, .pdfa3u: L("Archiving, and all text can be searched and copied.")
        case .pdfa1a, .pdfa2a, .pdfa3a: L("Archiving with structure: reflows and reads aloud (needs a tagged document).")
        case .pdfa4e: L("Archiving engineering documents (3D and rich media allowed).")
        case .pdfa4f: L("Archiving with any files attached.")
        case .pdfx1a: L("Printing: all colours CMYK or spot, no transparency.")
        case .pdfx3: L("Printing with colour profiles, no transparency.")
        case .pdfx4: L("Printing with colour profiles, transparency and layers.")
        case .pdfua1: L("Accessible to people using screen readers and other assistive technology.")
        }
    }
    public var isPDFA: Bool { rawValue.hasPrefix("pdfa") }
    public var isPDFX: Bool { rawValue.hasPrefix("pdfx") }
    public var part: Int? {
        guard isPDFA else { return nil }
        return Int(String(rawValue.dropFirst(4).prefix(1)))
    }
    /// "A", "B", "U", "E", "F", or nil for PDF/A-4.
    public var conformance: String? {
        guard isPDFA, rawValue.count > 5 else { return nil }
        return rawValue.suffix(1).uppercased()
    }
    public var pdfVersion: String {
        switch self {
        case .pdfa1a, .pdfa1b, .pdfx1a, .pdfx3: "1.4"
        case .pdfx4: "1.6"
        case .pdfa4, .pdfa4e, .pdfa4f: "2.0"
        default: "1.7"
        }
    }
    public var pdfxVersion: String? {
        switch self { case .pdfx1a: "PDF/X-1a:2003"; case .pdfx3: "PDF/X-3:2003"; case .pdfx4: "PDF/X-4"; default: nil }
    }
    public static func pdfa(part: Int, conformance: String?) -> PDFStandard? {
        PDFStandard(rawValue: "pdfa\(part)\((conformance ?? "").lowercased())")
    }
}

public struct StandardIssue: Equatable, Sendable {
    public enum Severity: String, Sendable { case error, warning, info }
    public var severity: Severity
    public var code: String
    public var message: String
    public var pages: [Int] = []
    public init(_ severity: Severity, _ code: String, _ message: String, pages: [Int] = []) { self.severity = severity; self.code = code; self.message = message; self.pages = pages }
}

/// What a file says it conforms to (its XMP metadata and PDF/X keys).
public struct StandardClaims: Equatable, Sendable {
    public var pdfa: String?    // "2B"
    public var pdfx: String?    // "PDF/X-4"
    public var pdfua: String?   // "1"
    public var isEmpty: Bool { pdfa == nil && pdfx == nil && pdfua == nil }
    public var standards: [PDFStandard] {
        var out: [PDFStandard] = []
        if let a = pdfa, let p = Int(String(a.prefix(1))), let s = PDFStandard.pdfa(part: p, conformance: a.count > 1 ? String(a.dropFirst()) : nil) { out.append(s) }
        if let x = pdfx { out.append(x.contains("1a") ? .pdfx1a : x.contains("X-3") ? .pdfx3 : .pdfx4) }
        if pdfua != nil { out.append(.pdfua1) }
        return out
    }
    public var summary: String {
        var parts: [String] = []
        if let a = pdfa { parts.append("PDF/A-\(a.prefix(1).lowercased())\(a.dropFirst().lowercased())") }
        if let x = pdfx { parts.append(x) }
        if let u = pdfua { parts.append("PDF/UA-\(u)") }
        return parts.joined(separator: ", ")
    }
    public static func read(_ f: PDFFile) -> StandardClaims {
        var c = StandardClaims()
        if let ref = f.catalog["Metadata"], let data = try? f.streamData(ref) {
            let v = XMP.read(String(decoding: data, as: UTF8.self))
            if let p = v.pdfaPart { c.pdfa = p + (v.pdfaConformance ?? "").uppercased() }
            c.pdfx = v.pdfx
            c.pdfua = v.pdfua
        }
        if c.pdfx == nil, let x = f.resolve(f.info?["GTS_PDFXVersion"]).textValue { c.pdfx = x }
        return c
    }
}

public struct StandardReport: Sendable {
    public var standard: PDFStandard
    public var claims: StandardClaims
    public var issues: [StandardIssue] = []
    /// What a conversion changed (empty for a check).
    public var fixes: [String] = []
    public var meets: Bool { !issues.contains { $0.severity == .error } }
    public var errors: [StandardIssue] { issues.filter { $0.severity == .error } }
    public var warnings: [StandardIssue] { issues.filter { $0.severity == .warning } }

    public var verdict: String { String(format: meets ? L("Meets %@") : L("Does not meet %@"), standard.title) }

    public static func pages(_ p: [Int]) -> String {
        guard !p.isEmpty else { return "" }
        let shown = p.prefix(12).map { String($0 + 1) }.joined(separator: ", ")
        return " (" + String(format: p.count == 1 ? L("page %@") : L("pages %@"), shown + (p.count > 12 ? "…" : "")) + ")"
    }

    public func text() -> String {
        var s = verdict + "\n"
        if !claims.isEmpty { s += String(format: L("The file claims: %@"), claims.summary) + "\n" } else { s += L("The file claims no standard.") + "\n" }
        if !fixes.isEmpty { s += "\n" + L("Fixes") + " (\(fixes.count))\n" + fixes.map { "  • " + $0 }.joined(separator: "\n") + "\n" }
        for (title, list) in [(L("Errors"), errors), (L("Warnings"), warnings), (L("Notes"), issues.filter { $0.severity == .info })] where !list.isEmpty {
            s += "\n\(title) (\(list.count))\n" + list.map { "  • " + $0.message + Self.pages($0.pages) }.joined(separator: "\n") + "\n"
        }
        return s
    }

    public func html() -> String {
        func esc(_ s: String) -> String { XMLText.esc(s) }
        var s = "<!DOCTYPE html><html><head><meta charset=\"utf-8\"><title>\(esc(verdict))</title><style>body{font-family:-apple-system,Helvetica,sans-serif;font-size:11pt}h1{font-size:16pt}.ok{color:#1a7f37}.bad{color:#cf222e}li.error{color:#cf222e}li.warning{color:#9a6700}</style></head><body>"
        s += "<h1 class=\"\(meets ? "ok" : "bad")\">\(esc(verdict))</h1><p>\(esc(claims.isEmpty ? L("The file claims no standard.") : String(format: L("The file claims: %@"), claims.summary)))</p>"
        if !fixes.isEmpty { s += "<h2>\(esc(L("Fixes")))</h2><ul>" + fixes.map { "<li>\(esc($0))</li>" }.joined() + "</ul>" }
        if !issues.isEmpty { s += "<h2>\(esc(L("Results")))</h2><ul>" + issues.map { "<li class=\"\($0.severity.rawValue)\">\(esc($0.message + Self.pages($0.pages)))</li>" }.joined() + "</ul>" }
        return s + "</body></html>"
    }

    public func xml() -> String {
        func esc(_ s: String) -> String { XMLText.esc(s) }
        var s = "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<report standard=\"\(standard.title)\" meets=\"\(meets)\" claims=\"\(esc(claims.summary))\">\n"
        for f in fixes { s += "  <fix>\(esc(f))</fix>\n" }
        for i in issues { s += "  <issue severity=\"\(i.severity.rawValue)\" code=\"\(i.code)\" pages=\"\(i.pages.map { String($0 + 1) }.joined(separator: " "))\">\(esc(i.message))</issue>\n" }
        return s + "</report>\n"
    }
}

/// Checking a document against a standard (T-A9.87, T-A9.159–T-A9.163): what keeps it from meeting it, page by page.
public enum StandardsCheck {
    /// The standard the file claims, else PDF/A-2b.
    public static func automatic(_ f: PDFFile) -> PDFStandard { StandardClaims.read(f).standards.first ?? .pdfa2b }

    struct Usage { var pages: [PageUsage]; func on(_ p: (PageUsage) -> Bool) -> [Int] { pages.indices.filter { p(pages[$0]) } } }

    static let forbiddenActionsA1: Set<String> = ["Launch", "Sound", "Movie", "ResetForm", "ImportData", "JavaScript", "Hide", "SetOCGState", "Rendition", "Trans", "GoTo3DView"]
    static let forbiddenActions: Set<String> = ["Launch", "Sound", "Movie", "ResetForm", "ImportData", "JavaScript", "Hide", "Rendition", "Trans", "GoTo3DView", "SetOCGState"]
    static let allowedNamed: Set<String> = ["NextPage", "PrevPage", "FirstPage", "LastPage"]

    public static func check(_ f: PDFFile, against s: PDFStandard, progress: ((Int, Int) -> Bool)? = nil) -> StandardReport {
        var r = StandardReport(standard: s, claims: StandardClaims.read(f))
        if f.needsPassword { r.issues.append(.init(.error, "encrypted", L("The document is protected with a password; open it with its password to check it."))); return r }
        var pages: [PageUsage] = []
        for i in 0..<f.pageCount {
            if let progress, !progress(i, f.pageCount) { break }
            pages.append(ContentWalk.usage(f, page: i))
        }
        let u = Usage(pages: pages)
        func add(_ sev: StandardIssue.Severity, _ code: String, _ msg: String, _ p: [Int] = []) { r.issues.append(.init(sev, code, msg, pages: p)) }
        let cat = f.catalog
        let a1 = s.part == 1

        if s.isPDFA || s.isPDFX {
            if f.security != nil { add(.error, "encrypted", L("The document is encrypted; the standard doesn't allow encryption.")) }
            if f.trailerID.isEmpty { add(.error, "id", L("The file has no document ID.")) }
        }
        // Metadata and claims.
        let xmp = cat["Metadata"].flatMap { try? f.streamData($0) }.map { String(decoding: $0, as: UTF8.self) }
        if s.isPDFA {
            if xmp == nil { add(.error, "xmp", L("The document has no XMP metadata.")) }
            else if r.claims.pdfa != "\(s.part!)\(s.conformance ?? "")" { add(.error, "claim", String(format: L("The metadata doesn't identify the document as %@."), s.title)) }
            for m in DocumentMetadata.mismatches(f) { add(.error, "infoxmp", String(format: L("Document information and XMP metadata differ: %@."), m)) }
            if s.part == 4, f.version != "2.0" { add(.error, "version", L("PDF/A-4 files must be PDF 2.0.")) }
        }
        // Output intent and colour.
        let intents = (f.array(cat["OutputIntents"]) ?? []).compactMap { f.dict($0) }
        func intent(_ sub: String) -> PDFDict? { intents.first { $0.name("S") == sub } }
        func comps(_ i: PDFDict?) -> Int? {
            guard let ref = i?["DestOutputProfile"] else { return nil }
            if case .stream(let d, _) = f.resolve(ref) { return d.int("N") }
            return nil
        }
        if s.isPDFA {
            let n = comps(intent("GTS_PDFA1"))
            if intent("GTS_PDFA1") == nil, !u.on({ $0.deviceRGB || $0.deviceCMYK || $0.deviceGray }).isEmpty {
                add(.error, "intent", L("Device colours are used but there is no PDF/A output intent."), u.on { $0.deviceRGB || $0.deviceCMYK || $0.deviceGray })
            }
            if n == 3 { let p = u.on { $0.deviceCMYK && !$0.defaultSpaces.contains("DefaultCMYK") }; if !p.isEmpty { add(.error, "cmyk", L("CMYK colours are used with an RGB output intent."), p) } }
            if n == 4 { let p = u.on { $0.deviceRGB && !$0.defaultSpaces.contains("DefaultRGB") }; if !p.isEmpty { add(.error, "rgb", L("RGB colours are used with a CMYK output intent."), p) } }
            if intents.filter({ $0.name("S") == "GTS_PDFA1" }).count > 1 { add(.error, "intents", L("There is more than one PDF/A output intent.")) }
        }
        if s.isPDFX {
            let x = intent("GTS_PDFX")
            if x == nil { add(.error, "intent", L("There is no PDF/X output intent (the printing condition).")) }
            let n = comps(x)
            if s == .pdfx1a {
                let p = u.on { $0.deviceRGB || $0.iccRGB || $0.lab }
                if !p.isEmpty { add(.error, "rgb", L("RGB or Lab colours are used; PDF/X-1a allows only CMYK, grey and spot colours."), p) }
            } else if n == 4 {
                let p = u.on { $0.deviceRGB && !$0.defaultSpaces.contains("DefaultRGB") }
                if !p.isEmpty { add(.error, "rgb", L("Device RGB colours are used with a CMYK printing condition."), p) }
            }
            let noBox = (0..<f.pageCount).filter { f.box("TrimBox", page: $0) == nil && f.box("ArtBox", page: $0) == nil }
            if !noBox.isEmpty { add(.error, "trim", L("Pages have no trim box."), noBox) }
            let trapped = f.resolve(f.info?["Trapped"]).nameValue
            if trapped != "True" && trapped != "False" { add(.error, "trapped", L("The document doesn't say whether it is trapped (True or False).")) }
            if let v = s.pdfxVersion {
                if s == .pdfx4 { if r.claims.pdfx != v { add(.error, "claim", String(format: L("The metadata doesn't identify the document as %@."), v)) } }
                else if f.resolve(f.info?["GTS_PDFXVersion"]).textValue != v { add(.error, "claim", String(format: L("The document information doesn't identify the document as %@."), v)) }
            }
            if f.version > s.pdfVersion { add(.error, "version", String(format: L("The file is PDF %@; %@ allows up to PDF %@."), f.version, s.title, s.pdfVersion)) }
        }
        // Transparency.
        if a1 || s == .pdfx1a || s == .pdfx3 {
            let p = u.on { $0.transparency || $0.transparencyGroups }
            if !p.isEmpty { add(.error, "transparency", String(format: L("Transparency is used; %@ doesn't allow it."), s.title), p) }
        }
        // Fonts.
        let unembedded = u.on { !$0.unembeddedFonts.isEmpty }
        if !unembedded.isEmpty {
            let names = Set(pages.flatMap(\.unembeddedFonts)).sorted().prefix(8).joined(separator: ", ")
            add(.error, "fonts", String(format: L("Fonts are not embedded: %@."), names), unembedded)
        }
        if ["U", "A"].contains(s.conformance ?? "") || s == .pdfua1 || (s.part == 4) {
            let p = u.on { !$0.fontsWithoutUnicode.isEmpty }
            if !p.isEmpty { add(s.part == 4 ? .warning : .error, "unicode", String(format: L("Text in these fonts can't be mapped to Unicode: %@."), Set(pages.flatMap(\.fontsWithoutUnicode)).sorted().prefix(8).joined(separator: ", ")), p) }
        }
        if a1 { let p = u.on { $0.lzwStreams > 0 }; if !p.isEmpty { add(.error, "lzw", L("Pictures use LZW compression, which PDF/A-1 doesn't allow."), p) } }

        // Objects: actions, scripts, external data, picture keys, transfer functions.
        if s.isPDFA || s.isPDFX {
            var js = 0, actions = Set<String>(), external = 0, alternates = 0, interpolate = 0, transfer = 0, postscript = 0
            for num in f.objectNumbers {
                let o = f.object(PDFRef(num))
                var d: PDFDict
                switch o { case .dict(let x): d = x; case .stream(let x, _): d = x; default: continue }
                if let st = d.name("S"), d["Type"] == nil || d.name("Type") == "Action" {
                    if st == "JavaScript" { js += 1 }
                    else if (a1 ? forbiddenActionsA1 : forbiddenActions).contains(st) { actions.insert(st) }
                    else if st == "Named", let n = d.name("N"), !allowedNamed.contains(n) { actions.insert("Named " + n) }
                }
                if case .stream = o, d["F"] != nil { external += 1 }
                if d.name("Subtype") == "Image" {
                    if d["Alternates"] != nil || d["OPI"] != nil { alternates += 1 }
                    if d["Interpolate"]?.boolValue == true { interpolate += 1 }
                }
                if d.name("Subtype") == "PS" || (d.name("Subtype") == "Form" && d.name("Subtype2") == "PS") { postscript += 1 }
                if d.name("Type") == "ExtGState", let tr = d["TR"] ?? d["TR2"], f.resolve(tr).nameValue != "Default" { transfer += 1 }
            }
            if js > 0 || f.dict(cat["Names"])?["JavaScript"] != nil { add(.error, "javascript", L("The document contains JavaScript.")) }
            if !actions.isEmpty { add(.error, "actions", String(format: L("The document has actions the standard doesn't allow: %@."), actions.sorted().joined(separator: ", "))) }
            if cat["AA"] != nil { add(.error, "aa", L("The document runs actions when it opens, closes, saves or prints.")) }
            if external > 0 { add(.error, "external", L("Content is kept in files outside the PDF.")) }
            if alternates > 0 { add(.error, "alternates", L("Pictures have alternate versions or OPI links.")) }
            if interpolate > 0, s.isPDFA { add(.error, "interpolate", L("Pictures ask to be smoothed (Interpolate), which PDF/A doesn't allow.")) }
            if postscript > 0 { add(.error, "postscript", L("The document contains PostScript.")) }
            if transfer > 0 { add(.error, "transfer", L("Transfer functions are used.")) }
        }
        // Annotations and forms.
        if s.isPDFA || s.isPDFX || s == .pdfua1 {
            var noAppearance: [Int] = [], noPrint: [Int] = [], forbidden: [Int: Set<String>] = [:], noTabs: [Int] = []
            let banned: Set<String> = a1 ? ["Sound", "Movie", "FileAttachment", "3D", "RichMedia", "Screen"] : (s.part == 4 && s == .pdfa4e) ? ["Sound", "Movie"] : ["Sound", "Movie", "3D", "RichMedia", "Screen"]
            for i in 0..<f.pageCount {
                let annots = f.array(f.pages[i].dict["Annots"]) ?? []
                if s == .pdfua1, !annots.isEmpty, f.pages[i].dict.name("Tabs") != "S" { noTabs.append(i) }
                guard s.isPDFA || s.isPDFX else { continue }
                for a in annots {
                    guard let d = f.dict(a), let sub = d.name("Subtype") else { continue }
                    if banned.contains(sub) { forbidden[i, default: []].insert(sub); continue }
                    if sub == "Popup" { continue }
                    let flags = d.int("F") ?? 0
                    if s.isPDFA, flags & 4 == 0 || flags & (1 | 2 | 32) != 0 { noPrint.append(i) }
                    let rect = f.array(d["Rect"])?.compactMap(\.numberValue) ?? []
                    let empty = rect.count == 4 && (abs(rect[2] - rect[0]) < 0.01 || abs(rect[3] - rect[1]) < 0.01)
                    if sub != "Link", !empty, f.dict(d["AP"])?["N"] == nil { noAppearance.append(i) }
                }
            }
            if !forbidden.isEmpty { add(.error, "annotkinds", String(format: L("Comments of kinds the standard doesn't allow: %@."), Set(forbidden.values.flatMap { $0 }).sorted().joined(separator: ", ")), forbidden.keys.sorted()) }
            if !noAppearance.isEmpty { add(.error, "appearance", L("Comments or fields have no appearance of their own."), Array(Set(noAppearance)).sorted()) }
            if !noPrint.isEmpty { add(.error, "printflag", L("Comments are hidden or set not to print."), Array(Set(noPrint)).sorted()) }
            if !noTabs.isEmpty { add(.error, "tabs", L("Pages with comments or fields don't move between them in structure order."), noTabs) }
            if let af = f.dict(cat["AcroForm"]) {
                if af["NeedAppearances"]?.boolValue == true || f.resolve(af["NeedAppearances"]).boolValue == true, s.isPDFA { add(.error, "needappearances", L("The form asks the reader to draw its fields (NeedAppearances).")) }
                if af["XFA"] != nil, s.isPDFA || s.isPDFX { add(.error, "xfa", L("The document contains an XFA form.")) }
            }
        }
        // Embedded files and layers.
        if s.isPDFA {
            let files = f.nameTreeEntries(f.dict(f.dict(cat["Names"])?["EmbeddedFiles"]))
            if !files.isEmpty {
                switch s.part {
                case 1: add(.error, "attachments", L("Attached files aren't allowed in PDF/A-1."))
                case 2: add(.warning, "attachments", L("Attached files must themselves be PDF/A files in PDF/A-2; check them, or use PDF/A-3."))
                case 3, 4:
                    let missing = files.filter { f.dict($0.1)?["AFRelationship"] == nil }.count
                    if missing > 0 || (s.part == 3 && cat["AF"] == nil) { add(.error, "af", L("Attached files aren't linked to the document with a relationship (Source, Data…).")) }
                default: break
                }
            }
            if let ocp = f.dict(cat["OCProperties"]) {
                if a1 { add(.error, "layers", L("Layers aren't allowed in PDF/A-1.")) }
                else {
                    let configs = [f.dict(ocp["D"])].compactMap { $0 } + (f.array(ocp["Configs"]) ?? []).compactMap { f.dict($0) }
                    if configs.contains(where: { $0["AS"] != nil }) { add(.error, "layersas", L("Layer settings switch layers automatically (AS), which PDF/A doesn't allow.")) }
                    if configs.contains(where: { $0["Name"] == nil }) { add(.error, "layersname", L("A layer configuration has no name.")) }
                }
            }
        }
        // Tagging and accessibility.
        if s == .pdfua1 || s.conformance == "A" {
            let marked = f.dict(cat["MarkInfo"])?["Marked"]?.boolValue == true || f.resolve(f.dict(cat["MarkInfo"])?["Marked"]).boolValue == true
            if !marked || cat["StructTreeRoot"] == nil { add(.error, "tagged", L("The document isn't tagged (no structure for reading order).")) }
            if s == .pdfua1 {
                if f.resolve(cat["Lang"]).textValue?.isEmpty != false { add(.error, "lang", L("The document's language isn't set.")) }
                let title = f.resolve(f.info?["Title"]).textValue ?? (xmp.map { XMP.read($0).title ?? "" } ?? "")
                if title.isEmpty { add(.error, "title", L("The document has no title.")) }
                if f.dict(cat["ViewerPreferences"])?["DisplayDocTitle"]?.boolValue != true { add(.error, "displaytitle", L("The window doesn't show the document's title (Display Document Title is off).")) }
                if r.claims.pdfua == nil { add(.warning, "uaclaim", L("The metadata doesn't claim PDF/UA-1.")) }
                if f.dict(cat["MarkInfo"])?["Suspects"]?.boolValue == true { add(.error, "suspects", L("The tags are marked as unreliable (Suspects).")) }
                let missingAlt = figuresWithoutAlt(f)
                if missingAlt > 0 { add(.error, "alt", String(format: L("%d figures have no alternate text."), missingAlt)) }
            }
        }
        return r
    }

    static func figuresWithoutAlt(_ f: PDFFile) -> Int {
        guard let root = f.dict(f.catalog["StructTreeRoot"]) else { return 0 }
        let roleMap = f.dict(root["RoleMap"])
        var count = 0, visited = 0
        func walk(_ o: PDFObject?, depth: Int) {
            guard depth < 64, visited < 200_000 else { return }
            visited += 1
            if let a = f.array(o) { for k in a { walk(k, depth: depth + 1) }; return }
            guard let d = f.dict(o), d["Type"] == nil || d.name("Type") == "StructElem" else { return }
            var role = d.name("S") ?? ""
            if let mapped = roleMap?.name(role) { role = mapped }
            if role == "Figure", d["Alt"] == nil, d["ActualText"] == nil { count += 1 }
            walk(d["K"], depth: depth + 1)
        }
        walk(root["K"], depth: 0)
        return count
    }

    // MARK: Print checks (preflight profile "Print production")

    public struct PrintOptions: Codable, Equatable, Sendable {
        public var minimumPPI: Double = 150
        public var hairline: Double = 0.25
        public var flagRGB = true
        public var flagSpot = true
        public var flagTransparency = true
        public init() {}
    }

    public static func printCheck(_ f: PDFFile, options o: PrintOptions = PrintOptions()) -> [StandardIssue] {
        var out: [StandardIssue] = []
        guard !f.needsPassword else { return [.init(.error, "encrypted", L("The document is protected with a password; open it with its password to check it."))] }
        let pages = (0..<f.pageCount).map { ContentWalk.usage(f, page: $0, hairline: o.hairline) }
        func on(_ p: (PageUsage) -> Bool) -> [Int] { pages.indices.filter { p(pages[$0]) } }
        let fonts = on { !$0.unembeddedFonts.isEmpty }
        if !fonts.isEmpty { out.append(.init(.error, "fonts", L("Fonts are not embedded."), pages: fonts)) }
        let low = on { $0.imagePPI.contains { $0 < o.minimumPPI } }
        if !low.isEmpty { out.append(.init(.warning, "lowres", String(format: L("Pictures have less than %.0f ppi."), o.minimumPPI), pages: low)) }
        let hair = on { $0.hairlines > 0 }
        if !hair.isEmpty { out.append(.init(.warning, "hairlines", String(format: L("Lines are thinner than %.2f pt."), o.hairline), pages: hair)) }
        if o.flagRGB { let p = on { $0.deviceRGB || $0.iccRGB }; if !p.isEmpty { out.append(.init(.warning, "rgb", L("RGB colours are used."), pages: p)) } }
        if o.flagSpot {
            let p = on { !$0.spotColours.isEmpty }
            if !p.isEmpty { out.append(.init(.info, "spot", String(format: L("Spot colours: %@."), Set(pages.flatMap(\.spotColours)).sorted().joined(separator: ", ")), pages: p)) }
        }
        if o.flagTransparency { let p = on { $0.transparency || $0.transparencyGroups }; if !p.isEmpty { out.append(.init(.info, "transparency", L("Transparency is used."), pages: p)) } }
        let noTrim = (0..<f.pageCount).filter { f.box("TrimBox", page: $0) == nil }
        if !noTrim.isEmpty { out.append(.init(.info, "trim", L("Pages have no trim box."), pages: noTrim)) }
        return out
    }
}
