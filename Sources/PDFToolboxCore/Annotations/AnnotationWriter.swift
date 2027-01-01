import Foundation
import CoreGraphics

/// Writes comment changes into a file as an incremental update (the original bytes, and any signatures over them,
/// stay as they are). Also flattens comments into the page and removes them.
public enum AnnotationWriter {
    public struct Changes {
        public var upserts: [Annotation] = []
        public var deletions: [Annotation] = []
        public init(upserts: [Annotation] = [], deletions: [Annotation] = []) { self.upserts = upserts; self.deletions = deletions }
        public var isEmpty: Bool { upserts.isEmpty && deletions.isEmpty }
    }

    /// Kinds that get a pop-up window for their note text.
    static let popupKinds: Set<AnnotKind> = [.note, .highlight, .underline, .squiggly, .strikeOut, .caret, .square, .circle,
                                             .line, .polygon, .polyLine, .ink, .stamp, .fileAttachment, .sound]

    /// Keys this writer manages; everything else in an existing dictionary is kept.
    static let managed: Set<String> = ["Type", "Subtype", "Rect", "NM", "Contents", "T", "Subj", "CreationDate", "M", "F", "C", "IC",
                                       "CA", "BM", "BS", "Border", "BE", "LE", "L", "Vertices", "InkList", "QuadPoints", "LL", "LLE",
                                       "LLO", "Cap", "CP", "CL", "IT", "DA", "DS", "Q", "RC", "Name", "Rotate", "RD", "State",
                                       "StateModel", "IRT", "RT", "Measure", "P", "Popup", "Open", "GPDFPressure", "GPDFDetail"]

    /// A file opened for writing: a damaged file is rewritten first (it can't take an update), then unlocked again.
    static func writable(_ file: PDFFile, producer: String) throws -> PDFFile {
        if try PDFIncrementalUpdate(file: file).canAppend { return file }
        var o = PageJob.Options(); o.primary = file
        let fixed = try PDFFile(data: PageJob(producer: producer).write((0..<file.pageCount).map { OutPage(file, $0) }, options: o))
        guard fixed.unlock(like: file) else { throw PageToolError.invalid("The repaired file could not be reopened.") }
        return fixed
    }

    static func checkAllowed(_ file: PDFFile, name: String) throws {
        if let sec = file.security, !sec.isOwner, !sec.canAnnotate { throw PageToolError.notAllowed(name, "adding or changing comments") }
    }

