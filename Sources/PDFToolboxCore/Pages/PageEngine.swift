import CoreGraphics
import Foundation

public enum PageToolError: Error, Equatable, CustomStringConvertible {
    /// The file is protected and no correct password was given yet.
    case needsPassword(String)
    /// The file's permissions don't allow this without the owner password.
    case notAllowed(String, String)
    case noPages
    case invalid(String)

    public var description: String {
        switch self {
        case .needsPassword(let f): return "“\(f)” is protected. Enter its password to use it."
        case .notAllowed(let f, let what):
            return "“\(f)” doesn’t allow \(what). Open it with the owner password to do this."
        case .noPages: return "There are no pages to save."
        case .invalid(let s): return s
        }
    }
}

/// A row-vector affine matrix [a b c d e f]: (x, y) → (a x + c y + e, b x + d y + f).
public enum Affine {
    public static let identity: [Double] = [1, 0, 0, 1, 0, 0]
    /// First `m1`, then `m2`.
    public static func then(_ m1: [Double], _ m2: [Double]) -> [Double] {
        [m1[0] * m2[0] + m1[1] * m2[2], m1[0] * m2[1] + m1[1] * m2[3],
         m1[2] * m2[0] + m1[3] * m2[2], m1[2] * m2[1] + m1[3] * m2[3],
         m1[4] * m2[0] + m1[5] * m2[2] + m2[4], m1[4] * m2[1] + m1[5] * m2[3] + m2[5]]
    }
    public static func apply(_ m: [Double], _ x: Double, _ y: Double) -> (Double, Double) {
        (m[0] * x + m[2] * y + m[4], m[1] * x + m[3] * y + m[5])
    }
}

/// One page of an output: what the composer writes, plus which source pages it shows (so bookmarks, labels and
/// named destinations can follow their pages).
public struct OutPage {
    public var page: PDFComposer.Page
    public var shows: [(file: PDFFile, page: Int)]
    /// False once the page's content no longer sits where it did (scaled, moved, n-up): views stored in bookmarks
    /// then open the whole page.
    public var keepsViews = true

    public init(_ file: PDFFile, _ index: Int) {
        page = PDFComposer.Page(file: file, index: index)
        shows = [(file, index)]
    }
    public init(generated g: PDFComposer.Generated, shows: [(file: PDFFile, page: Int)] = []) {
        page = PDFComposer.Page(generated: g)
        self.shows = shows
        keepsViews = false
    }

    // MARK: geometry

    public var mediaBox: [Double] {
        if let m = page.boxes["MediaBox"], m.count == 4 { return m }
        if let g = page.generated { return g.mediaBox }
        return page.file?.mediaBox(page.index) ?? [0, 0, 612, 792]
    }
    /// The visible area in the page's own coordinates.
    public var cropBox: [Double] {
        if let c = page.boxes["CropBox"] { return c.count == 4 ? c : mediaBox }
        if page.generated != nil || page.boxes["MediaBox"] != nil { return mediaBox }
        return page.file?.cropBox(page.index) ?? mediaBox
    }
    public var rotation: Int {
        let r = page.rotate ?? (page.generated != nil ? 0 : page.file?.rotation(page.index) ?? 0)
        return ((r % 360) + 360) % 360
    }
    /// Width and height as shown.
    public var displayedSize: (w: Double, h: Double) { PageLayoutMath.displayedSize(box: cropBox, rotation: rotation) }

    // MARK: changes

    /// Turns the page by a multiple of 90° (T-A2.55).
    public func rotated(by degrees: Int) -> OutPage {
        var o = self
        o.page.rotate = ((rotation + degrees) % 360 + 360) % 360
        return o
    }

    /// Moves the content (and annotations) by a matrix in page coordinates.
    func transformed(_ m: [Double]) -> OutPage {
        var o = self
        let cm = Data((PageLayoutMath.cm(m) + "\n").utf8)
        o.page.wrapPrefix = cm + (page.wrapPrefix ?? Data())
        o.page.annotTransform = Affine.then(page.annotTransform ?? Affine.identity, m)
        o.keepsViews = false
        return o
    }

