import Foundation
import CoreGraphics
import CoreText
import ImageIO
import CoreImage
import PDFKit

/// Page marks (M8): watermarks, headers and footers, page numbers, Bates numbers and backgrounds.
///
/// Each mark is drawn by Core Graphics into a page of its own (text stays real text, so it can be selected and found),
/// then placed over or under the document's page as a form, inside a Pagination artifact of the PDF standard
/// (Watermark, Header, Footer, PageNum, Bates; Background). That marking lets us, and other readers, tell marks from
/// the page's own content: they can be listed, updated and removed, also when another app made them. Our own marks
/// also carry their settings, so they can be edited later.

public struct MarkColor: Codable, Equatable, Sendable {
    public var r: Double, g: Double, b: Double
    public init(_ r: Double, _ g: Double, _ b: Double) { self.r = r; self.g = g; self.b = b }
    public static let black = MarkColor(0, 0, 0), red = MarkColor(0.85, 0.1, 0.1), grey = MarkColor(0.5, 0.5, 0.5), white = MarkColor(1, 1, 1)
    var cg: CGColor { CGColor(red: r, green: g, blue: b, alpha: 1) }
}

/// What a mark shows.
public enum MarkSource: Codable, Equatable, Sendable {
    case text(String)
    case image(Data)
    /// A page of another PDF (0-based page).
    case pdf(Data, page: Int)
    /// A plain colour (backgrounds).
    case color(MarkColor)
    /// A QR code of this text (macros allowed), drawn as squares so it stays sharp (T-A10.29).
    case qrCode(String)
    /// A printed grid of lines every `spacing` points (T-A8.66).
    case grid(spacing: Double, color: MarkColor)
}

/// Where a mark shows: always, only on screen, or only when printing (T-A10.51, T-A15.31).
public enum MarkVisibility: String, Codable, CaseIterable, Sendable { case always, screenOnly, printOnly }

/// Decodes a field when it is there and readable, so settings saved by older versions still open.
extension KeyedDecodingContainer {
    func take<T: Decodable>(_ k: Key, _ into: inout T) { if let v = try? decode(T.self, forKey: k) { into = v } }
}

public struct MarkFont: Codable, Equatable, Sendable {
    /// A PostScript or family name; unknown names fall back to Helvetica.
    public var name = "Helvetica"
    /// Points; 0 = fit (watermarks: the text is sized to `scale` of the page width).
    public var size: Double = 12
    public var color = MarkColor.black
    public var outlineColor: MarkColor?
    public var outlineWidth: Double = 0
    public var underline = false
    public init(name: String = "Helvetica", size: Double = 12, color: MarkColor = .black) { self.name = name; self.size = size; self.color = color }
    enum CodingKeys: String, CodingKey { case name, size, color, outlineColor, outlineWidth, underline }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        c.take(.name, &name); c.take(.size, &size); c.take(.color, &color); outlineColor = try? c.decode(MarkColor.self, forKey: .outlineColor)
        c.take(.outlineWidth, &outlineWidth); c.take(.underline, &underline)
    }
}

public enum MarkAnchor: String, Codable, CaseIterable, Sendable {
    case topLeft, top, topRight, left, center, right, bottomLeft, bottom, bottomRight
    var column: Int { switch self { case .topLeft, .left, .bottomLeft: return 0; case .top, .center, .bottom: return 1; default: return 2 } }
    var row: Int { switch self { case .topLeft, .top, .topRight: return 0; case .left, .center, .right: return 1; default: return 2 } }
    /// The same anchor seen in a mirror (left ↔ right), for even pages.
    var mirrored: MarkAnchor {
        switch self {
        case .topLeft: return .topRight; case .topRight: return .topLeft
        case .left: return .right; case .right: return .left
        case .bottomLeft: return .bottomRight; case .bottomRight: return .bottomLeft
        default: return self
        }
    }
}

/// Where a mark goes on the page.
public struct MarkPlacement: Codable, Equatable, Sendable {
    public var anchor = MarkAnchor.center
    /// Distance from the anchor's edges in points (horizontal, vertical); ignored for the centre line.
    public var dx: Double = 0
    public var dy: Double = 0
    /// Degrees, counter-clockwise.
    public var rotation: Double = 0
    /// Size as a share of the page width (pictures, PDF pages, and text with font size 0); nil = natural size.
    public var scale: Double? = 0.5
    /// Repeat the mark over the whole page with these gaps (points).
    public var tile = false
    public var tileGapX: Double = 72
    public var tileGapY: Double = 72
    public var behindPage = false
    public var opacity: Double = 1
    /// Swap left and right on even pages (bound documents).
    public var mirrorOnEvenPages = false
    /// Each page's mark slightly moved and turned, like a rubber stamp pressed by hand (T-A10.59).
    public var handStamp = false
    public init() {}
    enum CodingKeys: String, CodingKey { case anchor, dx, dy, rotation, scale, tile, tileGapX, tileGapY, behindPage, opacity, mirrorOnEvenPages, handStamp }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        c.take(.anchor, &anchor); c.take(.dx, &dx); c.take(.dy, &dy); c.take(.rotation, &rotation)
        scale = (try? c.decode(Double.self, forKey: .scale)) ?? (c.contains(.scale) ? nil : 0.5)
        c.take(.tile, &tile); c.take(.tileGapX, &tileGapX); c.take(.tileGapY, &tileGapY); c.take(.behindPage, &behindPage)
        c.take(.opacity, &opacity); c.take(.mirrorOnEvenPages, &mirrorOnEvenPages); c.take(.handStamp, &handStamp)
    }
}

/// Which pages get a mark.
public struct MarkPages: Codable, Equatable, Sendable {
    /// A page range as typed ("1-3, 7", "last", …); empty = all pages.
    public var range = ""
    public var subset = PageSelection.Subset.all
    public init(range: String = "", subset: PageSelection.Subset = .all) { self.range = range; self.subset = subset }

    public func pages(count: Int) throws -> [Int] {
        let base = range.trimmingCharacters(in: .whitespaces).isEmpty ? Array(0..<count) : try PageSelection.evaluate(range, pageCount: count)
        return PageSelection.apply(subset, to: base)
    }
}

public enum NumberStyle: String, Codable, CaseIterable, Sendable {
    case decimal, lowerRoman, upperRoman, lowerLetters, upperLetters
    public func format(_ n: Int) -> String {
        switch self {
        case .decimal: return String(n)
        case .lowerRoman: return PDFPageLabelRange.format(n, .lowerRoman)
        case .upperRoman: return PDFPageLabelRange.format(n, .upperRoman)
        case .lowerLetters: return PDFPageLabelRange.format(n, .lowerLetters)
        case .upperLetters: return PDFPageLabelRange.format(n, .upperLetters)
        }
    }
}

