import Foundation

/// Builds a new PDF from pages of one or more source files, plus pages it makes itself.
///
/// Objects are copied with new numbers. A reference to a page that isn't in the output becomes null, so leaving a
/// page out never drags it back in through a link, an annotation or the structure tree. The page tree, outline,
/// page labels, named destinations and form fields are rebuilt for the output. With `encryption` set to an unlocked
/// source's security handler, the output keeps that source's protection (same passwords and permissions).
public final class PDFComposer {
    public struct Generated {
        public var mediaBox: [Double]
        public var content: Data
        /// May refer to objects made with `add(_:)` (negative numbers).
        public var resources: PDFDict
        public var annots: [PDFObject]
        public init(mediaBox: [Double], content: Data, resources: PDFDict = PDFDict(), annots: [PDFObject] = []) {
            self.mediaBox = mediaBox; self.content = content; self.resources = resources; self.annots = annots
        }
    }

    public struct Page {
        public var file: PDFFile?
        public var index: Int
        /// Absolute rotation for the output (nil = keep the source's).
        public var rotate: Int?
        /// Box overrides: MediaBox, CropBox, BleedBox, TrimBox, ArtBox. An empty array removes the box.
        public var boxes: [String: [Double]] = [:]
        /// Content drawn under and over the page (content-stream syntax), and a wrapper around it (e.g. a flip).
        public var underlay: Data?
        public var overlay: Data?
        public var wrapPrefix: Data?
        public var wrapSuffix: Data?
        /// Merged into the page's resources (XObject, Font, ExtGState… sub-dictionaries).
        public var extraResources: PDFDict?
        public var generated: Generated?
        /// Drop the page's annotations (e.g. comments "don't copy").
        public var dropAnnotations = false
        /// When set, only annotations of these subtypes are kept (e.g. links and form fields without comments).
        public var keepOnlyAnnotations: Set<String>?
        /// Annotations of these subtypes are left out (e.g. other apps' watermark annotations being removed).
        public var dropAnnotationSubtypes: Set<String> = []
        /// These annotations (object numbers in the source) are left out; a form field whose boxes are all left out
        /// goes too, value and all (redaction).
        public var dropAnnotationRefs: Set<Int> = []
        /// Names taken out of the page's resources, by category ("XObject": names of removed marks' drawings).
        public var dropResourceNames: [String: Set<String>] = [:]
        /// Link areas added to the page ([x0 y0 x1 y1] in the page's coordinates) that go to an output page.
        public var links: [(rect: [Double], page: Int)] = []
        /// Annotations added to the page (may refer to the page's file's objects and to objects made with `add(_:)`).
        public var extraAnnots: [PDFObject] = []
        /// When the content is moved, scaled or flipped by a wrapper, the same matrix moves the copied annotations.
        public var annotTransform: [Double]?
        /// New decoded content for a source page, used instead of its own (resources are kept).
        public var replacementContent: Data?
        /// Page dictionary entries to set (.null removes one), e.g. Tabs.
        public var extraKeys: [String: PDFObject] = [:]

        public init(file: PDFFile, index: Int) { self.file = file; self.index = index }
        public init(generated: Generated) { self.file = nil; self.index = 0; self.generated = generated }
    }

    public var pages: [Page] = []
    /// Outline entries; `.page` targets are output page numbers.
    public var outline: [PDFOutlineItem] = []
    public var labels: [PDFPageLabelRange] = []
    /// Named destinations of the output (name, output page, view).
    public var namedDestinations: [(name: String, page: Int, view: [PDFObject])] = []
    /// Catalogue-level settings (viewer preferences, layers, metadata, language…) come from here.
    public var primary: PDFFile?
    /// Files whose embedded files are carried over (in order; later names that clash get a number).
    public var attachmentSources: [PDFFile] = []
    /// A file embedded in the output document (an attachment).
    public struct NewAttachment {
        public var name: String
        public var data: Data
        public var mimeType: String?
        public var description: String?
        public var modified: Date?
        /// PDF/A-3 relationship to the document (Source, Data, Alternative, Supplement, Unspecified); files with one
        /// are also listed in the catalogue's associated files.
        public var relationship: String?
        public init(name: String, data: Data, mimeType: String? = nil, description: String? = nil, modified: Date? = nil, relationship: String? = nil) {
            self.name = name; self.data = data; self.mimeType = mimeType; self.description = description; self.modified = modified; self.relationship = relationship
        }
    }
    public var newAttachments: [NewAttachment] = []
    /// Attached files of the sources left out, and new descriptions for kept ones (by name).
    public var dropAttachmentNames: Set<String> = []
    public var attachmentDescriptions: [String: String] = [:]
    /// Catalogue entries set by the job (output intents, metadata, version); may refer to objects from `add(_:)`.
    /// They replace what the primary file had for the same keys.
    public var catalogExtras: [String: PDFObject] = [:]
    /// The PDF version written in the header (nil = the newest of the sources).
    public var versionOverride: String?
    /// The modification date written (nil = now); standards need it to match the XMP metadata.
    public var modDate: Date?
    /// Form-wide entries left out of the rebuilt form (XFA, NeedAppearances for PDF/A).
    public var dropAcroFormKeys: Set<String> = []
    /// Keep the tagged structure (only when the page set is the primary's own pages in their order).
    public var keepStructure = false
    /// Remove signature values (merging or changing pages breaks signatures).
    public var removeSignatures = false
    /// Leave form fields (and their widgets) out.
    public var dropFormFields = false
    /// Fields of later files with the same name, type and value as an earlier one become one field (they then
    /// share their value); other clashing names are renamed (T-A5.57).
    public var mergeSameNamedFields = false
    public var info: [String: PDFObject] = [:]
    public var producer = ""
    /// Keep the protection of this (unlocked) source.
    public var encryption: PDFSecurity?
    public var encryptionID: Data?
    /// Rewrites each copied object before it is written (source file, source object number, object). Used by the
    /// optimiser to re-encode images and streams and strip keys; return the object unchanged to keep it.
    public var objectTransform: ((PDFFile, Int, PDFObject) -> PDFObject)?
    /// Catalogue entries, name trees and page entries to leave out (the optimiser's clean-up options).
    public var dropCatalogKeys: Set<String> = []
    public var dropNameTrees: Set<String> = []
    public var dropPageKeys: Set<String> = []
    /// Copy the primary file's document information (title, author…); off leaves only what `info` sets.
    public var keepPrimaryInfo = true
    /// Pack small objects into compressed object streams (smaller files; ignored for encrypted output).
    public var useObjectStreams = false
    /// Optional-content groups added by this job (placeholders from `add`), merged into the catalogue's
    /// OCProperties: shown on screen and/or when printing (page marks, T-A10.51).
    public var addedOptionalContent: [(group: PDFRef, view: Bool, print: Bool)] = []