    public static func apply(_ ch: Changes, to file: PDFFile, name: String = "", producer: String, now: Date = Date()) throws -> Data {
        try checkAllowed(file, name: name)
        let f = try writable(file, producer: producer)
        let u = try PDFIncrementalUpdate(file: f)
        let existing = AnnotationReader.read(f)
        var refByID: [String: PDFRef] = [:]
        for a in existing { if let r = a.ref { refByID[a.id] = r } }

        // Refs for new comments first, so replies can point at parents saved in the same change.
        var upserts = ch.upserts
        for i in upserts.indices {
            if upserts[i].ref == nil {
                let r = u.add(.null)
                upserts[i].ref = r
                refByID[upserts[i].id] = r
            }
        }

        // Comments to remove: the ones asked for, their pop-ups and every reply under them.
        var deleteRefs = Set(ch.deletions.compactMap { $0.ref?.num } + ch.deletions.compactMap { refByID[$0.id]?.num })
        var grew = true
        while grew {
            grew = false
            for a in existing { if let r = a.ref, !deleteRefs.contains(r.num), let p = a.inReplyTo.flatMap({ refByID[$0] }), deleteRefs.contains(p.num) {
                deleteRefs.insert(r.num); grew = true } }
        }

        var pages = Set(upserts.map(\.page))
        for a in existing where a.ref.map({ deleteRefs.contains($0.num) }) == true { pages.insert(a.page) }

        for pi in pages.sorted() {
            guard pi < f.pageCount, let pageRef = f.pages[pi].ref, var rawPage = f.object(pageRef).dictValue else { continue }
            let annotsObj = rawPage["Annots"]
            var arr = f.array(annotsObj) ?? []
            // Remove deleted comments and their pop-ups.
            var popupOf: [Int: Int] = [:]
            for item in arr { if let r = item.refValue, let d = f.dict(item), let p = d["Popup"]?.refValue { popupOf[r.num] = p.num } }
            let deletedPopups = Set(deleteRefs.compactMap { popupOf[$0] })
            arr.removeAll { item in
                guard let r = item.refValue else { return false }
                return deleteRefs.contains(r.num) || deletedPopups.contains(r.num)
            }
            let media = f.mediaBox(pi)
            for var a in upserts where a.page == pi {
                guard let ref = a.ref else { continue }
                if a.id.hasPrefix("ref:") || a.id.hasPrefix("p\(pi)-") { a.id = Annotation.newID() }
                let isNew = !arr.contains { $0.refValue?.num == ref.num }
                var popupRef = a.raw["Popup"]?.refValue
                if let k = a.kind, popupKinds.contains(k), !a.isStatusReply, a.inReplyTo == nil || a.replyType == "Group" {
                    let pr = a.popupRect ?? CGRect(x: min(media[2] - 190, a.rect.maxX + 12), y: max(media[1], a.rect.maxY - 120), width: 180, height: 120)
                    var pd = (popupRef.flatMap { f.object($0).dictValue }) ?? PDFDict()
                    pd["Type"] = .name("Annot"); pd["Subtype"] = .name("Popup")
                    pd["Rect"] = .rect([pr.minX, pr.minY, pr.maxX, pr.maxY])
                    pd["Parent"] = .ref(ref); pd["Open"] = .bool(a.popupOpen); pd["F"] = .int(28)
                    if let p = popupRef { u.replace(p, with: .dict(pd)) } else {
                        let p = u.add(.dict(pd)); popupRef = p; arr.append(.ref(p))
                    }
                }
                let irt = a.inReplyTo.flatMap { refByID[$0] }
                let d = try dictionary(a, pageRef: pageRef, popup: popupRef, irt: irt, now: now, update: u)
                u.replace(ref, with: .dict(d))
                if isNew { arr.append(.ref(ref)) }
            }
            if let r = annotsObj?.refValue {
                u.replace(r, with: .array(arr))
            } else {
                rawPage["Annots"] = arr.isEmpty ? nil : .array(arr)
                u.replace(pageRef, with: .dict(rawPage))
            }
        }
        return u.data()
    }