public struct BatesSettings: Codable, Equatable, Sendable {
    public var prefix = ""
    public var suffix = ""
    public var start = 1
    public var digits = 6
    /// How much the number goes up from one page to the next (1 to 9,999).
    public var step = 1
    public init(prefix: String = "", suffix: String = "", start: Int = 1, digits: Int = 6, step: Int = 1) {
        self.prefix = prefix; self.suffix = suffix; self.start = start; self.digits = digits; self.step = step
    }
    enum CodingKeys: String, CodingKey { case prefix, suffix, start, digits, step }
    public init(from decoder: Decoder) throws {
        self.init()
        let c = try decoder.container(keyedBy: CodingKeys.self)
        c.take(.prefix, &prefix); c.take(.suffix, &suffix); c.take(.start, &start); c.take(.digits, &digits); c.take(.step, &step)
        step = max(1, step)
    }
    /// The number on the k-th numbered page of a run, and the number the next run starts at after `count` pages.
    public func number(_ k: Int) -> Int { start + k * max(1, step) }
    public func next(after count: Int) -> Int { number(count) }
    /// The last number given, when the next run starts at `next`.
    public func last(beforeNext next: Int) -> Int { next - max(1, step) }
    public func format(_ n: Int) -> String {
        let s = String(n)
        return prefix + String(repeating: "0", count: max(0, digits - s.count)) + s + suffix
    }
}

/// A watermark: text, a picture or a PDF page, drawn over or under the chosen pages.
public struct Watermark: Codable, Equatable, Sendable {
    public var source = MarkSource.text("CONFIDENTIAL")
    public var font = MarkFont(name: "Helvetica-Bold", size: 0, color: .red)
    public var placement: MarkPlacement = { var p = MarkPlacement(); p.rotation = 45; p.opacity = 0.3; p.scale = 0.7; return p }()
    public var pages = MarkPages()
    /// Text drawn as shapes: it can't be selected or found, and needs no font in the file.
    public var textAsShapes = false
    public var visibility = MarkVisibility.always
    public init() {}
    enum CodingKeys: String, CodingKey { case source, font, placement, pages, textAsShapes, visibility }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        c.take(.source, &source); c.take(.font, &font); c.take(.placement, &placement); c.take(.pages, &pages)
        c.take(.textAsShapes, &textAsShapes); c.take(.visibility, &visibility)
    }
}

/// Headers and footers: six boxes (left, centre, right of header and footer) with macros, also used for page
/// numbers and Bates numbers.
public struct HeaderFooter: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable { case headerFooter, pageNumbers, bates }
    public var kind = Kind.headerFooter
    /// Header left, centre, right; footer left, centre, right.
    public var texts = ["", "", "", "", "", ""]
    public var font = MarkFont(name: "Helvetica", size: 10)
    /// Distances from the page edges in points: top, bottom, left, right.
    public var top: Double = 36, bottom: Double = 36, left: Double = 72, right: Double = 72
    public var pages = MarkPages()
    /// Swap left and right boxes on even pages.
    public var mirrorOnEvenPages = false
    public var numberStyle = NumberStyle.decimal
    /// The number shown on the first chosen page; nil = the page's own number.
    public var startNumber: Int?
    public var bates = BatesSettings()
    public var opacity: Double = 1
    /// Scale the page's content down so the header and footer don't cover it.
    public var shrinkContent = false
    public var visibility = MarkVisibility.always
    public init() {}
    enum CodingKeys: String, CodingKey {
        case kind, texts, font, top, bottom, left, right, pages, mirrorOnEvenPages, numberStyle, startNumber, bates, opacity, shrinkContent, visibility
    }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        c.take(.kind, &kind); c.take(.texts, &texts); c.take(.font, &font); c.take(.top, &top); c.take(.bottom, &bottom)
        c.take(.left, &left); c.take(.right, &right); c.take(.pages, &pages); c.take(.mirrorOnEvenPages, &mirrorOnEvenPages)
        c.take(.numberStyle, &numberStyle); startNumber = try? c.decode(Int.self, forKey: .startNumber); c.take(.bates, &bates)
        c.take(.opacity, &opacity); c.take(.shrinkContent, &shrinkContent); c.take(.visibility, &visibility)
        while texts.count < 6 { texts.append("") }
    }

    /// Page numbers at one place, as "{page}" or a pattern such as "Page {page} of {pages}".
    public static func pageNumbers(_ pattern: String = "{page}", at box: Int = 4) -> HeaderFooter {
        var h = HeaderFooter(); h.kind = .pageNumbers; h.texts[max(0, min(5, box))] = pattern; return h
    }
    public static func batesNumbers(_ b: BatesSettings, at box: Int = 5) -> HeaderFooter {
        var h = HeaderFooter(); h.kind = .bates; h.bates = b; h.texts[max(0, min(5, box))] = "{bates}"; return h
    }
}

/// A background: a colour, a picture or a PDF page behind (or in front of) the page's content.
public struct Background: Codable, Equatable, Sendable {
    public var source = MarkSource.color(MarkColor(1, 0.98, 0.9))
    public var placement: MarkPlacement = { var p = MarkPlacement(); p.behindPage = true; p.scale = 1; return p }()
    public var pages = MarkPages()
    public var visibility = MarkVisibility.always
    public init() {}
    enum CodingKeys: String, CodingKey { case source, placement, pages, visibility }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        c.take(.source, &source); c.take(.placement, &placement); c.take(.pages, &pages); c.take(.visibility, &visibility)
    }
}

/// Legal-style line numbers in the left margin, beside every line of text (T-A10.55).
public struct LineNumbers: Codable, Equatable, Sendable {
    public var font = MarkFont(name: "Helvetica", size: 8, color: MarkColor(0.35, 0.35, 0.35))
    /// Where the numbers end, from the left edge of the page (points).
    public var distance: Double = 30
    /// Number every line (1), or every fifth (5)…
    public var every = 1
    public var restartEachPage = true
    public var start = 1
    /// Lines this close to the top or bottom (headers, footers) aren't counted.
    public var skipTop: Double = 28, skipBottom: Double = 28
    public var pages = MarkPages()
    public var visibility = MarkVisibility.always
    public init() {}
    enum CodingKeys: String, CodingKey { case font, distance, every, restartEachPage, start, skipTop, skipBottom, pages, visibility }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        c.take(.font, &font); c.take(.distance, &distance); c.take(.every, &every); c.take(.restartEachPage, &restartEachPage)
        c.take(.start, &start); c.take(.skipTop, &skipTop); c.take(.skipBottom, &skipBottom); c.take(.pages, &pages); c.take(.visibility, &visibility)
    }
}

