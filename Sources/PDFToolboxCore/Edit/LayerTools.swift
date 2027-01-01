import CoreGraphics
import Foundation

/// Layers (optional content groups): list, add, change, delete, move content onto one, import pages as one, flatten
/// (T-A1.48, T-A1.49, T-A8.137, T-A8.200–T-A8.203).
public enum LayerTools {
    public struct Layer: Equatable, Sendable, Identifiable {
        /// Object number of the group in the file.
        public var id: Int
        public var name: String
        /// Shown when the file opens.
        public var on: Bool
        public var locked: Bool
        /// Usage: nil = follows "on"; otherwise the state when viewing, printing or exporting.
        public var view: Bool?
        public var print: Bool?
        public var export: Bool?
        public var intent: String
    }

    public struct Settings: Equatable, Sendable {
        public var name: String
        public var on = true
        public var locked = false
        public var view: Bool?
        public var print: Bool?
        public var export: Bool?
        public init(name: String) { self.name = name }
        public init(_ l: Layer) { name = l.name; on = l.on; locked = l.locked; view = l.view; print = l.print; export = l.export }
    }

    public static func list(_ f: PDFFile) -> [Layer] {
        guard let ocp = f.dict(f.catalog["OCProperties"]) else { return [] }
        let d = f.dict(ocp["D"])
        let off = Set((f.array(d?["OFF"]) ?? []).compactMap { $0.refValue?.num })
        let locked = Set((f.array(d?["Locked"]) ?? []).compactMap { $0.refValue?.num })
        let baseOff = d?.name("BaseState") == "OFF"
        let on = Set((f.array(d?["ON"]) ?? []).compactMap { $0.refValue?.num })
        func state(_ u: PDFDict?, _ key: String, _ sub: String) -> Bool? {
            guard let s = f.dict(u?[key])?.name(sub) else { return nil }
            return s == "ON"
        }
        return (f.array(ocp["OCGs"]) ?? []).compactMap { g in
            guard let r = g.refValue, let gd = f.dict(g) else { return nil }
            let u = f.dict(gd["Usage"])
            let intent = f.resolve(gd["Intent"]).nameValue ?? (f.array(gd["Intent"])?.compactMap { f.resolve($0).nameValue }.joined(separator: ", ")) ?? "View"
            return Layer(id: r.num, name: f.resolve(gd["Name"]).textValue ?? "", on: baseOff ? on.contains(r.num) : !off.contains(r.num),
                         locked: locked.contains(r.num), view: state(u, "View", "ViewState"), print: state(u, "Print", "PrintState"),
                         export: state(u, "Export", "ExportState"), intent: intent)
        }
    }

    static func usage(_ s: Settings) -> PDFDict? {
        var u = PDFDict()
        if let v = s.view { u["View"] = .dict(PDFDict([("ViewState", .name(v ? "ON" : "OFF"))])) }
        if let p = s.print { u["Print"] = .dict(PDFDict([("PrintState", .name(p ? "ON" : "OFF"))])) }
        if let e = s.export { u["Export"] = .dict(PDFDict([("ExportState", .name(e ? "ON" : "OFF"))])) }
        return u.isEmpty ? nil : u
    }