    private var extra: [(PDFObject, PDFFile?)] = []
    private var formCache: [String: PDFRef] = [:]

    public init() {}

    /// Adds an object made by the caller; returns a placeholder reference (negative number) to use in resources.
    /// `file` is the source whose references the object contains, if any.
    @discardableResult
    public func add(_ o: PDFObject, file: PDFFile? = nil) -> PDFRef {
        extra.append((o, file))
        return PDFRef(-extra.count)
    }

    /// A Form XObject showing a source page (its crop box), for placing pages on other pages.
    public func formXObject(_ file: PDFFile, page i: Int, bbox: [Double]? = nil, extra: PDFDict? = nil) throws -> PDFRef {
        let key = "\(ObjectIdentifier(file).hashValue):\(i):\(bbox ?? [])"
        if extra == nil, let r = formCache[key] { return r }
        let p = file.pages[i].dict
        var d = PDFDict()
        d["Type"] = .name("XObject"); d["Subtype"] = .name("Form")
        d["BBox"] = .rect(bbox ?? file.cropBox(i))
        d["Resources"] = p["Resources"] ?? .dict(PDFDict())
        if let g = p["Group"] { d["Group"] = g }
        d["Filter"] = .name("FlateDecode")
        for (k, v) in extra?.pairs ?? [] { d[k] = v }
        let r = add(.stream(d, PDFFilters.deflate(try file.pageContent(i))), file: file)
        if extra == nil { formCache[key] = r }
        return r
    }

    // MARK: writing

    private struct Key: Hashable { let file: ObjectIdentifier; let scope: Int; let num: Int }
    private var out: [PDFObject?] = []
    private var memo: [Key: Int] = [:]
    private var queue: [(PDFFile, Int, Int, Int)] = []   // file, source number, new number, scope
    private var blocked: [ObjectIdentifier: Set<Int>] = [:]
    private var pageMap: [ObjectIdentifier: [Int: [Int: Int]]] = [:]   // file → scope → source page number → new number
    private var extraMap: [Int: Int] = [:]
    private var includedWidgets: [ObjectIdentifier: Set<Int>] = [:]
    private var fieldMemo: [Key: Bool] = [:]
    private var annotFix: [(Int, [Double])] = []
    private var pageNumsForLinks: [Int] = []

    private func alloc() -> Int { out.append(nil); return out.count }

    /// Adds this job's optional-content groups to the catalogue's OCProperties (keeping the document's own groups):
    /// groups hidden on screen start off, and usage entries tell viewers what to show when viewing and printing.
    private func mergeOptionalContent(into cat: inout PDFDict) {
        func resolved(_ o: PDFObject?) -> PDFObject? {
            guard let o else { return nil }
            if case .ref(let r) = o, r.num > 0, r.num <= out.count { return out[r.num - 1] }
            return o
        }
        var ocp = resolved(cat["OCProperties"])?.dictValue ?? PDFDict()
        var ocgs = resolved(ocp["OCGs"])?.arrayValue ?? []
        var d = resolved(ocp["D"])?.dictValue ?? PDFDict()
        var off = resolved(d["OFF"])?.arrayValue ?? []
        var asList = resolved(d["AS"])?.arrayValue ?? []
        var viewGroups: [PDFObject] = [], printGroups: [PDFObject] = []
        for g in addedOptionalContent {
            let r = mapRef(g.group, nil, scope: 0)
            ocgs.append(r)
            if !g.view { off.append(r) }
            // Only groups that differ between viewing and printing need the automatic states.
            if !(g.view && g.print) { viewGroups.append(r); printGroups.append(r) }
        }
        drainQueue()
        // One View and one Print entry: earlier runs' entries take the new groups instead of piling up.
        for (event, groups) in [("View", viewGroups), ("Print", printGroups)] where !groups.isEmpty {
            if let i = asList.firstIndex(where: { resolved($0)?.dictValue?.name("Event") == event }), var e = resolved(asList[i])?.dictValue {
                e["OCGs"] = .array((resolved(e["OCGs"])?.arrayValue ?? []) + groups)
                asList[i] = .dict(e)
            } else {
                asList.append(.dict(PDFDict([("Event", .name(event)), ("OCGs", .array(groups)), ("Category", .array([.name(event)]))])))
            }
        }
        if !off.isEmpty { d["OFF"] = .array(off) }
        if !asList.isEmpty { d["AS"] = .array(asList) }
        ocp["OCGs"] = .array(ocgs)
        ocp["D"] = .dict(d)
        cat["OCProperties"] = .dict(ocp)
    }

    /// The key that marks an optional-content group as one made for page marks; such a group goes when nothing
    /// draws in it any more (its marks were removed or their pages deleted).
    public static let markLayerKey = "GPDFPageMark"

