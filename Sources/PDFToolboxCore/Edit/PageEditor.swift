import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// How new or rewritten page text looks (T-A8.107, T-A8.108).
public struct PageTextStyle: Codable, Equatable, Sendable {
    public enum Alignment: String, Codable, CaseIterable, Sendable { case left, center, right }
    /// A font from the document ("ABCDEF+Garamond") or an installed font's name.
    public var font = "Arial"
    public var size = 12.0
    public var colour = "000000"
    public var alignment = Alignment.left
    /// Distance between baselines as a multiple of the size.
    public var lineHeight = 1.2
    public var opacity = 1.0
    public init() {}
    public init(font: String, size: Double, colour: String = "000000") { self.font = font; self.size = size; self.colour = colour }
}

/// One change to a page's own content (M12).
public enum PageEdit: Sendable {
    /// Take objects out (T-A7.33, T-A8.123).
    case delete(Set<Int>)
    /// Move, resize, rotate or flip objects by a transform in page space (T-A8.57, T-A8.127).
    case transform(Set<Int>, CGAffineTransform)
    /// Fill or stroke colour (RRGGBB), opacity 0–1, line width (T-A8.124, T-A8.126).
    case fill(Set<Int>, String)
    case stroke(Set<Int>, String)
    case opacity(Set<Int>, Double)
    case lineWidth(Set<Int>, Double)
    /// Bring to the front or send to the back (T-A8.127).
    case front(Set<Int>)
    case back(Set<Int>)
    /// New text for some lines of a text object, each in its place (find and replace, small edits) (T-A8.112).
    case lines(object: Int, [Int: String])
    /// New text for a whole text object, laid out from its first line within its width (T-A8.104).
    case text(object: Int, String, PageTextStyle?)
    /// New text (T-A8.106): `rect` gives the top left and the width to wrap at (0 = no wrapping).
    case addText(CGRect, String, PageTextStyle)
    /// A picture from a file's bytes, fitted into the rectangle (T-A8.130).
    case addImage(CGRect, Data)
    /// Another picture in the place of one (T-A8.132).
    case replaceImage(Int, Data)
    /// Puts objects on a layer (the group's reference: one in the file, or one made with the composer) (T-A8.137).
    case layer(Set<Int>, PDFObject)
}

public enum PageEditError: Error, LocalizedError, Equatable {
    case noFont(String)
    case badImage
    case notFound
    public var errorDescription: String? {
        switch self {
        case .noFont(let t): return String(format: L("No installed font has every character of “%@”."), t)
        case .badImage: return L("The picture can’t be read.")
        case .notFound: return L("What was selected isn’t on the page any more.")
        }
    }
}

/// Writes page edits into the file: the page's content is rewritten, everything else is kept (M12).
public enum PageEditor {
    public struct Outcome {
        public var data: Data
        /// Fonts that were used instead of the wanted one ("Garamond → Arial").
        public var substitutions: [String] = []
    }

    static func num(_ v: Double) -> PDFObject {
        abs(v - v.rounded()) < 1e-6 && abs(v) < 1e9 ? .int(Int(v.rounded())) : .real((v * 10000).rounded() / 10000)
    }
    static func colourOp(_ hex: String, stroke: Bool) -> PDFContent.Op {
        let c = AnnotColor(hex: hex) ?? .black
        return PDFContent.Op(stroke ? "RG" : "rg", [num(c.r), num(c.g), num(c.b)])
    }
    static func matrix(_ t: CGAffineTransform) -> PDFContent.Matrix { [t.a, t.b, t.c, t.d, t.tx, t.ty] }
    static func invert(_ m: PDFContent.Matrix) -> PDFContent.Matrix? {
        let det = m[0] * m[3] - m[1] * m[2]
        guard abs(det) > 1e-12 else { return nil }
        return [m[3] / det, -m[1] / det, -m[2] / det, m[0] / det, (m[2] * m[5] - m[3] * m[4]) / det, (m[1] * m[4] - m[0] * m[5]) / det]
    }