    /// Rebuilds OCProperties with these groups (existing ones by number, new ones by reference) and their states.
    static func properties(_ f: PDFFile, groups: [(PDFObject, Settings)]) -> PDFObject {
        let old = f.dict(f.catalog["OCProperties"])
        var d = f.dict(old?["D"]) ?? PDFDict()
        let refs = groups.map(\.0)
        d["BaseState"] = nil
        d["ON"] = .array(groups.filter { $0.1.on }.map(\.0))
        d["OFF"] = .array(groups.filter { !$0.1.on }.map(\.0))
        let locked = groups.filter { $0.1.locked }.map(\.0)
        d["Locked"] = locked.isEmpty ? nil : .array(locked)
        // The panel order: the old order for groups still there, new ones at the end.
        let kept = Set(refs.compactMap { $0.refValue?.num }.filter { $0 > 0 })
        func prune(_ o: PDFObject) -> PDFObject? {
            if let r = o.refValue, f.dict(o)?.name("Type") == "OCG" { return kept.contains(r.num) ? o : nil }
            if let a = f.array(o) {
                let inner = a.compactMap { prune($0) }
                return inner.isEmpty || (inner.count == 1 && inner[0].stringData != nil) ? nil : .array(inner)
            }
            return o
        }
        var order = (f.array(d["Order"]) ?? []).compactMap { prune($0) }
        let inOrder = Set(flatRefs(f, .array(order)))
        for r in refs where !(r.refValue.map { inOrder.contains($0.num) } ?? false) { order.append(r) }
        d["Order"] = .array(order)
        // Automatic states for groups whose viewing and printing differ.
        let viewG = groups.filter { $0.1.view != nil }.map(\.0), printG = groups.filter { $0.1.print != nil }.map(\.0)
        var asList: [PDFObject] = []
        if !viewG.isEmpty { asList.append(.dict(PDFDict([("Event", .name("View")), ("OCGs", .array(viewG)), ("Category", .array([.name("View")]))]))) }
        if !printG.isEmpty { asList.append(.dict(PDFDict([("Event", .name("Print")), ("OCGs", .array(printG)), ("Category", .array([.name("Print")]))]))) }
        d["AS"] = asList.isEmpty ? nil : .array(asList)
        d["RBGroups"] = (f.array(d["RBGroups"]) ?? []).isEmpty ? nil : .array((f.array(d["RBGroups"]) ?? []).compactMap { prune($0) })
        var ocp = old ?? PDFDict()
        ocp["OCGs"] = .array(refs)
        ocp["D"] = .dict(d)
        ocp["Configs"] = nil
        return .dict(ocp)
    }
    static func flatRefs(_ f: PDFFile, _ o: PDFObject) -> [Int] {
        if let r = o.refValue, f.dict(o)?.name("Type") == "OCG" { return [r.num] }
        if let a = f.array(o) { return a.flatMap { flatRefs(f, $0) } }
        return []
    }

    /// New, changed and removed layers in one pass. `changes` keys are existing layers' ids.
    public static func update(_ f: PDFFile, changes: [Int: Settings] = [:], adding new: [Settings] = [], removing: Set<Int> = [],
                              removeContent: Bool = false, producer: String) throws -> Data {
        try PageJob.check(f, name: "", modify: true)
        let c = PDFComposer.wholeDocument(f, producer: producer)
        var groups: [(PDFObject, Settings)] = []
        for l in list(f) where !removing.contains(l.id) { groups.append((.ref(PDFRef(l.id)), changes[l.id] ?? Settings(l))) }
        for s in new {
            var d = PDFDict([("Type", .name("OCG")), ("Name", .text(s.name))])
            if let u = usage(s) { d["Usage"] = .dict(u) }
            groups.append((.ref(c.add(.dict(d))), s))
        }
        // Names and usage of changed groups.
        if !changes.isEmpty {
            let prior = c.objectTransform
            c.objectTransform = { file, num, obj in
                let o = prior?(file, num, obj) ?? obj
                guard file === f, let s = changes[num], var d = o.dictValue, d.name("Type") == "OCG" else { return o }
                d["Name"] = .text(s.name)
                if let u = usage(s) { var old = f.dict(d["Usage"]) ?? PDFDict(); for (k, v) in u.pairs { old[k] = v }; d["Usage"] = .dict(old) }
                else if var old = f.dict(d["Usage"]) { for k in ["View", "Print", "Export"] { old[k] = nil }; d["Usage"] = old.isEmpty ? nil : .dict(old) }
                return .dict(d)
            }
        }
        if groups.isEmpty { c.dropCatalogKeys.insert("OCProperties") } else { c.catalogExtras["OCProperties"] = properties(f, groups: groups) }
        if !removing.isEmpty { try strip(f, groups: removing, removeContent: removeContent, composer: c) }
        return try c.write()
    }