    private func pruneMarkLayers(in cat: inout PDFDict, catalogNum: Int) {
        func resolved(_ o: PDFObject?) -> PDFObject? {
            guard let o else { return nil }
            if case .ref(let r) = o, r.num > 0, r.num <= out.count { return out[r.num - 1] }
            return o
        }
        guard var ocp = resolved(cat["OCProperties"])?.dictValue, let ocgs = resolved(ocp["OCGs"])?.arrayValue else { return }
        var ours = Set<Int>()
        for g in ocgs {
            if case .ref(let r) = g, r.num > 0, r.num <= out.count, case .dict(let d)? = out[r.num - 1], d[Self.markLayerKey] != nil { ours.insert(r.num) }
        }
        guard !ours.isEmpty else { return }
        // Objects that are part of the optional-content properties themselves don't count as uses.
        var parts = Set<Int>()
        func collectParts(_ o: PDFObject) {
            switch o {
            case .ref(let r):
                guard !ours.contains(r.num), r.num > 0, r.num <= out.count, !parts.contains(r.num) else { return }
                parts.insert(r.num)
                if let x = out[r.num - 1] { collectParts(x) }
            case .array(let a): a.forEach(collectParts)
            case .dict(let d): d.pairs.forEach { collectParts($0.1) }
            default: break
            }
        }
        if case .ref(let r)? = cat["OCProperties"] { parts.insert(r.num) }
        collectParts(.dict(ocp))
        var used = Set<Int>()
        func scan(_ o: PDFObject) {
            switch o {
            case .ref(let r): if ours.contains(r.num) { used.insert(r.num) }
            case .array(let a): a.forEach(scan)
            case .dict(let d): d.pairs.forEach { scan($0.1) }
            case .stream(let d, _): d.pairs.forEach { scan($0.1) }
            default: break
            }
        }
        for (k, o) in out.enumerated() where !parts.contains(k + 1) && !ours.contains(k + 1) && k + 1 != catalogNum { if let o { scan(o) } }
        for (k, v) in cat.pairs where k != "OCProperties" { scan(v) }
        let unused = ours.subtracting(used)
        guard !unused.isEmpty else { return }
        func keep(_ o: PDFObject) -> Bool { if case .ref(let r) = o { return !unused.contains(r.num) }; return true }
        func cleanArray(_ a: [PDFObject]) -> [PDFObject] {
            a.filter(keep).map { e in if case .array(let inner) = e { return .array(cleanArray(inner)) }; return e }
        }
        func clean(_ o: PDFObject?) -> PDFObject? {
            guard let o = resolved(o) else { return nil }
            if case .array(let a) = o { return .array(cleanArray(a)) }
            return o
        }
        let left = ocgs.filter(keep)
        for n in unused { out[n - 1] = .null }
        if left.isEmpty { cat["OCProperties"] = nil; return }
        ocp["OCGs"] = .array(left)
        if var d = resolved(ocp["D"])?.dictValue {
            for k in ["ON", "OFF", "Order", "RBGroups", "Locked"] { if d[k] != nil { d[k] = clean(d[k]) } }
            if let a = resolved(d["AS"])?.arrayValue {
                let entries: [PDFObject] = a.compactMap { e in
                    guard var ed = resolved(e)?.dictValue else { return e }
                    let groups = (resolved(ed["OCGs"])?.arrayValue ?? []).filter(keep)
                    if groups.isEmpty { return nil }
                    ed["OCGs"] = .array(groups)
                    return .dict(ed)
                }
                d["AS"] = entries.isEmpty ? nil : .array(entries)
            }
            ocp["D"] = .dict(d)
        }
        cat["OCProperties"] = .dict(ocp)
    }

    private func mapRef(_ r: PDFRef, _ f: PDFFile?, scope: Int) -> PDFObject {
        if r.num < 0 {
            if let n = extraMap[r.num] { return .ref(PDFRef(n)) }
            let n = alloc(); extraMap[r.num] = n
            let (o, file) = extra[-r.num - 1]
            out[n - 1] = remap(o, file, scope: scope)
            return .ref(PDFRef(n))
        }
        guard let f else { return .null }
        let fid = ObjectIdentifier(f)
        if blocked[fid]?.contains(r.num) == true {
            if let n = pageMap[fid]?[scope]?[r.num] ?? pageMap[fid]?[0]?[r.num] { return .ref(PDFRef(n)) }
            return .null
        }
        if r == f.security?.encryptRef { return .null }
        let k = Key(file: fid, scope: scope, num: r.num)
        if let n = memo[k] { return .ref(PDFRef(n)) }
        let n = alloc()
        memo[k] = n
        queue.append((f, r.num, n, scope))
        return .ref(PDFRef(n))
    }

    private func remap(_ o: PDFObject, _ f: PDFFile?, scope: Int, depth: Int = 0) -> PDFObject {
        guard depth < 128 else { return .null }
        switch o {
        case .ref(let r): return mapRef(r, f, scope: scope)
        case .array(let a): return .array(a.map { remap($0, f, scope: scope, depth: depth + 1) })
        case .dict(let d): return .dict(remapDict(d, f, scope: scope, depth: depth))
        case .stream(let d, let data):
            var dd = remapDict(d, f, scope: scope, depth: depth)
            dd["Length"] = nil
            return .stream(dd, data)
        default: return o
        }
    }
    private func remapDict(_ d: PDFDict, _ f: PDFFile?, scope: Int, depth: Int) -> PDFDict {
        var n = PDFDict()
        for (k, v) in d.pairs { n[k] = remap(v, f, scope: scope, depth: depth + 1) }
        return n
    }

    /// Does this source field (or one of its kids) have a widget on an output page?
    private func fieldKept(_ f: PDFFile, _ r: PDFRef, depth: Int = 0) -> Bool {
        let k = Key(file: ObjectIdentifier(f), scope: 0, num: r.num)
        if let v = fieldMemo[k] { return v }
        guard depth < 32, let d = f.dict(.ref(r)) else { return false }
        var kept = includedWidgets[ObjectIdentifier(f)]?.contains(r.num) == true
        if !kept, let kids = f.array(d["Kids"]) {
            kept = kids.contains { $0.refValue.map { fieldKept(f, $0, depth: depth + 1) } ?? false }
        }
        fieldMemo[k] = kept
        return kept
    }

