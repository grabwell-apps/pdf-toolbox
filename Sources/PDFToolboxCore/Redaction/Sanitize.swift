import Foundation
import CoreGraphics

/// Remove Hidden Information and Sanitize (T-A7.25–T-A7.32, T-A7.58): find the kinds of hidden data a document holds,
/// then remove the ones chosen. The whole file is always rewritten, so older versions and loose objects go too.
public enum DocumentSanitizer {
    public enum Kind: String, CaseIterable, Codable, Sendable, Identifiable {
        case metadata, attachments, scripts, links, comments, formFields, bookmarks, hiddenText, hiddenLayers, croppedContent,
             thumbnails, privateData, tags
        public var id: String { rawValue }
        public var title: String {
            switch self {
            case .metadata: L("Metadata (title, author, XMP)")
            case .attachments: L("Attached files")
            case .scripts: L("Scripts and actions")
            case .links: L("Links")
            case .comments: L("Comments and markups")
            case .formFields: L("Form fields")
            case .bookmarks: L("Bookmarks")
            case .hiddenText: L("Hidden text")
            case .hiddenLayers: L("Hidden layers")
            case .croppedContent: L("Content outside the visible page")
            case .thumbnails: L("Page thumbnails")
            case .privateData: L("Private data of other apps")
            case .tags: L("Tags for accessibility")
            }
        }
        public var explanation: String {
            switch self {
            case .metadata: L("Document properties and XMP metadata on the document, pages and pictures can name people, apps and earlier titles.")
            case .attachments: L("Files embedded in the document or pinned to pages travel with it.")
            case .scripts: L("JavaScript and actions that run, launch, submit or import can bring removed data back or reach out.")
            case .links: L("Links to web addresses and other files.")
            case .comments: L("Notes, highlights, drawings and their replies.")
            case .formFields: L("Fields are drawn into the page as they look now, then removed with their values.")
            case .bookmarks: L("Bookmark titles can repeat names and headings.")
            case .hiddenText: L("Invisible text, such as a text layer added by recognition, can hold text no one sees.")
            case .hiddenLayers: L("Layers that are switched off are still in the file.")
            case .croppedContent: L("Cropping only hides what lies outside the crop; this removes it.")
            case .thumbnails: L("Small pictures of the pages can show them as they were.")
            case .privateData: L("Data other apps keep for themselves, including search indexes.")
            case .tags: L("Tags make the document accessible; removing them also removes their alternate text. Off by default.")
            }
        }
        /// Kinds ticked when the window opens (tags are kept unless asked: they serve screen readers).
        public static var usual: Set<Kind> { Set(allCases).subtracting([.tags]) }
    }

    public struct Finding: Equatable, Sendable { public var kind: Kind; public var count: Int }

    static let scriptActions: Set<String> = ["JavaScript", "Launch", "SubmitForm", "ImportData", "Rendition", "Movie", "Sound", "GoToE", "GoToR"]

    // MARK: examine (T-A7.58)