    /// Applies the edits to one page and returns the new file.
    public static func apply(_ f: PDFFile, page i: Int, edits: [PageEdit], producer: String) throws -> Outcome {
        let model = try PageObjects.read(f, page: i)
        let c = PDFComposer.wholeDocument(f, producer: producer)
        var w = Writer(file: f, page: i, model: model, composer: c)
        for e in edits { try w.apply(e) }
        try w.finish()
        return Outcome(data: try c.write(), substitutions: w.substitutions)
    }

    /// Copies objects of one page onto other pages, same place (T-A8.58).
    public static func duplicate(_ f: PDFFile, page i: Int, objects ids: Set<Int>, to pages: [Int], offset: CGSize = .zero, producer: String) throws -> Data {
        let model = try PageObjects.read(f, page: i)
        let c = PDFComposer.wholeDocument(f, producer: producer)
        let objs = model.objects.filter { ids.contains($0.id) }
        guard !objs.isEmpty else { throw PageEditError.notFound }
        let srcRes = f.dict(f.pages[i].dict["Resources"])
        for p in pages where p != i && p >= 0 && p < f.pageCount {
            var w = Writer(file: f, page: p, model: try PageObjects.read(f, page: p), composer: c)
            let t = CGAffineTransform(translationX: offset.width, y: offset.height)
            for o in objs {
                var ops = Writer.redraw(o, in: model, transform: t)
                ops = w.importResources(ops, from: srcRes)
                w.appended += ops
            }
            try w.finish()
        }
        return try c.write()
    }

    struct Writer {
        let file: PDFFile
        let page: Int
        let model: PageModel
        let composer: PDFComposer
        /// Operator index → what replaces it.
        var replace: [Int: [PDFContent.Op]] = [:]
        var prefix: [PDFContent.Op] = []
        var appended: [PDFContent.Op] = []
        var resources: [String: [String: PDFObject]] = [:]
        var fonts: [String: (EditFont, String)] = [:]
        var substitutions: [String] = []
        var counter = 0
        let token = String(UUID().uuidString.prefix(4))
        lazy var taken: Set<String> = {
            var s = Set<String>()
            if let res = file.dict(file.pages[page].dict["Resources"]) { for (_, v) in res.pairs { for (n, _) in file.dict(v)?.pairs ?? [] { s.insert(n) } } }
            return s
        }()

        init(file: PDFFile, page: Int, model: PageModel, composer: PDFComposer) {
            self.file = file; self.page = page; self.model = model; self.composer = composer
        }

        mutating func fresh(_ base: String) -> String {
            while true { counter += 1; let n = "\(base)\(token)\(counter)"; if !taken.contains(n) { taken.insert(n); return n } }
        }
        func obj(_ id: Int) throws -> PageObject {
            guard let o = model.objects.first(where: { $0.id == id }) else { throw PageEditError.notFound }
            return o
        }

        // MARK: taking out

        /// Takes the object's painting out, leaving the state its operators set (so later content draws the same).
        mutating func remove(_ o: PageObject) {
            switch o.kind {
            case .text:
                for r in o.runs { removeRun(r) }
            case .path:
                guard let last = o.ops.last else { return }
                // The construction stays (it may also clip); only the painting goes.
                let clips = o.ops.contains { ["W", "W*"].contains(model.ops[$0].name) }
                replace[last] = clips ? [PDFContent.Op("n", [])] : [PDFContent.Op("n", [])]
            case .image, .form, .shading:
                for k in o.ops { replace[k] = [] }
            }
        }
        mutating func removeRun(_ r: TextRun) {
            let op = model.ops[r.op]
            let size = abs(r.size) > 1e-9 ? r.size : 1
            let gap = PDFContent.Op("TJ", [.array([PageEditor.num(-r.advance / r.th * 1000 / size)])])
            switch op.name {
            case "'": replace[r.op] = [PDFContent.Op("T*", []), gap]
            case "\"":
                let a = op.operands
                replace[r.op] = a.count == 3 ? [PDFContent.Op("Tw", [a[0]]), PDFContent.Op("Tc", [a[1]]), PDFContent.Op("T*", []), gap] : [PDFContent.Op("T*", []), gap]
            default: replace[r.op] = [gap]
            }
        }

        // MARK: drawing again