    /// The dictionary of one comment, with a new appearance when it needs one.
    static func dictionary(_ a: Annotation, pageRef: PDFRef?, popup: PDFRef?, irt: PDFRef?, now: Date, update u: PDFIncrementalUpdate?) throws -> PDFDict {
        var d = PDFDict()
        for (k, v) in a.raw.pairs where !managed.contains(k) && k != "AP" && k != "AS" { d[k] = v }
        func str(_ s: String) -> PDFObject { .string(PDFText.encode(s), hex: false) }
        func nums(_ p: [CGPoint]) -> PDFObject { .array(p.flatMap { [PDFObject.real($0.x), .real($0.y)] }) }
        d["Type"] = .name("Annot")
        d["Subtype"] = .name(a.subtype)
        d["Rect"] = .rect([a.rect.minX, a.rect.minY, a.rect.maxX, a.rect.maxY])
        d["NM"] = str(a.id)
        if let p = pageRef { d["P"] = .ref(p) }
        if !a.contents.isEmpty { d["Contents"] = str(a.contents) }
        // The line under a dynamic stamp (name and time), so the stamp keeps it when it is redrawn.
        if let s = a.stampDetail, !s.isEmpty { d["GPDFDetail"] = str(s) }
        if !a.author.isEmpty { d["T"] = str(a.author) }
        if !a.subject.isEmpty { d["Subj"] = str(a.subject) }
        d["CreationDate"] = str(PDFDate.format(a.created ?? now))
        d["M"] = str(PDFDate.format(now))
        d["F"] = .int(a.flags)
        if let c = a.color { d["C"] = c.pdf } else if a.kind == .freeText || a.kind?.isBoxed == true { d["C"] = .array([]) }
        if let c = a.interior { d["IC"] = c.pdf }
        if a.opacity < 1 { d["CA"] = .real(a.opacity) }
        if let bm = a.blendMode { d["BM"] = .name(bm) }
        if let it = a.intent { d["IT"] = .name(it) }
        if a.rotation != 0 { d["Rotate"] = .real(a.rotation) }
        if let n = a.icon { d["Name"] = .name(n) }
        if let p = popup { d["Popup"] = .ref(p) }
        if let r = irt { d["IRT"] = .ref(r) }
        if let rt = a.replyType { d["RT"] = .name(rt) }
        if let s = a.state { d["State"] = str(s) }
        if let s = a.stateModel { d["StateModel"] = str(s) }
        if a.kind == .note, a.popupOpen { d["Open"] = .bool(true) }

        let k = a.kind
        if k != nil, !k!.isTextMarkup, k != .note, k != .fileAttachment, k != .sound, k != .caret {
            var bs = PDFDict([("Type", .name("Border")), ("W", .real(a.kind == .freeText && a.borderColor == nil ? 0 : a.borderWidth))])
            if !a.dash.isEmpty { bs["S"] = .name("D"); bs["D"] = .array(a.dash.map { .real($0) }) } else { bs["S"] = .name("S") }
            d["BS"] = .dict(bs)
        }
        if a.cloudy > 0 { d["BE"] = .dict(PDFDict([("S", .name("C")), ("I", .real(a.cloudy))])) }
        if k == .line || k == .polyLine || (k == .freeText && !a.callout.isEmpty) {
            if a.startEnding != .none || a.endEnding != .none || k == .line {
                d["LE"] = .array([.name(a.startEnding.rawValue), .name(a.endEnding.rawValue)])
            }
        }
        switch k {
        case .line?:
            d["L"] = nums(a.points)
            if a.leaderLength != 0 { d["LL"] = .real(a.leaderLength) }
            if a.leaderExtension != 0 { d["LLE"] = .real(a.leaderExtension) }
            if a.leaderOffset != 0 { d["LLO"] = .real(a.leaderOffset) }
            if a.showCaption { d["Cap"] = .bool(true); d["CP"] = .name(a.captionTop ? "Top" : "Inline") }
        case .polygon?, .polyLine?: d["Vertices"] = nums(a.points)
        case .ink?:
            d["InkList"] = .array(a.ink.map(nums))
            if !a.pressure.isEmpty { d["GPDFPressure"] = .array(a.pressure.map { .array($0.map { .real($0) }) }) }
        case .highlight?, .underline?, .squiggly?, .strikeOut?, .redact?:
            if !a.quads.isEmpty {
                // ISO order per quad: x1 y1 (upper left) x2 y2 (upper right) x3 y3 (lower left) x4 y4 (lower right).
                d["QuadPoints"] = nums(a.quads.flatMap { $0 })
            }
            // A redaction mark's look after applying: overlay text font, size, colour and alignment.
            if k == .redact { for key in ["DA", "Q"] { if let v = a.raw[key] { d[key] = v } } }
        case .freeText?:
            let font = a.fontName.contains("Courier") ? "Cour" : a.fontName.contains("Times") ? "TiRo" : "Helv"
            var da = "/\(font) \(PDFSerializer.number(a.fontSize)) Tf \(n(a.textColor.r)) \(n(a.textColor.g)) \(n(a.textColor.b)) rg"
            if let b = a.borderColor { da += " \(n(b.r)) \(n(b.g)) \(n(b.b)) RG" }
            d["DA"] = str(da)
            var ds = "font: \(a.fontName) \(PDFSerializer.number(a.fontSize))pt; color:\(a.textColor.hex)"
            ds += "; text-align:\(["left", "center", "right"][max(0, min(2, a.alignment))])"
            if a.bold { ds += "; font-weight:bold" }
            if a.italic { ds += "; font-style:italic" }
            if a.underlineText { ds += "; text-decoration:underline" }
            d["DS"] = str(ds)
            d["Q"] = .int(a.alignment)
            d["RC"] = str(richText(a))
            if !a.callout.isEmpty { d["CL"] = nums(a.callout) }
        default: break
        }
        // Rectangle differences: where the drawn box sits inside /Rect (boxes with a callout arm, cloudy borders).
        if (k?.isBoxed == true || k == .freeText), a.rotation == 0, a.frame != a.rect, a.rect.contains(a.frame) {
            d["RD"] = .rect([a.frame.minX - a.rect.minX, a.frame.minY - a.rect.minY, a.rect.maxX - a.frame.maxX, a.rect.maxY - a.frame.maxY])
        }
        if let m = a.measure { d["Measure"] = .dict(measureDict(m)) }
        if k == .fileAttachment, let data = a.fileData, let u {
            let ef = u.add(.stream(PDFDict([("Type", .name("EmbeddedFile")), ("Filter", .name("FlateDecode")),
                                            ("Params", .dict(PDFDict([("Size", .int(data.count))])))]), PDFFilters.deflate(data)))
            let fname = a.fileName ?? "attachment"
            d["FS"] = .dict(PDFDict([("Type", .name("Filespec")), ("F", str(fname)), ("UF", str(fname)),
                                     ("EF", .dict(PDFDict([("F", .ref(ef))])))]))
        }
        if k == .sound, let data = a.fileData, let u {
            let rate = a.raw["GPDFRate"]?.numberValue ?? 22050
            d["Sound"] = .ref(u.add(.stream(PDFDict([("Type", .name("Sound")), ("R", .real(rate)), ("C", .int(1)), ("B", .int(16)),
                                                     ("E", .name("Signed"))]), data)))
        }

        // Appearance: drawn again when changed; kept as it was otherwise (also for kinds we don't draw).
        guard let u else { return d }
        if a.needsAppearance || a.raw["AP"] == nil, let ap = AppearanceBuilder.build(a) {
            d["AP"] = .dict(PDFDict([("N", .ref(try FormImport.add(ap, to: u)))]))
        } else {
            if let ap = a.raw["AP"] { d["AP"] = ap }
            if let s = a.raw["AS"] { d["AS"] = s }
        }
        return d
    }

