import Foundation
import CoreGraphics
import PDFKit

// MARK: - Layered PDF (T-A9.108)

/// Each chosen PDF becomes one layer of a new PDF: page n shows page n of every input, each on its own layer that can
/// be shown or hidden. Only page content is carried (comments and links aren't), as in other tools.
public enum LayeredPDF {
    public struct Input {
        public var file: PDFFile
        public var name: String
        /// Pages to use, in order (nil = all).
        public var pages: [Int]?
        public init(file: PDFFile, name: String, pages: [Int]? = nil) { self.file = file; self.name = name; self.pages = pages }
    }
    public struct Options: Codable, Equatable, Sendable {
        /// The first file's bookmarks, pointing at its pages.
        public var includeBookmarks = true
        public var includeAttachments = true
        /// The first file's title, author and other properties.
        public var mergeProperties = true
        public init() {}
    }

    public static func make(_ inputs: [Input], options o: Options = Options(), producer: String) throws -> Data {
        guard let first = inputs.first else { throw PageToolError.noPages }
        for i in inputs { try PageJob.check(i.file, name: i.name, assemble: true) }
        let lists = inputs.map { inp in (inp.pages ?? Array(0..<inp.file.pageCount)).filter { $0 >= 0 && $0 < inp.file.pageCount } }
        let count = lists.map(\.count).max() ?? 0
        guard count > 0 else { throw PageToolError.noPages }
        let c = PDFComposer()
        c.primary = first.file
        c.producer = producer
        c.keepPrimaryInfo = o.mergeProperties
        c.attachmentSources = o.includeAttachments ? inputs.map(\.file) : []
        if !o.mergeProperties { c.info["Title"] = .text(first.name) }
        // One group per input, named after it (duplicates numbered).
        var names = Set<String>()
        let groups: [PDFRef] = inputs.map { inp in
            var n = inp.name, k = 2
            while names.contains(n) { n = "\(inp.name) (\(k))"; k += 1 }
            names.insert(n)
            let g = c.add(.dict(PDFDict([("Type", .name("OCG")), ("Name", .text(n))])))
            c.addedOptionalContent.append((group: g, view: true, print: true))
            return g
        }
        for k in 0..<count {
            // The page size comes from the first input that has this page.
            guard let owner = lists.indices.first(where: { lists[$0].count > k }) else { continue }
            let ownerBox = inputs[owner].file.cropBox(lists[owner][k])
            let w = ownerBox[2] - ownerBox[0], h = ownerBox[3] - ownerBox[1]
            var content = ""
            var xobjects = PDFDict(), props = PDFDict()
            for (j, inp) in inputs.enumerated() where lists[j].count > k {
                let p = lists[j][k]
                let box = inp.file.cropBox(p)
                let form = try c.formXObject(inp.file, page: p)
                xobjects["GwL\(j)"] = .ref(form)
                props["GwOC\(j)"] = .ref(groups[j])
                content += String(format: "/OC /GwOC%d BDC q 1 0 0 1 %.4f %.4f cm /GwL%d Do Q EMC\n", j, -box[0], -box[1], j)
            }
            let res = PDFDict([("XObject", .dict(xobjects)), ("Properties", .dict(props))])
            if owner == 0, o.includeBookmarks {
                // The first file's own page object keeps bookmarks pointing at it; its content is replaced.
                var page = PDFComposer.Page(file: first.file, index: lists[0][k])
                page.replacementContent = Data(content.utf8)
                page.dropAnnotations = true
                var drop: [String: Set<String>] = [:]
                if let r = first.file.dict(first.file.pages[lists[0][k]].dict["Resources"]) {
                    for cat in ["Font", "XObject", "ExtGState", "Shading", "Pattern", "ColorSpace", "Properties"] { if let s = first.file.dict(r[cat]) { drop[cat] = Set(s.pairs.map(\.0)) } }
                }
                page.dropResourceNames = drop
                page.extraResources = res
                page.boxes = ["MediaBox": [0, 0, w, h], "CropBox": [], "TrimBox": [], "BleedBox": [], "ArtBox": []]
                page.rotate = 0
                page.extraKeys["StructParents"] = .null
                c.pages.append(page)
            } else {
                c.pages.append(PDFComposer.Page(generated: .init(mediaBox: [0, 0, w, h], content: Data(content.utf8), resources: res)))
            }
        }
        if o.includeBookmarks { c.outline = first.file.outline }
        return try c.write()
    }
}