/// One mark of any kind, as stored with our marks so they can be edited.
public enum PageMark: Codable, Equatable, Sendable {
    case watermark(Watermark)
    case headerFooter(HeaderFooter)
    case background(Background)
    case lineNumbers(LineNumbers)

    public var kind: MarkKind {
        switch self {
        case .watermark: return .watermark
        case .background: return .background
        case .lineNumbers: return .lineNumbers
        case .headerFooter(let h): return h.kind == .pageNumbers ? .pageNumbers : h.kind == .bates ? .bates : .headerFooter
        }
    }
    public var pages: MarkPages {
        switch self {
        case .watermark(let w): return w.pages; case .headerFooter(let h): return h.pages; case .background(let b): return b.pages
        case .lineNumbers(let l): return l.pages
        }
    }
    public var visibility: MarkVisibility {
        switch self {
        case .watermark(let w): return w.visibility; case .headerFooter(let h): return h.visibility; case .background(let b): return b.visibility
        case .lineNumbers(let l): return l.visibility
        }
    }
}

/// Kinds of mark as the standard tags them; header and footer count as one kind here.
public enum MarkKind: String, Codable, CaseIterable, Sendable {
    case watermark, headerFooter, pageNumbers, bates, background, lineNumbers
    /// Artifact subtypes (Pagination) or type (Background) that belong to this kind.
    var tags: Set<String> {
        switch self {
        case .watermark: return ["Watermark"]
        case .headerFooter: return ["Header", "Footer"]
        case .pageNumbers: return ["PageNum"]
        case .bates: return ["Bates"]
        case .background: return ["Background"]
        case .lineNumbers: return ["LineNum"]
        }
    }
}

/// What macros read: the page, the document and the moment.
public struct MarkContext {
    public var pageIndex = 0
    public var pageCount = 1
    /// The number shown for this page (already counted from the start number).
    public var number = 1
    public var numberStyle = NumberStyle.decimal
    public var label = ""
    public var bates = ""
    public var date = Date()
    public var fileName = ""
    public var info: [String: String] = [:]
    public var locale = Locale.current
    /// Line numbers: the middle of each counted line (as shown, from the bottom) and the number of the first.
    public var lineMiddles: [Double] = []
    public var firstLine = 1
    public var userName = NSFullUserName()
    public var computerName = Host.current().localizedName ?? ""
    public init() {}
}

public enum MarkMacros {
    /// The macros a text box understands, with a short description for the picker.
    public static let all: [(macro: String, description: String)] = [
        ("{page}", "Page number"), ("{pages}", "Number of pages"), ("{label}", "Page label"),
        ("{date}", "Date"), ("{date:dd/MM/yyyy}", "Date in your own format"), ("{time}", "Time"),
        ("{file}", "File name without extension"), ("{filename}", "File name"),
        ("{title}", "Title"), ("{author}", "Author"), ("{subject}", "Subject"), ("{keywords}", "Keywords"),
        ("{bates}", "Bates number"),
        ("{user}", "Your name"), ("{computer}", "Computer name"),
        ("{creator}", "App that made the document"), ("{producer}", "App that wrote the PDF"), ("{appversion}", "This app’s version"),
    ]

    /// The text with every macro replaced; unknown macros stay as typed.
    public static func expand(_ template: String, _ c: MarkContext) -> String {
        var out = ""
        var rest = Substring(template)
        while let open = rest.firstIndex(of: "{") {
            out += rest[..<open]
            guard let close = rest[open...].firstIndex(of: "}") else { out += rest[open...]; return out }
            let body = String(rest[rest.index(after: open)..<close])
            out += value(body, c) ?? "{\(body)}"
            rest = rest[rest.index(after: close)...]
        }
        return out + rest
    }

    static func value(_ body: String, _ c: MarkContext) -> String? {
        let parts = body.split(separator: ":", maxSplits: 1).map(String.init)
        let name = parts.first?.lowercased() ?? "", arg = parts.count > 1 ? parts[1] : nil
        func formatted(_ style: DateFormatter.Style?, time: Bool) -> String {
            let f = DateFormatter(); f.locale = c.locale
            if let arg { f.dateFormat = arg } else if time { f.timeStyle = .short; f.dateStyle = .none } else { f.dateStyle = style ?? .medium; f.timeStyle = .none }
            return f.string(from: c.date)
        }
        switch name {
        case "page", "n": return c.numberStyle.format(c.number)
        case "pages", "total": return c.numberStyle == .decimal ? String(c.pageCount) : c.numberStyle.format(c.pageCount)
        case "label": return c.label.isEmpty ? String(c.pageIndex + 1) : c.label
        case "date": return formatted(nil, time: false)
        case "time": return formatted(nil, time: true)
        case "file": return (c.fileName as NSString).deletingPathExtension
        case "filename": return c.fileName
        case "title": return c.info["Title"] ?? ""
        case "author": return c.info["Author"] ?? ""
        case "subject": return c.info["Subject"] ?? ""
        case "keywords": return c.info["Keywords"] ?? ""
        case "bates": return c.bates
        case "user": return c.userName
        case "computer": return c.computerName
        case "creator": return c.info["Creator"] ?? ""
        case "producer": return c.info["Producer"] ?? ""
        case "appversion": return AppInfo.version
        default: return nil
        }
    }
}

/// A mark found in a document.
public struct FoundMark: Equatable {
    public var kind: MarkKind
    public var pages: [Int]
    /// Our own marks carry their settings; marks made by other apps don't.
    public var settings: PageMark?
}

public enum PageMarks {
    public static let pieceKey = "GPDFPageMarks"

    // MARK: applying