    /// What the document holds, kind by kind (only kinds that are present).
    public static func examine(_ f: PDFFile) -> [Finding] {
        var n: [Kind: Int] = [:]
        let cat = f.catalog
        if let info = f.info { n[.metadata, default: 0] += info.pairs.filter { $0.0 != "Producer" && $0.0 != "ModDate" && !(f.resolve($0.1).textValue ?? "x").isEmpty }.count }
        var annotsBy: [String: Int] = [:]
        for i in 0..<f.pageCount {
            let p = f.pages[i].dict
            if p["Thumb"] != nil { n[.thumbnails, default: 0] += 1 }
            if p["PieceInfo"] != nil { n[.privateData, default: 0] += 1 }
            if p["AA"] != nil { n[.scripts, default: 0] += 1 }
            let crop = f.cropBox(i), media = f.mediaBox(i)
            if crop[0] > media[0] + 0.5 || crop[1] > media[1] + 0.5 || crop[2] < media[2] - 0.5 || crop[3] < media[3] - 0.5 { n[.croppedContent, default: 0] += 1 }
            for a in f.array(p["Annots"]) ?? [] {
                guard let d = f.dict(a) else { continue }
                annotsBy[d.name("Subtype") ?? "?", default: 0] += 1
            }
            if let content = try? f.pageContent(i), PDFContent.removingInvisibleText(content) != nil { n[.hiddenText, default: 0] += 1 }
        }
        n[.links] = annotsBy["Link"]
        n[.attachments] = annotsBy["FileAttachment"]
        n[.comments] = annotsBy.filter { !["Link", "Widget", "Popup", "FileAttachment"].contains($0.key) }.values.reduce(0, +)
        if n[.comments] == 0 { n[.comments] = nil }
        if let names = f.dict(cat["Names"]) {
            if let ef = f.dict(names["EmbeddedFiles"]) { n[.attachments, default: 0] += countNames(f, ef) }
            if let js = f.dict(names["JavaScript"]) { n[.scripts, default: 0] += countNames(f, js) }
        }
        if let fields = f.array(f.dict(cat["AcroForm"])?["Fields"]), !fields.isEmpty { n[.formFields] = fields.count }
        let outline = f.outline.count
        if outline > 0 { n[.bookmarks] = outline }
        if cat["StructTreeRoot"] != nil { n[.tags] = 1 }
        if cat["PieceInfo"] != nil { n[.privateData, default: 0] += 1 }
        if cat["AA"] != nil { n[.scripts, default: 0] += 1 }
        if let oa = f.dict(cat["OpenAction"]), scriptActions.contains(oa.name("S") ?? "") { n[.scripts, default: 0] += 1 }
        n[.hiddenLayers] = offLayers(f).count
        if n[.hiddenLayers] == 0 { n[.hiddenLayers] = nil }
        // One pass over every object for metadata streams, actions and private data elsewhere.
        for num in f.objectNumbers {
            guard let d = f.object(PDFRef(num)).dictValue else { continue }
            if d.name("Type") == "Metadata" || d.name("Subtype") == "XML" { n[.metadata, default: 0] += 1 }
            if d.name("Type") == "Page" { continue }
            if d["AA"] != nil, d.name("Type") != "Catalog" { n[.scripts, default: 0] += 1 }
            if d.name("Type") == "Action" || d["S"]?.nameValue.map(scriptActions.contains) == true, scriptActions.contains(d.name("S") ?? "") { n[.scripts, default: 0] += 1 }
            if d["PieceInfo"] != nil, d.name("Type") != "Catalog" { n[.privateData, default: 0] += 1 }
        }
        return Kind.allCases.compactMap { k in n[k].flatMap { $0 > 0 ? Finding(kind: k, count: $0) : nil } }
    }

    static func countNames(_ f: PDFFile, _ tree: PDFDict, depth: Int = 0) -> Int {
        guard depth < 32 else { return 0 }
        var c = (f.array(tree["Names"])?.count ?? 0) / 2
        for k in f.array(tree["Kids"]) ?? [] { if let d = f.dict(k) { c += countNames(f, d, depth: depth + 1) } }
        return c
    }

    /// Layers switched off in the default view.
    static func offLayers(_ f: PDFFile) -> Set<Int> {
        guard let oc = f.dict(f.catalog["OCProperties"]), let d = f.dict(oc["D"]) else { return [] }
        var off = Set((f.array(d["OFF"]) ?? []).compactMap(\.refValue?.num))
        if d.name("BaseState") == "OFF" {
            let all = Set((f.array(oc["OCGs"]) ?? []).compactMap(\.refValue?.num))
            off = all.subtracting((f.array(d["ON"]) ?? []).compactMap(\.refValue?.num))
        }
        return off
    }

    // MARK: apply (T-A7.25)

    public struct Result { public var data: Data; public var removed: [Finding] }