// MARK: - Printer marks (T-A9.171)

/// Trim, bleed and registration marks, colour bars and page information drawn around each page; the page grows to
/// make room, and its trim and bleed boxes are set.
public enum PrinterMarks {
    public enum Style: String, Codable, CaseIterable, Sendable {
        /// Single corner marks.
        case western
        /// Corner marks doubled at the trim and bleed edges, with centre marks.
        case japanese
    }
    public struct Options: Codable, Equatable, Sendable {
        public var trimMarks = true
        public var bleedMarks = true
        public var registrationMarks = true
        public var colourBars = true
        public var pageInformation = true
        public var style: Style = .western
        /// Points.
        public var lineWeight = 0.25
        /// Bleed used when a page has no bleed box (points; 9 pt = 1/8 in).
        public var bleed = 9.0
        /// Gap between the bleed edge and the marks.
        public var offset = 6.0
        public var markLength = 18.0
        /// Marks on their own layer, so they can be hidden.
        public var ownLayer = true
        public init() {}
    }

    public static func apply(_ f: PDFFile, pages: [Int]? = nil, options o: Options = Options(), documentName: String,
                             producer: String, date: Date = Date()) throws -> Data {
        try PageJob.check(f, name: documentName, modify: true)
        let list = (pages ?? Array(0..<f.pageCount)).filter { $0 >= 0 && $0 < f.pageCount }
        let c = PDFComposer.wholeDocument(f, producer: producer)
        let fn = c.add(.dict(PDFDict([("FunctionType", .int(2)), ("Domain", .array([.int(0), .int(1)])),
                                      ("C0", .array([.int(0), .int(0), .int(0), .int(0)])), ("C1", .array([.int(1), .int(1), .int(1), .int(1)])), ("N", .int(1))])))
        let all = PDFObject.array([.name("Separation"), .name("All"), .name("DeviceCMYK"), .ref(fn)])
        let font = c.add(.dict(PDFDict([("Type", .name("Font")), ("Subtype", .name("Type1")), ("BaseFont", .name("Helvetica")), ("Encoding", .name("WinAnsiEncoding"))])))
        var layer: PDFRef?
        if o.ownLayer {
            let g = c.add(.dict(PDFDict([("Type", .name("OCG")), ("Name", .text(L("Printer marks")))])))
            c.addedOptionalContent.append((group: g, view: true, print: true))
            layer = g
        }
        let stamp = DateFormatter.localizedString(from: date, dateStyle: .medium, timeStyle: .short)
        for i in list {
            let trim = f.box("TrimBox", page: i) ?? f.cropBox(i)
            let b = f.box("BleedBox", page: i).map { max(trim[0] - $0[0], trim[1] - $0[1], $0[2] - trim[2], $0[3] - trim[3], 0) } ?? o.bleed
            let bleed = [trim[0] - b, trim[1] - b, trim[2] + b, trim[3] + b]
            let margin = b + o.offset + o.markLength + 14
            let media = [trim[0] - margin, trim[1] - margin, trim[2] + margin, trim[3] + margin]
            let content = marks(trim: trim, bleed: b, media: media, options: o, info: String(format: L("%@  Page %d  %@"), documentName, i + 1, stamp), layered: layer != nil)
            c.pages[i].boxes["MediaBox"] = media
            c.pages[i].boxes["CropBox"] = media
            c.pages[i].boxes["TrimBox"] = trim
            c.pages[i].boxes["BleedBox"] = bleed
            c.pages[i].overlay = Data(content.utf8)
            var res = PDFDict([("ColorSpace", .dict(PDFDict([("GwAll", all)]))), ("Font", .dict(PDFDict([("GwMF", .ref(font))])))])
            if let layer { res["Properties"] = .dict(PDFDict([("GwMarks", .ref(layer))])) }
            c.pages[i].extraResources = res
        }
        return try c.write()
    }