    /// Draws the marks over or under the pages (one rewrite). `batesStart` continues a series across files; the
    /// next free Bates number comes back in `nextBates`.
    public static func apply(_ marks: [PageMark], to pages: [OutPage], file: PDFFile, fileName: String, job: PageJob,
                             date: Date = Date(), locale: Locale = .current, only: Set<Int>? = nil) throws -> (pages: [OutPage], nextBates: Int?) {
        var out = pages
        var nextBates: Int?
        var lineMiddlesByPage: [Int: [Double]] = [:], lineFirst: [Int: Int] = [:]
        let info = infoStrings(file)
        let labels = PDFPageLabelRange.labels(file.pageLabelRanges, pageCount: pages.count)
        for mark in marks {
            let chosen = try mark.pages.pages(count: pages.count)
            guard !chosen.isEmpty else { continue }
            // One generated page per target page; equal drawings share one form.
            var forms: [String: PDFRef] = [:]
            // Each mark in a layer of its kind, named as other PDF apps name them, so a layers panel can hide it or
            // keep it from printing; screen-only and print-only marks say so in the layer's usage.
            let layer = layerName(mark.kind)
            var usage = PDFDict([("PageElement", .dict(PDFDict([("Subtype", .name(layer.element))])))])
            let view = mark.visibility != .printOnly, print = mark.visibility != .screenOnly
            if mark.visibility != .always {
                usage["View"] = .dict(PDFDict([("ViewState", .name(view ? "ON" : "OFF"))]))
                usage["Print"] = .dict(PDFDict([("PrintState", .name(print ? "ON" : "OFF"))]))
            }
            let group = job.composer.add(.dict(PDFDict([("Type", .name("OCG")), ("Name", .text(layer.name)), ("Usage", .dict(usage)),
                                                        (PDFComposer.markLayerKey, .bool(true))])))
            job.composer.addedOptionalContent.append((group: group, view: view, print: print))
            let oc = PDFDict([("OC", .ref(group))])
            // The settings once per mark, shared by every page's drawing, so any page that is left can tell them.
            let settingsRef = job.composer.add(.string(try JSONEncoder().encode(mark), hex: false))
            var lineCounter = 0
            var textDocs: [ObjectIdentifier: PDFDocument] = [:]
            for (k, p) in chosen.enumerated() {
                if case .lineNumbers(let l) = mark {
                    // Lines are counted on every chosen page, also those not drawn now (previews), so numbers run on.
                    let mids = lineMiddles(out[p], skipTop: l.skipTop, skipBottom: l.skipBottom, docs: &textDocs)
                    lineMiddlesByPage[p] = mids
                    lineFirst[p] = l.restartEachPage ? l.start : l.start + lineCounter
                    lineCounter += mids.count
                }
                if let only, !only.contains(p) {
                    if case .headerFooter(let h) = mark, h.kind == .bates { nextBates = h.bates.next(after: chosen.count) }
                    continue
                }
                let size = out[p].displayedSize
                var c = MarkContext()
                c.pageIndex = p; c.pageCount = pages.count; c.date = date; c.locale = locale
                c.fileName = fileName; c.info = info; c.label = labels?[p] ?? ""
                c.number = p + 1
                var drawKey = "\(size.w)x\(size.h)"
                if case .headerFooter(let h) = mark {
                    c.numberStyle = h.numberStyle
                    c.number = (h.startNumber.map { $0 + k }) ?? (p + 1)
                    c.bates = h.bates.format(h.bates.number(k))
                    if h.kind == .bates { nextBates = h.bates.next(after: chosen.count) }
                    let even = (p + 1) % 2 == 0
                    drawKey += "|" + h.texts.map { MarkMacros.expand($0, c) }.joined(separator: "\u{1}") + (h.mirrorOnEvenPages && even ? "|m" : "")
                } else if case .lineNumbers = mark {
                    c.lineMiddles = lineMiddlesByPage[p] ?? []
                    c.firstLine = lineFirst[p] ?? 1
                    guard !c.lineMiddles.isEmpty else { continue }
                    drawKey += "|\(c.firstLine)|" + c.lineMiddles.map { String(format: "%.1f", $0) }.joined(separator: ",")
                } else if case .watermark(let w) = mark {
                    if w.placement.mirrorOnEvenPages, (p + 1) % 2 == 0 { drawKey += "|m" }
                    if w.placement.handStamp { drawKey += "|s\(p)" }
                    if case .text(let t) = w.source, t.contains("{") { drawKey += "|" + MarkMacros.expand(t, c) }
                    if case .qrCode(let t) = w.source {
                        // The code's text, with the page's fields filled, must be there and must fit (T-A10.29).
                        let filled = MarkMacros.expand(t, c)
                        if filled.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            throw PageToolError.invalid(String(format: L("The QR code has no text on page %d. Type its text, or check the fields it uses."), p + 1))
                        }
                        if filled.utf8.count > QRMatrix.maxBytes {
                            throw PageToolError.invalid(String(format: L("Too long to fit in a QR code (page %d has %d bytes; at most %d). Shorten the text."), p + 1, filled.utf8.count, QRMatrix.maxBytes))
                        }
                        if t.contains("{") { drawKey += "|" + filled }
                    }
                }
                if case .headerFooter(let h) = mark, h.shrinkContent {
                    out[p] = shrink(out[p], top: h.top + h.font.size * 1.6, bottom: h.bottom + h.font.size * 1.6)
                }
                for (n, part) in parts(mark).enumerated() {
                    let form: PDFRef
                    let key = drawKey + "|part\(n)"
                    if let f = forms[key] { form = f } else {
                        let pdf = try render(part.mark, size: size, context: c, evenPage: (p + 1) % 2 == 0)
                        let drawn = try PDFFile(data: pdf)
                        var extra = piece(mark.kind, settingsRef)
                        for (k, v) in oc.pairs { extra[k] = v }
                        form = try job.composer.formXObject(drawn, page: 0, bbox: [0, 0, size.w, size.h], extra: extra)
                        forms[key] = form
                    }
                    out[p] = job.marked(out[p], form: form, under: behind(mark), artifact: part.tag)
                }
            }
        }
        return (out, nextBates)
    }

    static func behind(_ m: PageMark) -> Bool {
        switch m { case .watermark(let w): return w.placement.behindPage; case .background(let b): return b.placement.behindPage; case .headerFooter, .lineNumbers: return false }
    }

    /// The layer a kind of mark goes into, with the standard page-element type (HF header/footer, FG foreground,
    /// BG background).
    static func layerName(_ k: MarkKind) -> (name: String, element: String) {
        switch k {
        case .watermark: return ("Watermark", "FG")
        case .headerFooter, .pageNumbers, .bates: return ("Headers/Footers", "HF")
        case .background: return ("Background", "BG")
        case .lineNumbers: return ("Line Numbers", "HF")
        }
    }

    /// What one mark draws on a page, each with its tag: a header & footer is a Header (top boxes) and a Footer
    /// (bottom boxes), as other apps tag them; every other mark is one drawing.
    static func parts(_ m: PageMark) -> [(mark: PageMark, tag: String)] {
        guard case .headerFooter(let h) = m, h.kind == .headerFooter else { return [(m, artifact(m, page: 0))] }
        var top = h, bottom = h
        while top.texts.count < 6 { top.texts.append(""); bottom.texts.append("") }
        for i in 3..<6 { top.texts[i] = "" }
        for i in 0..<3 { bottom.texts[i] = "" }
        var out: [(PageMark, String)] = []
        if top.texts.contains(where: { !$0.isEmpty }) { out.append((.headerFooter(top), "/Artifact <</Type /Pagination /Subtype /Header>> BDC")) }
        if bottom.texts.contains(where: { !$0.isEmpty }) { out.append((.headerFooter(bottom), "/Artifact <</Type /Pagination /Subtype /Footer>> BDC")) }
        return out
    }

    /// The marked-content tag that wraps the mark.
    static func artifact(_ m: PageMark, page: Int) -> String {
        switch m.kind {
        case .watermark: return "/Artifact <</Type /Pagination /Subtype /Watermark>> BDC"
        case .pageNumbers: return "/Artifact <</Type /Pagination /Subtype /PageNum>> BDC"
        case .bates: return "/Artifact <</Type /Pagination /Subtype /Bates>> BDC"
        case .headerFooter: return "/Artifact <</Type /Pagination /Subtype /Header>> BDC"
        case .background: return "/Artifact <</Type /Background>> BDC"
        case .lineNumbers: return "/Artifact <</Type /Pagination /Subtype /LineNum>> BDC"
        }
    }

    static func piece(_ kind: MarkKind, _ settings: PDFRef) -> PDFDict {
        var priv = PDFDict()
        priv["Kind"] = .name(kind.rawValue)
        priv["Settings"] = .ref(settings)
        var app = PDFDict()
        app["LastModified"] = .string(Data(PDFComposer.pdfDate(Date()).utf8), hex: false)
        app["Private"] = .dict(priv)
        var pi = PDFDict()
        pi[pieceKey] = .dict(app)
        return PDFDict([("PieceInfo", .dict(pi))])
    }

    static func infoStrings(_ f: PDFFile) -> [String: String] {
        var d: [String: String] = [:]
        for k in ["Title", "Author", "Subject", "Keywords", "Creator", "Producer"] {
            if let v = f.resolve(f.info?[k]).textValue, !v.isEmpty { d[k] = v }
        }
        return d
    }

    /// Scales the page's own content toward its centre so the given bands at top and bottom stay free.
    static func shrink(_ p: OutPage, top: Double, bottom: Double) -> OutPage {
        let (w, h) = p.displayedSize
        guard h > top + bottom + 72 else { return p }
        let s = (h - top - bottom) / h
        let tx = w * (1 - s) / 2, ty = bottom - 0 * s
        let c = p.cropBox
        var o = p
        // In the page's own coordinates (the shrink is the same on every side, so rotation only moves the origin).
        let m: [Double] = [s, 0, 0, s, c[0] * (1 - s) + tx, c[1] * (1 - s) + ty]
        o.page.wrapPrefix = Data("q \(PageLayoutMath.cm(m))\n".utf8) + (p.page.wrapPrefix ?? Data())
        o.page.wrapSuffix = (p.page.wrapSuffix ?? Data()) + Data("\nQ".utf8)
        o.page.annotTransform = m
        return o
    }

    // MARK: drawing

    /// One page, the size of the target page as shown, with the mark drawn on it.
    static func render(_ mark: PageMark, size: (w: Double, h: Double), context c: MarkContext, evenPage: Bool) throws -> Data {
        let data = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: size.w, height: size.h)
        guard let consumer = CGDataConsumer(data: data as CFMutableData), let ctx = CGContext(consumer: consumer, mediaBox: &box, nil) else {
            throw PageToolError.invalid("The mark couldn’t be drawn.")
        }
        ctx.beginPDFPage(nil)
        switch mark {
        case .watermark(let w): drawWatermark(w, in: ctx, size: size, context: c, evenPage: evenPage)
        case .headerFooter(let h): drawHeaderFooter(h, in: ctx, size: size, context: c, evenPage: evenPage)
        case .background(let b): drawBackground(b, in: ctx, size: size)
        case .lineNumbers(let l): drawLineNumbers(l, in: ctx, size: size, context: c)
        }
        ctx.endPDFPage()
        ctx.closePDF()
        return data as Data
    }

    /// Something that can be drawn at a natural size.
    struct Drawable {
        var size: CGSize
        var draw: (CGContext) -> Void
    }

    static func drawable(_ src: MarkSource, font: MarkFont, context c: MarkContext, asShapes: Bool, alignment: Int = 1) -> Drawable? {
        switch src {
        case .text(let t):
            let text = MarkMacros.expand(t, c)
            guard !text.isEmpty else { return nil }
            let lines = TextBlock(text, font: font, size: font.size > 0 ? font.size : 72, alignment: alignment)
            return Drawable(size: lines.size) { ctx in lines.draw(ctx, asShapes: asShapes) }
        case .image(let d):
            guard let s = CGImageSourceCreateWithData(d as CFData, nil), let img = CGImageSourceCreateImageAtIndex(s, 0, nil) else { return nil }
            let props = CGImageSourceCopyPropertiesAtIndex(s, 0, nil) as? [CFString: Any]
            let dpi = (props?[kCGImagePropertyDPIWidth] as? Double).flatMap { $0 > 0 ? $0 : nil } ?? 72
            let sz = CGSize(width: Double(img.width) * 72 / dpi, height: Double(img.height) * 72 / dpi)
            return Drawable(size: sz) { ctx in ctx.draw(img, in: CGRect(origin: .zero, size: sz)) }
        case .pdf(let d, let page):
            guard let provider = CGDataProvider(data: d as CFData), let doc = CGPDFDocument(provider), let pg = doc.page(at: page + 1) else { return nil }
            let r = pg.getBoxRect(.cropBox)
            let turn = ((pg.rotationAngle % 360) + 360) % 360
            let sz = turn == 90 || turn == 270 ? CGSize(width: r.height, height: r.width) : r.size
            return Drawable(size: sz) { ctx in
                // The page upright as it is shown, at 1:1 (getDrawingTransform never scales up, and here it needn't).
                ctx.saveGState()
                ctx.concatenate(pg.getDrawingTransform(.cropBox, rect: CGRect(origin: .zero, size: sz), rotate: 0, preserveAspectRatio: true))
                ctx.clip(to: r)
                ctx.drawPDFPage(pg)
                ctx.restoreGState()
            }
        case .color(let col):
            return Drawable(size: .zero) { ctx in ctx.setFillColor(col.cg); ctx.fill(CGRect(x: -1e5, y: -1e5, width: 2e5, height: 2e5)) }
        case .qrCode(let t):
            let text = MarkMacros.expand(t, c)
            guard let m = QRMatrix.make(text) else { return nil }
            let module = 2.0, side = Double(m.size + 8) * module   // four modules of quiet zone on each side
            return Drawable(size: CGSize(width: side, height: side)) { ctx in
                ctx.setFillColor(CGColor(gray: 1, alpha: 1)); ctx.fill(CGRect(x: 0, y: 0, width: side, height: side))
                ctx.setFillColor(font.color.cg)
                for y in 0..<m.size { for x in 0..<m.size where m.dark(x, y) {
                    ctx.fill(CGRect(x: Double(x + 4) * module, y: side - Double(y + 5) * module, width: module, height: module))
                } }
            }
        case .grid:
            return nil   // drawn over the whole page by drawGrid
        }
    }

    static func drawGrid(spacing: Double, color: MarkColor, in ctx: CGContext, page: CGSize) {
        guard spacing >= 2 else { return }
        ctx.setStrokeColor(color.cg); ctx.setLineWidth(0.5)
        var x = 0.0
        while x <= page.width { ctx.move(to: CGPoint(x: x, y: 0)); ctx.addLine(to: CGPoint(x: x, y: page.height)); x += spacing }
        var y = 0.0
        while y <= page.height { ctx.move(to: CGPoint(x: 0, y: y)); ctx.addLine(to: CGPoint(x: page.width, y: y)); y += spacing }
        ctx.strokePath()
    }

    /// The point where a box of `size` sits for an anchor, with distances from the edges.
    static func origin(_ a: MarkAnchor, box: CGSize, page: CGSize, dx: Double, dy: Double) -> CGPoint {
        let x: Double = a.column == 0 ? dx : a.column == 1 ? (page.width - box.width) / 2 + dx : page.width - dx - box.width
        let y: Double = a.row == 0 ? page.height - dy - box.height : a.row == 1 ? (page.height - box.height) / 2 + dy : dy
        return CGPoint(x: x, y: y)
    }

    static func drawWatermark(_ w: Watermark, in ctx: CGContext, size: (w: Double, h: Double), context c: MarkContext, evenPage: Bool) {
        let page = CGSize(width: size.w, height: size.h)
        if case .grid(let spacing, let color) = w.source {
            ctx.setAlpha(max(0, min(1, w.placement.opacity)))
            drawGrid(spacing: spacing, color: color, in: ctx, page: page)
            return
        }
        guard let d = drawable(w.source, font: w.font, context: c, asShapes: w.textAsShapes) else { return }
        var natural = d.size
        var s = 1.0
        let fits: Bool = { if case .text = w.source { return w.font.size <= 0 } else { return true } }()
        if fits, let share = w.placement.scale, natural.width > 0 { s = page.width * share / natural.width }
        natural = CGSize(width: natural.width * s, height: natural.height * s)
        ctx.setAlpha(max(0, min(1, w.placement.opacity)))
        ctx.beginTransparencyLayer(auxiliaryInfo: nil)
        let anchor = w.placement.mirrorOnEvenPages && evenPage ? w.placement.anchor.mirrored : w.placement.anchor
        // A hand-pressed look: a small move and turn that differs from page to page but is the same each time.
        var jitter = (dx: 0.0, dy: 0.0, turn: 0.0)
        if w.placement.handStamp {
            var g = SeededRandom(seed: UInt64(c.pageIndex + 1) &* 0x9E3779B97F4A7C15)
            jitter = (g.next(in: -6...6), g.next(in: -6...6), g.next(in: -4...4))
        }
        func place(at o: CGPoint) {
            ctx.saveGState()
            // Rotate around the mark's centre.
            ctx.translateBy(x: o.x + natural.width / 2 + jitter.dx, y: o.y + natural.height / 2 + jitter.dy)
            ctx.rotate(by: (w.placement.rotation + jitter.turn) * .pi / 180)
            ctx.translateBy(x: -natural.width / 2, y: -natural.height / 2)
            ctx.scaleBy(x: s, y: s)
            d.draw(ctx)
            ctx.restoreGState()
        }
        if w.placement.tile {
            let stepX = natural.width + max(0, w.placement.tileGapX), stepY = natural.height + max(0, w.placement.tileGapY)
            guard stepX > 1, stepY > 1 else { ctx.endTransparencyLayer(); return }
            let reach = hypot(page.width, page.height)
            var y = page.height / 2 - (reach / stepY).rounded(.up) * stepY
            while y < page.height / 2 + reach {
                var x = page.width / 2 - (reach / stepX).rounded(.up) * stepX
                while x < page.width / 2 + reach { place(at: CGPoint(x: x, y: y)); x += stepX }
                y += stepY
            }
        } else {
            place(at: origin(anchor, box: natural, page: page, dx: w.placement.dx, dy: w.placement.dy))
        }
        ctx.endTransparencyLayer()
    }

    static func drawHeaderFooter(_ h: HeaderFooter, in ctx: CGContext, size: (w: Double, h: Double), context c: MarkContext, evenPage: Bool) {
        let page = CGSize(width: size.w, height: size.h)
        ctx.setAlpha(max(0, min(1, h.opacity)))
        let anchors: [MarkAnchor] = [.topLeft, .top, .topRight, .bottomLeft, .bottom, .bottomRight]
        for (k, t) in h.texts.enumerated() where k < 6 && !t.isEmpty {
            var a = anchors[k]
            if h.mirrorOnEvenPages && evenPage { a = a.mirrored }
            let text = MarkMacros.expand(t, c)
            guard !text.isEmpty else { continue }
            let block = TextBlock(text, font: h.font, size: max(1, h.font.size), alignment: a.column)
            let dx = a.column == 0 ? h.left : a.column == 2 ? h.right : 0
            let dy = a.row == 0 ? h.top : h.bottom
            let o = origin(a, box: block.size, page: page, dx: dx, dy: dy)
            ctx.saveGState()
            ctx.translateBy(x: o.x, y: o.y)
            block.draw(ctx, asShapes: false)
            ctx.restoreGState()
        }
    }

    /// The middle of each line of text on a page, measured from the bottom of the page as shown.
    static func lineMiddles(_ p: OutPage, skipTop: Double, skipBottom: Double, docs: inout [ObjectIdentifier: PDFDocument]) -> [Double] {
        guard p.page.generated == nil, let f = p.page.file else { return [] }
        let key = ObjectIdentifier(f)
        if docs[key] == nil { docs[key] = PDFDocument(data: Data(f.bytes)) }
        var page = docs[key]?.page(at: p.page.index)
        // Text of page marks (headers, watermarks, earlier line numbers) isn't a line of the document: read the page
        // with every mark taken out.
        if let content = try? f.pageContent(p.page.index), let clean = removing(Set(MarkKind.allCases), from: content) {
            var bare = OutPage(f, p.page.index)
            bare.page.replacementContent = clean
            if let d = try? PageTools.rewrite(f, name: "lines", pages: [bare], producer: "lines", outline: .none) { page = PDFDocument(data: d)?.page(at: 0) }
        }
        guard let page, let all = page.selection(for: page.bounds(for: .mediaBox)) else { return [] }
        let c = p.cropBox
        let (_, h) = p.displayedSize
        var mids: [Double] = []
        for line in all.selectionsByLine() {
            guard let s = line.string, !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
            let r = line.bounds(for: page)
            guard r.height > 0 else { continue }
            let px = r.midX, py = r.midY
            // Page coordinates → as shown (the inverse of the placement in PageJob.marked).
            let dy: Double
            switch p.rotation {
            case 90: dy = c[2] - px
            case 180: dy = c[3] - py
            case 270: dy = px - c[0]
            default: dy = py - c[1]
            }
            guard dy > skipBottom, dy < h - skipTop else { continue }
            if let last = mids.last, abs(last - dy) < 2 { continue }   // pieces of one line
            mids.append(dy)
        }
        return mids.sorted(by: >)
    }

    static func drawLineNumbers(_ l: LineNumbers, in ctx: CGContext, size: (w: Double, h: Double), context c: MarkContext) {
        let every = max(1, l.every)
        for (k, y) in c.lineMiddles.enumerated() {
            let n = c.firstLine + k
            guard n % every == 0 || every == 1 else { continue }
            let block = TextBlock(String(n), font: l.font, size: max(4, l.font.size), alignment: 2)
            ctx.saveGState()
            ctx.translateBy(x: l.distance - block.size.width, y: y - block.size.height / 2)
            block.draw(ctx, asShapes: false)
            ctx.restoreGState()
        }
    }

    static func drawBackground(_ b: Background, in ctx: CGContext, size: (w: Double, h: Double)) {
        let page = CGSize(width: size.w, height: size.h)
        ctx.setAlpha(max(0, min(1, b.placement.opacity)))
        if case .color(let col) = b.source {
            ctx.setFillColor(col.cg); ctx.fill(CGRect(origin: .zero, size: page)); return
        }
        guard let d = drawable(b.source, font: MarkFont(), context: MarkContext(), asShapes: false), d.size.width > 0 else { return }
        let s = page.width * (b.placement.scale ?? 1) / d.size.width
        let sz = CGSize(width: d.size.width * s, height: d.size.height * s)
        let o = origin(b.placement.anchor, box: sz, page: page, dx: b.placement.dx, dy: b.placement.dy)
        ctx.saveGState()
        ctx.translateBy(x: o.x + sz.width / 2, y: o.y + sz.height / 2)
        ctx.rotate(by: b.placement.rotation * .pi / 180)
        ctx.translateBy(x: -sz.width / 2, y: -sz.height / 2)
        ctx.scaleBy(x: s, y: s)
        d.draw(ctx)
        ctx.restoreGState()
    }

    // MARK: finding and removing

    /// The marks on each page, grouped by kind (one entry per kind, with every page it's on and, for our own marks,
    /// the settings of the first one found).
    public static func find(_ f: PDFFile) -> [FoundMark] {
        var byKind: [MarkKind: FoundMark] = [:]
        for p in 0..<f.pageCount {
            guard let data = try? f.pageContent(p) else { continue }
            let resources = f.dict(f.pages[p].dict["Resources"])
            for (kind, name) in spans(PDFContent.tokenize(data)) {
                var entry = byKind[kind] ?? FoundMark(kind: kind, pages: [], settings: nil)
                if entry.pages.last != p { entry.pages.append(p) }
                if entry.settings == nil, let name, let xo = f.dict(resources?["XObject"]), let ref = xo[name],
                   case .stream(let sd, _) = f.resolve(ref), let s = settings(sd, f) {
                    entry.settings = s
                }
                byKind[kind] = entry
            }
            // Watermark annotations (some apps store a watermark that way): found as made by another app.
            if hasWatermarkAnnotation(f, p) {
                var entry = byKind[.watermark] ?? FoundMark(kind: .watermark, pages: [], settings: nil)
                if entry.pages.last != p { entry.pages.append(p) }
                byKind[.watermark] = entry
            }
        }
        return MarkKind.allCases.compactMap { byKind[$0] }
    }

    static func settings(_ d: PDFDict, _ f: PDFFile) -> PageMark? {
        guard let pi = f.dict(d["PieceInfo"]), let app = f.dict(pi[pieceKey]), let priv = f.dict(app["Private"]),
              case .string(let s, _) = f.resolve(priv["Settings"]) else { return nil }
        return try? JSONDecoder().decode(PageMark.self, from: s)
    }

    /// Each artifact span on a page: its kind and the first form it draws.
    static func spans(_ ops: [PDFContent.Op]) -> [(MarkKind, String?)] {
        var out: [(MarkKind, String?)] = []
        var stack: [MarkKind?] = []
        var firstForm: String?
        for op in ops {
            switch op.name {
            case "BDC", "BMC":
                let k = op.name == "BDC" ? kindOf(op) : nil
                if stack.allSatisfy({ $0 == nil }), k != nil { firstForm = nil }
                stack.append(k)
            case "EMC":
                guard let k = stack.popLast() else { continue }
                if let k, stack.allSatisfy({ $0 == nil }) { out.append((k, firstForm)) }
            case "Do":
                if firstForm == nil, stack.contains(where: { $0 != nil }), case .name(let n)? = op.operands.first { firstForm = n }
            default: break
            }
        }
        return out
    }

    static func kindOf(_ op: PDFContent.Op) -> MarkKind? {
        guard op.operands.count >= 2, case .name("Artifact") = op.operands[0], case .dict(let d) = op.operands[1] else { return nil }
        let sub = d.name("Subtype"), type = d.name("Type")
        for k in MarkKind.allCases {
            if let sub, k.tags.contains(sub) { return k }
            if sub == nil, let type, k.tags.contains(type) { return k }
        }
        return nil
    }

    static func hasWatermarkAnnotation(_ f: PDFFile, _ p: Int) -> Bool {
        (f.array(f.pages[p].dict["Annots"]) ?? []).contains { f.dict($0)?.name("Subtype") == "Watermark" }
    }

    /// The page's content without the marks of these kinds; nil when it has none.
    public static func removing(_ kinds: Set<MarkKind>, from data: Data) -> Data? {
        removingWithNames(kinds, from: data)?.data
    }

    /// The same, with the names of the drawings only the removed marks used (to take out of the page's resources).
    static func removingWithNames(_ kinds: Set<MarkKind>, from data: Data) -> (data: Data, names: Set<String>)? {
        let ops = PDFContent.tokenize(data)
        var out: [PDFContent.Op] = []
        var depth = 0          // inside a removed span: nesting depth
        var removed = false
        var gone = Set<String>()
        for op in ops {
            if depth > 0 {
                if op.name == "BDC" || op.name == "BMC" { depth += 1 }
                if op.name == "EMC" { depth -= 1 }
                if op.name == "Do", case .name(let n)? = op.operands.first { gone.insert(n) }
                continue
            }
            if op.name == "BDC", let k = kindOf(op), kinds.contains(k) { depth = 1; removed = true; continue }
            out.append(op)
        }
        guard removed else { return nil }
        let still = Set(out.compactMap { op -> String? in
            guard op.name == "Do", case .name(let n)? = op.operands.first else { return nil }
            return n
        })
        return (PDFContent.serialize(out), gone.subtracting(still))
    }

    /// Pages with the marks of these kinds removed (pages without such marks are left as they are).
    public static func remove(_ kinds: Set<MarkKind>, from pages: [OutPage], file: PDFFile, only chosen: Set<Int>? = nil) -> (pages: [OutPage], changed: Int) {
        var out = pages
        var changed = 0
        for (i, p) in pages.enumerated() where chosen?.contains(i) ?? true {
            guard p.page.generated == nil, let f = p.page.file else { continue }
            var did = false
            if kinds.contains(.watermark), hasWatermarkAnnotation(f, p.page.index) {
                out[i].page.dropAnnotationSubtypes.insert("Watermark"); did = true
            }
            if let data = try? f.pageContent(p.page.index), let cleaned = removingWithNames(kinds, from: p.page.replacementContent ?? data) {
                out[i].page.replacementContent = cleaned.data
                out[i].page.dropResourceNames["XObject", default: []].formUnion(cleaned.names)
                did = true
            }
            if did { changed += 1 }
        }
        return (out, changed)
    }
}

