import Foundation
import CoreGraphics

/// Writes form changes as an incremental update (the original bytes and any signatures over them stay): filled
/// values with fresh appearances, new or changed fields, deleted fields, calculation order; also flattening and
/// removing fields.
public enum FormWriter {
    public struct Changes {
        /// New values by field name.
        public var values: [String: FieldValue] = [:]
        /// Fields to create (ref nil) or rewrite (ref set) with every property they carry.
        public var upserts: [FormField] = []
        /// Names of fields to delete with their widgets.
        public var deletions: [String] = []
        /// A new calculation order (field names), or nil to keep it.
        public var calculationOrder: [String]? = nil
        /// Text (and colour) shown by custom format scripts, so the saved look matches the screen.
        public var display: [String: (String, [Double]?)] = [:]
        /// New tab order per page (T-A5.47).
        public var tabOrder: [Int: TabOrder] = [:]
        public init(values: [String: FieldValue] = [:], upserts: [FormField] = [], deletions: [String] = [], calculationOrder: [String]? = nil) {
            self.values = values; self.upserts = upserts; self.deletions = deletions; self.calculationOrder = calculationOrder
        }
        public var isEmpty: Bool { values.isEmpty && upserts.isEmpty && deletions.isEmpty && calculationOrder == nil && tabOrder.isEmpty }
        var designs: Bool { !upserts.isEmpty || !deletions.isEmpty || calculationOrder != nil || !tabOrder.isEmpty }
    }

    /// Keys of field and widget dictionaries this writer manages when rewriting a field; others are kept.
    static let fieldKeys: Swift.Set<String> = ["FT", "Ff", "T", "TU", "TM", "V", "DV", "DA", "Q", "Opt", "MaxLen", "TI", "RV", "AA"]
    static let widgetKeys: Swift.Set<String> = ["Rect", "F", "MK", "BS", "Border", "H", "AS", "AP", "A", "AA"]

    public static func apply(_ ch: Changes, to file: PDFFile, name: String = "", producer: String) throws -> Data {
        if let sec = file.security, !sec.isOwner {
            if ch.designs, !(sec.canAnnotate && sec.canModify) { throw PageToolError.notAllowed(name, "changing form fields") }
            if !ch.values.isEmpty, !sec.canFillForms { throw PageToolError.notAllowed(name, "filling in forms") }
        }
        let f = try AnnotationWriter.writable(file, producer: producer)
        let w = try Work(f)
        w.display = ch.display
        let form = FormReader.read(f)
        var fields = Dictionary(form.fields.map { ($0.name, $0) }, uniquingKeysWith: { a, _ in a })

        for n in ch.deletions { if let fl = fields[n] { w.delete(fl); fields[n] = nil } }
        for var fl in ch.upserts {
            if let v = ch.values[fl.name] { fl.value = v }
            if fl.ref == nil { fields[fl.name] = w.create(fl) } else { w.rewrite(fl, old: fields[fl.name]); fields[fl.name] = fl }
        }
        for (n, v) in ch.values where !ch.upserts.contains(where: { $0.name == n }) {
            guard var fl = fields[n] else { continue }
            fl.value = v
            w.setValue(fl)
            fields[n] = fl
        }
        if let order = ch.calculationOrder {
            let refs = order.compactMap { fields[$0]?.ref }.map { PDFObject.ref($0) }
            w.acro["CO"] = refs.isEmpty ? nil : .array(refs)
        }
        for (p, order) in ch.tabOrder where p < f.pageCount {
            guard let pr = f.pages[p].ref else { continue }
            if case .manual(let refs) = order {
                // The stored order is the order of /Annots: the listed widgets first, in order, then the rest.
                let current = w.pageAnnots(p)
                let listed = refs.compactMap { r in current.first { $0.refValue?.num == r.num } }
                w.annots[p] = listed + current.filter { a in !refs.contains { $0.num == a.refValue?.num } }
            }
            var raw = w.dict(pr)
            raw["Tabs"] = order.tabsName.map { .name($0) }
            w.set(pr, raw)
        }
        w.finish()
        return w.u.data()
    }