    static func marks(trim t: [Double], bleed b: Double, media m: [Double], options o: Options, info: String, layered: Bool) -> String {
        var s = layered ? "/OC /GwMarks BDC\n" : ""
        s += String(format: "/GwAll CS 1 SCN %.3f w 0 J\n", o.lineWeight)
        func line(_ x0: Double, _ y0: Double, _ x1: Double, _ y1: Double) { s += String(format: "%.3f %.3f m %.3f %.3f l S\n", x0, y0, x1, y1) }
        let gap = b + o.offset, len = o.markLength
        let corners: [(x: Double, y: Double, dx: Double, dy: Double)] = [(t[0], t[1], -1, -1), (t[2], t[1], 1, -1), (t[0], t[3], -1, 1), (t[2], t[3], 1, 1)]
        for c in corners {
            if o.trimMarks || o.style == .japanese {
                line(c.x + c.dx * gap, c.y, c.x + c.dx * (gap + len), c.y)
                line(c.x, c.y + c.dy * gap, c.x, c.y + c.dy * (gap + len))
            }
            if o.bleedMarks || o.style == .japanese {
                let bx = c.x + c.dx * b, by = c.y + c.dy * b
                let l = o.style == .japanese ? len : len / 2
                line(bx + c.dx * o.offset, by, bx + c.dx * (o.offset + l), by)
                line(bx, by + c.dy * o.offset, bx, by + c.dy * (o.offset + l))
            }
        }
        let mx = (t[0] + t[2]) / 2, my = (t[1] + t[3]) / 2
        if o.style == .japanese {
            // Centre marks on each side.
            for (x, y, horizontal) in [(mx, t[1] - gap - len / 2, false), (mx, t[3] + gap + len / 2, false), (t[0] - gap - len / 2, my, true), (t[2] + gap + len / 2, my, true)] {
                if horizontal { line(x - len / 2, y, x + len / 2, y); line(x, y - len / 3, x, y + len / 3) }
                else { line(x, y - len / 2, x, y + len / 2); line(x - len / 3, y, x + len / 3, y) }
            }
        }
        if o.registrationMarks {
            let r = len / 4
            for (x, y) in [(mx, t[1] - gap - len / 2), (mx, t[3] + gap + len / 2), (t[0] - gap - len / 2, my), (t[2] + gap + len / 2, my)] {
                let k = 0.5523 * r
                let pts: [(Double, Double)] = [(x + r, y + k), (x + k, y + r), (x, y + r), (x - k, y + r), (x - r, y + k), (x - r, y),
                                               (x - r, y - k), (x - k, y - r), (x, y - r), (x + k, y - r), (x + r, y - k), (x + r, y)]
                s += String(format: "%.3f %.3f m ", x + r, y)
                for q in stride(from: 0, to: 12, by: 3) {
                    s += String(format: "%.3f %.3f %.3f %.3f %.3f %.3f c ", pts[q].0, pts[q].1, pts[q + 1].0, pts[q + 1].1, pts[q + 2].0, pts[q + 2].1)
                }
                s += "S\n"
                line(x - r * 1.6, y, x + r * 1.6, y); line(x, y - r * 1.6, x, y + r * 1.6)
            }
        }
        if o.colourBars {
            let size = min(8.0, len * 0.45)
            let y = t[3] + gap + len + 2 - size
            let colours: [[Double]] = [[1, 0, 0, 0], [0, 1, 0, 0], [0, 0, 1, 0], [0, 0, 0, 1], [1, 1, 0, 0], [1, 0, 1, 0], [0, 1, 1, 0]]
                + stride(from: 0.1, through: 1.0, by: 0.1).map { [0, 0, 0, $0] }
            var x = t[0]
            for c in colours where x + size <= t[2] {
                s += String(format: "%.3f %.3f %.3f %.3f k %.3f %.3f %.3f %.3f re f\n", c[0], c[1], c[2], c[3], x, y, size, size)
                x += size
            }
        }
        if o.pageInformation {
            let ascii: [UInt8] = info.utf8.filter { $0 < 128 }
            let bytes: [UInt8] = FieldAppearance.winAnsi(info) ?? ascii
            var text = ""
            for b in bytes {
                if b == 40 || b == 41 || b == 92 { text += "\\" + String(UnicodeScalar(b)) }
                else if b < 32 || b > 126 { text += String(format: "\\%03o", Int(b)) }
                else { text.unicodeScalars.append(UnicodeScalar(b)) }
            }
            s += String(format: "/GwAll cs 1 scn BT /GwMF 6 Tf %.3f %.3f Td (%@) Tj ET\n", t[0], m[1] + 4, text)
        }
        if layered { s += "EMC\n" }
        return s
    }
}

