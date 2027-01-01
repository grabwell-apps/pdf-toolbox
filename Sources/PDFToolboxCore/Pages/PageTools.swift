import CoreGraphics
import Foundation

/// A file given to a page tool: the opened file, its display name and the pages to use (all when nil).
public struct PageInput {
    public var file: PDFFile
    public var name: String
    public var pages: [Int]?
    public init(file: PDFFile, name: String, pages: [Int]? = nil) { self.file = file; self.name = name; self.pages = pages }
    public var selectedPages: [Int] { pages ?? Array(0..<file.pageCount) }
}

/// What page tools do with form fields when files are combined (T-A5.57).
public enum FormFieldPolicy: String, CaseIterable, Codable, Sendable {
    /// Keep every field; later fields whose names are taken get a number (values kept).
    case rename
    /// Fields with the same name, type and value become one; other clashes are renamed.
    case mergeSameNamed
    /// Burn the values into the pages.
    case flatten
    /// Leave the fields out.
    case drop
}

public struct MergeOptions: Codable, Equatable, Sendable {
    public enum Bookmarks: String, CaseIterable, Codable, Sendable {
        /// Keep each file's bookmarks.
        case keep
        /// One bookmark per file, named after it, with the file's own bookmarks under it.
        case perFileWithInner
        /// One bookmark per file only.
        case perFile
        case none
    }
    public enum Labels: String, CaseIterable, Codable, Sendable {
        /// Each page keeps its label from its file.
        case keep
        /// Plain page numbers 1, 2, 3… through the merged file.
        case continuous
        /// Each file's pages labelled with its file name ("Report-1", "Report-2"…) (T-A2.100).
        case fileNames
    }
    public var bookmarks: Bookmarks = .keep
    public var labels: Labels = .keep
    /// A blank page after each file with an odd number of pages, so every file starts on a front side.
    public var blankAfterOddFiles = false
    /// Every page scaled to the width of the first page.
    public var sameWidth = false
    /// A contents page listing the files at the start.
    public var contentsPage = false
    public var contentsTitle = "Contents"
    public var dropComments = false
    public var dropFormFields = false
    /// Form fields: nil = rename clashes (or drop, when `dropFormFields`); optional so older saved settings load.
    public var formFields: FormFieldPolicy?
    public var fieldPolicy: FormFieldPolicy { dropFormFields ? .drop : formFields ?? .rename }
    /// Signatures can't stay valid in a merged file: their values are removed (the fields stay, empty).
    public var removeSignatures = true
    /// The name of the file each page came from, printed on the page (T-A10.13); nil = off. Optional so older
    /// saved settings load.
    public var fileNameStamp: FileNameStamp?
    public init() {}
}

/// Where and how big the source file's name is printed on merged pages.
public struct FileNameStamp: Codable, Equatable, Sendable {
    /// 0–5: top left, centre, right; bottom left, centre, right.
    public var box = 4
    public var size: Double = 10
    public var withExtension = false
    public init(box: Int = 4, size: Double = 10, withExtension: Bool = false) { self.box = box; self.size = size; self.withExtension = withExtension }
}

public enum PageTools {
    /// Each input that will be written into an output that can't carry its protection needs its owner password.
    public static func checkCarry(_ inputs: [PageInput], primary: PDFFile?) throws {
        for i in inputs {
            try PageJob.check(i.file, name: i.name, assemble: true)
            if let sec = i.file.security, i.file !== primary, !sec.isOwner {
                throw PageToolError.notAllowed(i.name, "copying its pages into another file")
            }
        }
    }

    // MARK: merge (T-A2.01–T-A2.12)