    /// Sets every field back to its default value (names nil = all; `exclude` inverts the list).
    public static func reset(_ file: PDFFile, names: [String]? = nil, exclude: Bool = false, name: String = "", producer: String) throws -> Data? {
        let form = FormReader.read(file)
        var values: [String: FieldValue] = [:]
        for fl in form.fields where fl.kind != .pushButton && fl.kind != .signature {
            let listed = names.map { l in l.contains(fl.name) || l.contains { fl.name.hasPrefix($0 + ".") } } ?? true
            guard names == nil || listed != exclude else { continue }
            let target: FieldValue = fl.defaultValue == .none && fl.kind.isButton ? .state("Off") : fl.defaultValue
            if fl.value != target { values[fl.name] = target }
        }
        // Image fields lose their picture too (T-A5.42).
        let pictures = form.fields.filter { fl in
            fl.kind == .pushButton && fl.widgets.contains(where: \.hasIcon) && fl.script(.mouseUp)?.contains("buttonImportIcon") == true
                && (names == nil || (names!.contains(fl.name) || names!.contains { fl.name.hasPrefix($0 + ".") }) != exclude)
        }.map(\.name)
        guard !values.isEmpty || !pictures.isEmpty else { return nil }
        var data = values.isEmpty ? nil : try apply(Changes(values: values), to: file, name: name, producer: producer)
        for p in pictures {
            let current = try data.map { try PDFFile(data: $0) } ?? file
            data = try setButtonImage(current, field: p, image: nil, name: name, producer: producer)
        }
        return data
    }

    /// Puts a picture into a push button (an image field, T-A5.75): an image file's bytes or a PDF (first page),
    /// fitted into the box with its proportions kept. nil clears the picture, so the button shows its caption again.
    public static func setButtonImage(_ file: PDFFile, field fname: String, image: Data?, name: String = "", producer: String) throws -> Data {
        if let sec = file.security, !sec.isOwner, !sec.canFillForms { throw PageToolError.notAllowed(name, "filling in forms") }
        let f = try AnnotationWriter.writable(file, producer: producer)
        let w = try Work(f)
        guard let fl = FormReader.read(f).field(named: fname), fl.kind == .pushButton else { throw PageToolError.invalid("“\(fname)” isn’t a button") }
        var icon: PDFRef?
        if let image {
            let pdf: Data
            if image.starts(with: Array("%PDF".utf8)) {
                guard let p = CGDataProvider(data: image as CFData), let doc = CGPDFDocument(p), let page = doc.page(at: 1) else {
                    throw PageToolError.invalid("the picture can’t be read")
                }
                pdf = StampLibrary.pagePDF(page)
            } else {
                guard let p = try? StampLibrary.asPDF(image) else { throw PageToolError.invalid("the picture can’t be read") }
                pdf = p
            }
            guard let size = StampLibrary.pageSize(pdf) else { throw PageToolError.invalid("the picture can’t be read") }
            let box = CGRect(origin: .zero, size: size)
            let r = try FormImport.add(AppearanceBuilder.Result(pdf: pdf, bbox: box, matrix: .identity), to: w.u)
            w.iconBoxes[r.num] = box
            icon = r
        }
        for wd in fl.widgets {
            guard let wref = wd.ref ?? (fl.widgets.count == 1 ? fl.ref : nil) else { continue }
            var d = w.dict(wref)
            var mk = f.dict(d["MK"]) ?? PDFDict()
            mk["I"] = icon.map { .ref($0) }
            mk["IF"] = nil
            // Label-only buttons switch to icon-only; other layouts keep their caption next to the picture.
            if icon != nil, (mk["TP"]?.intValue ?? 0) == 0 { mk["TP"] = .int(1) } else if icon == nil, mk["TP"]?.intValue == 1 { mk["TP"] = nil }
            d["MK"] = .dict(mk)
            w.set(wref, d)
            w.appearance(fl, wd)
        }
        w.finish()
        return w.u.data()
    }

    /// A copy for printing form field data only (T-A5.64): every page blank except its field boxes, so the values
    /// can be printed onto pre-printed paper. Comments are left out.
    public static func fieldsOnly(_ file: PDFFile, producer: String) throws -> Data {
        let f = try AnnotationWriter.writable(file, producer: producer)
        let u = try PDFIncrementalUpdate(file: f)
        let empty = u.add(.stream(PDFDict(), Data()))
        for p in f.pages {
            guard let r = p.ref, var d = f.object(r).dictValue else { continue }
            d["Contents"] = .ref(empty)
            let widgets = (f.array(d["Annots"]) ?? []).filter { f.dict($0)?.name("Subtype") == "Widget" }
            d["Annots"] = widgets.isEmpty ? nil : .array(widgets)
            u.replace(r, with: .dict(d))
        }
        return u.data()
    }

    /// Clears the read-only flag of every field (T-A5.58). Needs the right to change fields.
    public static func clearReadOnly(_ file: PDFFile, name: String = "", producer: String) throws -> Data? {
        let form = FormReader.read(file)
        let ups = form.fields.filter(\.isReadOnly).map { fl -> FormField in var g = fl; g.flags.remove(.readOnly); return g }
        guard !ups.isEmpty else { return nil }
        return try apply(Changes(upserts: ups), to: file, name: name, producer: producer)
    }