        /// Operators drawing the object again on top, at the same place moved by `t` (page space), with changes.
        static func redraw(_ o: PageObject, in model: PageModel, transform t: CGAffineTransform = .identity, fill: String? = nil,
                           stroke: String? = nil, gs: String? = nil, lineWidth: Double? = nil) -> [PDFContent.Op] {
            var out: [PDFContent.Op] = [PDFContent.Op("q", [])]
            let tm = PageEditor.matrix(t)
            if o.kind == .text {
                if let gs { out.append(PDFContent.Op("gs", [.name(gs)])) }
                for r in o.runs {
                    out.append(PDFContent.Op("BT", []))
                    out.append(PDFContent.Op("Tf", [.name(r.font), PageEditor.num(r.size)]))
                    if r.tc != 0 { out.append(PDFContent.Op("Tc", [PageEditor.num(r.tc)])) }
                    if r.tw != 0 { out.append(PDFContent.Op("Tw", [PageEditor.num(r.tw)])) }
                    if r.th != 1 { out.append(PDFContent.Op("Tz", [PageEditor.num(r.th * 100)])) }
                    if r.rise != 0 { out.append(PDFContent.Op("Ts", [PageEditor.num(r.rise)])) }
                    if r.renderMode != 0 { out.append(PDFContent.Op("Tr", [.int(r.renderMode)])) }
                    if let c = fill ?? r.fill { out.append(PageEditor.colourOp(c, stroke: false)); out.append(PageEditor.colourOp(c, stroke: true)) }
                    let m = PDFContent.concat(r.start, tm)
                    out.append(PDFContent.Op("Tm", m.map { PageEditor.num($0) }))
                    out.append(PDFContent.Op("TJ", [.array(r.items.count == 1 && r.items[0].arrayValue != nil ? r.items[0].arrayValue! : r.items)]))
                    out.append(PDFContent.Op("ET", []))
                }
            } else {
                // The state it was drawn in, with the move applied on top of the CTM.
                var state = o.state
                if let k = state.firstIndex(where: { $0.name == "cm" }) {
                    let m = PDFContent.concat(o.ctm, tm)
                    state[k] = PDFContent.Op("cm", m.map { PageEditor.num($0) })
                }
                out += state
                if let gs { out.append(PDFContent.Op("gs", [.name(gs)])) }
                if let fill { out.append(PageEditor.colourOp(fill, stroke: false)) }
                if let stroke { out.append(PageEditor.colourOp(stroke, stroke: true)) }
                if let lineWidth { out.append(PDFContent.Op("w", [PageEditor.num(lineWidth / max(1e-6, hypot(o.ctm[0], o.ctm[1])))])) }
                out += o.ops.map { model.ops[$0] }
            }
            out.append(PDFContent.Op("Q", []))
            return out
        }

        /// In place: the object's operators wrapped so a change applies to them only (paths, pictures, forms).
        mutating func wrap(_ o: PageObject, before: [PDFContent.Op], open: PDFContent.Op = PDFContent.Op("q", []), close: PDFContent.Op = PDFContent.Op("Q", [])) {
            guard let first = o.ops.first, let last = o.ops.last else { return }
            let head = replace[first] ?? [model.ops[first]]
            replace[first] = [open] + before + head
            if first == last { replace[first]!.append(close) }
            else { replace[last] = (replace[last] ?? [model.ops[last]]) + [close] }
        }

        mutating func opacityState(_ a: Double) -> String {
            let name = fresh("GPDFEdGS")
            resources["ExtGState", default: [:]][name] = .dict(PDFDict([("Type", .name("ExtGState")), ("CA", PageEditor.num(a)), ("ca", PageEditor.num(a))]))
            return name
        }

        // MARK: edits