    static func n(_ v: Double) -> String { PDFSerializer.number(v) }

    /// Rich text (XHTML, ISO 32000-2 §12.7.4.4) for a text box, from its plain text and style.
    static func richText(_ a: Annotation) -> String {
        let esc = a.contents.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
        let paras = esc.components(separatedBy: "\n").map { "<p dir=\"ltr\">\($0.isEmpty ? "&#160;" : $0)</p>" }.joined()
        var style = "font-size:\(n(a.fontSize))pt;text-align:\(["left", "center", "right"][max(0, min(2, a.alignment))]);color:\(a.textColor.hex)"
        style += ";font-weight:\(a.bold ? "bold" : "normal");font-style:\(a.italic ? "italic" : "normal");font-family:\(a.fontName)"
        if a.underlineText { style += ";text-decoration:underline" }
        return "<?xml version=\"1.0\"?><body xmlns=\"http://www.w3.org/1999/xhtml\" xmlns:xfa=\"http://www.xfa.org/schema/xfa-data/1.0/\" xfa:APIVersion=\"Acrobat:11.0.0\" xfa:spec=\"2.0.2\" style=\"\(style)\">\(paras)</body>"
    }

    /// A measure dictionary (ISO 32000-2 §12.9): the scale ratio and number formats for distance and area.
    static func measureDict(_ m: MeasureScale) -> PDFDict {
        func str(_ s: String) -> PDFObject { .string(PDFText.encode(s), hex: false) }
        let d = Int(pow(10, Double(m.precision)))
        func fmt(_ unit: String, _ c: Double) -> PDFObject {
            .array([.dict(PDFDict([("Type", .name("NumberFormat")), ("U", str(unit)), ("C", .real(c)), ("D", .int(d)), ("F", .name("D"))]))])
        }
        return PDFDict([("Type", .name("Measure")), ("Subtype", .name("RL")), ("R", str(m.ratio)), ("X", fmt(m.unit, m.factor)),
                        ("D", fmt(m.unit, 1)), ("A", fmt("sq " + m.unit, 1))])
    }

    // MARK: remove and flatten

    /// What to do with comments that don't print, when flattening.
    public enum NonPrinting: String, CaseIterable, Codable, Sendable { case flatten, leave, delete }

    /// Removes every comment (not links or form fields) from the pages given (nil = all). Returns nil when there was
    /// nothing to remove.
    public static func removeAll(from file: PDFFile, pages: [Int]? = nil, name: String = "", producer: String) throws -> Data? {
        try checkAllowed(file, name: name)
        let list = AnnotationReader.read(file).filter { $0.isComment && (pages?.contains($0.page) ?? true) }
        guard !list.isEmpty else { return nil }
        return try apply(Changes(deletions: list), to: file, name: name, producer: producer)
    }

    /// Draws comments into the page content and removes them (pages nil = all). Form fields and links stay. Returns
    /// nil when there was nothing to flatten.
    public static func flatten(_ file: PDFFile, pages: [Int]? = nil, ids: Set<String>? = nil, nonPrinting: NonPrinting = .flatten,
                               name: String = "", producer: String) throws -> Data? {
        if let sec = file.security, !sec.isOwner, !sec.canModify { throw PageToolError.notAllowed(name, "flattening comments") }
        let f = try writable(file, producer: producer)
        let all = AnnotationReader.read(f)
        let targets = all.filter { a in a.isComment && (pages?.contains(a.page) ?? true) && (ids?.contains(a.id) ?? true) && a.subtype != "Redact" }
        guard !targets.isEmpty else { return nil }
        let u = try PDFIncrementalUpdate(file: f)
        var counter = 0
        for pi in Set(targets.map(\.page)).sorted() {
            guard let pageRef = f.pages[pi].ref, var rawPage = f.object(pageRef).dictValue else { continue }
            var ops = ""
            var xobjects = PDFDict()
            var removed = Set<Int>()
            for a in targets where a.page == pi {
                guard let ref = a.ref else { continue }
                let printable = a.isPrintable && !a.isHidden
                if a.isReply || a.isStatusReply { removed.insert(ref.num); continue }
                if !printable {
                    switch nonPrinting {
                    case .leave: continue
                    case .delete: removed.insert(ref.num); continue
                    case .flatten: break
                    }
                }
                if a.isHidden || a.flag(1) && a.kind == nil { removed.insert(ref.num); continue }
                guard let (form, bbox, m) = appearanceForm(a, file: f, update: u) else { removed.insert(ref.num); continue }
                counter += 1
                let rn = "GPDFf\(counter)"
                xobjects[rn] = .ref(form)
                let tb = bbox.applying(m)
                guard tb.width > 0, tb.height > 0, a.rect.width > 0, a.rect.height > 0 else { removed.insert(ref.num); continue }
                let sx = a.rect.width / tb.width, sy = a.rect.height / tb.height
                let tx = a.rect.minX - tb.minX * sx, ty = a.rect.minY - tb.minY * sy
                ops += "q \(n(sx)) 0 0 \(n(sy)) \(n(tx)) \(n(ty)) cm /\(rn) Do Q\n"
                removed.insert(ref.num)
            }
            guard !removed.isEmpty else { continue }
            // Pop-ups of removed comments go too.
            let annotsObj = rawPage["Annots"]
            var arr = f.array(annotsObj) ?? []
            var popupOf = Set<Int>()
            for item in arr { if let r = item.refValue, removed.contains(r.num), let p = f.dict(item)?["Popup"]?.refValue { popupOf.insert(p.num) } }
            arr.removeAll { $0.refValue.map { removed.contains($0.num) || popupOf.contains($0.num) } ?? false }
            if !ops.isEmpty {
                var res = f.dict(f.pages[pi].dict["Resources"]) ?? PDFDict()
                var xo = f.dict(res["XObject"]) ?? PDFDict()
                for (k, v) in xobjects.pairs { xo[k] = v }
                res["XObject"] = .dict(xo)
                rawPage["Resources"] = .dict(res)
                let pre = u.add(.stream(PDFDict(), Data("q\n".utf8)))
                let post = u.add(.stream(PDFDict([("Filter", .name("FlateDecode"))]), PDFFilters.deflate(Data(("\nQ\n" + ops).utf8))))
                var contents: [PDFObject] = [.ref(pre)]
                switch rawPage["Contents"] {
                case .array(let a)?: contents += a
                case .ref(let r)?:
                    if case .array(let a) = f.object(r) { contents += a } else { contents.append(.ref(r)) }
                case nil: break
                default: break
                }
                contents.append(.ref(post))
                rawPage["Contents"] = .array(contents)
            }
            if let r = annotsObj?.refValue { u.replace(r, with: .array(arr)) } else { rawPage["Annots"] = arr.isEmpty ? nil : .array(arr) }
            u.replace(pageRef, with: .dict(rawPage))
        }
        return u.data()
    }

    /// The normal appearance of a comment as a form (its own, or a new one drawn for it): ref, BBox and Matrix.
    static func appearanceForm(_ a: Annotation, file f: PDFFile, update u: PDFIncrementalUpdate) -> (PDFRef, CGRect, CGAffineTransform)? {
        if let ap = f.dict(a.raw["AP"]) {
            var n = ap["N"]
            // A dictionary of states (check boxes, some stamps): pick the one /AS names.
            if case .dict(let states) = f.resolve(n), states["BBox"] == nil {
                n = a.raw.name("AS").flatMap { states[$0] } ?? states.pairs.first?.1
            }
            if let r = n?.refValue, let sd = f.object(r).dictValue, let bb = AnnotationReader.rect(AnnotationReader.numbers(sd["BBox"], f)) {
                let m = AnnotationReader.numbers(sd["Matrix"], f)
                let t = m.count == 6 ? CGAffineTransform(a: m[0], b: m[1], c: m[2], d: m[3], tx: m[4], ty: m[5]) : .identity
                return (r, bb, t)
            }
        }
        guard let built = AppearanceBuilder.build(a), let r = try? FormImport.add(built, to: u) else { return nil }
        return (r, built.bbox, built.matrix)
    }
}

/// Copies a one-page PDF made by Core Graphics into a file as a form XObject (with its fonts and images).
public enum FormImport {
    public static func add(_ r: AppearanceBuilder.Result, to u: PDFIncrementalUpdate) throws -> PDFRef {
        let src = try PDFFile(data: r.pdf)
        guard src.pageCount > 0 else { throw PageToolError.invalid("empty appearance") }
        let content = try src.pageContent(0)
        let copier = ObjectCopier(src: src, update: u)
        var d = PDFDict()
        d["Type"] = .name("XObject"); d["Subtype"] = .name("Form"); d["FormType"] = .int(1)
        d["BBox"] = .rect([r.bbox.minX, r.bbox.minY, r.bbox.maxX, r.bbox.maxY])
        if r.matrix != .identity {
            let m = r.matrix
            d["Matrix"] = .array([.real(m.a), .real(m.b), .real(m.c), .real(m.d), .real(m.tx), .real(m.ty)])
        }
        d["Resources"] = copier.copy(src.pages[0].dict["Resources"] ?? .dict(PDFDict()))
        d["Filter"] = .name("FlateDecode")
        return u.add(.stream(d, PDFFilters.deflate(content)))
    }
}

/// Deep-copies objects from one file into an update, giving each referenced object a new number once.
final class ObjectCopier {
    let src: PDFFile
    let u: PDFIncrementalUpdate
    var memo: [Int: PDFRef] = [:]
    init(src: PDFFile, update: PDFIncrementalUpdate) { self.src = src; self.u = update }