    /// What flattening does with the fields it is given.
    public enum FieldFlatten: Sendable { case flatten, remove }

    /// Draws fields into the page content and removes them (`.flatten`), or removes them (`.remove`).
    /// names nil = all fields; pages nil = all pages. Returns nil when nothing changed.
    public static func flatten(_ file: PDFFile, names: Swift.Set<String>? = nil, pages: [Int]? = nil, mode: FieldFlatten = .flatten,
                               name: String = "", producer: String) throws -> Data? {
        if let sec = file.security, !sec.isOwner, !sec.canModify { throw PageToolError.notAllowed(name, "flattening form fields") }
        let f = try AnnotationWriter.writable(file, producer: producer)
        let form = FormReader.read(f)
        let targets = form.fields.filter { names?.contains($0.name) ?? true }
        let widgets = targets.flatMap { fl in fl.widgets.filter { pages?.contains($0.page) ?? true }.map { (fl, $0) } }
        guard !widgets.isEmpty else { return nil }
        let w = try Work(f)
        var counter = 0
        for pi in Swift.Set(widgets.map(\.1.page)).sorted() {
            var ops = ""
            var xobjects: [(String, PDFObject)] = []
            for (_, wd) in widgets where wd.page == pi {
                guard mode == .flatten, let ref = wd.ref, !wd.isHidden, wd.isPrintable, let raw = f.dict(.ref(ref)),
                      let (form, bbox, m) = appearanceForm(raw, file: f) else { continue }
                counter += 1
                let rn = "GPDFw\(counter)"
                xobjects.append((rn, .ref(form)))
                let tb = bbox.applying(m)
                guard tb.width > 0, tb.height > 0, wd.rect.width > 0, wd.rect.height > 0 else { continue }
                let sx = wd.rect.width / tb.width, sy = wd.rect.height / tb.height
                let tx = wd.rect.minX - tb.minX * sx, ty = wd.rect.minY - tb.minY * sy
                ops += "q \(n(sx)) 0 0 \(n(sy)) \(n(tx)) \(n(ty)) cm /\(rn) Do Q\n"
            }
            if !ops.isEmpty { w.drawOnPage(pi, ops: ops, xobjects: xobjects) }
        }
        // Remove the widgets (and the fields left with none).
        let pageSet = pages.map(Swift.Set.init)
        for fl in targets {
            let gone = fl.widgets.filter { pageSet?.contains($0.page) ?? true }
            if gone.count == fl.widgets.count { w.delete(fl) } else { for g in gone { w.removeWidget(g, of: fl) } }
        }
        w.finish()
        return w.u.data()
    }

    static func n(_ v: CGFloat) -> String { PDFSerializer.number(Double(v)) }

    /// A widget's normal appearance as a form: ref, BBox and Matrix (the state /AS names for buttons).
    static func appearanceForm(_ raw: PDFDict, file f: PDFFile) -> (PDFRef, CGRect, CGAffineTransform)? {
        guard let ap = f.dict(raw["AP"]) else { return nil }
        var nObj = ap["N"]
        if case .dict(let states) = f.resolve(nObj), states["BBox"] == nil {
            guard let s = raw.name("AS"), let st = states[s] else { return nil }
            nObj = st
        }
        guard let r = nObj?.refValue, let sd = f.object(r).dictValue, let bb = AnnotationReader.rect(AnnotationReader.numbers(sd["BBox"], f)) else { return nil }
        let m = AnnotationReader.numbers(sd["Matrix"], f)
        return (r, bb, m.count == 6 ? CGAffineTransform(a: m[0], b: m[1], c: m[2], d: m[3], tx: m[4], ty: m[5]) : .identity)
    }

    // MARK: - The working state of one update

    final class Work {
        let f: PDFFile
        let u: PDFIncrementalUpdate
        var objects: [Int: PDFDict] = [:]
        var acro: PDFDict
        let acroRef: PDFRef?
        var catalog: PDFDict
        var topFields: [PDFObject]
        var annots: [Int: [PDFObject]] = [:]
        var fonts: [String: PDFObject] = [:]
        var baseFonts: [String: String] = [:]
        var drFonts: PDFDict
        var display: [String: (String, [Double]?)] = [:]
        /// Bounding boxes of button pictures added in this update (the file can't read them yet).
        var iconBoxes: [Int: CGRect] = [:]