        mutating func apply(_ e: PageEdit) throws {
            switch e {
            case .delete(let ids):
                for id in ids { remove(try obj(id)) }
            case .transform(let ids, let t):
                for id in ids {
                    let o = try obj(id)
                    if o.kind == .text { remove(o); appended += Writer.redraw(o, in: model, transform: t) }
                    else {
                        // cm before the object: C·T·C⁻¹ puts the move in page space.
                        guard let inv = PageEditor.invert(o.ctm) else { continue }
                        let m = PDFContent.concat(PDFContent.concat(o.ctm, PageEditor.matrix(t)), inv)
                        wrap(o, before: [PDFContent.Op("cm", m.map { PageEditor.num($0) })])
                    }
                }
            case .fill(let ids, let hex):
                for id in ids {
                    let o = try obj(id)
                    if o.kind == .text { remove(o); appended += Writer.redraw(o, in: model, fill: hex) }
                    else { wrap(o, before: [PageEditor.colourOp(hex, stroke: false)]) }
                }
            case .stroke(let ids, let hex):
                for id in ids { let o = try obj(id); if o.kind != .text { wrap(o, before: [PageEditor.colourOp(hex, stroke: true)]) } }
            case .lineWidth(let ids, let lw):
                for id in ids {
                    let o = try obj(id)
                    guard o.kind == .path else { continue }
                    wrap(o, before: [PDFContent.Op("w", [PageEditor.num(lw / max(1e-6, hypot(o.ctm[0], o.ctm[1])))])])
                }
            case .opacity(let ids, let a):
                let gs = opacityState(max(0, min(1, a)))
                for id in ids {
                    let o = try obj(id)
                    if o.kind == .text { remove(o); appended += Writer.redraw(o, in: model, gs: gs) }
                    else { wrap(o, before: [PDFContent.Op("gs", [.name(gs)])]) }
                }
            case .front(let ids):
                for id in ids.sorted() { let o = try obj(id); remove(o); appended += Writer.redraw(o, in: model) }
            case .back(let ids):
                for id in ids.sorted() { let o = try obj(id); remove(o); prefix += Writer.redraw(o, in: model) }
            case .lines(let id, let newLines):
                let o = try obj(id)
                for (n, text) in newLines.sorted(by: { $0.key < $1.key }) where n < o.lines.count {
                    let runs = o.lines[n].map { o.runs[$0] }
                    guard let first = runs.first else { continue }
                    for r in runs { removeRun(r) }
                    try writeLine(text, like: first, at: first.origin)
                }
            case .text(let id, let text, let style):
                let o = try obj(id)
                guard let first = o.runs.first else { return }
                remove(o)
                var st = style ?? PageTextStyle(font: first.baseFont, size: first.fontSize, colour: first.fill ?? "000000")
                if style == nil, o.lines.count >= 2 {
                    let a = o.runs[o.lines[0][0]].origin.y, b = o.runs[o.lines[1][0]].origin.y
                    st.lineHeight = max(0.8, Double(a - b) / max(1, first.fontSize))
                }
                // Same font and codes when it has every character; otherwise an installed font.
                if style == nil, let font = sameFont(first), text.split(separator: "\n").allSatisfy({ font.encode(String($0)) != nil }) {
                    var y = first.origin.y
                    for line in wrapSame(text, font: font, run: first, width: Double(o.bounds.width)) {
                        try writeLine(line, like: first, at: CGPoint(x: first.origin.x, y: y))
                        y -= CGFloat(st.lineHeight * first.fontSize)
                    }
                } else {
                    let top = CGPoint(x: first.origin.x, y: first.origin.y + CGFloat(first.fontSize * 0.8))
                    try addText(CGRect(x: top.x, y: top.y, width: o.bounds.width + 2, height: 0), text, st, firstBaseline: first.origin.y)
                }
            case .addText(let r, let text, let st):
                try addText(r, text, st, firstBaseline: nil)
            case .addImage(let r, let data):
                guard let (xo, size) = PageEditor.imageXObject(data, composer: composer) else { throw PageEditError.badImage }
                let name = fresh("GPDFEdIm")
                resources["XObject", default: [:]][name] = xo
                // Fitted into the rectangle, keeping its proportions.
                let s = min(r.width / size.width, r.height / size.height)
                let w = size.width * s, h = size.height * s
                let x = r.minX + (r.width - w) / 2, y = r.minY + (r.height - h) / 2
                appended += [PDFContent.Op("q", []), PDFContent.Op("cm", [PageEditor.num(w), .int(0), .int(0), PageEditor.num(h), PageEditor.num(x), PageEditor.num(y)]),
                             PDFContent.Op("Do", [.name(name)]), PDFContent.Op("Q", [])]
            case .layer(let ids, let group):
                let name = fresh("GPDFEdOC")
                resources["Properties", default: [:]][name] = group
                let bdc = PDFContent.Op("BDC", [.name("OC"), .name(name)]), emc = PDFContent.Op("EMC", [])
                for id in ids {
                    let o = try obj(id)
                    if o.kind == .text { remove(o); appended += [bdc] + Writer.redraw(o, in: model) + [emc] }
                    else { wrap(o, before: [], open: bdc, close: emc) }
                }
            case .replaceImage(let id, let data):
                let o = try obj(id)
                guard o.kind == .image, let k = o.ops.first, model.ops[k].name == "Do" else { throw PageEditError.notFound }
                guard let (xo, _) = PageEditor.imageXObject(data, composer: composer) else { throw PageEditError.badImage }
                let name = fresh("GPDFEdIm")
                resources["XObject", default: [:]][name] = xo
                replace[k] = [PDFContent.Op("Do", [.name(name)])]
            }
        }