    /// Field keys that belong to the field, not to one of its boxes.
    private static let fieldOnlyKeys: Set<String> = ["FT", "T", "TU", "TM", "V", "DV", "Ff", "Q", "Opt", "MaxLen", "TI", "RV", "Kids"]

    /// Makes `q` (a later field with the same name, type and value) part of field `p`; returns the field's ref,
    /// which is new when `p` was a field and box in one dictionary.
    private func joinField(_ p: PDFRef, _ q: PDFRef) -> PDFRef {
        guard var pd = out[p.num - 1]?.dictValue else { return p }
        var parentRef = p
        if pd["Kids"] == nil {
            // Split p: a new parent takes the field keys; p stays the box the page points to.
            var parent = PDFDict()
            for k in Self.fieldOnlyKeys where pd[k] != nil { parent[k] = pd[k] }
            if let da = pd["DA"] { parent["DA"] = da }
            let n = alloc()
            parentRef = PDFRef(n)
            for k in Self.fieldOnlyKeys { pd[k] = nil }
            pd["Parent"] = .ref(parentRef)
            parent["Kids"] = .array([.ref(p)])
            out[p.num - 1] = .dict(pd)
            out[n - 1] = .dict(parent)
        }
        guard var parent = out[parentRef.num - 1]?.dictValue, var qd = out[q.num - 1]?.dictValue else { return parentRef }
        var kids = parent["Kids"]?.arrayValue ?? []
        if let qk = qd["Kids"]?.arrayValue {
            for k in qk {
                guard let kr = k.refValue, var kd = out[kr.num - 1]?.dictValue else { continue }
                kd["Parent"] = .ref(parentRef); out[kr.num - 1] = .dict(kd)
                kids.append(k)
            }
            out[q.num - 1] = .null
        } else {
            for k in Self.fieldOnlyKeys { qd[k] = nil }
            qd["Parent"] = .ref(parentRef)
            out[q.num - 1] = .dict(qd)
            kids.append(.ref(q))
        }
        parent["Kids"] = .array(kids)
        out[parentRef.num - 1] = .dict(parent)
        return parentRef
    }

    private func drainQueue() {
        while !queue.isEmpty {
            let (f, src, n, scope) = queue.removeFirst()
            var o = f.object(PDFRef(src))
            // A form field: keep only the kids that still have widgets on output pages.
            if var d = o.dictValue, case .dict = o, d["Kids"] != nil, d["T"] != nil || d["FT"] != nil, d.name("Type") != "Pages" {
                let kids = (f.array(d["Kids"]) ?? []).filter { k in k.refValue.map { fieldKept(f, $0) } ?? true }
                d["Kids"] = kids.isEmpty ? nil : .array(kids)
                o = .dict(d)
            }
            if let t = objectTransform { o = t(f, src, o) }
            out[n - 1] = remap(o, f, scope: scope)
        }
    }

    static func pdfDate(_ d: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "yyyyMMddHHmmss"
        return "D:" + f.string(from: d) + "Z"
    }

