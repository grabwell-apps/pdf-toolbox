import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

/// Converts a document to PDF/A, PDF/X or PDF/UA (T-A9.120–T-A9.131): removes what the standard forbids, adds what
/// it requires (output intent, XMP claim, trim boxes…), turns pages it can't fix otherwise into pictures when allowed,
/// and checks the result again. Also removes claims (T-A9.132) and sets the PDF version.
public enum StandardsConvert {
    public struct Options: Codable, Equatable, Sendable {
        /// nil = automatic: the part and level that fit the document (see `automaticTarget`).
        public var standard: PDFStandard?
        /// Pages with transparency the standard forbids, or fonts that aren't embedded, become pictures.
        public var rasteriseWhenNeeded = true
        /// Fonts that aren't embedded get an installed font of the same name or widths first (T-A9.135).
        public var embedFonts = true
        public var rasterDPI: Double = 300
        /// PDF/X: comments and form fields are drawn into the pages (printers ignore them otherwise).
        public var flattenForPrint = true
        /// Used when the document has no title and the standard asks for one (PDF/X, PDF/UA).
        public var title = ""
        /// PDF/UA: the document language when it has none (e.g. "en-GB").
        public var language = ""
        public init(standard: PDFStandard? = nil) { self.standard = standard }
    }

    public struct Result {
        public var data: Data
        public var standard: PDFStandard
        /// The check of the written file, with the list of what was changed in `fixes`.
        public var report: StandardReport
        /// Pages that were turned into pictures.
        public var rasterised: [Int]
    }

    public enum Failure: Error, Equatable, CustomStringConvertible {
        case needsPassword
        case needsOwnerPassword
        case dynamicXFA
        public var description: String {
            switch self {
            case .needsPassword: L("Open the document with its password first.")
            case .needsOwnerPassword: L("The document's protection can only be removed with its owner password; standards don't allow protected files.")
            case .dynamicXFA: L("The document is a dynamic XFA form, which can't be converted. Print it to PDF first.")
            }
        }
    }

    static let srgbPath = "/System/Library/ColorSync/Profiles/sRGB Profile.icc"
    static let cmykPath = "/System/Library/ColorSync/Profiles/Generic CMYK Profile.icc"

    // MARK: Automatic target

    /// The standard Auto picks: the claimed PDF/A part (or PDF/A-2b), raised for what an older part forbids
    /// (transparency or layers for part 1, non-PDF/A attachments for parts 1 and 2), and lowered from level A or U
    /// when the document isn't tagged or its text can't be mapped to Unicode.
    public static func automaticTarget(_ f: PDFFile) -> PDFStandard {
        let claimed = StandardClaims.read(f).standards.first { $0.isPDFA }
        var part = claimed?.part ?? 2
        var level = claimed?.conformance ?? (part == 4 ? nil : "B")
        let usage = (0..<f.pageCount).map { ContentWalk.usage(f, page: $0) }
        if part == 1, usage.contains(where: { $0.transparency || $0.transparencyGroups }) || f.catalog["OCProperties"] != nil { part = 2 }
        let files = attachments(f)
        if !files.isEmpty, part < 3, part == 1 || files.contains(where: { !$0.isPDFA }) { part = 3 }
        if level == "A", !isTagged(f) { level = "B" }
        if level == "U", usage.contains(where: { !$0.fontsWithoutUnicode.isEmpty }) { level = "B" }
        if part == 4, level == "B" || level == "U" || level == "A" { level = nil }
        return PDFStandard.pdfa(part: part, conformance: level) ?? .pdfa2b
    }

    static func isTagged(_ f: PDFFile) -> Bool {
        let mi = f.dict(f.catalog["MarkInfo"])
        return (mi?["Marked"].map { f.resolve($0).boolValue == true } ?? false) && f.catalog["StructTreeRoot"] != nil
    }

    struct Attached {
        var name: String, data: Data, mime: String?, description: String?, modified: Date?, relationship: String?
        var isPDFA: Bool
    }

    static func attachments(_ f: PDFFile) -> [Attached] {
        let entries = f.nameTreeEntries(f.dict(f.dict(f.catalog["Names"])?["EmbeddedFiles"]))
        return entries.compactMap { name, v in
            guard let fs = f.dict(v), let ef = f.dict(fs["EF"]), let s = ef["UF"] ?? ef["F"], let data = try? f.streamData(s) else { return nil }
            var mime: String?, mod: Date?
            if case .stream(let sd, _) = f.resolve(s) {
                mime = sd.name("Subtype")
                mod = f.dict(sd["Params"]).flatMap { f.resolve($0["ModDate"]).textValue }.flatMap(PDFDate.parse)
            }
            let shown = f.resolve(fs["UF"]).textValue ?? f.resolve(fs["F"]).textValue ?? name
            let pdfa = data.starts(with: Data("%PDF".utf8)) && ((try? PDFFile(data: data)).map { StandardClaims.read($0).pdfa != nil } ?? false)
            return Attached(name: shown, data: data, mime: mime, description: f.resolve(fs["Desc"]).textValue, modified: mod,
                            relationship: f.resolve(fs["AFRelationship"]).nameValue, isPDFA: pdfa)
        }
    }

    // MARK: Conversion

    public static func convert(_ input: Data, password: String? = nil, options o: Options = Options(), producer: String,
                               progress: ((Int, Int) -> Bool)? = nil) throws -> Result {
        var f = try PDFFile(data: input)
        if let pw = password, let sec = f.security, !sec.isAuthenticated { _ = sec.authenticate(pw) }
        return try convert(f: &f, data: input, options: o, producer: producer, progress: progress)
    }