    public static func merge(_ inputs: [PageInput], options: MergeOptions = MergeOptions(), producer: String) throws -> Data {
        let files = inputs.filter { !$0.selectedPages.isEmpty }
        guard !files.isEmpty else { throw PageToolError.noPages }
        let primary = files[0].file
        try checkCarry(files, primary: primary)
        let job = PageJob(producer: producer)
        var pages: [OutPage] = []
        var segments: [PageJob.Segment] = []
        var firstW: Double?
        var segmentPages: [(input: PageInput, pages: [Int])] = []
        for inp in files {
            let firstHere = pages.count
            segments.append(PageJob.Segment(title: (inp.name as NSString).deletingPathExtension, file: inp.file, firstOutputPage: pages.count))
            for p in inp.selectedPages where p >= 0 && p < inp.file.pageCount {
                var o = OutPage(inp.file, p)
                if options.sameWidth {
                    let (w, h) = o.displayedSize
                    if let fw = firstW { if abs(w - fw) > 0.5 { o = o.resized(to: fw, h * fw / w) } } else { firstW = w }
                }
                pages.append(o)
            }
            segmentPages.append((inp, Array(firstHere..<pages.count)))
            let count = inp.selectedPages.count
            if options.blankAfterOddFiles, count % 2 == 1, let last = pages.last {
                let (w, h) = last.displayedSize
                pages.append(OutPage(generated: PDFComposer.Generated(mediaBox: [0, 0, w, h], content: Data())))
            }
        }
        if options.dropComments { pages = pages.map(dropComments) }
        // Each file's name on its own pages; added blank pages stay blank.
        if let stamp = options.fileNameStamp {
            for seg in segmentPages where !seg.pages.isEmpty {
                var h = HeaderFooter()
                h.texts[max(0, min(5, stamp.box))] = stamp.withExtension ? "{filename}" : "{file}"
                h.font.size = max(4, min(72, stamp.size))
                h.left = 36; h.right = 36; h.top = 20; h.bottom = 20
                h.pages = MarkPages(range: MarkPages.rangeText(seg.pages))
                pages = try PageMarks.apply([.headerFooter(h)], to: pages, file: seg.input.file, fileName: seg.input.name, job: job).pages
            }
        }
        var opts = PageJob.Options()
        opts.primary = primary
        opts.removeSignatures = options.removeSignatures
        opts.dropFormFields = options.fieldPolicy == .drop
        opts.mergeSameNamedFields = options.fieldPolicy == .mergeSameNamed
        switch options.bookmarks {
        case .keep: opts.outline = .keep
        case .perFile: opts.outline = .perSegment(keepInner: false)
        case .perFileWithInner: opts.outline = .perSegment(keepInner: true)
        case .none: opts.outline = .none
        }
        opts.labels = options.labels == .keep ? .keep : .none
        func fileNameLabels(offset: Int) -> [PDFPageLabelRange] {
            segments.map { PDFPageLabelRange(start: $0.firstOutputPage + offset, style: .decimal, prefix: $0.title + "-") }
        }
        if options.labels == .fileNames { opts.labels = .custom(fileNameLabels(offset: 0)) }
        if options.contentsPage {
            let size = pages[0].displayedSize
            let labels = options.labels == .keep ? PDFPageLabelRange.labels(PageJob.keptLabels(pages), pageCount: pages.count) : nil
            // Contents pages push everything back; their own count is known once laid out.
            var toc = PageGenerator.contentsPages(title: options.contentsTitle, entries: [], size: CGSize(width: size.w, height: size.h))
            var tocCount = 0
            for _ in 0..<3 {
                let entries = segments.map { s in
                    PageGenerator.TOCEntry(title: s.title, level: 1,
                                           pageLabel: labels?[s.firstOutputPage] ?? String(s.firstOutputPage + 1 + tocCount),
                                           target: s.firstOutputPage)
                }
                toc = PageGenerator.contentsPages(title: options.contentsTitle, entries: entries, size: CGSize(width: size.w, height: size.h))
                if toc.links.count == tocCount { break }
                tocCount = toc.links.count
            }
            let tocFile = try PDFFile(data: toc.data)
            var tocPages: [OutPage] = []
            for (k, links) in toc.links.enumerated() {
                var o = OutPage(tocFile, k)
                o.shows = []
                o.page.links = links.map { (rect: $0.rect, page: segments[$0.entry].firstOutputPage + toc.links.count) }
                tocPages.append(o)
            }
            for k in segments.indices { segments[k].firstOutputPage += tocPages.count }
            pages = tocPages + pages
            if case .keep = opts.labels, !PageJob.keptLabels(Array(pages.dropFirst(tocPages.count))).isEmpty {
                // Contents pages get roman numbers; the rest keep their labels.
                let rest = PageJob.keptLabels(Array(pages.dropFirst(tocPages.count))).map {
                    PDFPageLabelRange(start: $0.start + tocPages.count, style: $0.style, prefix: $0.prefix, firstNumber: $0.firstNumber)
                }
                opts.labels = .custom([PDFPageLabelRange(start: 0, style: .lowerRoman)] + rest)
            }
            if options.labels == .fileNames { opts.labels = .custom([PDFPageLabelRange(start: 0, style: .lowerRoman)] + fileNameLabels(offset: 0)) }
        }
        opts.segments = segments
        let out = try job.write(pages, options: opts)
        if options.fieldPolicy == .flatten, let flat = try FormWriter.flatten(PDFFile(data: out), producer: producer) { return flat }
        return out
    }