    public enum ResizeMode: String, CaseIterable, Codable, Sendable {
        /// Scale the content to fit the new size, keeping proportions, centred.
        case fit
        /// Keep the content's size and centre it on the new paper.
        case center
    }

    /// The page on paper of a new size (as shown), its content fitted or centred (T-A2.65, T-A2.64).
    public func resized(to w: Double, _ h: Double, mode: ResizeMode = .fit, margin: Double = 0) -> OutPage {
        let target = PDFRect(margin, margin, w - 2 * margin, h - 2 * margin)
        let m = PageLayoutMath.placement(box: cropBox, rotation: rotation, into: target, scale: mode == .center ? 1 : nil)
        var o = transformed(m)
        o.page.rotate = 0
        o.page.boxes = ["MediaBox": [0, 0, w, h], "CropBox": [], "TrimBox": [], "BleedBox": [], "ArtBox": []]
        return o
    }

    /// Margins added (positive) or cut (negative) around the page as shown, in points; the content stays where it
    /// is (T-A2.66).
    public func withMargins(left: Double, bottom: Double, right: Double, top: Double) -> OutPage {
        let (w, h) = displayedSize
        let b = PageLayoutMath.unrotate(PDFRect(-left, -bottom, w + left + right, h + bottom + top), box: cropBox, rotation: rotation)
        var o = self
        o.page.boxes["MediaBox"] = b
        o.page.boxes["CropBox"] = []
        return o
    }

    /// Keeps only a rectangle of the page as shown (points from its bottom-left); the rest stays in the file but is
    /// hidden, as other PDF tools do (T-A2.38). True removal of what's outside is a redaction (M10).
    public func cropped(to r: PDFRect) -> OutPage {
        var o = self
        o.page.boxes["CropBox"] = PageLayoutMath.unrotate(r, box: cropBox, rotation: rotation)
        return o
    }

    /// Mirrors the page as shown, left–right or top–bottom (T-A2.56).
    public func flipped(horizontally: Bool) -> OutPage {
        let c = cropBox
        let cx = (c[0] + c[2]) / 2, cy = (c[1] + c[3]) / 2
        // On a page shown turned by 90° or 270°, left–right on screen is top–bottom in the page.
        let aroundX = horizontally == (rotation % 180 == 0)
        return transformed(aroundX ? [-1, 0, 0, 1, 2 * cx, 0] : [1, 0, 0, -1, 0, 2 * cy])
    }

    /// Scales the content about the page's centre, keeping the paper size (T-A2.67).
    public func scaledContent(_ s: Double) -> OutPage {
        let c = cropBox
        let cx = (c[0] + c[2]) / 2, cy = (c[1] + c[3]) / 2
        return transformed([s, 0, 0, s, cx * (1 - s), cy * (1 - s)])
    }

    /// Shifts the content as shown by dx, dy points.
    public func shifted(dx: Double, dy: Double) -> OutPage {
        let (x, y): (Double, Double)
        switch rotation {
        case 90: (x, y) = (-dy, dx)
        case 180: (x, y) = (-dx, -dy)
        case 270: (x, y) = (dy, -dx)
        default: (x, y) = (dx, dy)
        }
        return transformed([1, 0, 0, 1, x, y])
    }
}

/// Makes one output file from pages. Hold one job per output file.
public final class PageJob {
    public let composer = PDFComposer()
    var nameCounter = 0

    public init(producer: String) { composer.producer = producer }

    // MARK: checks

    /// Throws unless the file is open (with a password when it needs one) and allows `what`.
    public static func check(_ file: PDFFile, name: String, assemble: Bool = false, modify: Bool = false) throws {
        if file.needsPassword { throw PageToolError.needsPassword(name) }
        guard let sec = file.security else { return }
        if assemble, !sec.canAssemble { throw PageToolError.notAllowed(name, "changing its pages") }
        if modify, !sec.canModify { throw PageToolError.notAllowed(name, "changing its content") }
    }