    public static func convert(_ file: PDFFile, data: Data, options o: Options = Options(), producer: String,
                               progress: ((Int, Int) -> Bool)? = nil) throws -> Result {
        var f = file
        return try convert(f: &f, data: data, options: o, producer: producer, progress: progress)
    }

    static func convert(f: inout PDFFile, data input: Data, options o: Options, producer: String, progress: ((Int, Int) -> Bool)?) throws -> Result {
        if f.needsPassword { throw Failure.needsPassword }
        if let sec = f.security, !sec.isOwner, !sec.permissions.isAll { throw Failure.needsOwnerPassword }
        if let af = f.dict(f.catalog["AcroForm"]), af["XFA"] != nil, (f.array(af["Fields"]) ?? []).isEmpty { throw Failure.dynamicXFA }
        let target = o.standard ?? automaticTarget(f)
        var fixes: [String] = []
        var data = input
        func reopen(_ d: Data) throws { data = d; f = try PDFFile(data: d) }

        // 1. Pre-passes that rewrite the file.
        if f.security != nil {
            // Written once without protection so later passes work on plain objects.
            let c = PDFComposer.wholeDocument(f, producer: producer, keepProtection: false)
            try reopen(try c.write())
            fixes.append(L("Removed the password protection."))
        }
        if target.isPDFX, o.flattenForPrint {
            if let d = try FormWriter.flatten(f, producer: producer) { try reopen(d); fixes.append(L("Drew form fields into the pages.")) }
            if let d = try AnnotationWriter.flatten(f, nonPrinting: .delete, producer: producer) { try reopen(d); fixes.append(L("Drew comments into the pages.")) }
        } else if let missing = widgetsWithoutAppearance(f), !missing.isEmpty {
            let d = try FormWriter.apply(FormWriter.Changes(values: missing), to: f, producer: producer)
            try reopen(d)
            fixes.append(String(format: L("Drew the appearance of %d form fields."), missing.count))
        }
        if o.embedFonts, !FontEmbedding.uses(f).isEmpty {
            let r = try FontEmbedding.embed(f, producer: producer)
            if !r.embedded.isEmpty {
                try reopen(r.data)
                let list = r.embedded.sorted { $0.key < $1.key }.map { String(format: L("%@ as %@"), $0.key, $0.value) }.joined(separator: ", ")
                fixes.append(String(format: L("Embedded fonts: %@."), list))
            }
            for (name, why) in r.failed.sorted(by: { $0.key < $1.key }) { fixes.append(String(format: L("Couldn't embed %@: %@"), name, why)) }
        }
        var usage = (0..<f.pageCount).map { ContentWalk.usage(f, page: $0) }
        let rgbUsed = usage.contains { $0.deviceRGB || ($0.iccRGB && target == .pdfx1a) || ($0.lab && target == .pdfx1a) }
        if target.isPDFX, rgbUsed {
            let r = try ColourConversion.convert(f, to: .cmyk, producer: producer)
            try reopen(r.data)
            usage = (0..<f.pageCount).map { ContentWalk.usage(f, page: $0) }
            fixes.append(L("Converted RGB colours to CMYK for printing."))
        }

        // 2. What the main pass changes.
        let a1 = target.part == 1
        let noTransparency = a1 || target == .pdfx1a || target == .pdfx3
        var rasterPages: [Int] = []
        if o.rasteriseWhenNeeded {
            rasterPages = usage.indices.filter { i in
                !usage[i].unembeddedFonts.isEmpty || (noTransparency && (usage[i].transparency || usage[i].transparencyGroups))
            }
        }
        let c = PDFComposer.wholeDocument(f, producer: producer, keepProtection: false)
        let now = Date()
        c.modDate = now

        // Output intent.
        let deviceRGB = usage.contains { $0.deviceRGB }, deviceCMYK = usage.contains { $0.deviceCMYK }
        let useCMYKIntent = target.isPDFX || (deviceCMYK && !deviceRGB)
        guard let srgb = FileManager.default.contents(atPath: srgbPath), let cmyk = FileManager.default.contents(atPath: cmykPath) else {
            throw PageToolError.invalid(L("The system colour profiles couldn't be read."))
        }
        let srgbRef = c.add(.stream(PDFDict([("N", .int(3)), ("Filter", .name("FlateDecode"))]), PDFFilters.deflate(srgb)))
        let cmykRef = c.add(.stream(PDFDict([("N", .int(4)), ("Filter", .name("FlateDecode"))]), PDFFilters.deflate(cmyk)))
        if target.isPDFA || target.isPDFX {
            let profile = useCMYKIntent ? cmykRef : srgbRef
            let condition = useCMYKIntent ? "Generic CMYK Profile" : "sRGB IEC61966-2.1"
            let intent = PDFDict([("Type", .name("OutputIntent")), ("S", .name(target.isPDFX ? "GTS_PDFX" : "GTS_PDFA1")),
                                  ("OutputConditionIdentifier", .text(useCMYKIntent ? "Custom" : condition)),
                                  ("OutputCondition", .text(condition)), ("Info", .text(condition)), ("DestOutputProfile", .ref(profile))])
            c.catalogExtras["OutputIntents"] = .array([.ref(c.add(.dict(intent)))])
            fixes.append(String(format: L("Set the output intent to %@."), condition))
        }
        // Device colours the intent doesn't cover get a default colour space in every resource dictionary.
        var defaults = PDFDict()
        if target.isPDFA, useCMYKIntent, deviceRGB { defaults["DefaultRGB"] = .array([.name("ICCBased"), .ref(srgbRef)]) }
        if target.isPDFA, !useCMYKIntent, deviceCMYK { defaults["DefaultCMYK"] = .array([.name("ICCBased"), .ref(cmykRef)]) }
        if (target == .pdfx3 || target == .pdfx4), deviceRGB { defaults["DefaultRGB"] = .array([.name("ICCBased"), .ref(srgbRef)]) }
        if !defaults.pairs.isEmpty { fixes.append(L("Gave device colours a colour profile.")) }

        // Catalogue, names, pages.
        let cat = f.catalog
        c.dropCatalogKeys.insert("AA")
        c.dropNameTrees.insert("JavaScript")
        c.dropPageKeys.insert("AA")
        if noTransparency { c.dropPageKeys.insert("Group") }
        if let oa = f.dict(cat["OpenAction"]), let s = oa.name("S"), s == "JavaScript" || forbidden(target).contains(s) { c.dropCatalogKeys.insert("OpenAction") }
        c.dropAcroFormKeys = ["NeedAppearances", "XFA"]
        if cat["AA"] != nil || f.dict(cat["Names"])?["JavaScript"] != nil { fixes.append(L("Removed scripts and automatic actions.")) }
        if f.dict(cat["AcroForm"])?["XFA"] != nil { fixes.append(L("Removed the XFA form (the ordinary form is kept).")) }

        // Layers.
        if let ocp = f.dict(cat["OCProperties"]) {
            if a1 {
                c.dropCatalogKeys.insert("OCProperties")
                fixes.append(L("Removed the layer list (PDF/A-1 doesn't allow layers; all layers stay visible)."))
            } else if target.isPDFA || target == .pdfx4 {
                var newOCP = ocp
                func fixConfig(_ o: PDFObject?, _ fallback: String) -> PDFObject? {
                    guard var d = f.dict(o) else { return nil }
                    d["AS"] = nil
                    if d["Name"] == nil { d["Name"] = .text(fallback) }
                    return .dict(d)
                }
                newOCP["D"] = fixConfig(ocp["D"], L("Default"))
                if let cfgs = f.array(ocp["Configs"]) {
                    newOCP["Configs"] = .array(cfgs.enumerated().compactMap { fixConfig($1, String(format: L("Configuration %d"), $0 + 1)) })
                }
                c.catalogExtras["OCProperties"] = .dict(newOCP)
            }
        }

        // Attachments.
        let files = attachments(f)
        if !files.isEmpty, target.isPDFA {
            c.attachmentSources = []
            c.dropCatalogKeys.insert("AF")
            var kept: [Attached] = []
            switch target.part {
            case 1: break
            case 2: kept = files.filter(\.isPDFA)
            default: kept = files
            }
            let relationship = (target.part ?? 0) >= 3
            c.newAttachments = kept.map {
                PDFComposer.NewAttachment(name: $0.name, data: $0.data, mimeType: $0.mime ?? mimeType(for: $0.name), description: $0.description,
                                          modified: $0.modified ?? now, relationship: relationship ? ($0.relationship ?? "Unspecified") : nil)
            }
            if kept.count < files.count { fixes.append(String(format: L("Removed %d attached files the standard doesn't allow."), files.count - kept.count)) }
            if relationship { fixes.append(L("Linked attached files to the document.")) }
        }

        // Annotations the standard forbids.
        let banned: Set<String> = a1 ? ["Sound", "Movie", "FileAttachment", "3D", "RichMedia", "Screen"]
            : target == .pdfa4e ? ["Sound", "Movie"] : (target.isPDFA || target.isPDFX) ? ["Sound", "Movie", "3D", "RichMedia", "Screen"] : []
        var droppedAnnots = 0
        for i in 0..<f.pageCount {
            for a in f.array(f.pages[i].dict["Annots"]) ?? [] { if let s = f.dict(a)?.name("Subtype"), banned.contains(s) { droppedAnnots += 1 } }
            c.pages[i].dropAnnotationSubtypes = banned
            if target == .pdfua1, !(f.array(f.pages[i].dict["Annots"]) ?? []).isEmpty { c.pages[i].extraKeys["Tabs"] = .name("S") }
            if target.isPDFX, f.box("TrimBox", page: i) == nil, f.box("ArtBox", page: i) == nil {
                c.pages[i].boxes["TrimBox"] = f.cropBox(i)
            }
            if !defaults.pairs.isEmpty {
                var extra = PDFDict(); extra["ColorSpace"] = .dict(defaults)
                c.pages[i].extraResources = extra
            }
        }
        if droppedAnnots > 0 { fixes.append(String(format: L("Removed %d comments of kinds the standard doesn't allow."), droppedAnnots)) }
        if target.isPDFX, (0..<f.pageCount).contains(where: { f.box("TrimBox", page: $0) == nil && f.box("ArtBox", page: $0) == nil }) {
            fixes.append(L("Set the trim box to the visible page area."))
        }

        // Pages turned into pictures.
        if !rasterPages.isEmpty, let doc = CGPDFDocument(CGDataProvider(data: data as CFData)!) {
            for i in rasterPages {
                if let progress, !progress(i, f.pageCount) { break }
                guard let page = doc.page(at: i + 1) else { continue }
                let box = f.cropBox(i)
                guard let img = rasterImage(page, box: box, dpi: o.rasterDPI, cmyk: target == .pdfx1a, srgb: srgbRef) else { continue }
                let ref = c.add(img)
                let w = box[2] - box[0], h = box[3] - box[1]
                c.pages[i].replacementContent = Data("q \(fmt(w)) 0 0 \(fmt(h)) \(fmt(box[0])) \(fmt(box[1])) cm /GwPage Do Q".utf8)
                var drop: [String: Set<String>] = [:]
                if let res = f.dict(f.pages[i].dict["Resources"]) {
                    for k in ["Font", "XObject", "ExtGState", "Shading", "Pattern", "ColorSpace", "Properties"] {
                        if let sub = f.dict(res[k]) { drop[k] = Set(sub.pairs.map(\.0)) }
                    }
                }
                c.pages[i].dropResourceNames = drop
                var extra = c.pages[i].extraResources ?? PDFDict()
                extra["XObject"] = .dict(PDFDict([("GwPage", .ref(ref))]))
                c.pages[i].extraResources = extra
                if !keepsStructure(target) { c.pages[i].extraKeys["StructParents"] = .null }
            }
            fixes.append(String(format: L("Turned %d pages into pictures (%@)."), rasterPages.count, StandardReport.pages(rasterPages)))
        }

        // Objects: actions, pictures, external data, transfer functions, annotation flags and appearances.
        var counts = [String: Int]()
        let forbiddenActions = forbidden(target)
        let pdfa = target.isPDFA
        c.objectTransform = { file, num, obj in
            var d: PDFDict, payload: Data?
            switch obj {
            case .dict(let x): d = x; payload = nil
            case .stream(let x, let raw): d = x; payload = raw
            default: return obj
            }
            var changed = false
            // Actions.
            if let s = d.name("S"), d["Type"] == nil || d.name("Type") == "Action" {
                if s == "JavaScript" || forbiddenActions.contains(s) || (s == "Named" && !StandardsCheck.allowedNamed.contains(d.name("N") ?? "")) {
                    counts["actions", default: 0] += 1
                    return .null   // a reference to nothing counts as no action
                }
            }
            if d["AA"] != nil { d["AA"] = nil; changed = true }
            // Annotations.
            if d["Subtype"] != nil, d["Rect"] != nil, d.name("Type") == nil || d.name("Type") == "Annot" {
                let sub = d.name("Subtype") ?? ""
                if let a = file.dict(d["A"]), let s = a.name("S"), s == "JavaScript" || forbiddenActions.contains(s) { d["A"] = nil; changed = true; counts["actions", default: 0] += 1 }
                if pdfa, sub != "Popup" {
                    var flags = d.int("F") ?? 0
                    let fixed = (flags | 4) & ~(1 | 2 | 32)
                    if fixed != flags { flags = fixed; d["F"] = .int(flags); changed = true; counts["flags", default: 0] += 1 }
                }
                let rect = (file.array(d["Rect"]) ?? []).compactMap { file.resolve($0).numberValue }
                if sub != "Link", sub != "Popup", rect.count == 4, file.dict(d["AP"])?["N"] == nil {
                    let w = abs(rect[2] - rect[0]), h = abs(rect[3] - rect[1])
                    if w > 0.01, h > 0.01 {
                        let content = sub == "Text" ? noteIcon(w: w, h: h) : Data()
                        let form = PDFDict([("Type", .name("XObject")), ("Subtype", .name("Form")), ("BBox", .rect([0, 0, w, h])), ("Resources", .dict(PDFDict()))])
                        d["AP"] = .dict(PDFDict([("N", .ref(c.add(.stream(form, content))))]))
                        changed = true; counts["appearances", default: 0] += 1
                    }
                }
                if (target.part ?? 0) >= 3, sub == "FileAttachment", let fs = d["FS"], d["AF"] == nil { d["AF"] = .array([fs]); changed = true }
            }
            // File specifications in PDF/A-3 and 4 need a relationship.
            if (target.part ?? 0) >= 3, d["EF"] != nil, d["AFRelationship"] == nil { d["AFRelationship"] = .name("Unspecified"); changed = true }
            // Transfer functions.
            if d.name("Type") == "ExtGState" || (d["TR"] != nil && d["Type"] == nil) {
                if d["TR"] != nil { d["TR"] = nil; changed = true; counts["transfer", default: 0] += 1 }
                if let tr2 = d["TR2"], file.resolve(tr2).nameValue != "Default" { d["TR2"] = nil; changed = true; counts["transfer", default: 0] += 1 }
                if noTransparency, d["SMask"] != nil || d["CA"] != nil || d["ca"] != nil || d["BM"] != nil {
                    // Only reached on pages that weren't turned into pictures (rasterising off): leave as is.
                }
            }
            // Pictures and other streams.
            if var raw = payload {
                if d["F"] != nil || d["FFilter"] != nil || d["FDecodeParms"] != nil {
                    d["F"] = nil; d["FFilter"] = nil; d["FDecodeParms"] = nil; changed = true; counts["external", default: 0] += 1
                }
                let filters = filterNames(file.resolve(d["Filter"]))
                if filters.contains("LZWDecode"), filters.allSatisfy({ ["LZWDecode", "FlateDecode", "ASCIIHexDecode", "ASCII85Decode", "RunLengthDecode"].contains($0) }),
                   let plain = try? file.streamData(ref: PDFRef(num)) {
                    raw = PDFFilters.deflate(plain); d["Filter"] = .name("FlateDecode"); d["DecodeParms"] = nil; d["Length"] = nil
                    changed = true; counts["lzw", default: 0] += 1
                }
                if d.name("Subtype") == "Image" {
                    if pdfa, d["Interpolate"] != nil { d["Interpolate"] = nil; changed = true; counts["interpolate", default: 0] += 1 }
                    if d["Alternates"] != nil || d["OPI"] != nil { d["Alternates"] = nil; d["OPI"] = nil; changed = true; counts["alternates", default: 0] += 1 }
                    if (a1 || target == .pdfx1a || target == .pdfx3), filters == ["JPXDecode"], let img = reencodeJPX(raw, cmyk: target == .pdfx1a) {
                        var nd = d
                        for k in ["Filter", "DecodeParms", "SMaskInData", "Decode", "Length"] { nd[k] = nil }
                        nd["ColorSpace"] = img.0; nd["BitsPerComponent"] = .int(8); nd["Filter"] = .name("FlateDecode")
                        counts["jpx", default: 0] += 1
                        return .stream(nd, img.1)
                    }
                }
                if d.name("Subtype") == "PS" {
                    counts["postscript", default: 0] += 1
                    return .stream(PDFDict([("Type", .name("XObject")), ("Subtype", .name("Form")), ("BBox", .rect([0, 0, 0, 0]))]), Data())
                }
                if d.name("Subtype") == "Form" {
                    if d["Subtype2"] != nil || d["PS"] != nil { d["Subtype2"] = nil; d["PS"] = nil; changed = true; counts["postscript", default: 0] += 1 }
                    if d["Ref"] != nil { d["Ref"] = nil; changed = true }
                    if noTransparency, let g = file.dict(d["Group"]), g.name("S") == "Transparency" { d["Group"] = nil; changed = true }
                    if !defaults.pairs.isEmpty, let res = file.dict(d["Resources"]), d["Resources"]?.refValue == nil {
                        d["Resources"] = .dict(withDefaults(res, defaults, file)); changed = true
                    }
                }
                if !defaults.pairs.isEmpty, d.int("PatternType") == 1, let res = file.dict(d["Resources"]), d["Resources"]?.refValue == nil {
                    d["Resources"] = .dict(withDefaults(res, defaults, file)); changed = true
                }
                return changed ? .stream(d, raw) : obj
            }
            // Resource dictionaries kept as their own objects.
            if !defaults.pairs.isEmpty, d["Type"] == nil, ["Font", "XObject", "ExtGState", "ColorSpace", "Pattern", "Shading", "ProcSet"].contains(where: { d[$0] != nil }) {
                d = withDefaults(d, defaults, file); changed = true
            }
            return changed ? .dict(d) : obj
        }

        // Metadata: information dictionary and XMP with the claim.
        var m = DocumentMetadata.read(f)
        m.producer = producer
        m.modified = now
        if m.created == nil { m.created = now }
        if m.title.isEmpty, !o.title.isEmpty, target.isPDFX || target == .pdfua1 || target.conformance == "A" { m.title = o.title }
        if target.isPDFX, m.trapped != .yes { m.trapped = .no }
        if target == .pdfua1 { m.claimsPDFUA = true }
        let packet = XMP.setClaims(m.xmpPacket(), standard: target, uaClaim: m.claimsPDFUA)
        var md = PDFDict([("Type", .name("Metadata")), ("Subtype", .name("XML"))])
        md["Length"] = .int(packet.utf8.count)
        c.catalogExtras["Metadata"] = .ref(c.add(.stream(md, Data(packet.utf8))))
        c.keepPrimaryInfo = false
        if target.part == 4 {
            c.producer = ""   // PDF/A-4: only the modification date may stay in the information dictionary.
            c.info = [:]
        } else {
            c.info = Dictionary(m.infoDictionary().pairs, uniquingKeysWith: { a, _ in a })
            if let v = target.pdfxVersion { c.info["GTS_PDFXVersion"] = .text(v) }
            if target == .pdfx1a { c.info["GTS_PDFXConformance"] = .text("PDF/X-1a:2003") }
        }
        fixes.append(String(format: L("Marked the document as %@ in its metadata."), target.title))

        // PDF/UA: show the title, set the language.
        if target == .pdfua1 {
            var vp = f.dict(cat["ViewerPreferences"]) ?? PDFDict()
            vp["DisplayDocTitle"] = .bool(true)
            c.catalogExtras["ViewerPreferences"] = .dict(vp)
            if f.resolve(cat["Lang"]).textValue?.isEmpty != false, !o.language.isEmpty { c.catalogExtras["Lang"] = .text(o.language) }
        }

        // Version.
        switch target {
        case .pdfa1a, .pdfa1b, .pdfx1a, .pdfx3: c.versionOverride = "1.4"
        case .pdfa4, .pdfa4e, .pdfa4f: c.versionOverride = "2.0"
        case .pdfx4: if f.version > "1.6" { c.versionOverride = "1.6" }
        default: if f.version > "1.7" { c.versionOverride = "1.7" }
        }

        let out = try c.write()
        if let n = counts["actions"], n > 0 { fixes.append(String(format: L("Removed %d actions the standard doesn't allow."), n)) }
        if let n = counts["flags"], n > 0 { fixes.append(String(format: L("Set %d comments to print and show."), n)) }
        if let n = counts["appearances"], n > 0 { fixes.append(String(format: L("Gave %d comments an appearance of their own."), n)) }
        if let n = counts["lzw"], n > 0 { fixes.append(String(format: L("Recompressed %d LZW streams."), n)) }
        if let n = counts["jpx"], n > 0 { fixes.append(String(format: L("Re-encoded %d JPEG 2000 pictures."), n)) }
        if let n = counts["interpolate"], n > 0 { fixes.append(String(format: L("Turned off smoothing on %d pictures."), n)) }
        if let n = counts["alternates"], n > 0 { fixes.append(String(format: L("Removed alternate versions from %d pictures."), n)) }
        if let n = counts["transfer"], n > 0 { fixes.append(String(format: L("Removed %d transfer functions."), n)) }
        if let n = counts["external"], n > 0 { fixes.append(String(format: L("Removed %d links to outside files."), n)) }
        if let n = counts["postscript"], n > 0 { fixes.append(String(format: L("Removed PostScript from %d objects."), n)) }

        let written = try PDFFile(data: out)
        var report = StandardsCheck.check(written, against: target)
        report.fixes = fixes
        return Result(data: out, standard: target, report: report, rasterised: rasterPages)
    }