// MARK: - Recreate a damaged PDF (T-A9.109)

extension Repair {
    /// A new file drawn page by page from what macOS can still read; comments are copied onto the new pages and the
    /// bookmarks put back when our reader can read them. Form fields become plain comments' appearances, as in
    /// other tools.
    public static func recreate(_ data: Data, password: String? = nil, producer: String) -> Data? {
        guard let provider = CGDataProvider(data: data as CFData), let doc = CGPDFDocument(provider) else { return nil }
        if doc.isEncrypted, !doc.isUnlocked { guard let pw = password, doc.unlockWithPassword(pw) else { return nil } }
        guard doc.numberOfPages > 0 else { return nil }
        let out = NSMutableData()
        guard let consumer = CGDataConsumer(data: out as CFMutableData), let ctx = CGContext(consumer: consumer, mediaBox: nil, nil) else { return nil }
        for n in 1...doc.numberOfPages {
            guard let page = doc.page(at: n) else { continue }
            var media = page.getBoxRect(.mediaBox)
            let crop = page.getBoxRect(.cropBox)
            let info: [CFString: Any] = [kCGPDFContextMediaBox: Data(bytes: &media, count: MemoryLayout<CGRect>.size) as CFData,
                                         kCGPDFContextCropBox: withUnsafeBytes(of: crop) { Data($0) } as CFData]
            ctx.beginPDFPage(info as CFDictionary)
            ctx.drawPDFPage(page)
            ctx.endPDFPage()
        }
        ctx.closePDF()
        // Rotation and comments through PDFKit.
        guard let fresh = PDFDocument(data: out as Data) else { return nil }
        let old = PDFDocument(data: data)
        if let old, old.isLocked, let pw = password { old.unlock(withPassword: pw) }
        for i in 0..<fresh.pageCount {
            guard let np = fresh.page(at: i) else { continue }
            np.rotation = Int(doc.page(at: i + 1)?.rotationAngle ?? 0)
            guard let op = old?.page(at: i) else { continue }
            for a in op.annotations where a.type != "Widget" {
                if let copy = a.copy() as? PDFAnnotation { np.addAnnotation(copy) }
            }
        }
        guard var result = fresh.dataRepresentation() else { return nil }
        // Bookmarks (PDFKit doesn't keep a new outline when saving).
        if let f = try? PDFFile(data: data), !f.needsPassword || (password.map { f.authenticate(password: $0) } ?? false),
           !f.outline.isEmpty, let g = try? PDFFile(data: result), g.pageCount == f.pageCount {
            let c = PDFComposer.wholeDocument(g, producer: producer)
            c.outline = f.outline
            if let d = try? c.write() { result = d }
        }
        return result
    }
}

// MARK: - Structure browser (T-A9.166)

/// A read-only view of a file's objects for diagnosis: the trailer, each dictionary's entries, arrays, and streams
/// (exported as stored or decoded), plus the list of fonts.
public enum StructureBrowser {
    public struct Node: Identifiable, Equatable {
        public var id: String
        public var key: String
        public var summary: String
        public var ref: PDFRef?
        public var object: PDFObject
        public var hasChildren: Bool
        public var isStream: Bool
    }

    public static func root(_ f: PDFFile) -> [Node] {
        f.trailer.pairs.filter { $0.0 != "Prev" && $0.0 != "XRefStm" }.map { node(f, key: $0.0, value: $0.1, path: "trailer") }
    }