    // MARK: sheets with several pages

    /// Names differ from job to job, so a page that went through an earlier job (marks, overlays) keeps its own
    /// resources: an added resource with the same name would replace them and redraw old marks with new content.
    private let nameToken = String(UInt32.random(in: 0...UInt32.max), radix: 36)
    func resourceName() -> String { nameCounter += 1; return "GPDF\(nameToken)p\(nameCounter)" }

    /// Draws `p` into `target` on a sheet: returns the content and the XObject it needs.
    func place(_ p: OutPage, into target: PDFRect, scale: Double? = nil, clip: PDFRect? = nil) throws -> (Data, String, PDFRef)? {
        guard let f = p.page.file else { return nil }
        let form = try composer.formXObject(f, page: p.page.index, bbox: p.cropBox)
        let name = resourceName()
        let m = PageLayoutMath.placement(box: p.cropBox, rotation: p.rotation, into: target, scale: scale)
        var s = "q\n"
        if let c = clip { s += "\(PDFSerializer.number(c.x)) \(PDFSerializer.number(c.y)) \(PDFSerializer.number(c.w)) \(PDFSerializer.number(c.h)) re W n\n" }
        s += "\(PageLayoutMath.cm(m))\n/\(name) Do\nQ\n"
        return (Data(s.utf8), name, form)
    }

    public struct SheetStyle {
        public var margin: Double = 0
        public var gap: Double = 0
        public var order: PageLayoutMath.Order = .rows
        public var rightToLeft = false
        public var frame = false
        public init(margin: Double = 0, gap: Double = 0, order: PageLayoutMath.Order = .rows, rightToLeft: Bool = false, frame: Bool = false) {
            self.margin = margin; self.gap = gap; self.order = order; self.rightToLeft = rightToLeft; self.frame = frame
        }
    }

    /// Several pages on each sheet (T-A2.69, T-A2.70). `pages` may hold nil for an empty cell.
    public func nUp(_ pages: [OutPage?], sheet: PaperSize, rows: Int, cols: Int, style: SheetStyle = SheetStyle()) throws -> [OutPage] {
        let cells = PageLayoutMath.cells(sheet: sheet, rows: rows, cols: cols, margin: style.margin, gap: style.gap,
                                         order: style.order, rightToLeft: style.rightToLeft)
        var out: [OutPage] = []
        var i = 0
        while i < pages.count {
            var content = Data(), xobjects = PDFDict(), shows: [(file: PDFFile, page: Int)] = []
            for c in cells where i < pages.count {
                defer { i += 1 }
                guard let p = pages[i] else { continue }
                if let (d, name, form) = try place(p, into: c) {
                    content.append(d); xobjects[name] = .ref(form); shows += p.shows
                    if style.frame {
                        content.append(Data("q 0.5 w 0 G \(PDFSerializer.number(c.x)) \(PDFSerializer.number(c.y)) \(PDFSerializer.number(c.w)) \(PDFSerializer.number(c.h)) re S Q\n".utf8))
                    }
                }
            }
            out.append(OutPage(generated: PDFComposer.Generated(mediaBox: [0, 0, sheet.width, sheet.height], content: content,
                                                                resources: PDFDict([("XObject", .dict(xobjects))])), shows: shows))
        }
        return out
    }

    /// A booklet: pages in folding order, two to a side (T-A2.71). Blank pages fill up to a multiple of four.
    public func booklet(_ pages: [OutPage], sheet: PaperSize, sheetsPerSignature: Int = 0, rightToLeft: Bool = false,
                        style: SheetStyle = SheetStyle()) throws -> [OutPage] {
        let sides = PageLayoutMath.bookletSides(pageCount: pages.count, sheetsPerSignature: sheetsPerSignature, rightToLeft: rightToLeft)
        var flat: [OutPage?] = []
        for s in sides { flat += [s.left >= 0 ? pages[s.left] : nil, s.right >= 0 ? pages[s.right] : nil] }
        var st = style
        st.rightToLeft = false; st.order = .rows
        return try nUp(flat, sheet: sheet.landscape, rows: 1, cols: 2, style: st)
    }