    static func forbidden(_ s: PDFStandard) -> Set<String> {
        s.part == 1 ? StandardsCheck.forbiddenActionsA1 : (s.isPDFA || s.isPDFX) ? StandardsCheck.forbiddenActions : ["JavaScript"]
    }

    static func keepsStructure(_ s: PDFStandard) -> Bool { s.conformance == "A" || s == .pdfua1 }

    static func filterNames(_ o: PDFObject) -> [String] {
        if let n = o.nameValue { return [n] }
        return (o.arrayValue ?? []).compactMap(\.nameValue)
    }

    static func withDefaults(_ res: PDFDict, _ defaults: PDFDict, _ f: PDFFile) -> PDFDict {
        var r = res
        var cs = f.dict(res["ColorSpace"]) ?? PDFDict()
        for (k, v) in defaults.pairs where cs[k] == nil { cs[k] = v }
        r["ColorSpace"] = .dict(cs)
        return r
    }

    /// Fields whose widgets have no appearance, with their current values (to draw them).
    static func widgetsWithoutAppearance(_ f: PDFFile) -> [String: FieldValue]? {
        guard f.catalog["AcroForm"] != nil else { return nil }
        let form = FormReader.read(f)
        var out: [String: FieldValue] = [:]
        for field in form.fields {
            let missing = field.widgets.contains { w in
                guard let r = w.ref, let d = f.dict(.ref(r)) else { return false }
                return f.dict(d["AP"])?["N"] == nil
            }
            if missing { out[field.name] = field.value }
        }
        return out
    }

