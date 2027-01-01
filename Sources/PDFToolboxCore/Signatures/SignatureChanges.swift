import Foundation

/// What changed in a document after a signature was applied (T-A6.65, T-A6.38): later revisions compared with the
/// signed one, each change sorted into a kind and judged against the certification level and the signature's field
/// locks. A signature stays mathematically intact through later incremental saves, so this is how a reader learns
/// whether what is shown now still matches what was signed.
public enum SignatureChanges {
    public enum Kind: String, CaseIterable, Sendable {
        case metadata, signatureFieldAdded, certification, formFieldAdded, fieldSigned, formFilled, fieldProperties, fieldRemoved
        case annotationAdded, annotationChanged, annotationRemoved, pageContent, pagesAdded, pagesRemoved
        case encryption, structure, attachments, extensions, xfa, ltv, documentTimestamp, signatureReplaced, other

        public var title: String {
            switch self {
            case .metadata: return L("Document information or metadata changed")
            case .signatureFieldAdded: return L("Signature field added")
            case .certification: return L("Certification applied")
            case .formFieldAdded: return L("Form field added")
            case .fieldSigned: return L("Signature field signed")
            case .formFilled: return L("Form field filled in")
            case .fieldProperties: return L("Form field properties changed")
            case .fieldRemoved: return L("Form field removed")
            case .annotationAdded: return L("Comment added")
            case .annotationChanged: return L("Comment changed")
            case .annotationRemoved: return L("Comment removed")
            case .pageContent: return L("Page content changed")
            case .pagesAdded: return L("Pages added")
            case .pagesRemoved: return L("Pages removed")
            case .encryption: return L("Security changed")
            case .structure: return L("Tags (structure) changed")
            case .attachments: return L("Attachments changed")
            case .extensions: return L("Extensions declared")
            case .xfa: return L("XFA form data changed")
            case .ltv: return L("Long-term validation data added")
            case .documentTimestamp: return L("Document timestamp added")
            case .signatureReplaced: return L("The signature itself was replaced")
            case .other: return L("Other changes")
            }
        }
    }