        init(_ f: PDFFile) throws {
            self.f = f
            u = try PDFIncrementalUpdate(file: f)
            catalog = f.catalog
            acroRef = catalog["AcroForm"]?.refValue
            acro = f.dict(catalog["AcroForm"]) ?? PDFDict()
            topFields = f.array(acro["Fields"]) ?? []
            var dr = f.dict(acro["DR"]) ?? PDFDict()
            drFonts = f.dict(dr["Font"]) ?? PDFDict()
            if drFonts["Helv"] == nil { drFonts["Helv"] = .ref(u.add(.dict(FieldAppearance.helvetica))) }
            if drFonts["ZaDb"] == nil { drFonts["ZaDb"] = .ref(u.add(.dict(FieldAppearance.zapf))) }
            for (k, v) in drFonts.pairs {
                guard let fd = f.dict(v) ?? (k == "Helv" ? FieldAppearance.helvetica : k == "ZaDb" ? FieldAppearance.zapf : nil) else { continue }
                let base = fd.name("BaseFont") ?? ""
                let enc = f.resolve(fd["Encoding"]).nameValue
                let standard = ["Helvetica", "Times", "Courier"].contains { base.hasPrefix($0) } && fd.name("Subtype") == "Type1"
                if k == "ZaDb" || k == "Helv" || standard && (enc == "WinAnsiEncoding" || enc == nil) {
                    fonts[k] = v
                    baseFonts[k] = k == "Helv" ? "Helvetica" : base
                }
            }
            dr["Font"] = .dict(drFonts)
            acro["DR"] = .dict(dr)
            if acro["DA"] == nil { acro["DA"] = .text("/Helv 0 Tf 0 g") }
        }

        func dict(_ r: PDFRef) -> PDFDict { objects[r.num] ?? f.object(r).dictValue ?? PDFDict() }
        func set(_ r: PDFRef, _ d: PDFDict) { objects[r.num] = d }
        func pageAnnots(_ p: Int) -> [PDFObject] {
            if let a = annots[p] { return a }
            return f.array(f.pages[p].dict["Annots"]) ?? []
        }

        // Values

        func setValue(_ fl: FormField) {
            guard let ref = fl.ref else { return }
            var d = dict(ref)
            d["V"] = valueObject(fl)
            if fl.kind == .text, fl.flags.contains(.richText) { d["RV"] = nil }
            set(ref, d)
            for wd in fl.widgets { appearance(fl, wd) }
        }

        func valueObject(_ fl: FormField) -> PDFObject? {
            switch fl.value {
            case .none: return nil
            case .text(let s): return .text(s)
            case .state(let s): return .name(s.isEmpty ? "Off" : s)
            case .list(let l): return l.count == 1 ? .text(l[0]) : .array(l.map { .text($0) })
            }
        }

        /// Builds and stores the appearance of one widget (and its /AS for buttons).
        func appearance(_ fl: FormField, _ wd: FormWidget) {
            guard let wref = wd.ref ?? (fl.widgets.count == 1 ? fl.ref : nil) else { return }
            var d = dict(wref)
            var widget = wd
            if fl.kind == .checkBox || fl.kind == .radio {
                if widget.onState == nil { widget.onState = fl.kind == .radio ? "Choice\(fl.widgets.firstIndex(of: wd).map { $0 + 1 } ?? 1)" : "Yes" }
                let on = widget.onState!
                d["AS"] = .name(fl.value.text == on ? on : "Off")
            }
            if fl.kind == .pushButton, let icon = f.dict(d["MK"])?["I"]?.refValue, let ap = iconAppearance(icon, widget: widget) {
                d["AP"] = .dict(PDFDict([("N", .ref(ap))]))
                set(wref, d)
                return
            }
            let aps = FieldAppearance.build(fl, widget: widget, fonts: fonts, baseFonts: baseFonts, display: display[fl.name])
            var ap = PDFDict()
            func obj(_ s: FieldAppearance.Stream) -> PDFObject? {
                switch s {
                case .content(var sd, let data):
                    sd["Filter"] = .name("FlateDecode")
                    return .ref(u.add(.stream(sd, PDFFilters.deflate(data))))
                case .drawn(let r): return (try? FormImport.add(r, to: u)).map { .ref($0) }
                }
            }
            if let single = aps.single, aps.normal.count == 1 { ap["N"] = obj(single) }
            else {
                var nd = PDFDict(); for (k, v) in aps.normal.sorted(by: { $0.key < $1.key }) { nd[k] = obj(v) }
                ap["N"] = .dict(nd)
            }
            if !aps.down.isEmpty {
                if let s = aps.down[""], aps.down.count == 1 { ap["D"] = obj(s) }
                else { var dd = PDFDict(); for (k, v) in aps.down.sorted(by: { $0.key < $1.key }) { dd[k] = obj(v) }; ap["D"] = .dict(dd) }
            }
            d["AP"] = .dict(ap)
            set(wref, d)
        }