    public func write() throws -> Data {
        out = []; memo = [:]; queue = []; extraMap = [:]; pageMap = [:]; blocked = [:]; includedWidgets = [:]; fieldMemo = [:]; annotFix = []
        let catalogNum = alloc(), pagesNum = alloc()
        // Every page-tree object of every source is blocked; output pages get their numbers now.
        // In order of first appearance: the first file's fields keep their names.
        var seenFiles = Set<ObjectIdentifier>()
        let files = (pages.compactMap(\.file) + [primary].compactMap { $0 } + attachmentSources).map(ObjectIdentifier.init).filter { seenFiles.insert($0).inserted }
        var fileByID: [ObjectIdentifier: PDFFile] = [:]
        for f in pages.compactMap(\.file) + [primary].compactMap({ $0 }) + attachmentSources { fileByID[ObjectIdentifier(f)] = f }
        for fid in files {
            guard let f = fileByID[fid] else { continue }
            var set = Set(f.pages.compactMap { $0.ref?.num })
            func walk(_ o: PDFObject?, depth: Int) {
                guard depth < 64, let r = o?.refValue, !set.contains(r.num) || depth == 0, let d = f.dict(o) else { return }
                set.insert(r.num)
                for k in f.array(d["Kids"]) ?? [] { walk(k, depth: depth + 1) }
            }
            walk(f.catalog["Pages"], depth: 0)
            blocked[fid] = set
        }
        var pageNums: [Int] = []
        var occurrence: [Key: Int] = [:]
        var scopes: [Int] = []
        for p in pages {
            let n = alloc()
            pageNums.append(n)
            var scope = 0
            if let f = p.file, let r = f.pages[p.index].ref {
                let k = Key(file: ObjectIdentifier(f), scope: 0, num: r.num)
                scope = occurrence[k, default: 0]
                occurrence[k] = scope + 1
                pageMap[ObjectIdentifier(f), default: [:]][scope, default: [:]][r.num] = n
                if scope == 0, !p.dropAnnotations {
                    for a in f.array(f.pages[p.index].dict["Annots"]) ?? [] {
                        if let ar = a.refValue, !p.dropAnnotationRefs.contains(ar.num) { includedWidgets[ObjectIdentifier(f), default: []].insert(ar.num) }
                    }
                }
            }
            scopes.append(scope)
        }
        pageNumsForLinks = pageNums
        // Pages.
        for (i, p) in pages.enumerated() {
            out[pageNums[i] - 1] = .dict(buildPage(p, scope: scopes[i], parent: pagesNum))
            drainQueue()
        }
        var pagesDict = PDFDict()
        pagesDict["Type"] = .name("Pages")
        pagesDict["Kids"] = .array(pageNums.map { .ref(PDFRef($0)) })
        pagesDict["Count"] = .int(pages.count)
        out[pagesNum - 1] = .dict(pagesDict)

        // Catalogue.
        var cat = PDFDict()
        cat["Type"] = .name("Catalog")
        cat["Pages"] = .ref(PDFRef(pagesNum))
        if let pf = primary {
            let pc = pf.catalog
            for k in ["ViewerPreferences", "PageLayout", "PageMode", "Lang", "Metadata", "OCProperties", "AA", "Collection", "Extensions",
                      "Perms", "Legal"] {
                if let v = pc[k], !dropCatalogKeys.contains(k) { cat[k] = remap(v, pf, scope: 0) }
            }
            if keepStructure {
                for k in ["MarkInfo", "StructTreeRoot", "RoleMap"] { if let v = pc[k] { cat[k] = remap(v, pf, scope: 0) } }
                // The whole document in order: keep every other catalogue entry too (threads, output intents,
                // validation data, page-piece data…), except what is rebuilt below.
                let rebuilt: Set<String> = ["Type", "Pages", "Outlines", "PageLabels", "Names", "AcroForm", "OpenAction", "Dests"]
                for (k, v) in pc.pairs where cat[k] == nil && !rebuilt.contains(k) && !dropCatalogKeys.contains(k) { cat[k] = remap(v, pf, scope: 0) }
                if let d = pc["Dests"], !dropNameTrees.contains("Dests") { cat["Dests"] = remap(d, pf, scope: 0) }
            }
            // An opening view that points at a page that is still there.
            if let oa = pc["OpenAction"], !dropCatalogKeys.contains("OpenAction") {
                let r = pf.resolve(oa)
                if r.arrayValue != nil {
                    if case .page(let sp, let view) = pf.resolveDestination(r), let op = outputIndex(of: pf, page: sp) {
                        cat["OpenAction"] = .array([.ref(PDFRef(pageNums[op]))] + view)
                    }
                } else { cat["OpenAction"] = remap(oa, pf, scope: 0) }
            }
            if cat["PageMode"]?.nameValue == "UseOutlines", outline.isEmpty { cat["PageMode"] = nil }
        }
        drainQueue()
        // Form fields from every source: the first file keeps its names; later clashing names are renamed with
        // their values kept, or joined when asked and name, type and value agree (T-A5.57).
        var fields: [PDFObject] = []
        var usedNames = Set<String>()
        var firstByName: [String: Int] = [:]   // name → index in `fields`
        var acro = PDFDict()
        var calcOrder: [PDFObject] = []
        let formFiles = files.filter { fid in fileByID[fid].map { f in f.dict(f.catalog["AcroForm"]) != nil } ?? false }
        for fid in files where !dropFormFields {
            guard let f = fileByID[fid], let af = f.dict(f.catalog["AcroForm"]) else { continue }
            var keptHere = Set<Int>()
            for fld in f.array(af["Fields"]) ?? [] {
                guard let r = fld.refValue, fieldKept(f, r) else { continue }
                let mapped = mapRef(r, f, scope: 0)
                drainQueue()
                keptHere.insert(r.num)
                if let mr = mapped.refValue, var d = out[mr.num - 1]?.dictValue, case .dict = out[mr.num - 1]! {
                    if let t = d["T"]?.textValue {
                        if mergeSameNamedFields, let at = firstByName[t], let pr = fields[at].refValue, let pd = out[pr.num - 1]?.dictValue,
                           pd["FT"] == d["FT"], pd["V"] == d["V"] {
                            fields[at] = .ref(joinField(pr, mr))
                            continue
                        }
                        var name = t, k = 2
                        while usedNames.contains(name) { name = "\(t)_\(k)"; k += 1 }
                        usedNames.insert(name)
                        if name != t { d["T"] = .text(name); out[mr.num - 1] = .dict(d) }
                        if firstByName[name] == nil { firstByName[name] = fields.count }
                    }
                }
                fields.append(mapped)
            }
            // Calculation orders are combined, in file order, keeping only fields that came along.
            for c in f.array(af["CO"]) ?? [] {
                guard let r = c.refValue, fieldKept(f, r) else { continue }
                calcOrder.append(mapRef(r, f, scope: 0))
            }
            if f === primary || acro.isEmpty {
                for k in ["DR", "DA", "Q", "NeedAppearances", "SigFlags", "XFA"] where acro[k] == nil && !dropAcroFormKeys.contains(k) {
                    // The XFA copy of a form only describes its own file: dropped once files are combined.
                    if k == "XFA", formFiles.count > 1 { continue }
                    if let v = af[k] { acro[k] = remap(v, f, scope: 0) }
                }
            }
        }
        drainQueue()
        if !calcOrder.isEmpty { acro["CO"] = .array(calcOrder) }
        if !fields.isEmpty {
            acro["Fields"] = .array(fields)
            if removeSignatures { acro["SigFlags"] = nil }
            cat["AcroForm"] = .dict(acro)
        }
        // Outline.
        if !outline.isEmpty {
            let root = alloc()
            let (first, last, count) = writeOutline(outline, parent: root, pageNums: pageNums)
            var rd = PDFDict()
            rd["Type"] = .name("Outlines")
            if let first, let last { rd["First"] = .ref(PDFRef(first)); rd["Last"] = .ref(PDFRef(last)) }
            rd["Count"] = .int(count)
            out[root - 1] = .dict(rd)
            cat["Outlines"] = .ref(PDFRef(root))
        }
        // Page labels.
        if !labels.isEmpty {
            var nums: [PDFObject] = []
            for r in labels.sorted(by: { $0.start < $1.start }) where r.start < pages.count {
                var d = PDFDict()
                if let s = r.style { d["S"] = .name(s.rawValue) }
                if !r.prefix.isEmpty { d["P"] = .text(r.prefix) }
                if r.firstNumber != 1 { d["St"] = .int(r.firstNumber) }
                nums += [.int(r.start), .dict(d)]
            }
            cat["PageLabels"] = .dict(PDFDict([("Nums", .array(nums))]))
        }
        // Names: destinations, attached files, document scripts.
        var names = PDFDict()
        if !namedDestinations.isEmpty {
            var arr: [PDFObject] = []
            var seen = Set<String>()
            for d in namedDestinations.sorted(by: { $0.name < $1.name }) where d.page >= 0 && d.page < pages.count && !seen.contains(d.name) {
                seen.insert(d.name)
                arr += [.text(d.name), .array([.ref(PDFRef(pageNums[d.page]))] + (d.view.isEmpty ? [.name("Fit")] : d.view))]
            }
            names["Dests"] = .dict(PDFDict([("Names", .array(arr))]))
        } else if keepStructure, !dropNameTrees.contains("Dests"), let pf = primary, let dests = pf.dict(pf.catalog["Names"])?["Dests"] {
            // The whole document: its named destinations stay (their pages are all in the output).
            names["Dests"] = remap(dests, pf, scope: 0); drainQueue()
        }
        var files2: [(String, PDFObject)] = []
        var fileNames = Set<String>()
        for f in attachmentSources where !dropNameTrees.contains("EmbeddedFiles") {
            for (n, v) in f.nameTreeEntries(f.dict(f.dict(f.catalog["Names"])?["EmbeddedFiles"])) where !dropAttachmentNames.contains(n) {
                var v = v
                if let desc = attachmentDescriptions[n], var fs = f.dict(v) { fs["Desc"] = desc.isEmpty ? nil : .text(desc); v = .dict(fs) }
                var name = n, k = 2
                while fileNames.contains(name) { name = "\(n) (\(k))"; k += 1 }
                fileNames.insert(name)
                files2.append((name, remap(v, f, scope: 0)))
            }
        }
        var associated: [PDFObject] = []
        for a in newAttachments where !dropNameTrees.contains("EmbeddedFiles") {
            var name = a.name, k = 2
            while fileNames.contains(name) { name = "\((a.name as NSString).deletingPathExtension) (\(k))" + ((a.name as NSString).pathExtension.isEmpty ? "" : "." + (a.name as NSString).pathExtension); k += 1 }
            fileNames.insert(name)
            var params = PDFDict([("Size", .int(a.data.count))])
            if let m = a.modified { params["ModDate"] = .text(Self.pdfDate(m)) }
            var ed = PDFDict([("Type", .name("EmbeddedFile")), ("Filter", .name("FlateDecode")), ("Params", .dict(params))])
            if let mt = a.mimeType { ed["Subtype"] = .name(mt) }
            let ef = alloc(); out[ef - 1] = .stream(ed, PDFFilters.deflate(a.data))
            var fs = PDFDict([("Type", .name("Filespec")), ("F", .text(name)), ("UF", .text(name)),
                              ("EF", .dict(PDFDict([("F", .ref(PDFRef(ef))), ("UF", .ref(PDFRef(ef)))])))])
            if let d = a.description { fs["Desc"] = .text(d) }
            if let r = a.relationship { fs["AFRelationship"] = .name(r) }
            let fsn = alloc(); out[fsn - 1] = .dict(fs)
            files2.append((name, .ref(PDFRef(fsn))))
            if a.relationship != nil { associated.append(.ref(PDFRef(fsn))) }
        }
        if !associated.isEmpty { cat["AF"] = .array((cat["AF"]?.arrayValue ?? []) + associated) }
        drainQueue()
        if !files2.isEmpty {
            names["EmbeddedFiles"] = .dict(PDFDict([("Names", .array(files2.sorted { $0.0 < $1.0 }.flatMap { [PDFObject.text($0.0), $0.1] }))]))
        }
        if let pf = primary, !dropNameTrees.contains("JavaScript"), let js = pf.dict(pf.catalog["Names"])?["JavaScript"] { names["JavaScript"] = remap(js, pf, scope: 0); drainQueue() }
        if keepStructure, let pf = primary, let pn = pf.dict(pf.catalog["Names"]) {
            for (k, v) in pn.pairs where names[k] == nil && !["Dests", "EmbeddedFiles", "JavaScript"].contains(k) && !dropNameTrees.contains(k) { names[k] = remap(v, pf, scope: 0) }
            drainQueue()
        }
        if !names.isEmpty { cat["Names"] = .dict(names) }
        for (k, v) in catalogExtras { cat[k] = v == .null ? nil : remap(v, primary, scope: 0) }
        drainQueue()
        if !addedOptionalContent.isEmpty { mergeOptionalContent(into: &cat) }
        if cat["OCProperties"] != nil { pruneMarkLayers(in: &cat, catalogNum: catalogNum) }
        out[catalogNum - 1] = .dict(cat)

        // Document information.
        var infoDict = PDFDict()
        if keepPrimaryInfo, let pf = primary, let pi = pf.info {
            for (k, v) in pi.pairs { infoDict[k] = pf.resolve(v) }
        }
        for (k, v) in info { infoDict[k] = v }
        if !producer.isEmpty { infoDict["Producer"] = .text(producer) }
        infoDict["ModDate"] = .text(modDate.map { PDFDate.format($0) } ?? Self.pdfDate(Date()))
        let infoNum = alloc()
        out[infoNum - 1] = .dict(infoDict)
        drainQueue()

        for (num, m) in annotFix {
            if case .dict(let d)? = out[num - 1] { out[num - 1] = .dict(Self.transformAnnotation(d, m)) }
        }

        if removeSignatures {
            for (k, o) in out.enumerated() {
                if case .dict(var d)? = o, d.name("FT") == "Sig" || (d.name("Type") == "Sig") {
                    if d.name("FT") == "Sig" { d["V"] = nil; d["Lock"] = nil; out[k] = .dict(d) }
                }
            }
        }

        // Trailer, encryption.
        var trailer = PDFDict()
        trailer["Root"] = .ref(PDFRef(catalogNum))
        trailer["Info"] = .ref(PDFRef(infoNum))
        var newID = [UInt8](repeating: 0, count: 16)
        _ = SecRandomCopyBytes(kSecRandomDefault, 16, &newID)
        var objects = out.map { $0 ?? .null }
        let id0 = encryptionID ?? primary?.trailerID.first ?? Data(newID)
        if let sec = encryption, sec.isAuthenticated {
            for k in objects.indices { objects[k] = sec.encryptObject(objects[k], ref: PDFRef(k + 1)) }
            objects.append(.dict(sec.encrypt))
            trailer["Encrypt"] = .ref(PDFRef(objects.count))
        }
        trailer["ID"] = .array([.string(id0, hex: true), .string(Data(newID), hex: true)])
        var version = "1.4"
        for f in pages.compactMap(\.file) + [primary].compactMap({ $0 }) where f.version > version { version = f.version }
        if encryption?.v == 5, version < "1.7" { version = "1.7" }
        if version > "2.0" { version = "2.0" }
        if let v = versionOverride { version = v }
        if useObjectStreams, trailer["Encrypt"] == nil { return PDFSerializer.packedFile(objects: objects, trailer: trailer, version: version) }
        return PDFSerializer.file(objects: objects, trailer: trailer, version: version)
    }