/// Lines of text laid out with Core Text (right-to-left scripts and mixed scripts included).
struct TextBlock {
    var lines: [CTLine] = []
    var widths: [Double] = []
    var ascent: Double = 0, descent: Double = 0, leading: Double = 0
    var size: CGSize = .zero
    var alignment: Int
    var font: MarkFont

    init(_ text: String, font: MarkFont, size: Double, alignment: Int) {
        self.alignment = alignment
        self.font = font
        let ct = CTFontCreateWithName(font.name as CFString, size, nil)
        var attrs: [NSAttributedString.Key: Any] = [.font: ct, .foregroundColor: font.color.cg]
        if font.underline { attrs[.underlineStyle] = 1 }
        for line in text.components(separatedBy: .newlines) {
            let l = CTLineCreateWithAttributedString(NSAttributedString(string: line.isEmpty ? " " : line, attributes: attrs))
            lines.append(l)
            widths.append(CTLineGetTypographicBounds(l, nil, nil, nil))
        }
        ascent = CTFontGetAscent(ct); descent = CTFontGetDescent(ct); leading = max(CTFontGetLeading(ct), size * 0.2)
        let lineH = ascent + descent + leading
        self.size = CGSize(width: widths.max() ?? 0, height: lineH * Double(lines.count) - leading)
    }