        /// A button's look with its picture: background and border as set, the picture fitted inside them.
        func iconAppearance(_ icon: PDFRef, widget wd: FormWidget) -> PDFRef? {
            let ib: CGRect
            if let b = iconBoxes[icon.num] { ib = b }
            else if let d = f.dict(.ref(icon)), let a = f.array(d["BBox"])?.compactMap({ f.resolve($0).numberValue }), a.count == 4 {
                ib = CGRect(x: min(a[0], a[2]), y: min(a[1], a[3]), width: abs(a[2] - a[0]), height: abs(a[3] - a[1]))
            } else { return nil }
            guard ib.width > 0, ib.height > 0 else { return nil }
            let size = FieldAppearance.boxSize(wd)
            let l = wd.look
            func n(_ v: Double) -> String { String(format: "%.4f", v) }
            var ops = "q\n"
            if let bg = l.backgroundColor, bg.count == 3 { ops += "\(n(bg[0])) \(n(bg[1])) \(n(bg[2])) rg 0 0 \(n(size.width)) \(n(size.height)) re f\n" }
            let bw = l.borderColor == nil ? 0 : l.borderWidth
            if let bc = l.borderColor, bc.count == 3, bw > 0 {
                ops += "\(n(bw)) w \(n(bc[0])) \(n(bc[1])) \(n(bc[2])) RG \(n(bw / 2)) \(n(bw / 2)) \(n(size.width - bw)) \(n(size.height - bw)) re S\n"
            }
            let inner = CGRect(origin: .zero, size: size).insetBy(dx: bw * 2, dy: bw * 2)
            if inner.width > 0, inner.height > 0 {
                let s = min(inner.width / ib.width, inner.height / ib.height)
                let tx = inner.midX - ib.width * s / 2 - ib.minX * s, ty = inner.midY - ib.height * s / 2 - ib.minY * s
                ops += "q \(n(inner.minX)) \(n(inner.minY)) \(n(inner.width)) \(n(inner.height)) re W n \(n(s)) 0 0 \(n(s)) \(n(tx)) \(n(ty)) cm /Icon Do Q\n"
            }
            ops += "Q\n"
            var sd = PDFDict()
            sd["Type"] = .name("XObject"); sd["Subtype"] = .name("Form")
            sd["BBox"] = .rect([0, 0, size.width, size.height].map(Double.init))
            if let m = FieldAppearance.matrix(wd, size) { sd["Matrix"] = .array(m.map { .real($0) }) }
            sd["Resources"] = .dict(PDFDict([("XObject", .dict(PDFDict([("Icon", .ref(icon))])))]))
            sd["Filter"] = .name("FlateDecode")
            return u.add(.stream(sd, PDFFilters.deflate(Data(ops.utf8))))
        }

        // Fields

        func fieldDict(_ fl: FormField, into d0: PDFDict, terminal: Bool = true) -> PDFDict {
            var d = d0
            d["FT"] = .name(fl.kind.fieldType)
            var flags = fl.flags
            switch fl.kind {
            case .radio: flags.insert(.radio); flags.remove(.pushButton)
            case .pushButton: flags.insert(.pushButton); flags.remove(.radio)
            case .checkBox: flags.remove(.radio); flags.remove(.pushButton)
            case .comboBox: flags.insert(.combo)
            case .listBox: flags.remove(.combo)
            default: break
            }
            d["Ff"] = flags.rawValue == 0 ? nil : .int(flags.rawValue)
            d["T"] = .text(fl.partialName)
            d["TU"] = fl.tooltip.flatMap { $0.isEmpty ? nil : .text($0) }
            d["TM"] = fl.mappingName.flatMap { $0.isEmpty ? nil : .text($0) }
            d["V"] = valueObject(fl)
            var dv = fl; dv.value = fl.defaultValue
            d["DV"] = valueObject(dv)
            d["DA"] = .text(fl.textStyle.da)
            d["Q"] = fl.alignment == .left ? nil : .int(fl.alignment.rawValue)
            d["MaxLen"] = fl.maxLength.map { .int($0) }
            d["TI"] = fl.topIndex == 0 ? nil : .int(fl.topIndex)
            d["PMD"] = fl.kind == .text ? fl.barcode.map { .dict($0.pmd) } : nil
            if fl.kind.isChoice || (fl.kind == .checkBox || fl.kind == .radio) && !fl.options.isEmpty {
                d["Opt"] = fl.options.isEmpty ? nil : .array(fl.options.map { o in
                    fl.kind.isChoice && o.export != o.display ? .array([.text(o.export), .text(o.display)]) : .text(fl.kind.isChoice ? o.display : o.export)
                })
            } else { d["Opt"] = nil }
            var aa = PDFDict()
            for t in [FieldTrigger.keystroke, .format, .validate, .calculate] { if let a = fl.actions[t] { aa[t.rawValue] = actionObject(a) } }
            d["AA"] = aa.isEmpty ? nil : .dict(aa)
            return d
        }

