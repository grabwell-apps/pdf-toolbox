import Foundation

/// Page templates (T-A5.72): a page given a name can be hidden and shown again, and new pages can be made from
/// it ("spawned"), as forms that grow page by page do. Visible templates are listed in the document's /Pages
/// name tree, hidden ones in /Templates; a hidden template page is not in the page tree. Each change is an
/// incremental update.
public enum PageTemplates {
    public struct Template: Equatable, Sendable {
        public var name: String
        public var ref: PDFRef
        /// The page's index while visible; nil while hidden.
        public var page: Int?
        public var isHidden: Bool { page == nil }
    }

    public enum Failure: Error, Equatable { case emptyName, nameTaken(String), notFound(String), noPage }

    public static func list(_ f: PDFFile) -> [Template] {
        let names = f.dict(f.catalog["Names"])
        var out: [Template] = []
        for (n, o) in f.nameTreeEntries(f.dict(names?["Pages"])) { if let r = o.refValue { out.append(Template(name: n, ref: r, page: f.pageIndexByRef[r])) } }
        for (n, o) in f.nameTreeEntries(f.dict(names?["Templates"])) where !out.contains(where: { $0.name == n }) {
            if let r = o.refValue { out.append(Template(name: n, ref: r, page: nil)) }
        }
        return out.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// Makes page `page` a (visible) template called `name`.
    public static func add(_ file: PDFFile, name: String, page: Int, producer: String) throws -> Data {
        let n = name.trimmingCharacters(in: .whitespaces)
        guard !n.isEmpty else { throw Failure.emptyName }
        guard !list(file).contains(where: { $0.name == n }) else { throw Failure.nameTaken(n) }
        guard page >= 0, page < file.pageCount, let r = file.pages[page].ref else { throw Failure.noPage }
        let e = try Edit(file, producer: producer)
        e.setTree("Pages", e.tree("Pages") + [(n, r)])
        return e.finish()
    }

    public static func rename(_ file: PDFFile, _ old: String, to new: String, producer: String) throws -> Data {
        let n = new.trimmingCharacters(in: .whitespaces)
        guard !n.isEmpty else { throw Failure.emptyName }
        guard let t = list(file).first(where: { $0.name == old }) else { throw Failure.notFound(old) }
        guard n == old || !list(file).contains(where: { $0.name == n }) else { throw Failure.nameTaken(n) }
        let e = try Edit(file, producer: producer)
        let key = t.isHidden ? "Templates" : "Pages"
        e.setTree(key, e.tree(key).map { $0.0 == old ? (n, $0.1) : $0 })
        return e.finish()
    }

    /// Points a visible template at another page.
    public static func replace(_ file: PDFFile, _ name: String, withPage page: Int, producer: String) throws -> Data {
        guard let t = list(file).first(where: { $0.name == name }) else { throw Failure.notFound(name) }
        guard page >= 0, page < file.pageCount, let r = file.pages[page].ref else { throw Failure.noPage }
        let e = try Edit(file, producer: producer)
        if t.isHidden { e.insertPage(t.ref, after: file.pageCount - 1); e.setTree("Templates", e.tree("Templates").filter { $0.0 != name }) }
        e.setTree("Pages", e.tree("Pages").filter { $0.0 != name } + [(name, r)])
        return e.finish()
    }

    /// Removes the template's name; its page stays (a hidden one is shown again, at the end).
    public static func delete(_ file: PDFFile, _ name: String, producer: String) throws -> Data {
        guard let t = list(file).first(where: { $0.name == name }) else { throw Failure.notFound(name) }
        let e = try Edit(file, producer: producer)
        if t.isHidden {
            e.insertPage(t.ref, after: file.pageCount - 1)
            e.setTree("Templates", e.tree("Templates").filter { $0.0 != name })
        } else {
            e.setTree("Pages", e.tree("Pages").filter { $0.0 != name })
        }
        return e.finish()
    }

    /// Hides a template (its page leaves the document) or shows it again (at the end).
    public static func setHidden(_ file: PDFFile, _ name: String, _ hidden: Bool, producer: String) throws -> Data? {
        guard let t = list(file).first(where: { $0.name == name }) else { throw Failure.notFound(name) }
        guard t.isHidden != hidden else { return nil }
        let e = try Edit(file, producer: producer)
        if hidden {
            guard file.pageCount > 1 else { throw Failure.noPage }
            e.removePage(t.ref, index: t.page!)
            e.setTree("Pages", e.tree("Pages").filter { $0.0 != name })
            e.setTree("Templates", e.tree("Templates") + [(name, t.ref)])
        } else {
            e.insertPage(t.ref, after: file.pageCount - 1)
            e.setTree("Templates", e.tree("Templates").filter { $0.0 != name })
            e.setTree("Pages", e.tree("Pages") + [(name, t.ref)])
        }
        return e.finish()
    }

    /// A new page made from the template, placed after page `after` (-1 = first). With `renameFields`, its fields
    /// are new ones named "P<page>.<template>.<name>" (page = the new page's index); without, its boxes join the
    /// template's fields and show the same values.
    public static func spawn(_ file: PDFFile, _ name: String, after: Int, renameFields: Bool = true, producer: String) throws -> Data {
        guard let t = list(file).first(where: { $0.name == name }) else { throw Failure.notFound(name) }
        let e = try Edit(file, producer: producer)
        var src = e.get(t.ref).dictValue ?? PDFDict()
        // Inherited attributes travel with the copy.
        if let i = t.page { for k in ["Resources", "MediaBox", "CropBox", "Rotate"] where src[k] == nil { src[k] = file.pages[i].dict[k] } }
        else { e.fillInherited(&src) }
        let newIndex = after + 1
        var page = PDFDict()
        for (k, v) in src.pairs where !["Parent", "Annots", "StructParents", "B", "Tabs", "Type"].contains(k) { page[k] = v }
        page["Type"] = .name("Page")
        if let tabs = src["Tabs"] { page["Tabs"] = tabs }
        let pageRef = e.u.add(.dict(page))
        // Comments and fields on the template.
        var annots: [PDFObject] = []
        let safeName = name.replacingOccurrences(of: ".", with: "_")
        var newFields: [Int: PDFRef] = [:]   // template terminal field → its new field
        var templateParent: PDFRef?
        for a in file.array(src["Annots"]) ?? [] {
            guard var d = file.dict(a) else { continue }
            if d.name("Subtype") == "Popup" { continue }
            d["P"] = .ref(pageRef); d["Popup"] = nil
            guard d.name("Subtype") == "Widget" else { annots.append(.ref(e.u.add(.dict(d)))); continue }
            let terminal = e.terminalField(a.refValue, d)
            if renameFields {
                // One new field per template field; its boxes become kids.
                var widget = d
                for k in FormWriter.fieldKeys where k != "AA" && k != "DA" { widget[k] = nil }
                widget["Kids"] = nil
                let wr = e.u.add(.null)
                if let term = terminal.ref, let nf = newFields[term.num] {
                    widget["Parent"] = .ref(nf)
                    var fd = e.get(nf).dictValue ?? PDFDict()
                    fd["Kids"] = .array((fd["Kids"]?.arrayValue ?? []) + [.ref(wr)])
                    e.set(nf, .dict(fd))
                } else {
                    if templateParent == nil {
                        let top = e.u.add(.null), mid = e.u.add(.null)
                        e.set(top, .dict(PDFDict([("T", .text("P\(newIndex)")), ("Kids", .array([.ref(mid)]))])))
                        e.set(mid, .dict(PDFDict([("T", .text(safeName)), ("Parent", .ref(top)), ("Kids", .array([]))])))
                        e.addTopField(top)
                        templateParent = mid
                    }
                    var fd = terminal.inherited
                    fd["T"] = .text(terminal.partialName)
                    fd["Parent"] = .ref(templateParent!)
                    fd["Kids"] = .array([.ref(wr)])
                    let nf = e.u.add(.dict(fd))
                    if let term = terminal.ref { newFields[term.num] = nf }
                    var mid = e.get(templateParent!).dictValue ?? PDFDict()
                    mid["Kids"] = .array((mid["Kids"]?.arrayValue ?? []) + [.ref(nf)])
                    e.set(templateParent!, .dict(mid))
                    widget["Parent"] = .ref(nf)
                }
                e.set(wr, .dict(widget))
                annots.append(.ref(wr))
            } else {
                var widget = d
                for k in FormWriter.fieldKeys where k != "AA" && k != "DA" { widget[k] = nil }
                widget["Kids"] = nil
                let wr = e.u.add(.null)
                if let term = terminal.ref { widget["Parent"] = .ref(e.joinable(term)) ; e.appendKid(e.joinable(term), wr) }
                e.set(wr, .dict(widget))
                annots.append(.ref(wr))
            }
        }
        if !annots.isEmpty { page["Annots"] = .array(annots); e.set(pageRef, .dict(page)) }
        e.insertPage(pageRef, after: after)
        return e.finish()
    }

    // MARK: editing

    final class Edit {
        let f: PDFFile
        let u: PDFIncrementalUpdate
        var objects: [Int: PDFObject] = [:]
        var names: PDFDict
        let namesRef: PDFRef?
        var catalog: PDFDict
        var namesChanged = false
        var acroChanged = false
        var acro: PDFDict
        let acroRef: PDFRef?

        init(_ file: PDFFile, producer: String) throws {
            f = try AnnotationWriter.writable(file, producer: producer)
            u = try PDFIncrementalUpdate(file: f)
            catalog = f.catalog
            namesRef = catalog["Names"]?.refValue
            names = f.dict(catalog["Names"]) ?? PDFDict()
            acroRef = catalog["AcroForm"]?.refValue
            acro = f.dict(catalog["AcroForm"]) ?? PDFDict()
        }

        func get(_ r: PDFRef) -> PDFObject { objects[r.num] ?? f.object(r) }
        func set(_ r: PDFRef, _ o: PDFObject) { objects[r.num] = o }

        func tree(_ key: String) -> [(String, PDFRef)] { f.nameTreeEntries(f.dict(names[key])).compactMap { n, o in o.refValue.map { (n, $0) } } }
        /// Writes a name tree as one sorted /Names array (no /Kids).
        func setTree(_ key: String, _ entries: [(String, PDFRef)]) {
            let sorted = entries.sorted { $0.0 < $1.0 }
            names[key] = sorted.isEmpty ? nil : .dict(PDFDict([("Names", .array(sorted.flatMap { [PDFObject.text($0.0), .ref($0.1)] }))]))
            namesChanged = true
        }

        /// Attributes a hidden page may have lost from its page tree: taken from the first page when missing.
        func fillInherited(_ d: inout PDFDict) {
            guard f.pageCount > 0 else { return }
            for k in ["Resources", "MediaBox"] where d[k] == nil { d[k] = f.pages[0].dict[k] }
        }

        func removePage(_ r: PDFRef, index: Int) {
            var pd = get(r).dictValue ?? PDFDict()
            for k in ["Resources", "MediaBox", "CropBox", "Rotate"] where pd[k] == nil { pd[k] = f.pages[index].dict[k] }
            guard let parent = pd["Parent"]?.refValue else { return }
            var p = get(parent).dictValue ?? PDFDict()
            p["Kids"] = .array((p["Kids"]?.arrayValue ?? []).filter { $0.refValue?.num != r.num })
            set(parent, .dict(p))
            bumpCount(from: parent, by: -1)
            pd["Parent"] = nil
            pd["Type"] = .name("Template")
            set(r, .dict(pd))
        }

        /// Puts a page after page `after` (-1 = first; past the end = last).
        func insertPage(_ r: PDFRef, after: Int) {
            let count = f.pageCount
            let anchor = count == 0 ? nil : f.pages[max(0, min(after, count - 1))].ref
            var pd = get(r).dictValue ?? PDFDict()
            let parent: PDFRef
            var kids: [PDFObject]
            var at: Int
            if let a = anchor, let ap = (get(a).dictValue ?? PDFDict())["Parent"]?.refValue {
                parent = ap
                kids = (get(ap).dictValue ?? PDFDict())["Kids"]?.arrayValue ?? []
                let pos = kids.firstIndex { $0.refValue?.num == a.num } ?? (kids.count - 1)
                at = after < 0 ? pos : pos + 1
            } else {
                guard let root = catalog["Pages"]?.refValue else { return }
                parent = root; kids = (get(root).dictValue ?? PDFDict())["Kids"]?.arrayValue ?? []; at = after < 0 ? 0 : kids.count
            }
            kids.insert(.ref(r), at: min(max(0, at), kids.count))
            var p = get(parent).dictValue ?? PDFDict()
            p["Kids"] = .array(kids)
            set(parent, .dict(p))
            bumpCount(from: parent, by: 1)
            pd["Parent"] = .ref(parent)
            pd["Type"] = .name("Page")
            set(r, .dict(pd))
        }

        func bumpCount(from node: PDFRef, by n: Int) {
            var cur: PDFRef? = node
            var guardN = 0
            while let c = cur, guardN < 64 {
                var d = get(c).dictValue ?? PDFDict()
                d["Count"] = .int((f.resolve(d["Count"]).intValue ?? 0) + n)
                set(c, .dict(d))
                cur = d["Parent"]?.refValue
                guardN += 1
            }
        }

        func addTopField(_ r: PDFRef) {
            acro["Fields"] = .array((f.array(acro["Fields"]) ?? []) + [.ref(r)])
            acroChanged = true
        }

        /// The field a widget belongs to: its reference, last name part, and field keys with inherited ones filled in.
        func terminalField(_ ref: PDFRef?, _ d: PDFDict) -> (ref: PDFRef?, partialName: String, inherited: PDFDict) {
            var termRef = ref, term = d
            if d["T"] == nil, let p = d["Parent"]?.refValue, let pd = f.dict(.ref(p)) { termRef = p; term = pd }
            var inh = PDFDict()
            var node: PDFDict? = term
            var depth = 0
            while let n = node, depth < 32 {
                for k in ["FT", "Ff", "V", "DV", "DA", "Q", "Opt", "MaxLen", "TU", "AA"] where inh[k] == nil { if let v = n[k] { inh[k] = v } }
                node = n["Parent"]?.refValue.flatMap { f.dict(.ref($0)) }
                depth += 1
            }
            let name = (f.resolve(term["T"]).textValue ?? "Field").replacingOccurrences(of: ".", with: "_")
            return (termRef, name, inh)
        }

        /// A field that can take more boxes: itself when it already has kids; otherwise it is split into a new
        /// field (taking its place) and the box it was.
        var splits: [Int: PDFRef] = [:]
        func joinable(_ r: PDFRef) -> PDFRef {
            if let s = splits[r.num] { return s }
            var d = get(r).dictValue ?? PDFDict()
            if d["Kids"] != nil { return r }
            var field = PDFDict()
            for k in FormWriter.fieldKeys where d[k] != nil && k != "AA" { field[k] = d[k] }
            if let p = d["Parent"] { field["Parent"] = p }
            let nf = u.add(.null)
            field["Kids"] = .array([.ref(r)])
            for k in FormWriter.fieldKeys where k != "AA" && k != "DA" { d[k] = nil }
            d["Parent"] = .ref(nf)
            set(r, .dict(d))
            set(nf, .dict(field))
            // The new field takes the old one's place among its siblings.
            if let p = field["Parent"]?.refValue {
                var pd = get(p).dictValue ?? PDFDict()
                pd["Kids"] = .array((pd["Kids"]?.arrayValue ?? []).map { $0.refValue?.num == r.num ? .ref(nf) : $0 })
                set(p, .dict(pd))
            } else {
                acro["Fields"] = .array((f.array(acro["Fields"]) ?? []).map { $0.refValue?.num == r.num ? .ref(nf) : $0 })
                acroChanged = true
            }
            splits[r.num] = nf
            return nf
        }
        func appendKid(_ field: PDFRef, _ kid: PDFRef) {
            var d = get(field).dictValue ?? PDFDict()
            d["Kids"] = .array((d["Kids"]?.arrayValue ?? []) + [.ref(kid)])
            set(field, .dict(d))
        }

        func finish() -> Data {
            if namesChanged {
                if let r = namesRef { set(r, .dict(names)) } else { catalog["Names"] = .dict(names) }
            }
            if acroChanged {
                if let r = acroRef { set(r, .dict(acro)) } else { catalog["AcroForm"] = .dict(acro) }
            }
            if (namesChanged && namesRef == nil) || (acroChanged && acroRef == nil), let cr = f.catalogRef { set(cr, .dict(catalog)) }
            for (n, o) in objects { u.replace(PDFRef(n, f.generation(of: n)), with: o) }
            return u.data()
        }
    }
}