    static func dropComments(_ o: OutPage) -> OutPage {
        // Comments are every annotation that isn't a link or a form field.
        guard let f = o.page.file else { return o }
        let annots = f.array(f.pages[o.page.index].dict["Annots"]) ?? []
        let hasComments = annots.contains { a in
            let t = f.dict(a)?.name("Subtype") ?? ""
            return t != "Link" && t != "Widget"
        }
        guard hasComments else { return o }
        var c = o
        c.page.keepOnlyAnnotations = ["Link", "Widget"]
        return c
    }

    // MARK: extract, delete, reorder (T-A2.13–T-A2.24, T-A2.50–T-A2.54)

    /// A new file with these pages of one file, in this order (pages may repeat).
    public static func extract(_ input: PageInput, producer: String, keepProtection: Bool = true) throws -> Data {
        try PageJob.check(input.file, name: input.name, assemble: true)
        if !keepProtection, let sec = input.file.security, !sec.isOwner { throw PageToolError.notAllowed(input.name, "removing its protection") }
        let job = PageJob(producer: producer)
        var o = PageJob.Options()
        o.primary = input.file
        o.keepProtection = keepProtection
        return try job.write(input.selectedPages.map { OutPage(input.file, $0) }, options: o)
    }

    /// The file with changed pages (rotated, reordered, cropped…), keeping everything else.
    public static func rewrite(_ file: PDFFile, name: String, pages: [OutPage], producer: String, labels: PageJob.LabelsMode = .keep,
                               outline: PageJob.OutlineMode = .keep, job: PageJob? = nil) throws -> Data {
        try PageJob.check(file, name: name, assemble: true)
        let job = job ?? PageJob(producer: producer)
        var o = PageJob.Options()
        o.primary = file
        o.labels = labels
        o.outline = outline
        return try job.write(pages, options: o)
    }

    // MARK: split (T-A2.26–T-A2.33)

    public struct Part {
        public var pages: [Int]
        public var title: String
        public var data: Data
    }

    /// One file per part; each keeps the bookmarks, labels and links of its pages and the file's protection.
    public static func split(_ input: PageInput, parts: [[Int]], titles: [String] = [], producer: String) throws -> [Part] {
        try PageJob.check(input.file, name: input.name, assemble: true)
        return try parts.enumerated().compactMap { k, pages in
            guard !pages.isEmpty else { return nil }
            let data = try extract(PageInput(file: input.file, name: input.name, pages: pages), producer: producer)
            return Part(pages: pages, title: k < titles.count ? titles[k] : "", data: data)
        }
    }

    // MARK: insert (T-A2.46–T-A2.49)

    public static func blankPage(like p: OutPage?, size: PaperSize? = nil, style: PaperStyle = .plain) -> OutPage {
        let (w, h) = size.map { ($0.width, $0.height) } ?? p?.displayedSize ?? (PaperSize.a4.width, PaperSize.a4.height)
        return OutPage(generated: PDFComposer.Generated(mediaBox: [0, 0, w, h], content: style.content(width: w, height: h)))
    }

    // MARK: page labels (T-A2.75–T-A2.77)