        func widgetDict(_ fl: FormField, _ wd: FormWidget, into d0: PDFDict, parent: PDFRef?) -> PDFDict {
            var d = d0
            d["Type"] = .name("Annot"); d["Subtype"] = .name("Widget")
            d["Rect"] = .rect([wd.rect.minX, wd.rect.minY, wd.rect.maxX, wd.rect.maxY].map(Double.init))
            d["F"] = .int(wd.flags)
            if wd.page < f.pageCount, let pr = f.pages[wd.page].ref { d["P"] = .ref(pr) }
            if let parent { d["Parent"] = .ref(parent) }
            var mk = PDFDict()
            let l = wd.look
            if let bc = l.borderColor { mk["BC"] = .array(bc.map { .real($0) }) }
            if let bg = l.backgroundColor { mk["BG"] = .array(bg.map { .real($0) }) }
            if l.rotation != 0 { mk["R"] = .int(l.rotation) }
            switch fl.kind {
            case .checkBox, .radio: mk["CA"] = .text(l.checkStyle.glyph)
            case .pushButton:
                if let old = f.dict(d0["MK"]) { for k in ["I", "RI", "IX", "IF"] { mk[k] = old[k] } }
                if let c = l.caption { mk["CA"] = .text(c) }
                if let c = l.rolloverCaption { mk["RC"] = .text(c) }
                if let c = l.downCaption { mk["AC"] = .text(c) }
                if l.layout != 0 { mk["TP"] = .int(l.layout) }
                d["H"] = l.highlight == "I" ? nil : .name(l.highlight)
            default: break
            }
            d["MK"] = mk.isEmpty ? nil : .dict(mk)
            var bs = PDFDict([("W", .real(l.borderColor == nil ? 0 : l.borderWidth)), ("S", .name(l.borderStyle.rawValue))])
            if l.borderStyle == .dashed { bs["D"] = .array(l.dash.map { .real($0) }) }
            d["BS"] = .dict(bs)
            d["Border"] = nil
            // Mouse and focus actions live on the widget.
            if wd == fl.widgets.first {
                d["A"] = fl.actions[.mouseUp].map(actionObject)
                // A merged field/widget dictionary keeps the field's value events in the same /AA.
                var aa = f.dict(d["AA"]) ?? PDFDict()
                for t in [FieldTrigger.mouseDown, .mouseEnter, .mouseExit, .focus, .blur] { aa[t.rawValue] = fl.actions[t].map(actionObject) }
                d["AA"] = aa.isEmpty ? nil : .dict(aa)
            }
            return d
        }

        func actionObject(_ a: FieldAction) -> PDFObject {
            var d = PDFDict([("Type", .name("Action"))])
            func list(_ names: [String]) -> PDFObject { .array(names.map { .text($0) }) }
            switch a {
            case .javaScript(let js): d["S"] = .name("JavaScript"); d["JS"] = .text(js)
            case .resetForm(let fs, let ex):
                d["S"] = .name("ResetForm")
                if !fs.isEmpty { d["Fields"] = list(fs) }
                if ex { d["Flags"] = .int(1) }
            case .submitForm(let url, let fs, let ex, let flags):
                d["S"] = .name("SubmitForm")
                d["F"] = .dict(PDFDict([("Type", .name("Filespec")), ("FS", .name("URL")), ("F", .text(url))]))
                if !fs.isEmpty { d["Fields"] = list(fs) }
                d["Flags"] = .int(ex ? flags | 1 : flags & ~1)
            case .hide(let fs, let h): d["S"] = .name("Hide"); d["T"] = list(fs); if !h { d["H"] = .bool(false) }
            case .named(let nm): d["S"] = .name("Named"); d["N"] = .name(nm)
            case .uri(let s): d["S"] = .name("URI"); d["URI"] = .string(Data(s.utf8), hex: false)
            case .goToPage(let p):
                d["S"] = .name("GoTo")
                if p < f.pageCount, let pr = f.pages[p].ref { d["D"] = .array([.ref(pr), .name("Fit")]) }
            case .launch(let s): d["S"] = .name("Launch"); d["F"] = .text(s)
            case .other(let raw): return .dict(raw)
            }
            return .dict(d)
        }