    /// Takes the layer markers for some groups out of every page; their content goes too when asked.
    static func strip(_ f: PDFFile, groups: Set<Int>, removeContent: Bool, composer c: PDFComposer) throws {
        func inGroup(_ o: PDFObject?) -> Bool {
            guard let o else { return false }
            if let r = o.refValue, groups.contains(r.num) { return true }
            if let d = f.dict(o), d.name("Type") == "OCMD" {
                let members = f.array(d["OCGs"]) ?? [d["OCGs"]].compactMap { $0 }
                return members.contains { $0.refValue.map { groups.contains($0.num) } ?? false }
            }
            return false
        }
        for i in 0..<f.pageCount {
            let res = f.dict(f.pages[i].dict["Resources"])
            let props = f.dict(res?["Properties"])
            let xobjects = f.dict(res?["XObject"])
            let ops = PDFContent.tokenize(try f.pageContent(i))
            var out: [PDFContent.Op] = []
            var depth: [Bool] = []   // marked-content stack: true = one of the removed groups
            var changed = false
            for op in ops {
                let hidden = depth.contains(true)
                switch op.name {
                case "BDC":
                    let isOC = op.operands.first?.nameValue == "OC"
                    let target = op.operands.count > 1 ? (op.operands[1].nameValue.flatMap { props?[$0] } ?? op.operands[1]) : nil
                    let ours = isOC && inGroup(target)
                    depth.append(ours)
                    if ours { out.append(PDFContent.Op("BMC", [.name("GPDFLayerRemoved")])); changed = true } else { out.append(op) }
                case "BMC": depth.append(false); out.append(op)
                case "EMC": _ = depth.popLast(); out.append(op)
                case "Tj", "TJ", "sh", "BI", "'", "\"", "S", "s", "f", "F", "f*", "B", "B*", "b", "b*":
                    guard hidden && removeContent else { out.append(op); continue }
                    changed = true
                    if op.name == "'" || op.name == "\"" { out.append(PDFContent.Op("T*", [])) }
                    else if !["Tj", "TJ", "sh", "BI"].contains(op.name) { out.append(PDFContent.Op("n", [])) }
                case "Do":
                    let name = op.operands.first?.nameValue
                    let xo = name.flatMap { f.dict(xobjects?[$0]) }
                    if removeContent && (hidden || inGroup(xo?["OC"])) { changed = true } else { out.append(op) }
                default: out.append(op)
                }
            }
            if changed { c.pages[i].replacementContent = PDFContent.serialize(out) }
            // Annotations in a removed group.
            if removeContent, let annots = f.array(f.pages[i].dict["Annots"]) {
                for a in annots { if let r = a.refValue, inGroup(f.dict(a)?["OC"]) { c.pages[i].dropAnnotationRefs.insert(r.num) } }
            }
        }
        // Forms that point at a removed group lose the pointer (the drawing stays, always shown) when content stays.
        if !removeContent {
            let prior = c.objectTransform
            c.objectTransform = { file, num, obj in
                let o = prior?(file, num, obj) ?? obj
                guard file === f, case .stream(var d, let data) = o, inGroup(d["OC"]) else {
                    if file === f, var d = o.dictValue, inGroup(d["OC"]) { d["OC"] = nil; return .dict(d) }
                    return o
                }
                d["OC"] = nil
                return .stream(d, data)
            }
        }
    }

    /// Every layer's content shown or left out by its current state, and no layers left (T-A8.142 flatten layers).
    public static func flatten(_ f: PDFFile, producer: String) throws -> Data {
        try PageJob.check(f, name: "", modify: true)
        let layers = list(f)
        guard !layers.isEmpty else { return try PDFComposer.wholeDocument(f, producer: producer).write() }
        let c = PDFComposer.wholeDocument(f, producer: producer)
        c.dropCatalogKeys.insert("OCProperties")
        let hidden = Set(layers.filter { !$0.on }.map(\.id)), shown = Set(layers.filter(\.on).map(\.id))
        if !hidden.isEmpty { try strip(f, groups: hidden, removeContent: true, composer: c) }
        // Shown groups lose their markers too (a second pass over the result keeps the code simple).
        let first = try c.write()
        let g = try PDFFile(data: first)
        let c2 = PDFComposer.wholeDocument(g, producer: producer)
        c2.dropCatalogKeys.insert("OCProperties")
        let left = Set(list(g).map(\.id))
        _ = shown
        // After the first pass the catalogue no longer lists groups; find the ones pages still point at.
        var refs = left
        for i in 0..<g.pageCount {
            for (_, v) in g.dict(g.dict(g.pages[i].dict["Resources"])?["Properties"])?.pairs ?? [] { if let r = v.refValue, g.dict(v)?.name("Type") == "OCG" { refs.insert(r.num) } }
        }
        try strip(g, groups: refs, removeContent: false, composer: c2)
        return try c2.write()
    }