    public static func apply(_ file: PDFFile, kinds: Set<Kind>, producer: String) throws -> Result {
        try PageJob.check(file, name: "", modify: true)
        let found = examine(file).filter { kinds.contains($0.kind) }
        var f = file
        // Fields are drawn into the page first, so what they show stays as page content.
        if kinds.contains(.formFields), f.dict(f.catalog["AcroForm"]) != nil, let flat = try FormWriter.flatten(f, producer: producer) {
            f = try reopen(flat, like: file)
        }
        // Content outside the crop box is removed by the redaction engine (no look is drawn).
        if kinds.contains(.croppedContent) {
            var marks: [RedactionMark] = []
            var look = RedactionLook(); look.fill = nil
            for i in 0..<f.pageCount {
                let c = f.cropBox(i), m = f.mediaBox(i)
                let media = CGRect(x: m[0], y: m[1], width: m[2] - m[0], height: m[3] - m[1]).insetBy(dx: -2, dy: -2)
                let crop = CGRect(x: c[0], y: c[1], width: c[2] - c[0], height: c[3] - c[1])
                guard crop.width > 0, crop.height > 0, !crop.insetBy(dx: -0.5, dy: -0.5).contains(media.insetBy(dx: 2, dy: 2)) else { continue }
                let outside = [CGRect(x: media.minX, y: media.minY, width: crop.minX - media.minX, height: media.height),
                               CGRect(x: crop.maxX, y: media.minY, width: media.maxX - crop.maxX, height: media.height),
                               CGRect(x: crop.minX, y: media.minY, width: crop.width, height: crop.minY - media.minY),
                               CGRect(x: crop.minX, y: crop.maxY, width: crop.width, height: media.maxY - crop.maxY)]
                for r in outside where r.width > 0.5 && r.height > 0.5 { marks.append(RedactionMark(page: i, rect: r, look: look)) }
            }
            if !marks.isEmpty {
                var o = RedactionOptions(); o.comments = false; o.formFields = false; o.links = false
                f = try reopen(try Redactor.apply(f, marks: marks, options: o, producer: producer).data, like: file)
            }
        }
        let c = PDFComposer.wholeDocument(f, producer: producer)
        if kinds.contains(.metadata) { c.keepPrimaryInfo = false; c.dropCatalogKeys.insert("Metadata") }
        if kinds.contains(.attachments) { c.dropNameTrees.insert("EmbeddedFiles"); c.attachmentSources = []; c.catalogExtras["AF"] = .null }
        if kinds.contains(.scripts) {
            c.dropNameTrees.insert("JavaScript"); c.dropCatalogKeys.insert("AA"); c.dropPageKeys.insert("AA"); c.dropAcroFormKeys.insert("XFA")
            if let oa = f.dict(f.catalog["OpenAction"]), scriptActions.contains(oa.name("S") ?? "") { c.dropCatalogKeys.insert("OpenAction") }
        }
        if kinds.contains(.bookmarks) { c.outline = []; c.dropCatalogKeys.insert("Outlines") }
        if kinds.contains(.thumbnails) { c.dropPageKeys.insert("Thumb") }
        if kinds.contains(.privateData) { c.dropCatalogKeys.insert("PieceInfo"); c.dropPageKeys.insert("PieceInfo") }
        if kinds.contains(.tags) { c.keepStructure = false; c.dropCatalogKeys.formUnion(["StructTreeRoot", "MarkInfo"]); c.dropPageKeys.insert("StructParents") }
        let off = kinds.contains(.hiddenLayers) ? offLayers(f) : []
        for i in 0..<f.pageCount {
            var drop = Set<String>()
            if kinds.contains(.attachments) { drop.insert("FileAttachment") }
            if kinds.contains(.links) { drop.insert("Link") }
            if kinds.contains(.formFields) { drop.insert("Widget") }
            if kinds.contains(.comments) {
                let present = Set((f.array(f.pages[i].dict["Annots"]) ?? []).compactMap { f.dict($0)?.name("Subtype") })
                drop.formUnion(present.subtracting(["Link", "Widget", "FileAttachment"]))
            }
            c.pages[i].dropAnnotationSubtypes = drop
            if kinds.contains(.hiddenText) || !off.isEmpty, var content = try? f.pageContent(i) {
                var changed = false
                if kinds.contains(.hiddenText), let v = PDFContent.removingInvisibleText(content) { content = v; changed = true }
                if !off.isEmpty, let v = withoutLayers(f, content, resources: f.dict(f.pages[i].dict["Resources"]), off: off) { content = v; changed = true }
                if changed { c.pages[i].replacementContent = content }
            }
            if kinds.contains(.croppedContent) {
                let crop = f.cropBox(i)
                c.pages[i].boxes["MediaBox"] = crop
                for b in ["BleedBox", "TrimBox", "ArtBox"] {
                    if let v = f.box(b, page: i) {
                        let r = [max(v[0], crop[0]), max(v[1], crop[1]), min(v[2], crop[2]), min(v[3], crop[3])]
                        c.pages[i].boxes[b] = r[2] > r[0] && r[3] > r[1] ? r : []
                    }
                }
            }
        }
        if !off.isEmpty, let oc = f.dict(f.catalog["OCProperties"]) {
            // Switched-off layers leave the layer list too.
            var o = oc
            o["OCGs"] = .array((f.array(oc["OCGs"]) ?? []).filter { !off.contains($0.refValue?.num ?? -1) })
            if var d = f.dict(oc["D"]) {
                d["OFF"] = nil
                d["Order"] = d["Order"].map { strip(f, $0, off) }
                o["D"] = .dict(d)
            }
            o["Configs"] = nil
            c.catalogExtras["OCProperties"] = .dict(o)
        }
        let strip = kinds
        c.objectTransform = { file, _, obj in
            guard var d = obj.dictValue else { return obj }
            var changed = false
            func drop(_ k: String) { if d[k] != nil { d[k] = nil; changed = true } }
            if strip.contains(.metadata), d.name("Type") != "Catalog" { drop("Metadata") }
            if strip.contains(.privateData) { drop("PieceInfo") }
            if strip.contains(.attachments) { drop("AF") }
            if strip.contains(.tags) { drop("StructParent"); drop("StructParents") }
            if strip.contains(.scripts) {
                drop("AA")
                if let a = file.dict(d["A"]), scriptActions.contains(a.name("S") ?? "") { drop("A") }
                if let nx = d["Next"] {
                    let kept = (file.array(nx) ?? [nx]).filter { !scriptActions.contains(file.dict($0)?.name("S") ?? "") }
                    if kept.count != (file.array(nx)?.count ?? 1) { d["Next"] = kept.isEmpty ? nil : .array(kept); changed = true }
                }
            }
            guard changed else { return obj }
            if case .stream(_, let raw) = obj { return .stream(d, raw) }
            return .dict(d)
        }
        if strip.contains(.metadata) { c.info = [:] }
        let data = try c.write()
        return Result(data: data, removed: found)
    }