    /// A page printed large over several sheets (T-A2.35): each tile is a page of the tile size plus `margin`, with
    /// cut marks when asked.
    public func poster(_ p: OutPage, scale: Double, tile: PaperSize, overlap: Double = 0, margin: Double = 0, cutMarks: Bool = false) throws -> [OutPage] {
        let (w, h) = p.displayedSize
        let tw = tile.width - 2 * margin, th = tile.height - 2 * margin
        var out: [OutPage] = []
        for t in PageLayoutMath.posterTiles(w: w, h: h, scale: scale, tile: (w: tw, h: th), overlap: overlap) {
            let clip = PDFRect(margin, margin, t.w, t.h)
            let target = PDFRect(margin - t.x, margin - t.y, w * scale, h * scale)
            guard var (content, name, form) = try place(p, into: target, scale: scale, clip: clip) else { continue }
            if cutMarks {
                var s = "q 0.3 w 0 G\n"
                for (x, y) in [(clip.x, clip.y), (clip.x + clip.w, clip.y), (clip.x, clip.y + clip.h), (clip.x + clip.w, clip.y + clip.h)] {
                    let l = min(margin, 12)
                    s += "\(x - l) \(y) m \(x + l) \(y) l S \(x) \(y - l) m \(x) \(y + l) l S\n"
                }
                content.append(Data((s + "Q\n").utf8))
            }
            out.append(OutPage(generated: PDFComposer.Generated(mediaBox: [0, 0, t.w + 2 * margin, t.h + 2 * margin], content: content,
                                                                resources: PDFDict([("XObject", .dict(PDFDict([(name, .ref(form))])))])),
                               shows: p.shows))
        }
        return out
    }

    /// Cuts a page as shown into tiles at the given distances (halving scanned spreads, T-A2.36). Each tile keeps the
    /// page's links and annotations (only the visible area changes).
    public static func tiles(_ p: OutPage, verticalCuts: [Double], horizontalCuts: [Double], rightToLeft: Bool = false) -> [OutPage] {
        let (w, h) = p.displayedSize
        var rects = PageLayoutMath.tiles(w: w, h: h, verticalCuts: verticalCuts, horizontalCuts: horizontalCuts)
        if rightToLeft {
            let cols = verticalCuts.filter { $0 > 0 && $0 < w }.count + 1
            rects = stride(from: 0, to: rects.count, by: cols).flatMap { Array(rects[$0..<min(rects.count, $0 + cols)].reversed()) }
        }
        return rects.map { p.cropped(to: $0) }
    }

    /// All pages one under the other (or side by side) on one tall page (T-A2.37).
    public func stack(_ pages: [OutPage], vertical: Bool = true, gap: Double = 0) throws -> OutPage {
        let sizes = pages.map(\.displayedSize)
        let W = vertical ? (sizes.map(\.w).max() ?? 0) : sizes.reduce(0) { $0 + $1.w } + gap * Double(max(0, pages.count - 1))
        let H = vertical ? sizes.reduce(0) { $0 + $1.h } + gap * Double(max(0, pages.count - 1)) : (sizes.map(\.h).max() ?? 0)
        var content = Data(), xobjects = PDFDict(), shows: [(file: PDFFile, page: Int)] = []
        var pos = vertical ? H : 0
        for (k, p) in pages.enumerated() {
            let s = sizes[k]
            let target = vertical ? PDFRect((W - s.w) / 2, pos - s.h, s.w, s.h) : PDFRect(pos, (H - s.h) / 2, s.w, s.h)
            if let (d, name, form) = try place(p, into: target, scale: 1) { content.append(d); xobjects[name] = .ref(form); shows += p.shows }
            pos = vertical ? pos - s.h - gap : pos + s.w + gap
        }
        return OutPage(generated: PDFComposer.Generated(mediaBox: [0, 0, W, H], content: content, resources: PDFDict([("XObject", .dict(xobjects))])),
                       shows: shows)
    }