    /// A contents page from the file's bookmarks (T-A2.08): inserted at `at`, entries down to `depth` levels.
    public static func contentsFromBookmarks(_ file: PDFFile, pages: [OutPage], at: Int, depth: Int, title: String,
                                             fontName: String = "Helvetica") throws -> [OutPage] {
        var entries: [PageGenerator.TOCEntry] = []
        var map: [Int: Int] = [:]
        for (k, p) in pages.enumerated() { for s in p.shows where s.file === file && map[s.page] == nil { map[s.page] = k } }
        func walk(_ items: [PDFOutlineItem], level: Int) {
            for it in items where level <= depth {
                if case .page(let sp, _) = it.target, let op = map[sp] {
                    entries.append(PageGenerator.TOCEntry(title: it.title, level: level, pageLabel: "", target: op))
                }
                walk(it.children, level: level + 1)
            }
        }
        walk(file.outline, level: 1)
        let size = pages.isEmpty ? (PaperSize.a4.width, PaperSize.a4.height) : pages[min(at, pages.count - 1)].displayedSize
        let labels = PDFPageLabelRange.labels(PageJob.keptLabels(pages), pageCount: pages.count)
        var toc = PageGenerator.contentsPages(title: title, entries: [], size: CGSize(width: size.0, height: size.1), fontName: fontName)
        var count = 0
        for _ in 0..<3 {
            let e = entries.map { en -> PageGenerator.TOCEntry in
                var x = en
                let shifted = en.target >= at ? en.target + count : en.target
                x.pageLabel = labels?[en.target] ?? String(shifted + 1)
                return x
            }
            toc = PageGenerator.contentsPages(title: title, entries: e, size: CGSize(width: size.0, height: size.1), fontName: fontName)
            if toc.links.count == count { break }
            count = toc.links.count
        }
        let tocFile = try PDFFile(data: toc.data)
        let tocPages: [OutPage] = toc.links.enumerated().map { k, links in
            var o = OutPage(tocFile, k)
            o.shows = []
            o.page.links = links.map { l in
                let t = entries[l.entry].target
                return (rect: l.rect, page: t >= at ? t + toc.links.count : t)
            }
            return o
        }
        var out = pages
        out.insert(contentsOf: tocPages, at: min(max(0, at), out.count))
        return out
    }
}

/// Settings of the pages-per-sheet, booklet, poster and tall-page tools (T-A2.68–T-A2.71, T-A2.35, T-A15.40,
/// T-A15.41). Lengths are in millimetres, as people type them.
public struct SheetLayout: Codable, Equatable, Sendable {
    public enum Mode: String, CaseIterable, Codable, Sendable { case perSheet, booklet, poster, tallPage }
    public enum Orientation: String, CaseIterable, Codable, Sendable { case automatic, portrait, landscape }
    public var mode: Mode = .perSheet
    public var perSheet = 2
    /// Rows × columns when `perSheet` is 0 (custom).
    public var rows = 2, cols = 2
    public var paper = "A4"
    public var orientation: Orientation = .automatic
    public var order: PageLayoutMath.Order = .rows
    public var rightToLeft = false
    public var marginMM = 0.0
    public var gapMM = 0.0
    public var frame = false
    public var sheetsPerSignature = 0
    public var posterScalePercent = 200.0
    public var overlapMM = 5.0
    public var cutMarks = true
    public init() {}

    static func pt(_ mm: Double) -> Double { mm * 72 / 25.4 }

    public var grid: (rows: Int, cols: Int) {
        if perSheet <= 0 { return (max(1, rows), max(1, cols)) }
        return PageLayoutMath.grid(for: perSheet, landscape: sheet.width > sheet.height)
    }

    /// The sheet for pages per sheet: two, six and eight pages go across a landscape sheet unless told otherwise.
    public var sheet: PaperSize {
        let p = PaperSize.named(paper) ?? .a4
        switch orientation {
        case .portrait: return p.portrait
        case .landscape: return p.landscape
        case .automatic:
            if mode == .booklet { return p.landscape }
            let landscapeCounts = [2, 3, 6, 8, 12]
            return landscapeCounts.contains(perSheet) ? p.landscape : p.portrait
        }
    }

    public func apply(_ pages: [OutPage], job: PageJob) throws -> [OutPage] {
        switch mode {
        case .perSheet:
            let g = grid
            return try job.nUp(pages, sheet: sheet, rows: g.rows, cols: g.cols,
                               style: .init(margin: Self.pt(marginMM), gap: Self.pt(gapMM), order: order, rightToLeft: rightToLeft, frame: frame))
        case .booklet:
            return try job.booklet(pages, sheet: PaperSize.named(paper) ?? .a4, sheetsPerSignature: sheetsPerSignature, rightToLeft: rightToLeft,
                                   style: .init(margin: Self.pt(marginMM), frame: frame))
        case .poster:
            let tile = orientation == .landscape ? (PaperSize.named(paper) ?? .a4).landscape : (PaperSize.named(paper) ?? .a4).portrait
            return try pages.flatMap { try job.poster($0, scale: posterScalePercent / 100, tile: tile, overlap: Self.pt(overlapMM),
                                                      margin: Self.pt(max(marginMM, cutMarks ? 8 : 0)), cutMarks: cutMarks) }
        case .tallPage:
            return [try job.stack(pages, gap: Self.pt(gapMM))]
        }
    }
}