        func create(_ fl0: FormField) -> FormField {
            var fl = fl0
            // Parents for dotted names.
            let parts = fl.name.split(separator: ".").map(String.init)
            var parentRef: PDFRef? = nil
            var level = topFields
            for p in parts.dropLast() {
                if let existing = level.first(where: { f.resolve(f.dict($0)?["T"]).textValue == p || ($0.refValue.map { dict($0) }?["T"]?.textValue == p) }),
                   let r = existing.refValue {
                    parentRef = r
                    level = f.array(dict(r)["Kids"]) ?? []
                } else {
                    var pd = PDFDict([("T", .text(p)), ("Kids", .array([]))])
                    if let parentRef { pd["Parent"] = .ref(parentRef) }
                    let r = u.add(.dict(pd)); set(r, pd)
                    attach(r, to: parentRef)
                    parentRef = r
                    level = []
                }
            }
            let fieldRef = u.add(.null)
            fl.ref = fieldRef
            var fd = fieldDict(fl, into: PDFDict())
            if let parentRef { fd["Parent"] = .ref(parentRef) }
            if fl.widgets.count == 1 {
                fl.widgets[0].ref = fieldRef
                fd = widgetDict(fl, fl.widgets[0], into: fd, parent: nil)
                if let parentRef { fd["Parent"] = .ref(parentRef) }
                set(fieldRef, fd)
                addToPage(fieldRef, page: fl.widgets[0].page)
            } else {
                var kids: [PDFObject] = []
                for i in fl.widgets.indices {
                    let wr = u.add(.null)
                    fl.widgets[i].ref = wr
                    set(wr, widgetDict(fl, fl.widgets[i], into: PDFDict(), parent: fieldRef))
                    addToPage(wr, page: fl.widgets[i].page)
                    kids.append(.ref(wr))
                }
                fd["Kids"] = .array(kids)
                set(fieldRef, fd)
            }
            attach(fieldRef, to: parentRef)
            for wd in fl.widgets { appearance(fl, wd) }
            return fl
        }

        func attach(_ r: PDFRef, to parent: PDFRef?) {
            if let parent {
                var pd = dict(parent)
                pd["Kids"] = .array((f.array(pd["Kids"]) ?? []) + [.ref(r)])
                set(parent, pd)
            } else {
                topFields.append(.ref(r))
            }
        }

        func addToPage(_ r: PDFRef, page: Int) {
            guard page < f.pageCount else { return }
            annots[page] = pageAnnots(page) + [.ref(r)]
        }

        func rewrite(_ fl: FormField, old: FormField?) {
            guard let ref = fl.ref else { return }
            var fd = dict(ref)
            fd = fieldDict(fl, into: fd)
            set(ref, fd)
            var current = fl
            // Widgets removed from the field.
            if let old {
                for ow in old.widgets where !fl.widgets.contains(where: { $0.ref == ow.ref }) { removeWidget(ow, of: old) }
            }
            for (i, wd) in fl.widgets.enumerated() {
                if let wr = wd.ref {
                    if let oldW = old?.widgets.first(where: { $0.ref == wr }), oldW.page != wd.page {
                        annots[oldW.page] = pageAnnots(oldW.page).filter { $0.refValue?.num != wr.num }
                        addToPage(wr, page: wd.page)
                    }
                    let isMerged = wr == ref
                    set(wr, widgetDict(fl, wd, into: dict(wr), parent: isMerged ? nil : ref))
                    if isMerged { var d = dict(wr); if let p = fd["Parent"] { d["Parent"] = p }; set(wr, d) }
                } else {
                    // A new widget on an existing field: a merged field/widget dictionary is split first.
                    if dict(ref)["Subtype"] != nil, dict(ref).name("Subtype") == "Widget" { splitMerged(ref, &current) }
                    let wr = u.add(.null)
                    current.widgets[i].ref = wr
                    set(wr, widgetDict(fl, current.widgets[i], into: PDFDict(), parent: ref))
                    addToPage(wr, page: wd.page)
                    var pd = dict(ref)
                    pd["Kids"] = .array((f.array(pd["Kids"]) ?? []) + [.ref(wr)])
                    set(ref, pd)
                }
            }
            for wd in current.widgets { appearance(current, wd) }
        }