    func draw(_ ctx: CGContext, asShapes: Bool) {
        let lineH = ascent + descent + leading
        for (k, l) in lines.enumerated() {
            let x = alignment == 0 ? 0 : alignment == 1 ? (size.width - widths[k]) / 2 : size.width - widths[k]
            let y = size.height - ascent - Double(k) * lineH
            ctx.saveGState()
            ctx.textMatrix = .identity
            ctx.textPosition = CGPoint(x: x, y: y)
            if asShapes {
                drawShapes(l, ctx, at: CGPoint(x: x, y: y))
            } else {
                if let o = font.outlineColor, font.outlineWidth > 0 {
                    ctx.setStrokeColor(o.cg); ctx.setLineWidth(font.outlineWidth); ctx.setTextDrawingMode(.fillStroke)
                }
                CTLineDraw(l, ctx)
            }
            ctx.restoreGState()
        }
    }

    /// The glyphs as filled shapes (no font in the file, nothing to select).
    func drawShapes(_ line: CTLine, _ ctx: CGContext, at origin: CGPoint) {
        ctx.setFillColor(font.color.cg)
        for run in (CTLineGetGlyphRuns(line) as? [CTRun]) ?? [] {
            let n = CTRunGetGlyphCount(run)
            guard n > 0, let attrs = CTRunGetAttributes(run) as? [NSAttributedString.Key: Any], let rf = attrs[.font] else { continue }
            let runFont = rf as! CTFont
            var glyphs = [CGGlyph](repeating: 0, count: n), pos = [CGPoint](repeating: .zero, count: n)
            CTRunGetGlyphs(run, CFRange(location: 0, length: n), &glyphs)
            CTRunGetPositions(run, CFRange(location: 0, length: n), &pos)
            for i in 0..<n {
                guard let path = CTFontCreatePathForGlyph(runFont, glyphs[i], nil) else { continue }
                ctx.saveGState()
                ctx.translateBy(x: origin.x + pos[i].x, y: origin.y + pos[i].y)
                ctx.addPath(path)
                ctx.fillPath()
                ctx.restoreGState()
            }
        }
    }
}