extension PageTools {
    /// Pages of several files taken in turn (T-A2.22): each file with its own pace and order.
    public static func alternate(_ inputs: [PageInput], paces: [Int], reverse: [Bool], producer: String) throws -> Data {
        guard let primary = inputs.first?.file else { throw PageToolError.noPages }
        try checkCarry(inputs, primary: primary)
        let sel = inputs.map(\.selectedPages)
        let order = PageOrder.interleave(counts: sel.map(\.count), paces: paces, reverse: reverse)
        let job = PageJob(producer: producer)
        var o = PageJob.Options(); o.primary = primary; o.removeSignatures = true
        return try job.write(order.map { OutPage(inputs[$0.file].file, sel[$0.file][$0.page]) }, options: o)
    }

    /// The pages of `insert` after every `every` pages of `base` (T-A2.23).
    public static func insertRepeatedly(base: PageInput, insert: PageInput, every: Int, atEnd: Bool, producer: String) throws -> Data {
        try checkCarry([base, insert], primary: base.file)
        let bp = base.selectedPages, ip = insert.selectedPages
        let order = PageOrder.insertRepeatedly(baseCount: bp.count, every: every, insertPages: Array(ip.indices), atEnd: atEnd)
        let job = PageJob(producer: producer)
        var o = PageJob.Options(); o.primary = base.file; o.removeSignatures = true
        return try job.write(order.map { $0.file == 0 ? OutPage(base.file, bp[$0.page]) : OutPage(insert.file, ip[$0.page]) }, options: o)
    }
}

/// How the Split tool cuts a file (T-A2.26–T-A2.33).
public struct SplitSettings: Codable, Equatable, Sendable {
    public enum Method: String, CaseIterable, Codable, Sendable {
        case everyN, afterPages, afterOdd, afterEven, parts, size, bookmarks, blankPages, codeSheets, textChanges, textMatches
        /// Each listed range becomes its own file ("1-3; 4-10; 11-"), read from `afterPages` (T-A2.88).
        case ranges
    }
    public var method: Method = .everyN
    public var n = 1
    public var afterPages = ""
    public var maxMB = 10.0
    public var bookmarkLevel = 1
    public var bookmarkPattern = ""
    public var removeSeparators = true
    /// Regular expression: for textChanges its first group (or the whole match) is the value that starts a new part;
    /// for textMatches a part ends after each page where it matches.
    public var textPattern = ""
    public var naming = "[BASENAME]-[FILENUMBER]"
    public init() {}

    /// What the plan needs to look at pages: their text, which are blank, which carry a code sheet.
    public struct Inputs {
        public var texts: () -> [String]
        public var blankPages: () -> Set<Int>
        public var codePages: () -> Set<Int>
        public init(texts: @escaping () -> [String] = { [] }, blankPages: @escaping () -> Set<Int> = { [] }, codePages: @escaping () -> Set<Int> = { [] }) {
            self.texts = texts; self.blankPages = blankPages; self.codePages = codePages
        }
    }