    /// A page mark (a form the size of the page as shown) drawn over or under a page inside a marked-content tag
    /// (M8). The form is placed in the page's own coordinates, so it stands upright as the page is shown.
    public func marked(_ p: OutPage, form: PDFRef, under: Bool, artifact: String) -> OutPage {
        var o = p
        let c = p.cropBox
        let toPage: [Double]
        switch p.rotation {
        case 90: toPage = [0, 1, -1, 0, c[2], c[1]]
        case 180: toPage = [-1, 0, 0, -1, c[2], c[3]]
        case 270: toPage = [0, -1, 1, 0, c[0], c[3]]
        default: toPage = [1, 0, 0, 1, c[0], c[1]]
        }
        let name = resourceName()
        let s = Data("\(artifact)\nq \(PageLayoutMath.cm(toPage))\n/\(name) Do\nQ\nEMC".utf8)
        if under { o.page.underlay = (p.page.underlay.map { $0 + Data("\n".utf8) } ?? Data()) + s }
        else { o.page.overlay = (p.page.overlay.map { $0 + Data("\n".utf8) } ?? Data()) + s }
        var xo = o.page.extraResources?["XObject"]?.dictValue ?? PDFDict()
        xo[name] = .ref(form)
        var er = o.page.extraResources ?? PDFDict()
        er["XObject"] = .dict(xo)
        o.page.extraResources = er
        return o
    }

    /// Another file's page drawn over or under a page, fitted to it (letterheads, stamps; T-A2.44, T-A2.45).
    public func layered(_ p: OutPage, with layer: OutPage, under: Bool, fit: Bool = true) throws -> OutPage {
        var o = p
        let c = p.cropBox
        // Placed in the page's own coordinates: undo the page's rotation so the layer stands upright as shown.
        guard let lf = layer.page.file else { return p }
        let form = try composer.formXObject(lf, page: layer.page.index, bbox: layer.cropBox)
        let name = resourceName()
        let (dw, dh) = p.displayedSize
        let shownM = PageLayoutMath.placement(box: layer.cropBox, rotation: layer.rotation, into: PDFRect(0, 0, dw, dh), scale: fit ? nil : 1)
        // Displayed → page coordinates.
        let toPage: [Double]
        switch p.rotation {
        case 90: toPage = [0, 1, -1, 0, c[2], c[1]]
        case 180: toPage = [-1, 0, 0, -1, c[2], c[3]]
        case 270: toPage = [0, -1, 1, 0, c[0], c[3]]
        default: toPage = [1, 0, 0, 1, c[0], c[1]]
        }
        let m = Affine.then(shownM, toPage)
        let s = Data("\(PageLayoutMath.cm(m))\n/\(name) Do".utf8)
        if under { o.page.underlay = (p.page.underlay.map { $0 + Data("\n".utf8) } ?? Data()) + s }
        else { o.page.overlay = (p.page.overlay.map { $0 + Data("\n".utf8) } ?? Data()) + s }
        var xo = o.page.extraResources?["XObject"]?.dictValue ?? PDFDict()
        xo[name] = .ref(form)
        var er = o.page.extraResources ?? PDFDict()
        er["XObject"] = .dict(xo)
        o.page.extraResources = er
        return o
    }

    // MARK: writing