/// A small fixed-seed random source (the same marks every time a document is marked).
struct SeededRandom {
    var state: UInt64
    init(seed: UInt64) { state = seed == 0 ? 0x2545F4914F6CDD1D : seed }
    mutating func next() -> UInt64 { state ^= state << 13; state ^= state >> 7; state ^= state << 17; return state }
    mutating func next(in r: ClosedRange<Double>) -> Double { r.lowerBound + Double(next() % 10_000) / 10_000 * (r.upperBound - r.lowerBound) }
}

/// The dark and light modules of a QR code, from Core Image's generator.
struct QRMatrix {
    /// The most bytes a code holds at the medium error correction used here (version 40, byte mode).
    static let maxBytes = 2331
    let size: Int
    let bits: [Bool]
    func dark(_ x: Int, _ y: Int) -> Bool { bits[y * size + x] }

    static func make(_ text: String) -> QRMatrix? {
        guard !text.isEmpty, let f = CIFilter(name: "CIQRCodeGenerator") else { return nil }
        f.setValue(Data(text.utf8), forKey: "inputMessage")
        f.setValue("M", forKey: "inputCorrectionLevel")
        guard let img = f.outputImage else { return nil }
        let ext = img.extent.integral
        let w = Int(ext.width), h = Int(ext.height)
        guard w > 0, w == h else { return nil }
        var px = [UInt8](repeating: 0, count: w * h)
        let ctx = CIContext(options: [.useSoftwareRenderer: true])
        ctx.render(img, toBitmap: &px, rowBytes: w, bounds: ext, format: .L8, colorSpace: CGColorSpaceCreateDeviceGray())
        return QRMatrix(size: w, bits: px.map { $0 < 128 })
    }
}