    static func reopen(_ d: Data, like f: PDFFile) throws -> PDFFile {
        let g = try PDFFile(data: d)
        if g.needsPassword { _ = g.unlock(like: f) }
        return g
    }

    static func strip(_ f: PDFFile, _ o: PDFObject, _ off: Set<Int>) -> PDFObject {
        guard let a = f.array(o) else { return o }
        return .array(a.filter { !off.contains($0.refValue?.num ?? -1) }.map { $0.refValue == nil ? strip(f, $0, off) : $0 })
    }

    /// The content without what is drawn inside switched-off layers (marked content and forms tagged with them).
    static func withoutLayers(_ f: PDFFile, _ data: Data, resources: PDFDict?, off: Set<Int>) -> Data? {
        let ops = PDFContent.tokenize(data)
        var out: [PDFContent.Op] = []
        var depth = 0, hiddenAt: Int?
        var changed = false
        func isOff(_ o: PDFObject?) -> Bool {
            guard let r = o?.refValue else { return false }
            if off.contains(r.num) { return true }
            // A membership dictionary hides when all (AllOn, default AnyOn) of its layers are off.
            if let m = f.dict(o), m.name("Type") == "OCMD" {
                let groups = (f.array(m["OCGs"]) ?? [m["OCGs"]].compactMap { $0 }).compactMap(\.refValue?.num)
                let p = m.name("P") ?? "AnyOn"
                switch p {
                case "AllOff", "AnyOff": return false
                case "AllOn": return groups.contains { off.contains($0) }
                default: return !groups.isEmpty && groups.allSatisfy { off.contains($0) }
                }
            }
            return false
        }
        for op in ops {
            switch op.name {
            case "BMC", "BDC":
                depth += 1
                if hiddenAt == nil, op.name == "BDC", op.operands.first?.nameValue == "OC", op.operands.count > 1,
                   let name = op.operands[1].nameValue, isOff(f.dict(resources?["Properties"])?[name]) {
                    hiddenAt = depth; changed = true; continue
                }
                if hiddenAt == nil { out.append(op) }
            case "EMC":
                if let h = hiddenAt, h == depth { hiddenAt = nil; depth -= 1; continue }
                depth -= 1
                if hiddenAt == nil { out.append(op) }
            case "Do":
                guard hiddenAt == nil else { continue }
                if let n = op.operands.first?.nameValue, let x = f.dict(resources?["XObject"])?[n], isOff(f.dict(x)?["OC"]) { changed = true; continue }
                out.append(op)
            default:
                if hiddenAt == nil { out.append(op) }
            }
        }
        return changed ? PDFContent.serialize(out) : nil
    }
}