    public static func children(_ f: PDFFile, of n: Node) -> [Node] {
        var o = f.resolve(n.object)
        if case .stream(let d, _) = o { o = .dict(d) }
        switch o {
        case .dict(let d): return d.pairs.map { node(f, key: $0.0, value: $0.1, path: n.id) }
        case .array(let a): return a.enumerated().map { node(f, key: "[\($0)]", value: $1, path: n.id) }
        default: return []
        }
    }

    static func node(_ f: PDFFile, key: String, value: PDFObject, path: String) -> Node {
        let r = f.resolve(value)
        var stream = false, kids = false
        switch r {
        case .stream: stream = true; kids = true
        case .dict(let d): kids = !d.pairs.isEmpty
        case .array(let a): kids = !a.isEmpty
        default: break
        }
        return Node(id: path + "/" + key, key: key, summary: summary(f, value), ref: value.refValue, object: value, hasChildren: kids, isStream: stream)
    }

    /// One line describing an object: "12 0 R → Dictionary (Page)", "Array [4]", "Stream 1,234 bytes (FlateDecode)".
    public static func summary(_ f: PDFFile, _ o: PDFObject) -> String {
        let prefix = o.refValue.map { "\($0.num) 0 R → " } ?? ""
        let r = f.resolve(o)
        let body: String
        switch r {
        case .null: body = "null"
        case .bool(let b): body = b ? "true" : "false"
        case .int(let i): body = "\(i)"
        case .real(let d): body = String(format: "%g", d)
        case .name(let n): body = "/" + n
        case .string(let s, let hex):
            let text = r.textValue ?? ""
            body = hex && text.isEmpty ? "<" + s.prefix(32).map { String(format: "%02X", $0) }.joined() + (s.count > 32 ? "…" : "") + ">" : "(" + String(text.prefix(80)) + ")"
        case .array(let a): body = String(format: L("Array [%d]"), a.count)
        case .dict(let d): body = L("Dictionary") + (d.name("Type").map { " (\($0))" } ?? d.name("Subtype").map { " (\($0))" } ?? "")
        case .stream(let d, let raw):
            let filters = (f.resolve(d["Filter"]).nameValue.map { [$0] } ?? f.resolve(d["Filter"]).arrayValue?.compactMap(\.nameValue) ?? []).joined(separator: ", ")
            body = String(format: L("Stream %@ bytes"), NumberFormatter.localizedString(from: NSNumber(value: raw.count), number: .decimal))
                + (d.name("Type").map { " \($0)" } ?? "") + (d.name("Subtype").map { " \($0)" } ?? "") + (filters.isEmpty ? "" : " (\(filters))")
        case .ref(let x): body = "\(x.num) 0 R"
        }
        return prefix + body
    }

    /// A stream's bytes as stored (after decryption) or decoded (image filters stay).
    public static func streamData(_ f: PDFFile, _ o: PDFObject, decoded: Bool) throws -> Data {
        if decoded { return try f.streamData(o) }
        guard case .stream(_, let raw) = f.resolve(o) else { return Data() }
        return raw
    }

    public struct FontRow: Equatable {
        public var name: String, subtype: String, embedded: Bool, unicode: Bool, ref: PDFRef?, pages: [Int]
    }

    /// Every font the pages use, with whether it is embedded and mapped to Unicode.
    public static func fonts(_ f: PDFFile) -> [FontRow] {
        var rows: [Int: FontRow] = [:]
        for i in 0..<f.pageCount {
            for t in ContentWalk.streams(f, page: i) {
                for (_, v) in f.dict(t.resources?["Font"])?.pairs ?? [] {
                    guard let r = v.refValue, let d = f.dict(v) else { continue }
                    if rows[r.num] == nil {
                        rows[r.num] = FontRow(name: d.name("BaseFont") ?? d.name("Name") ?? "?", subtype: d.name("Subtype") ?? "?",
                                              embedded: d.name("Subtype") == "Type3" || ContentWalk.fontEmbedded(f, d), unicode: ContentWalk.fontHasUnicode(f, d), ref: r, pages: [])
                    }
                    if rows[r.num]?.pages.last != i { rows[r.num]?.pages.append(i) }
                }
            }
        }
        return rows.values.sorted { $0.name < $1.name }
    }
}