        func sameFont(_ r: TextRun) -> TextFont? {
            let fonts = file.dict(file.dict(file.pages[page].dict["Resources"])?["Font"])
            let t = TextFont(file, fonts?[r.font])
            return t.usable && !t.reverse.isEmpty ? t : nil
        }

        /// Lines of `text` (its own line breaks kept) wrapped to `width` in the run's font.
        func wrapSame(_ text: String, font: TextFont, run r: TextRun, width: Double) -> [String] {
            let k = r.fontSize / max(1e-6, r.size)
            func w(_ s: String) -> Double {
                guard let d = font.encode(s) else { return 0 }
                return font.codes(d).reduce(0) { $0 + (font.width($1.code) * font.scale * r.size + r.tc + ($1.single && $1.code == 32 ? r.tw : 0)) * r.th } * k
            }
            var out: [String] = []
            for para in text.components(separatedBy: "\n") {
                var line = ""
                for word in para.split(separator: " ", omittingEmptySubsequences: false) {
                    let next = line.isEmpty ? String(word) : line + " " + word
                    if !line.isEmpty, width > 0, w(next) > width + 1 { out.append(line); line = String(word) } else { line = next }
                }
                out.append(line)
            }
            return out
        }

        /// One line in the run's look at a baseline point: the same font when it has the characters, else an
        /// installed font of the same name or a fallback.
        mutating func writeLine(_ text: String, like r: TextRun, at origin: CGPoint) throws {
            guard !text.isEmpty else { return }
            let m = r.start
            // Text matrix for the new place: the run's own direction and scale, moved to the origin.
            let scaleOnly: PDFContent.Matrix = [m[0], m[1], m[2], m[3], 0, 0]
            let shifted = PDFContent.concat(scaleOnly, [1, 0, 0, 1, origin.x, origin.y])
            // Undo the rise so the baseline lands on `origin`.
            var ops: [PDFContent.Op] = [PDFContent.Op("q", []), PDFContent.Op("BT", [])]
            if let font = sameFont(r), let codes = font.encode(text) {
                ops.append(PDFContent.Op("Tf", [.name(r.font), PageEditor.num(r.size)]))
                if r.tc != 0 { ops.append(PDFContent.Op("Tc", [PageEditor.num(r.tc)])) }
                if r.tw != 0 { ops.append(PDFContent.Op("Tw", [PageEditor.num(r.tw)])) }
                if r.th != 1 { ops.append(PDFContent.Op("Tz", [PageEditor.num(r.th * 100)])) }
                if let c = r.fill { ops.append(PageEditor.colourOp(c, stroke: false)) }
                ops.append(PDFContent.Op("Tm", shifted.map { PageEditor.num($0) }))
                ops.append(PDFContent.Op("Tj", [.string(codes, hex: font.composite)]))
            } else {
                let size = r.size * hypot(m[2], m[3])
                guard let (font, name) = try editFont(r.baseFont, for: text) else { throw PageEditError.noFont(text) }
                guard let glyphs = font.shape(text) else { throw PageEditError.noFont(text) }
                ops.append(PDFContent.Op("Tf", [.name(name), PageEditor.num(size)]))
                if let c = r.fill { ops.append(PageEditor.colourOp(c, stroke: false)) }
                let dir = hypot(m[0], m[1]) > 0 ? (m[0] / hypot(m[0], m[1]), m[1] / hypot(m[0], m[1])) : (1, 0)
                ops.append(PDFContent.Op("Tm", [PageEditor.num(dir.0), PageEditor.num(dir.1), PageEditor.num(-dir.1), PageEditor.num(dir.0), PageEditor.num(origin.x), PageEditor.num(origin.y)]))
                ops.append(PDFContent.Op("TJ", [font.tj(glyphs)]))
            }
            ops += [PDFContent.Op("ET", []), PDFContent.Op("Q", [])]
            appended += ops
        }