    static func mimeType(for name: String) -> String {
        UTType(filenameExtension: (name as NSString).pathExtension)?.preferredMIMEType ?? "application/octet-stream"
    }

    static func fmt(_ v: Double) -> String { String(format: "%.4f", v) }

    /// A small note symbol for sticky notes without an appearance.
    static func noteIcon(w: Double, h: Double) -> Data {
        let s = min(w, h)
        return Data("q 1 0.9 0.4 rg 0.4 0.35 0.1 RG 0.5 w 0.5 0.5 \(fmt(s - 1)) \(fmt(s - 1)) re B 0.4 0.35 0.1 RG \(fmt(s * 0.2)) \(fmt(s * 0.65)) m \(fmt(s * 0.8)) \(fmt(s * 0.65)) l \(fmt(s * 0.2)) \(fmt(s * 0.45)) m \(fmt(s * 0.8)) \(fmt(s * 0.45)) l \(fmt(s * 0.2)) \(fmt(s * 0.25)) m \(fmt(s * 0.6)) \(fmt(s * 0.25)) l S Q".utf8)
    }

    /// The page drawn as a picture (content only: comments and fields stay live on top).
    static func rasterImage(_ page: CGPDFPage, box: [Double], dpi: Double, cmyk: Bool, srgb: PDFRef) -> PDFObject? {
        let wPt = box[2] - box[0], hPt = box[3] - box[1]
        var scale = dpi / 72
        if max(wPt, hPt) * scale > Double(ImageExport.maxSide) { scale = Double(ImageExport.maxSide) / max(wPt, hPt) }
        let w = max(1, Int((wPt * scale).rounded())), h = max(1, Int((hPt * scale).rounded()))
        let space = cmyk ? CGColorSpaceCreateDeviceCMYK() : (CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB())
        let info = cmyk ? CGImageAlphaInfo.none.rawValue : CGImageAlphaInfo.noneSkipLast.rawValue
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: space, bitmapInfo: info) else { return nil }
        if cmyk { ctx.setFillColor(CGColor(genericCMYKCyan: 0, magenta: 0, yellow: 0, black: 0, alpha: 1)) } else { ctx.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)) }
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        ctx.interpolationQuality = .high
        ctx.scaleBy(x: CGFloat(w) / wPt, y: CGFloat(h) / hPt)
        ctx.translateBy(x: -box[0], y: -box[1])
        ctx.drawPDFPage(page)
        var d = PDFDict([("Type", .name("XObject")), ("Subtype", .name("Image")), ("Width", .int(w)), ("Height", .int(h)), ("BitsPerComponent", .int(8))])
        if cmyk {
            guard let base = ctx.data else { return nil }
            let bpr = ctx.bytesPerRow
            var px = Data(capacity: w * h * 4)
            for y in 0..<h { px.append(Data(bytes: base + y * bpr, count: w * 4)) }
            d["ColorSpace"] = .name("DeviceCMYK"); d["Filter"] = .name("FlateDecode")
            return .stream(d, PDFFilters.deflate(px))
        }
        guard let img = ctx.makeImage() else { return nil }
        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(out, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, img, [kCGImageDestinationLossyCompressionQuality: 0.92] as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { return nil }
        d["ColorSpace"] = .array([.name("ICCBased"), .ref(srgb)]); d["Filter"] = .name("DCTDecode")
        return .stream(d, out as Data)
    }

    /// A JPEG 2000 picture as plain 8-bit pixels (JPEG 2000 came with PDF 1.5): colour space and Flate data.
    static func reencodeJPX(_ raw: Data, cmyk: Bool) -> (PDFObject, Data)? {
        guard let src = CGImageSourceCreateWithData(raw as CFData, nil), let img = CGImageSourceCreateImageAtIndex(src, 0, nil) else { return nil }
        let w = img.width, h = img.height
        let grey = img.colorSpace?.model == .monochrome
        let comps = grey ? 1 : 3
        let space = grey ? CGColorSpaceCreateDeviceGray() : CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                  bitmapInfo: grey ? CGImageAlphaInfo.none.rawValue : CGImageAlphaInfo.noneSkipLast.rawValue), let _ = ctx.data else { return nil }
        ctx.setFillColor(CGColor(gray: 1, alpha: 1)); ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
        let base = ctx.data!.assumingMemoryBound(to: UInt8.self), bpr = ctx.bytesPerRow
        var px = [UInt8](); px.reserveCapacity(w * h * (cmyk && !grey ? 4 : comps))
        for y in 0..<h {
            let row = base + y * bpr
            for x in 0..<w {
                if grey { px.append(row[x]); continue }
                let r = row[x * 4], g = row[x * 4 + 1], b = row[x * 4 + 2]
                if cmyk {
                    for v in ColourMath.cmyk(r: Double(r) / 255, g: Double(g) / 255, b: Double(b) / 255) { px.append(UInt8(max(0, min(255, (v * 255).rounded())))) }
                } else { px.append(r); px.append(g); px.append(b) }
            }
        }
        let cs: PDFObject = grey ? .name("DeviceGray") : cmyk ? .name("DeviceCMYK") : .name("DeviceRGB")
        return (cs, PDFFilters.deflate(Data(px)))
    }

    // MARK: Claims and version

    /// Removes PDF/A, PDF/X and PDF/UA claims from the metadata (T-A9.132); the content stays as it is.
    public static func removeClaims(_ f: PDFFile, producer: String) throws -> Data {
        try PageJob.check(f, name: "", modify: true)
        let c = PDFComposer.wholeDocument(f, producer: producer)
        var m = DocumentMetadata.read(f)
        m.claimsPDFUA = false
        m.producer = producer
        let packet = XMP.setClaims(m.xmpPacket(), standard: nil, uaClaim: false)
        var md = PDFDict([("Type", .name("Metadata")), ("Subtype", .name("XML"))])
        md["Length"] = .int(packet.utf8.count)
        c.catalogExtras["Metadata"] = .ref(c.add(.stream(md, Data(packet.utf8))))
        var info = f.info ?? PDFDict()
        info["GTS_PDFXVersion"] = nil; info["GTS_PDFXConformance"] = nil
        c.keepPrimaryInfo = false
        c.info = Dictionary(info.pairs.map { ($0.0, f.resolve($0.1)) }, uniquingKeysWith: { a, _ in a })
        return try c.write()
    }

    /// The versions the PDF version option offers.
    public static let versions = ["1.3", "1.4", "1.5", "1.6", "1.7", "2.0"]

    /// Writes the file with another version number in its header; returns the data and warnings for features the
    /// chosen version doesn't have (they stay; most viewers show them anyway).
    public static func setVersion(_ f: PDFFile, to version: String, producer: String) throws -> (data: Data, warnings: [String]) {
        try PageJob.check(f, name: "", modify: true)
        let c = PDFComposer.wholeDocument(f, producer: producer)
        c.versionOverride = version
        var warnings: [String] = []
        let usage = (0..<f.pageCount).map { ContentWalk.usage(f, page: $0) }
        if version < "1.4", usage.contains(where: { $0.transparency || $0.transparencyGroups }) { warnings.append(L("The document uses transparency, which came with PDF 1.4.")) }
        var jpx = false, aes = false
        for num in f.objectNumbers { if case .stream(let d, _) = f.object(PDFRef(num)), filterNames(f.resolve(d["Filter"])).contains("JPXDecode") { jpx = true; break } }
        if let sec = f.security { aes = sec.v >= 4 }
        if version < "1.5", jpx { warnings.append(L("The document has JPEG 2000 pictures, which came with PDF 1.5.")) }
        if version < "1.5", f.catalog["OCProperties"] != nil { warnings.append(L("The document has layers, which came with PDF 1.5.")) }
        if version < "1.6", aes { warnings.append(L("The protection uses AES, which came with PDF 1.6; older readers can't open it.")) }
        return (try c.write(), warnings)
    }
}