    public enum OutlineMode {
        /// Each source's bookmarks follow their pages.
        case keep
        case none
        /// One entry per segment, with the segment's own bookmarks under it (`keepInner` false: entry only).
        case perSegment(keepInner: Bool)
        case custom([PDFOutlineItem])
    }
    public enum LabelsMode {
        /// Each page keeps the label it had in its file.
        case keep
        case none
        case custom([PDFPageLabelRange])
    }
    public struct Segment {
        public var title: String
        public var file: PDFFile
        public var firstOutputPage: Int
        public init(title: String, file: PDFFile, firstOutputPage: Int) { self.title = title; self.file = file; self.firstOutputPage = firstOutputPage }
    }
    public struct Options {
        public var outline: OutlineMode = .keep
        public var labels: LabelsMode = .keep
        public var segments: [Segment] = []
        /// Viewer settings, metadata, scripts and protection come from here (default: the first page's file).
        public var primary: PDFFile?
        /// Keep the primary file's password and permissions on the output.
        public var keepProtection = true
        public var removeSignatures = false
        public var dropFormFields = false
        public var mergeSameNamedFields = false
        public var info: [String: PDFObject] = [:]
        public var keepNamedDestinations = true
        /// New protection for the output (replaces the primary's); `removeProtection` writes it without any.
        public var newSecurity: PDFSecurity?
        public var newSecurityID: Data?
        public var removeProtection = false
        public init() {}
    }

    /// Writes the pages as one PDF.
    public func write(_ pages: [OutPage], options: Options = Options()) throws -> Data {
        guard !pages.isEmpty else { throw PageToolError.noPages }
        let c = composer
        c.pages = pages.map(\.page)
        c.dropFormFields = options.dropFormFields
        c.mergeSameNamedFields = options.mergeSameNamedFields
        let primary = options.primary ?? pages.first { $0.page.file != nil }?.page.file
        c.primary = primary
        c.removeSignatures = options.removeSignatures
        c.info = options.info
        // Which output page shows each source page first.
        var map: [ObjectIdentifier: [Int: (Int, Bool)]] = [:]
        var fileOrder: [PDFFile] = []
        for (o, p) in pages.enumerated() {
            for s in p.shows {
                let id = ObjectIdentifier(s.file)
                if map[id] == nil { fileOrder.append(s.file) }
                if map[id, default: [:]][s.page] == nil { map[id, default: [:]][s.page] = (o, p.keepsViews && p.shows.count == 1) }
            }
        }
        c.attachmentSources = fileOrder.filter { !$0.needsPassword }
        func remap(_ items: [PDFOutlineItem], _ f: PDFFile) -> [PDFOutlineItem] {
            let m = map[ObjectIdentifier(f)] ?? [:]
            return items.compactMap { it in
                var n = it
                n.children = remap(it.children, f)
                if case .page(let sp, let view) = it.target {
                    if let (op, keep) = m[sp] { n.target = .page(op, view: keep ? view : []) }
                    else if n.children.isEmpty { return nil }
                    else { n.target = .none }
                }
                return n
            }
        }
        switch options.outline {
        case .none: c.outline = []
        case .custom(let items): c.outline = items
        case .keep: c.outline = fileOrder.flatMap { remap($0.outline, $0) }
        case .perSegment(let inner):
            c.outline = options.segments.map { s in
                PDFOutlineItem(title: s.title, target: .page(s.firstOutputPage, view: []), children: inner ? remap(s.file.outline, s.file) : [])
            }
        }
        switch options.labels {
        case .none: c.labels = []
        case .custom(let r): c.labels = r
        case .keep: c.labels = Self.keptLabels(pages)
        }
        if options.keepNamedDestinations {
            var dests: [(name: String, page: Int, view: [PDFObject])] = []
            for f in fileOrder {
                let m = map[ObjectIdentifier(f)] ?? [:]
                for (name, t) in f.namedDestinations {
                    if case .page(let sp, let view) = t, let (op, keep) = m[sp] { dests.append((name, op, keep ? view : [])) }
                }
            }
            c.namedDestinations = dests
        }
        // Tagged structure only survives when the output is the primary's pages, unchanged and in order.
        if let pf = primary, pages.count == pf.pageCount,
           pages.enumerated().allSatisfy({ $0.element.page.file === pf && $0.element.page.index == $0.offset && $0.element.keepsViews }) {
            c.keepStructure = true
        }
        if let ns = options.newSecurity {
            c.encryption = ns
            c.encryptionID = options.newSecurityID
        } else if options.keepProtection, !options.removeProtection, let pf = primary, let sec = pf.security, sec.isAuthenticated {
            c.encryption = sec
            c.encryptionID = pf.trailerID.first
        }
        return try c.write()
    }