        /// An installed font for some text, added to the page's fonts once.
        mutating func editFont(_ wanted: String, for text: String) throws -> (EditFont, String)? {
            let plain = PageObjects.plainFontName(wanted)
            if let have = fonts[plain], have.0.covers(text) { return have }
            guard let (font, substituted) = EditFont.choose(plain, for: text) else { return nil }
            if let existing = fonts.values.first(where: { $0.0.postScriptName == font.postScriptName }) { fonts[plain] = existing; return existing }
            if substituted { let s = "\(plain) → \(font.displayName)"; if !substitutions.contains(s) { substitutions.append(s) } }
            let name = fresh("GPDFEdF")
            fonts[plain] = (font, name)
            return (font, name)
        }

        /// New text from a top-left point, wrapped at the width when given (T-A8.106).
        mutating func addText(_ r: CGRect, _ text: String, _ st: PageTextStyle, firstBaseline: CGFloat?) throws {
            guard let (font, name) = try editFont(st.font, for: text) else { throw PageEditError.noFont(text) }
            let size = st.size
            // Lines: the text's own breaks, then wrapping by words.
            var lines: [String] = []
            for para in text.components(separatedBy: "\n") {
                var line = ""
                for word in para.split(separator: " ", omittingEmptySubsequences: false) {
                    let next = line.isEmpty ? String(word) : line + " " + word
                    if !line.isEmpty, r.width > 0, font.width(next) * size / 1000 > Double(r.width) { lines.append(line); line = String(word) } else { line = next }
                }
                lines.append(line)
            }
            var ops: [PDFContent.Op] = [PDFContent.Op("q", [])]
            if st.opacity < 1 { ops.append(PDFContent.Op("gs", [.name(opacityState(st.opacity))])) }
            ops.append(PDFContent.Op("BT", []))
            ops.append(PDFContent.Op("Tf", [.name(name), PageEditor.num(size)]))
            ops.append(PageEditor.colourOp(st.colour, stroke: false))
            var y = Double(firstBaseline ?? (r.minY - CGFloat(font.ascent * size)))
            for line in lines {
                guard let glyphs = font.shape(line) else { throw PageEditError.noFont(line) }
                let width = glyphs.reduce(0) { $0 + $1.advance + $1.gap } * size / 1000
                var x = Double(r.minX)
                if r.width > 0 {
                    switch st.alignment {
                    case .left: break
                    case .center: x += (Double(r.width) - width) / 2
                    case .right: x += Double(r.width) - width
                    }
                }
                ops.append(PDFContent.Op("Tm", [.int(1), .int(0), .int(0), .int(1), PageEditor.num(x), PageEditor.num(y)]))
                if !glyphs.isEmpty { ops.append(PDFContent.Op("TJ", [font.tj(glyphs)])) }
                y -= st.lineHeight * size
            }
            ops += [PDFContent.Op("ET", []), PDFContent.Op("Q", [])]
            appended += ops
        }

        /// Resources the operators name, copied from another page's resources under names free on this page.
        mutating func importResources(_ ops: [PDFContent.Op], from src: PDFDict?) -> [PDFContent.Op] {
            var renames: [String: String] = [:]
            let cats: [(String, Set<String>)] = [("Font", ["Tf"]), ("XObject", ["Do"]), ("ExtGState", ["gs"]), ("ColorSpace", ["cs", "CS"]),
                                                  ("Pattern", ["scn", "SCN"]), ("Shading", ["sh"])]
            func ref(_ cat: String, _ n: String) -> PDFObject? { file.dict(src?[cat])?[n] }
            var out = ops
            for k in out.indices {
                let op = out[k]
                for (cat, names) in cats where names.contains(op.name) {
                    for (j, a) in op.operands.enumerated() {
                        guard let n = a.nameValue, let value = ref(cat, n) else { continue }
                        let key = cat + "/" + n
                        let new: String
                        if let r = renames[key] { new = r } else {
                            new = fresh("GPDFEdR"); renames[key] = new
                            resources[cat, default: [:]][new] = value
                        }
                        out[k].operands[j] = .name(new)
                    }
                }
            }
            return out
        }