extension XMP {
    static let pdfaExtensionNS = "http://www.aiim.org/pdfa/ns/extension/"
    static let pdfaSchemaNS = "http://www.aiim.org/pdfa/ns/schema#"
    static let pdfaPropertyNS = "http://www.aiim.org/pdfa/ns/property#"
    static let xmpMMNS = "http://ns.adobe.com/xap/1.0/mm/"

    /// The packet with its PDF/A and PDF/X claims replaced by `standard`'s (nil removes them), plus what the claims
    /// need: the PDF/A extension schema for properties PDF/A doesn't know, and document ids for PDF/X-4.
    static func setClaims(_ packet: String, standard s: PDFStandard?, uaClaim: Bool) -> String {
        guard let doc = try? XMLDocument(xmlString: packet, options: [.nodePreserveWhitespace]), let root = doc.rootElement() else { return packet }
        var rdf: XMLElement?
        var hasDocumentID = false
        let removed: [(String, String?)] = [(ns["pdfaid"]!, nil), (ns["pdfxid"]!, nil), (pdfaExtensionNS, nil),
                                            (ns["pdfx"]!, "GTS_PDFXVersion"), (ns["pdfx"]!, "GTS_PDFXConformance")]
        func walk(_ e: XMLElement) {
            if e.uri == ns["rdf"], e.localName == "RDF" { rdf = e }
            if e.uri == ns["rdf"], e.localName == "Description" {
                for a in e.attributes ?? [] {
                    let uri = a.uri ?? e.resolveNamespace(forName: a.name ?? "")?.stringValue
                    if removed.contains(where: { $0.0 == uri && ($0.1 == nil || $0.1 == a.localName) }) { e.removeAttribute(forName: a.name ?? "") }
                    if uri == xmpMMNS, a.localName == "DocumentID" { hasDocumentID = true }
                }
                for c in e.children?.compactMap({ $0 as? XMLElement }) ?? [] {
                    if removed.contains(where: { $0.0 == c.uri && ($0.1 == nil || $0.1 == c.localName) }) { c.detach() }
                    if c.uri == xmpMMNS, c.localName == "DocumentID" { hasDocumentID = true }
                }
            }
            for c in e.children?.compactMap({ $0 as? XMLElement }) ?? [] { walk(c) }
        }
        walk(root)
        guard let rdf else { return packet }
        var props: [String] = [], extra: [(prefix: String, uri: String, name: String, type: String, schema: String)] = []
        if let s {
            if s.isPDFA, let part = s.part {
                props.append("<pdfaid:part>\(part)</pdfaid:part>")
                if let c = s.conformance { props.append("<pdfaid:conformance>\(c)</pdfaid:conformance>") }
                if part == 4 { props.append("<pdfaid:rev>2020</pdfaid:rev>") }
            }
            if s == .pdfx4 {
                props.append("<pdfxid:GTS_PDFXVersion>PDF/X-4</pdfxid:GTS_PDFXVersion>")
            } else if let v = s.pdfxVersion {
                props.append("<pdfx:GTS_PDFXVersion>\(v)</pdfx:GTS_PDFXVersion>")
                if s == .pdfx1a { props.append("<pdfx:GTS_PDFXConformance>\(v)</pdfx:GTS_PDFXConformance>") }
            }
            if s.isPDFX, !hasDocumentID {
                let id = "uuid:" + UUID().uuidString.lowercased()
                props.append("<xmpMM:DocumentID>\(id)</xmpMM:DocumentID><xmpMM:InstanceID>uuid:\(UUID().uuidString.lowercased())</xmpMM:InstanceID>")
                props.append("<xmpMM:VersionID>1</xmpMM:VersionID><xmpMM:RenditionClass>default</xmpMM:RenditionClass>")
            }
            // PDF/A-1 to 3 only accept properties of schemas they know or that the file describes.
            if s.isPDFA, (s.part ?? 4) < 4 {
                if uaClaim { extra.append(("pdfuaid", ns["pdfuaid"]!, "part", "Integer", "PDF/UA identification schema")) }
            }
        }
        var desc = "<rdf:Description rdf:about=\"\" xmlns:rdf=\"\(ns["rdf"]!)\" xmlns:pdfaid=\"\(ns["pdfaid"]!)\" xmlns:pdfxid=\"\(ns["pdfxid"]!)\" xmlns:pdfx=\"\(ns["pdfx"]!)\" xmlns:xmpMM=\"\(xmpMMNS)\""
        desc += " xmlns:pdfaExtension=\"\(pdfaExtensionNS)\" xmlns:pdfaSchema=\"\(pdfaSchemaNS)\" xmlns:pdfaProperty=\"\(pdfaPropertyNS)\">"
        desc += props.joined()
        if !extra.isEmpty {
            desc += "<pdfaExtension:schemas><rdf:Bag>"
            for e in extra {
                desc += "<rdf:li rdf:parseType=\"Resource\"><pdfaSchema:schema>\(esc(e.schema))</pdfaSchema:schema><pdfaSchema:namespaceURI>\(e.uri)</pdfaSchema:namespaceURI>"
                desc += "<pdfaSchema:prefix>\(e.prefix)</pdfaSchema:prefix><pdfaSchema:property><rdf:Seq><rdf:li rdf:parseType=\"Resource\">"
                desc += "<pdfaProperty:name>\(e.name)</pdfaProperty:name><pdfaProperty:valueType>\(e.type)</pdfaProperty:valueType>"
                desc += "<pdfaProperty:category>internal</pdfaProperty:category><pdfaProperty:description>\(esc(e.schema))</pdfaProperty:description>"
                desc += "</rdf:li></rdf:Seq></pdfaSchema:property></rdf:li>"
            }
            desc += "</rdf:Bag></pdfaExtension:schemas>"
        }
        desc += "</rdf:Description>"
        if !props.isEmpty || !extra.isEmpty, let el = try? XMLElement(xmlString: desc) { rdf.addChild(el) }
        let body = root.xmlString(options: [.nodePreserveWhitespace])
        return "<?xpacket begin=\"\u{FEFF}\" id=\"W5M0MpCehiHzreSzNTczkc9d\"?>\n" + body + "\n" + String(repeating: " ", count: 2000) + "\n<?xpacket end=\"w\"?>"
    }
}