        /// Moves the widget part of a merged field/widget dictionary into its own kid.
        func splitMerged(_ ref: PDFRef, _ fl: inout FormField) {
            let d = dict(ref)
            var field = PDFDict(), widget = PDFDict()
            for (k, v) in d.pairs {
                if FormWriter.fieldKeys.contains(k) || k == "Parent" || k == "Kids" { field[k] = v } else { widget[k] = v }
            }
            let wr = u.add(.null)
            widget["Parent"] = .ref(ref)
            set(wr, widget)
            field["Kids"] = .array([.ref(wr)])
            set(ref, field)
            for i in fl.widgets.indices where fl.widgets[i].ref == ref { fl.widgets[i].ref = wr }
            for p in 0..<f.pageCount {
                let a = pageAnnots(p)
                if a.contains(where: { $0.refValue?.num == ref.num }) { annots[p] = a.map { $0.refValue?.num == ref.num ? .ref(wr) : $0 } }
            }
        }

        func removeWidget(_ wd: FormWidget, of fl: FormField) {
            guard let wr = wd.ref else { return }
            annots[wd.page] = pageAnnots(wd.page).filter { $0.refValue?.num != wr.num }
            if let fr = fl.ref, fr != wr {
                var d = dict(fr)
                d["Kids"] = .array((f.array(d["Kids"]) ?? []).filter { $0.refValue?.num != wr.num })
                set(fr, d)
            }
        }

        func delete(_ fl: FormField) {
            for wd in fl.widgets { if let wr = wd.ref { annots[wd.page] = pageAnnots(wd.page).filter { $0.refValue?.num != wr.num } } }
            guard let ref = fl.ref else { return }
            let d = dict(ref)
            if let parent = d["Parent"]?.refValue {
                var pd = dict(parent)
                let kids = (f.array(pd["Kids"]) ?? []).filter { $0.refValue?.num != ref.num }
                pd["Kids"] = .array(kids)
                set(parent, pd)
                if kids.isEmpty, pd["FT"] == nil {
                    // An empty parent goes too.
                    var gp = FormField(ref: parent, name: "", kind: .text); gp.widgets = []
                    delete(gp)
                }
            } else {
                topFields.removeAll { $0.refValue?.num == ref.num }
            }
            if let co = f.array(acro["CO"]) { acro["CO"] = .array(co.filter { $0.refValue?.num != ref.num }) }
        }

        /// Appends drawing operators to a page (wrapped so the old content can't leak its graphics state).
        func drawOnPage(_ pi: Int, ops: String, xobjects: [(String, PDFObject)]) {
            guard let pageRef = f.pages[pi].ref else { return }
            var raw = dict(pageRef)
            var res = f.dict(f.pages[pi].dict["Resources"]) ?? PDFDict()
            var xo = f.dict(res["XObject"]) ?? PDFDict()
            for (k, v) in xobjects { xo[k] = v }
            res["XObject"] = .dict(xo)
            raw["Resources"] = .dict(res)
            let pre = u.add(.stream(PDFDict(), Data("q\n".utf8)))
            let post = u.add(.stream(PDFDict([("Filter", .name("FlateDecode"))]), PDFFilters.deflate(Data(("\nQ\n" + ops).utf8))))
            var contents: [PDFObject] = [.ref(pre)]
            switch raw["Contents"] {
            case .array(let a)?: contents += a
            case .ref(let r)?: if case .array(let a) = f.object(r) { contents += a } else { contents.append(.ref(r)) }
            default: break
            }
            contents.append(.ref(post))
            raw["Contents"] = .array(contents)
            set(pageRef, raw)
        }

        func finish() {
            for (p, arr) in annots {
                guard p < f.pageCount, let pr = f.pages[p].ref else { continue }
                var raw = dict(pr)
                if let ar = raw["Annots"]?.refValue { u.replace(ar, with: .array(arr)) } else { raw["Annots"] = arr.isEmpty ? nil : .array(arr) }
                set(pr, raw)
            }
            acro["Fields"] = .array(topFields)
            // A static XFA form keeps a second copy of its fields that other apps would show instead of these
            // changes; once filled or edited here it becomes an ordinary form (T-A5.56, our decision).
            acro["XFA"] = nil
            if topFields.isEmpty { acro["NeedAppearances"] = nil }
            if let ar = acroRef { set(ar, acro) } else {
                let r = u.add(.dict(acro))
                catalog["AcroForm"] = .ref(r)
                if let cr = f.catalogRef { u.replace(cr, with: .dict(catalog)) }
            }
            for (num, d) in objects {
                let ref = PDFRef(num, f.generation(of: num))
                if case .stream(_, let data) = f.object(ref) { u.replace(ref, with: .stream(d, data)) } else { u.replace(ref, with: .dict(d)) }
            }
        }
    }
}