        mutating func finish() throws {
            var ops: [PDFContent.Op] = []
            ops.reserveCapacity(model.ops.count + replace.count)
            for (k, op) in model.ops.enumerated() { if let r = replace[k] { ops += r } else { ops.append(op) } }
            var data = Data()
            if !prefix.isEmpty { data.append(PDFContent.serialize(prefix)); data.append(Data("\n".utf8)) }
            data.append(Data("q\n".utf8))
            data.append(PDFContent.serialize(ops))
            data.append(Data("\nQ\n".utf8))
            if !appended.isEmpty { data.append(PDFContent.serialize(appended)) }
            composer.pages[page].replacementContent = data
            for (_, (font, name)) in fonts {
                if resources["Font"]?[name] == nil, let o = font.object(composer) { resources["Font", default: [:]][name] = o }
            }
            var extra = composer.pages[page].extraResources ?? PDFDict()
            for (cat, names) in resources {
                var sub = extra[cat]?.dictValue ?? PDFDict()
                for (n, v) in names { sub[n] = v }
                extra[cat] = .dict(sub)
            }
            composer.pages[page].extraResources = extra
            composer.pages[page].extraKeys["Thumb"] = .null
        }
    }

    /// An image XObject from a picture file (PNG, JPEG, TIFF, GIF, HEIC…), with its transparency as a soft mask;
    /// JPEG files are kept as they are.
    static func imageXObject(_ data: Data, composer c: PDFComposer) -> (PDFObject, CGSize)? {
        guard let src = CGImageSourceCreateWithData(data as CFData, nil), let img = CGImageSourceCreateImageAtIndex(src, 0, nil) else { return nil }
        let size = CGSize(width: img.width, height: img.height)
        let type = CGImageSourceGetType(src) as String?
        if type == UTType.jpeg.identifier, img.colorSpace?.model == .rgb || img.colorSpace?.model == .monochrome {
            let grey = img.colorSpace?.model == .monochrome
            let d = PDFDict([("Type", .name("XObject")), ("Subtype", .name("Image")), ("Width", .int(img.width)), ("Height", .int(img.height)),
                             ("ColorSpace", .name(grey ? "DeviceGray" : "DeviceRGB")), ("BitsPerComponent", .int(8)), ("Filter", .name("DCTDecode"))])
            return (.ref(c.add(.stream(d, data))), size)
        }
        // Pixels as 8-bit RGB plus alpha.
        let w = img.width, h = img.height
        var px = [UInt8](repeating: 0, count: w * h * 4)
        guard let ctx = CGContext(data: &px, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
        var rgb = Data(capacity: w * h * 3), alpha = Data(capacity: w * h)
        var opaque = true
        for k in 0..<(w * h) {
            let a = px[k * 4 + 3]
            if a < 255 { opaque = false }
            for ch in 0..<3 {
                let v = px[k * 4 + ch]
                rgb.append(a == 0 ? 255 : UInt8(min(255, Int(v) * 255 / Int(a))))
            }
            alpha.append(a)
        }
        var d = PDFDict([("Type", .name("XObject")), ("Subtype", .name("Image")), ("Width", .int(w)), ("Height", .int(h)),
                         ("ColorSpace", .name("DeviceRGB")), ("BitsPerComponent", .int(8)), ("Filter", .name("FlateDecode"))])
        if !opaque {
            let mask = c.add(.stream(PDFDict([("Type", .name("XObject")), ("Subtype", .name("Image")), ("Width", .int(w)), ("Height", .int(h)),
                                              ("ColorSpace", .name("DeviceGray")), ("BitsPerComponent", .int(8)), ("Filter", .name("FlateDecode"))]),
                                     PDFFilters.deflate(alpha)))
            d["SMask"] = .ref(mask)
        }
        return (.ref(c.add(.stream(d, PDFFilters.deflate(rgb)))), size)
    }
}