    /// The parts (title, pages). Throws for settings that can't be used.
    public func plan(_ f: PDFFile, inputs: Inputs = Inputs()) throws -> [(title: String, pages: [Int])] {
        let n = f.pageCount
        func untitled(_ p: [[Int]]) -> [(title: String, pages: [Int])] { p.map { (title: "", pages: $0) } }
        switch method {
        case .everyN: return untitled(SplitPlan.everyN(max(1, self.n), pageCount: n))
        case .afterPages:
            let pages = try PageSelection.evaluate(afterPages, pageCount: n)
            return untitled(SplitPlan.after(pages, pageCount: n))
        case .ranges:
            let parts = afterPages.split(whereSeparator: { $0 == ";" || $0 == "\n" }).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            guard !parts.isEmpty else { throw PageToolError.invalid("Type the ranges, separated by semicolons, for example 1-3; 4-10; 11-.") }
            return try parts.map { (title: "", pages: try PageSelection.evaluate($0, pageCount: n)) }.filter { !$0.pages.isEmpty }
        case .afterOdd: return untitled(SplitPlan.afterEveryOdd(true, pageCount: n))
        case .afterEven: return untitled(SplitPlan.afterEveryOdd(false, pageCount: n))
        case .parts: return untitled(SplitPlan.parts(max(1, self.n), pageCount: n))
        case .size:
            guard maxMB > 0 else { throw PageToolError.invalid("Type a size larger than 0.") }
            let meter = PageSizeMeter(f)
            return untitled(SplitPlan.bySize(maxBytes: Int(maxMB * 1_000_000), pageCount: n) { meter.bytes($0) })
        case .bookmarks:
            if !bookmarkPattern.isEmpty, (try? NSRegularExpression(pattern: bookmarkPattern)) == nil {
                throw PageToolError.invalid("The bookmark pattern isn’t a valid regular expression.")
            }
            guard !f.outline.isEmpty else { throw PageToolError.invalid("This file has no bookmarks to split by.") }
            return SplitPlan.byBookmarks(f.outline, level: max(1, bookmarkLevel), pattern: bookmarkPattern, pageCount: n)
        case .blankPages: return untitled(SplitPlan.atSeparators(inputs.blankPages(), pageCount: n, removeSeparators: removeSeparators))
        case .codeSheets: return untitled(SplitPlan.atSeparators(inputs.codePages(), pageCount: n, removeSeparators: removeSeparators))
        case .textChanges, .textMatches:
            guard let re = try? NSRegularExpression(pattern: textPattern, options: [.caseInsensitive]), !textPattern.isEmpty else {
                throw PageToolError.invalid("Type a valid pattern to look for.")
            }
            let texts = inputs.texts()
            func match(_ t: String) -> NSTextCheckingResult? { re.firstMatch(in: t, range: NSRange(t.startIndex..., in: t)) }
            if method == .textMatches {
                let cuts = texts.enumerated().filter { match($0.element) != nil }.map(\.offset)
                return untitled(SplitPlan.after(cuts, pageCount: n))
            }
            let values: [String?] = (0..<n).map { i in
                guard i < texts.count, let m = match(texts[i]) else { return nil }
                let r = m.numberOfRanges > 1 && m.range(at: 1).location != NSNotFound ? m.range(at: 1) : m.range
                return Range(r, in: texts[i]).map { String(texts[i][$0]) }
            }
            return SplitPlan.byValue(values).map { (title: $0.value, pages: $0.pages) }
        }
    }
}

/// Ruled, squared and dotted blank pages (T-A2.95), drawn as thin vector lines.
public enum PaperStyle: String, CaseIterable, Codable, Sendable {
    case plain, lined, linedWide, squares5mm, squares1cm, squaresQuarterInch, dots5mm, graph, music

    public var title: String {
        switch self {
        case .plain: return L("Plain")
        case .lined: return L("Lined (7 mm)")
        case .linedWide: return L("Lined, wide (9 mm)")
        case .squares5mm: return L("Squares (5 mm)")
        case .squares1cm: return L("Squares (1 cm)")
        case .squaresQuarterInch: return L("Squares (¼ inch)")
        case .dots5mm: return L("Dots (5 mm)")
        case .graph: return L("Graph paper (1 mm and 1 cm)")
        case .music: return L("Music staves")
        }
    }

    /// The page's content stream.
    public func content(width w: Double, height h: Double) -> Data {
        let mm = 72 / 25.4
        var s = ""
        func f(_ v: Double) -> String { String(format: "%.2f", v) }
        func line(_ x1: Double, _ y1: Double, _ x2: Double, _ y2: Double) { s += "\(f(x1)) \(f(y1)) m \(f(x2)) \(f(y2)) l\n" }
        func grid(_ step: Double, colour: String, width lw: Double) {
            s += "\(colour) RG \(f(lw)) w\n"
            var x = 0.0; while x <= w + 0.01 { line(x, 0, x, h); x += step }
            var y = h; while y >= -0.01 { line(0, y, w, y); y -= step }
            s += "S\n"
        }
        let blue = "0.62 0.74 0.9"
        switch self {
        case .plain: return Data()
        case .lined, .linedWide:
            let step = (self == .lined ? 7.1 : 8.7) * mm
            s += "\(blue) RG 0.5 w\n"
            var y = h - 25 * mm; while y > 12 * mm { line(0, y, w, y); y -= step }
            s += "S\n0.92 0.45 0.45 RG 0.6 w\n"; line(30 * mm, 0, 30 * mm, h); s += "S\n"
        case .squares5mm: grid(5 * mm, colour: blue, width: 0.35)
        case .squares1cm: grid(10 * mm, colour: blue, width: 0.4)
        case .squaresQuarterInch: grid(18, colour: blue, width: 0.35)
        case .graph:
            grid(1 * mm, colour: "0.8 0.88 0.96", width: 0.2)
            grid(10 * mm, colour: "0.5 0.66 0.88", width: 0.5)
        case .dots5mm:
            s += "0.55 0.65 0.78 rg\n"
            var y = h - 5 * mm
            while y > 0 { var x = 5 * mm; while x < w { s += "\(f(x - 0.5)) \(f(y - 0.5)) 1 1 re\n"; x += 5 * mm }; y -= 5 * mm }
            s += "f\n"
        case .music:
            s += "0.35 0.35 0.35 RG 0.5 w\n"
            let gap = 2 * mm, staffHeight = 4 * gap, top = h - 20 * mm, space = 13 * mm
            var y = top
            while y - staffHeight > 15 * mm {
                for k in 0..<5 { let yy = y - Double(k) * gap; line(15 * mm, yy, w - 15 * mm, yy) }
                y -= staffHeight + space
            }
            s += "S\n"
        }
        return Data(s.utf8)
    }
}