    func copy(_ o: PDFObject) -> PDFObject {
        switch o {
        case .ref(let r):
            if let m = memo[r.num] { return .ref(m) }
            let new = u.add(.null)
            memo[r.num] = new
            u.replace(new, with: copy(src.object(r)))
            return .ref(new)
        case .array(let a): return .array(a.map(copy))
        case .dict(let d): return .dict(copyDict(d))
        case .stream(let d, let data):
            var dd = copyDict(d)
            if case .ref? = d["Length"] { dd["Length"] = .int(data.count) }
            return .stream(dd, data)
        default: return o
        }
    }

    func copyDict(_ d: PDFDict) -> PDFDict {
        var out = PDFDict()
        for (k, v) in d.pairs { out[k] = k == "Length" && v.refValue != nil ? src.resolve(v) : copy(v) }
        return out
    }
}

/// Stacking order of comments on a page (T-A8.56): the order of the page's /Annots (later = drawn on top).
public enum CommentOrder {
    public enum Move: Sendable { case front, back, forward, backward }

    public static func move(_ a: Annotation, _ m: Move, in file: PDFFile, name: String = "", producer: String) throws -> Data? {
        try AnnotationWriter.checkAllowed(file, name: name)
        let f = try AnnotationWriter.writable(file, producer: producer)
        guard let ref = a.ref ?? AnnotationReader.read(f, page: a.page).first(where: { $0.id == a.id })?.ref,
              a.page < f.pageCount, let pageRef = f.pages[a.page].ref, var rawPage = f.object(pageRef).dictValue else { return nil }
        let annotsObj = rawPage["Annots"]
        var arr = f.array(annotsObj) ?? []
        guard let i = arr.firstIndex(where: { $0.refValue?.num == ref.num }) else { return nil }
        let item = arr.remove(at: i)
        let j: Int
        switch m {
        case .front: j = arr.count
        case .back: j = 0
        case .forward: j = min(arr.count, i + 1)
        case .backward: j = max(0, i - 1)
        }
        guard j != i || m == .front || m == .back else { return nil }
        arr.insert(item, at: j)
        let u = try PDFIncrementalUpdate(file: f)
        if let r = annotsObj?.refValue { u.replace(r, with: .array(arr)) } else { rawPage["Annots"] = .array(arr); u.replace(pageRef, with: .dict(rawPage)) }
        return u.data()
    }
}