    /// Labels for the output: each page keeps the label it had; generated pages continue the numbering before them.
    /// Nil-equivalent (empty) when no page had a label.
    public static func keptLabels(_ pages: [OutPage]) -> [PDFPageLabelRange] {
        var parts: [(PDFPageLabelRange.Style?, String, Int)] = []
        var any = false
        for p in pages {
            if p.shows.count == 1, let s = p.shows.first {
                if let lp = s.file.labelParts(s.page) { parts.append(lp); any = true } else { parts.append((.decimal, "", s.page + 1)) }
            } else if let last = parts.last {
                parts.append((last.0, last.1, last.2 + 1))
            } else { parts.append((.decimal, "", 1)) }
        }
        guard any else { return [] }
        return compressLabels(parts)
    }

    /// The fewest ranges that give these labels.
    public static func compressLabels(_ parts: [(PDFPageLabelRange.Style?, String, Int)]) -> [PDFPageLabelRange] {
        var out: [PDFPageLabelRange] = []
        for (i, p) in parts.enumerated() {
            if i > 0 {
                let q = parts[i - 1]
                if q.0 == p.0, q.1 == p.1, (p.0 == nil || q.2 + 1 == p.2) { continue }
            }
            out.append(PDFPageLabelRange(start: i, style: p.0, prefix: p.1, firstNumber: p.2))
        }
        if out.count == 1, out[0].style == .decimal, out[0].prefix.isEmpty, out[0].firstNumber == 1 { return [] }
        return out
    }
}

/// Bytes a set of pages takes in a file: the objects they reach, shared fonts and pictures counted once (for split by
/// size, T-A2.29).
public final class PageSizeMeter {
    let file: PDFFile
    var objectSize: [Int: Int] = [:]
    var reach: [Int: Set<Int>] = [:]
    let blocked: Set<Int>

    public init(_ file: PDFFile) {
        self.file = file
        var b = Set(file.pages.compactMap { $0.ref?.num })
        if let r = file.catalog["Pages"]?.refValue { b.insert(r.num) }
        blocked = b
    }

    func refs(in o: PDFObject, into s: inout [Int]) {
        switch o {
        case .ref(let r): s.append(r.num)
        case .array(let a): for x in a { refs(in: x, into: &s) }
        case .dict(let d): for (k, v) in d.pairs where k != "Parent" && k != "P" { refs(in: v, into: &s) }
        case .stream(let d, _): for (k, v) in d.pairs where k != "Parent" { refs(in: v, into: &s) }
        default: break
        }
    }

    func reachable(page i: Int) -> Set<Int> {
        if let r = reach[i] { return r }
        var seen = Set<Int>()
        var stack: [Int] = []
        refs(in: .dict(file.pages[i].dict), into: &stack)
        while let n = stack.popLast() {
            if seen.contains(n) || blocked.contains(n) { continue }
            seen.insert(n)
            let o = file.object(PDFRef(n))
            if objectSize[n] == nil {
                var size = 20
                if case .stream(let d, let data) = o { size += data.count + PDFSerializer.data(.dict(d)).count } else { size += PDFSerializer.data(o).count }
                objectSize[n] = size
            }
            refs(in: o, into: &stack)
        }
        reach[i] = seen
        return seen
    }

    public func bytes(_ pages: [Int]) -> Int {
        var all = Set<Int>()
        for p in pages { all.formUnion(reachable(page: p)) }
        return all.reduce(300 + pages.count * 120) { $0 + (objectSize[$1] ?? 0) }
    }
}