    /// The first output page that shows source page `page` of `file`.
    public func outputIndex(of file: PDFFile, page: Int) -> Int? {
        pages.firstIndex { $0.file === file && $0.index == page }
    }

    private func buildPage(_ p: Page, scope: Int, parent: Int) -> PDFDict {
        var d = PDFDict()
        if let g = p.generated {
            d["Type"] = .name("Page")
            d["Parent"] = .ref(PDFRef(parent))
            d["MediaBox"] = .rect(g.mediaBox)
            var content = Data()
            if let u = p.underlay { content.append(Data("q\n".utf8)); content.append(u); content.append(Data("\nQ\n".utf8)) }
            content.append(Data("q\n".utf8))
            if let w = p.wrapPrefix { content.append(w); content.append(10) }
            content.append(g.content)
            content.append(10)
            if let w = p.wrapSuffix { content.append(w); content.append(10) }
            content.append(Data("Q\n".utf8))
            if let o = p.overlay { content.append(Data("q\n".utf8)); content.append(o); content.append(Data("\nQ\n".utf8)) }
            var res = g.resources
            if let extraRes = p.extraResources {
                for (k, v) in extraRes.pairs {
                    if var sub = res[k]?.dictValue, let add = v.dictValue { for (n, o) in add.pairs { sub[n] = o }; res[k] = .dict(sub) } else { res[k] = v }
                }
            }
            d["Resources"] = remap(.dict(res), nil, scope: 0)
            let c = add(.stream(PDFDict([("Filter", .name("FlateDecode"))]), PDFFilters.deflate(content)))
            d["Contents"] = mapRef(c, nil, scope: 0)
            let annots = g.annots.map { remap($0, nil, scope: 0) } + linkAnnots(p.links)
            if !annots.isEmpty { d["Annots"] = .array(annots) }
            for (k, v) in p.boxes { d[k] = v.isEmpty ? nil : .rect(v) }
            if let r = p.rotate { d["Rotate"] = .int(r) }
            return d
        }
        guard let f = p.file else { return d }
        let src = f.pages[p.index].dict
        for (k, v) in src.pairs {
            switch k {
            case "Parent", "B", "Contents", "Annots": continue
            case "StructParents" where !keepStructure: continue
            case _ where dropPageKeys.contains(k): continue
            case "Resources":
                var res = f.dict(v) ?? PDFDict()
                if let extraRes = p.extraResources { res = Self.mergeResources(res, extraRes, f) }
                for (cat, names) in p.dropResourceNames where !names.isEmpty {
                    guard var sub = f.dict(res[cat]) else { continue }
                    for n in names { sub[n] = nil }
                    res[cat] = .dict(sub)
                }
                d[k] = remap(.dict(res), f, scope: scope)
            default: d[k] = remap(v, f, scope: scope)
            }
        }
        if d["Resources"] == nil {
            d["Resources"] = remap(.dict(p.extraResources ?? PDFDict()), f, scope: scope)
        }
        d["Type"] = .name("Page")
        d["Parent"] = .ref(PDFRef(parent))
        if let r = p.rotate { d["Rotate"] = r == 0 ? nil : .int(((r % 360) + 360) % 360) }
        for (k, v) in p.boxes { d[k] = v.isEmpty ? nil : .rect(v) }
        for (k, v) in p.extraKeys { d[k] = v == .null ? nil : remap(v, f, scope: scope) }
        // Contents, wrapped when something is added around them.
        var parts: [PDFObject] = []
        if let rc = p.replacementContent {
            parts = [mapRef(add(.stream(PDFDict([("Filter", .name("FlateDecode"))]), PDFFilters.deflate(rc))), nil, scope: 0)]
        } else {
            switch f.resolve(src["Contents"]) {
            case .array(let a): parts = a.map { remap($0, f, scope: scope) }
            case .stream: if let c = src["Contents"] { parts = [remap(c, f, scope: scope)] }
            default: break
            }
        }
        let wrapped = p.underlay != nil || p.overlay != nil || p.wrapPrefix != nil || p.wrapSuffix != nil
        if wrapped {
            var lead = Data()
            if let u = p.underlay { lead.append(Data("q\n".utf8)); lead.append(u); lead.append(Data("\nQ\n".utf8)) }
            lead.append(Data("q\n".utf8))
            if let w = p.wrapPrefix { lead.append(w); lead.append(10) }
            var trail = Data("\n".utf8)
            if let w = p.wrapSuffix { trail.append(w); trail.append(10) }
            trail.append(Data("Q\n".utf8))
            if let o = p.overlay { trail.append(Data("q\n".utf8)); trail.append(o); trail.append(Data("\nQ\n".utf8)) }
            parts = [mapRef(add(.stream(PDFDict(), lead)), nil, scope: 0)] + parts + [mapRef(add(.stream(PDFDict(), trail)), nil, scope: 0)]
        }
        if !parts.isEmpty { d["Contents"] = parts.count == 1 ? parts[0] : .array(parts) }
        var annots: [PDFObject] = []
        if !p.dropAnnotations, let a = f.array(src["Annots"]) {
            let kept = a.filter { o in
                let t = f.dict(o)?.name("Subtype") ?? ""
                if let r = o.refValue, p.dropAnnotationRefs.contains(r.num) { return false }
                if dropFormFields, t == "Widget" { return false }
                if let only = p.keepOnlyAnnotations, !only.contains(t) { return false }
                if p.dropAnnotationSubtypes.contains(t) { return false }
                return true
            }
            annots = kept.map { remap($0, f, scope: scope) }
            if let m = p.annotTransform {
                annots = annots.map { o in
                    if let r = o.refValue { annotFix.append((r.num, m)); return o }
                    if let dd = o.dictValue { return .dict(Self.transformAnnotation(dd, m)) }
                    return o
                }
            }
        }
        annots += linkAnnots(p.links)
        annots += p.extraAnnots.map { remap($0, f, scope: scope) }
        if !annots.isEmpty { d["Annots"] = .array(annots) }
        return d
    }