    /// How a change stands against what the signer allowed. Allowed: the certification level or the kind of change
    /// permits it. Noted: no certification forbids it, but it changes what is shown (an approval signature).
    /// Disallowed: the certification or a field lock forbids it. Tampering: a change that should never happen.
    public enum Verdict: Int, Comparable, Sendable {
        case allowed, noted, disallowed, tampering
        public static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }
        public var title: String {
            switch self {
            case .allowed: return L("allowed")
            case .noted: return L("allowed, but changes what is shown")
            case .disallowed: return L("not allowed")
            case .tampering: return L("tampering")
            }
        }
    }

    public struct Change: Equatable, Sendable {
        public var kind: Kind
        public var verdict: Verdict
        public var page: Int?
        public var detail: String
    }

    public struct Report: Sendable {
        public var changes: [Change] = []
        /// Why no verdict can be given, when the revisions can't be compared.
        public var unavailable: String?
        public var worst: Verdict? { changes.map(\.verdict).max() }
        public var isUnchanged: Bool { unavailable == nil && changes.isEmpty }
        /// Changes of each kind, for a summary line per kind.
        public var byKind: [(Kind, [Change])] {
            Kind.allCases.compactMap { k in let c = changes.filter { $0.kind == k }; return c.isEmpty ? nil : (k, c) }
        }
    }

    /// Compares the revision `info` signed with the document as it is now (`file`). `certification` is the document's
    /// certification level (1–3) if any signature certified it; `locked` are fields this signature locked (nil = all).
    public static func analyse(_ file: PDFFile, after info: SignatureInfo, certification: Int?, locked: Set<String>? = []) -> Report {
        var r = Report()
        guard info.isSigned, info.revisionEnd > 0 else { r.unavailable = L("The field isn’t signed."); return r }
        guard info.revisionEnd < file.bytes.count, !info.coversWholeFile else { return r }
        guard let old = try? PDFFile(data: Data(file.bytes.prefix(info.revisionEnd))) else {
            r.unavailable = L("The signed version can’t be read, so the changes can’t be analysed."); return r
        }
        let cert = certification
        func judge(_ k: Kind, field: String? = nil) -> Verdict {
            let fieldLocked = field.map { f in locked == nil || locked!.contains(f) } ?? false
            switch k {
            case .ltv, .documentTimestamp, .extensions: return .allowed
            case .encryption, .signatureReplaced: return .tampering
            case .pageContent, .pagesAdded, .pagesRemoved, .fieldRemoved: return .disallowed
            case .fieldSigned, .signatureFieldAdded:
                if fieldLocked { return .disallowed }
                return cert == 1 ? .disallowed : .allowed
            case .formFilled:
                if fieldLocked { return .disallowed }
                return cert == 1 ? .disallowed : .allowed
            case .annotationAdded, .annotationChanged, .annotationRemoved:
                guard let c = cert else { return .noted }
                return c == 3 ? .allowed : .disallowed
            case .certification: return .tampering                    // only the first signature can certify
            case .metadata, .formFieldAdded, .fieldProperties, .structure, .attachments, .xfa, .other:
                if fieldLocked { return .disallowed }
                return cert == nil ? .noted : .disallowed
            }
        }
        func add(_ k: Kind, page: Int? = nil, _ detail: String = "", field: String? = nil) {
            r.changes.append(Change(kind: k, verdict: judge(k, field: field), page: page, detail: detail))
        }

        // Security.
        if old.trailer["Encrypt"] != file.trailer["Encrypt"], (old.trailer["Encrypt"] == nil) != (file.trailer["Encrypt"] == nil) || resolved(old, old.trailer["Encrypt"]) != resolved(file, file.trailer["Encrypt"]) {
            add(.encryption)
        }

        // Pages and their content.
        let op = old.pages, np = file.pages
        if np.count > op.count { add(.pagesAdded, String(format: L("%d added"), np.count - op.count)) }
        if np.count < op.count { add(.pagesRemoved, String(format: L("%d removed"), op.count - np.count)) }
        for i in 0..<min(op.count, np.count) {
            let a = op[i].dict, b = np[i].dict
            if deep(old, a["Contents"]) != deep(file, b["Contents"]) || deep(old, a["Resources"]) != deep(file, b["Resources"])
                || a["MediaBox"] != b["MediaBox"] || a["CropBox"] != b["CropBox"] || a["Rotate"] != b["Rotate"] {
                add(.pageContent, page: i)
            }
            // Comments (not form widgets) by identity.
            func annots(_ f: PDFFile, _ d: PDFDict) -> [PDFRef: PDFObject] {
                var out: [PDFRef: PDFObject] = [:]
                for o in f.array(d["Annots"]) ?? [] {
                    guard let ref = o.refValue, let ad = f.dict(o), ad.name("Subtype") != "Widget" else { continue }
                    out[ref] = .dict(ad)
                }
                return out
            }
            let oa = annots(old, a), na = annots(file, b)
            for (ref, v) in na {
                guard let was = oa[ref] else { add(.annotationAdded, page: i, file.dict(v)?.name("Subtype") ?? ""); continue }
                if was != v { add(.annotationChanged, page: i, file.dict(v)?.name("Subtype") ?? "") }
            }
            for (ref, v) in oa where na[ref] == nil { add(.annotationRemoved, page: i, old.dict(v)?.name("Subtype") ?? "") }
        }

        // Form fields.
        let of = Dictionary(FormReader.read(old).fields.map { ($0.name, $0) }, uniquingKeysWith: { a, _ in a })
        let nf = Dictionary(FormReader.read(file).fields.map { ($0.name, $0) }, uniquingKeysWith: { a, _ in a })
        for (name, f) in nf.sorted(by: { $0.key < $1.key }) {
            let page = f.widgets.first?.page
            guard let was = of[name] else {
                if f.kind == .signature {
                    let sig = f.ref.flatMap { file.object($0).dictValue }.flatMap { file.dict($0["V"]) }
                    if sig?.name("Type") == "DocTimeStamp" { add(.documentTimestamp, page: page, name) }
                    else { add(.signatureFieldAdded, page: page, name, field: name) }
                } else { add(.formFieldAdded, page: page, name, field: name) }
                continue
            }
            if f.kind == .signature {
                let ov = was.ref.flatMap { old.object($0).dictValue }?["V"], nv = f.ref.flatMap { file.object($0).dictValue }?["V"]
                if ov == nil, nv != nil {
                    let sig = file.dict(nv)
                    if sig?.name("Type") == "DocTimeStamp" { add(.documentTimestamp, page: page, name) } else { add(.fieldSigned, page: page, name, field: name) }
                    if file.array(sig?["Reference"])?.contains(where: { file.dict($0)?.name("TransformMethod") == "DocMDP" }) == true { add(.certification, page: page, name) }
                } else if ov != nil, resolved(old, ov) != resolved(file, nv) {
                    add(name == info.fieldName ? .signatureReplaced : .other, page: page, name)
                }
            } else {
                if was.value != f.value { add(.formFilled, page: page, name, field: name) }
                if was.flags != f.flags || was.options.map(\.export) != f.options.map(\.export) || was.maxLength != f.maxLength
                    || was.widgets.map(\.rect) != f.widgets.map(\.rect) || was.actions.count != f.actions.count {
                    add(.fieldProperties, page: page, name, field: name)
                }
            }
        }
        for name in of.keys.sorted() where nf[name] == nil { add(.fieldRemoved, page: of[name]?.widgets.first?.page, name, field: name) }

        // Document-level parts.
        let oc = old.catalog, nc = file.catalog
        if resolved(old, oc["DSS"]) != resolved(file, nc["DSS"]) { add(.ltv) }
        if oc["Extensions"] != nc["Extensions"] { add(.extensions) }
        if deep(old, oc["Metadata"]) != deep(file, nc["Metadata"]) || deep(old, old.trailer["Info"]) != deep(file, file.trailer["Info"]) { add(.metadata) }
        if deep(old, oc["StructTreeRoot"], depth: 2) != deep(file, nc["StructTreeRoot"], depth: 2) { add(.structure) }
        let oe = old.dict(oc["Names"]).flatMap { old.dict($0["EmbeddedFiles"]) }, ne = file.dict(nc["Names"]).flatMap { file.dict($0["EmbeddedFiles"]) }
        if deep(old, oe.map { .dict($0) }) != deep(file, ne.map { .dict($0) }) { add(.attachments) }
        let ox = old.dict(oc["AcroForm"])?["XFA"], nx = file.dict(nc["AcroForm"])?["XFA"]
        if deep(old, ox) != deep(file, nx) { add(.xfa) }
        return r
    }

    /// One level resolved: refs replaced by what they point to (so rewritten-but-equal objects compare equal).
    static func resolved(_ f: PDFFile, _ o: PDFObject?) -> PDFObject? {
        guard let o else { return nil }
        return f.resolve(o)
    }
    /// Resolved to `depth` levels, through arrays and dictionaries.
    static func deep(_ f: PDFFile, _ o: PDFObject?, depth: Int = 4) -> PDFObject? {
        guard let o else { return nil }
        let v = f.resolve(o)
        guard depth > 0 else { return v }
        switch v {
        case .array(let a): return .array(a.map { deep(f, $0, depth: depth - 1) ?? .null })
        case .dict(let d):
            var out = PDFDict()
            for (k, x) in d.pairs where k != "Parent" && k != "P" { out[k] = deep(f, x, depth: depth - 1) }
            return .dict(out)
        case .stream(let d, let data):
            var out = PDFDict()
            for (k, x) in d.pairs where k != "Length" { out[k] = deep(f, x, depth: depth - 1) }
            return .stream(out, data)
        default: return v
        }
    }
}