extension PDFPageLabelRange {
    /// Page labels from the top-level bookmarks (T-A2.99): each bookmarked page starts a range named after its
    /// bookmark ("Introduction", then "Introduction 2", "Introduction 3"… on the pages up to the next bookmark).
    /// Pages before the first bookmark keep plain numbers. Empty when the file has no bookmarks with pages.
    public static func fromBookmarks(_ outline: [PDFOutlineItem], pageCount: Int) -> [PDFPageLabelRange] {
        var starts: [(Int, String)] = []
        for item in outline {
            guard case .page(let p, _) = item.target, p >= 0, p < pageCount, !starts.contains(where: { $0.0 == p }) else { continue }
            let t = item.title.trimmingCharacters(in: .whitespacesAndNewlines)
            starts.append((p, t.isEmpty ? String(format: L("Page %d"), p + 1) : t))
        }
        starts.sort { $0.0 < $1.0 }
        guard !starts.isEmpty else { return [] }
        var out: [PDFPageLabelRange] = []
        if starts[0].0 > 0 { out.append(PDFPageLabelRange(start: 0, style: .decimal)) }
        for (k, (p, title)) in starts.enumerated() {
            let end = k + 1 < starts.count ? starts[k + 1].0 : pageCount
            if end - p == 1 { out.append(PDFPageLabelRange(start: p, style: nil, prefix: title)) }
            else {
                // The first page shows the title alone; the next ones count on from 2.
                out.append(PDFPageLabelRange(start: p, style: nil, prefix: title))
                out.append(PDFPageLabelRange(start: p + 1, style: .decimal, prefix: title + " ", firstNumber: 2))
            }
        }
        return out
    }
}

extension PDFPageLabelRange {
    /// The ranges with page `page` given its own label `text`; the next page carries on with what it showed before
    /// (T-A2.98). An empty text gives the page back its plain number in its range.
    public static func setting(_ ranges: [PDFPageLabelRange], page: Int, to text: String, pageCount: Int) -> [PDFPageLabelRange] {
        let before = labels(ranges, pageCount: pageCount) ?? (1...max(1, pageCount)).map(String.init)
        var r = ranges.isEmpty ? [PDFPageLabelRange(start: 0, style: .decimal)] : ranges.sorted { $0.start < $1.start }
        if r.first?.start != 0 { r.insert(PDFPageLabelRange(start: 0, style: .decimal), at: 0) }
        // The range covering the next page, carried on from where it was.
        if page + 1 < pageCount, !r.contains(where: { $0.start == page + 1 }), let cover = r.last(where: { $0.start <= page + 1 }) {
            var next = cover
            next.start = page + 1
            next.firstNumber = cover.firstNumber + (page + 1 - cover.start)
            r.append(next)
        }
        r.removeAll { $0.start == page }
        if !text.isEmpty { r.append(PDFPageLabelRange(start: page, style: nil, prefix: text)) }
        else if let cover = r.last(where: { $0.start < page }) {
            var own = cover; own.start = page; own.firstNumber = cover.firstNumber + (page - cover.start); r.append(own)
        }
        r.sort { $0.start < $1.start }
        _ = before
        return r
    }
}