    private func linkAnnots(_ links: [(rect: [Double], page: Int)]) -> [PDFObject] {
        links.compactMap { l in
            guard l.page >= 0, l.page < pageNumsForLinks.count else { return nil }
            var a = PDFDict()
            a["Type"] = .name("Annot"); a["Subtype"] = .name("Link")
            a["Rect"] = .rect(l.rect)
            a["Border"] = .array([.int(0), .int(0), .int(0)])
            a["Dest"] = .array([.ref(PDFRef(pageNumsForLinks[l.page])), .name("Fit")])
            let n = alloc(); out[n - 1] = .dict(a)
            return .ref(PDFRef(n))
        }
    }

    /// Moves an annotation's points (Rect, QuadPoints, InkList, Vertices, L, CL) by a matrix.
    static func transformAnnotation(_ d: PDFDict, _ m: [Double]) -> PDFDict {
        func pt(_ x: Double, _ y: Double) -> (Double, Double) { (m[0] * x + m[2] * y + m[4], m[1] * x + m[3] * y + m[5]) }
        func points(_ o: PDFObject?) -> PDFObject? {
            guard let a = o?.arrayValue else { return nil }
            let n = a.compactMap(\.numberValue)
            guard n.count == a.count, n.count % 2 == 0 else { return o }
            var r: [PDFObject] = []
            for i in stride(from: 0, to: n.count, by: 2) { let p = pt(n[i], n[i + 1]); r += [.real(p.0), .real(p.1)] }
            return .array(r)
        }
        var d = d
        if let r = d["Rect"]?.arrayValue?.compactMap(\.numberValue), r.count == 4 {
            let c = [pt(r[0], r[1]), pt(r[2], r[3]), pt(r[0], r[3]), pt(r[2], r[1])]
            d["Rect"] = .rect([c.map(\.0).min()!, c.map(\.1).min()!, c.map(\.0).max()!, c.map(\.1).max()!])
        }
        for k in ["QuadPoints", "Vertices", "L", "CL"] { if let v = points(d[k]) { d[k] = v } }
        if let ink = d["InkList"]?.arrayValue { d["InkList"] = .array(ink.map { points($0) ?? $0 }) }
        return d
    }