    /// Puts page objects on a layer (an existing one by id, or a new one) (T-A8.137).
    public static func move(_ f: PDFFile, page: Int, objects: Set<Int>, to layer: Int?, newLayer: Settings? = nil, producer: String) throws -> Data {
        try PageJob.check(f, name: "", modify: true)
        let c = PDFComposer.wholeDocument(f, producer: producer)
        var target: PDFObject
        var groups: [(PDFObject, Settings)] = list(f).map { (.ref(PDFRef($0.id)), Settings($0)) }
        if let layer { target = .ref(PDFRef(layer)) } else {
            let s = newLayer ?? Settings(name: L("Layer"))
            var d = PDFDict([("Type", .name("OCG")), ("Name", .text(s.name))])
            if let u = usage(s) { d["Usage"] = .dict(u) }
            target = .ref(c.add(.dict(d)))
            groups.append((target, s))
            c.catalogExtras["OCProperties"] = properties(f, groups: groups)
        }
        var w = PageEditor.Writer(file: f, page: page, model: try PageObjects.read(f, page: page), composer: c)
        try w.apply(.layer(objects, target))
        try w.finish()
        return try c.write()
    }

    /// Pages of another file placed on pages of this one as a layer (T-A1.49, T-A8.203).
    public struct Import: Equatable, Sendable {
        public var sourcePages: [Int] = [0]
        /// Target pages; source pages repeat over them in order (the last one repeats when `repeatLast`).
        public var pages: [Int] = []
        public var repeatLast = true
        public var layer = Settings(name: L("Imported"))
        public var opacity = 1.0
        public var scale = 1.0
        public var rotation = 0.0
        /// Offset from the bottom-left corner, in points.
        public var offset = CGSize.zero
        public init() {}
    }
    public static func importLayer(_ f: PDFFile, from other: PDFFile, options o: Import, producer: String) throws -> Data {
        try PageJob.check(f, name: "", modify: true)
        guard !o.sourcePages.isEmpty, o.sourcePages.allSatisfy({ $0 >= 0 && $0 < other.pageCount }) else { throw PageEditError.notFound }
        let c = PDFComposer.wholeDocument(f, producer: producer)
        var d = PDFDict([("Type", .name("OCG")), ("Name", .text(o.layer.name))])
        if let u = usage(o.layer) { d["Usage"] = .dict(u) }
        let group = c.add(.dict(d))
        c.catalogExtras["OCProperties"] = properties(f, groups: list(f).map { (.ref(PDFRef($0.id)), Settings($0)) } + [(.ref(group), o.layer)])
        var gsRef: PDFRef?
        if o.opacity < 1 { gsRef = c.add(.dict(PDFDict([("Type", .name("ExtGState")), ("CA", PageEditor.num(o.opacity)), ("ca", PageEditor.num(o.opacity))]))) }
        let targets = o.pages.isEmpty ? Array(0..<f.pageCount) : o.pages
        for (k, p) in targets.enumerated() where p >= 0 && p < f.pageCount {
            guard k < o.sourcePages.count || o.repeatLast else { continue }
            let sp = o.sourcePages[min(k, o.sourcePages.count - 1)]
            let form = try c.formXObject(other, page: sp)
            let box = f.cropBox(p), sb = other.cropBox(sp)
            // Scale and rotate about the source page's centre, then put its corner at the offset.
            let w = (sb[2] - sb[0]) * o.scale, h = (sb[3] - sb[1]) * o.scale
            var t = CGAffineTransform(translationX: box[0] + o.offset.width + w / 2, y: box[1] + o.offset.height + h / 2)
            t = t.rotated(by: o.rotation * .pi / 180).scaledBy(x: o.scale, y: o.scale)
            t = t.translatedBy(x: -(sb[0] + sb[2]) / 2, y: -(sb[1] + sb[3]) / 2)
            var ops: [PDFContent.Op] = [PDFContent.Op("BDC", [.name("OC"), .name("GPDFImpOC")]), PDFContent.Op("q", [])]
            if gsRef != nil { ops.append(PDFContent.Op("gs", [.name("GPDFImpGS")])) }
            ops += [PDFContent.Op("cm", PageEditor.matrix(t).map { PageEditor.num($0) }), PDFContent.Op("Do", [.name("GPDFImpFm")]),
                    PDFContent.Op("Q", []), PDFContent.Op("EMC", [])]
            c.pages[p].overlay = (c.pages[p].overlay ?? Data()) + PDFContent.serialize(ops)
            var res = c.pages[p].extraResources ?? PDFDict()
            func put(_ cat: String, _ n: String, _ v: PDFObject) { var s = res[cat]?.dictValue ?? PDFDict(); s[n] = v; res[cat] = .dict(s) }
            put("XObject", "GPDFImpFm", .ref(form))
            put("Properties", "GPDFImpOC", .ref(group))
            if let gsRef { put("ExtGState", "GPDFImpGS", .ref(gsRef)) }
            c.pages[p].extraResources = res
        }
        return try c.write()
    }
}