    /// Adds sub-dictionaries (XObject, Font…) of `extra` to a page's resources.
    static func mergeResources(_ res: PDFDict, _ extra: PDFDict, _ f: PDFFile) -> PDFDict {
        var r = res
        for (k, v) in extra.pairs {
            if var sub = f.dict(r[k]), let add = v.dictValue {
                for (n, o) in add.pairs { sub[n] = o }
                r[k] = .dict(sub)
            } else { r[k] = v }
        }
        return r
    }

    private func writeOutline(_ items: [PDFOutlineItem], parent: Int, pageNums: [Int]) -> (Int?, Int?, Int) {
        let nums = items.map { _ in alloc() }
        var visible = 0
        for (k, item) in items.enumerated() {
            var d = PDFDict()
            d["Title"] = .text(item.title)
            d["Parent"] = .ref(PDFRef(parent))
            if k > 0 { d["Prev"] = .ref(PDFRef(nums[k - 1])) }
            if k + 1 < nums.count { d["Next"] = .ref(PDFRef(nums[k + 1])) }
            switch item.target {
            case .page(let p, let view) where p >= 0 && p < pageNums.count:
                d["Dest"] = .array([.ref(PDFRef(pageNums[p]))] + (view.isEmpty ? [.name("Fit")] : view))
            case .action(let a): d["A"] = remap(a, nil, scope: 0)
            default: break
            }
            if let c = item.color { d["C"] = .array(c.map { .real($0) }) }
            if item.flags != 0 { d["F"] = .int(item.flags) }
            if !item.children.isEmpty {
                let (f, l, c) = writeOutline(item.children, parent: nums[k], pageNums: pageNums)
                if let f, let l { d["First"] = .ref(PDFRef(f)); d["Last"] = .ref(PDFRef(l)) }
                d["Count"] = .int(item.open ? c : -c)
                if item.open { visible += c }
            }
            visible += 1
            out[nums[k] - 1] = .dict(d)
        }
        return (nums.first, nums.last, visible)
    }
}
