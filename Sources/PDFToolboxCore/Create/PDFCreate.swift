import Foundation
import AppKit
import PDFKit
import ImageIO
import UniformTypeIdentifiers

extension PaperSize {
    /// Letter where it is the usual paper (the United States, Canada, Mexico, the Philippines, Chile, Colombia), A4
    /// elsewhere.
    public static func usual(region: String? = Locale.current.region?.identifier) -> PaperSize {
        ["US", "CA", "MX", "PH", "CL", "CO"].contains(region ?? "") ? .letter : .a4
    }
    public static var standard: [PaperSize] { all }
}

public struct PageSetup: Codable, Equatable, Sendable {
    public struct Margins: Codable, Equatable, Sendable {
        public var top: Double, left: Double, bottom: Double, right: Double
        public init(_ all: Double) { top = all; left = all; bottom = all; right = all }
        public init(top: Double, left: Double, bottom: Double, right: Double) { self.top = top; self.left = left; self.bottom = bottom; self.right = right }
    }
    public var paper: PaperSize = .usual()
    public var landscape = false
    public var margins = Margins(54)
    public init() {}
    public init(paper: PaperSize, landscape: Bool = false, margins: Margins = Margins(54)) { self.paper = paper; self.landscape = landscape; self.margins = margins }
    public var size: CGSize { landscape ? CGSize(width: paper.height, height: paper.width) : CGSize(width: paper.width, height: paper.height) }
}

/// Title, author and the rest written into created documents.
public struct DocumentInfo: Codable, Equatable, Sendable {
    public var title = "", author = "", subject = "", keywords = "", creator = "", producer = ""
    public init() {}
    public init(title: String, producer: String = "") { self.title = title; self.producer = producer }
}

public enum PDFCreate {
    // MARK: Blank documents (T-A9.1)

    public static func blank(_ setup: PageSetup = PageSetup(), pages: Int = 1, info: DocumentInfo = DocumentInfo()) -> Data {
        var box = CGRect(origin: .zero, size: setup.size)
        let out = NSMutableData()
        let ctx = CGContext(consumer: CGDataConsumer(data: out as CFMutableData)!, mediaBox: &box, auxiliary(info))!
        for _ in 0..<max(1, pages) { ctx.beginPDFPage(nil); ctx.endPDFPage() }
        ctx.closePDF()
        return finish(out as Data, info: info)
    }

    static func auxiliary(_ info: DocumentInfo) -> CFDictionary {
        var d: [CFString: Any] = [:]
        if !info.title.isEmpty { d[kCGPDFContextTitle] = info.title }
        if !info.author.isEmpty { d[kCGPDFContextAuthor] = info.author }
        if !info.subject.isEmpty { d[kCGPDFContextSubject] = info.subject }
        if !info.keywords.isEmpty { d[kCGPDFContextKeywords] = info.keywords }
        d[kCGPDFContextCreator] = info.creator.isEmpty ? AppInfo.name : info.creator
        return d as CFDictionary
    }

    /// Links, bookmarks and the producer go in afterwards.
    struct Link { var page: Int; var rect: CGRect; var url: URL }
    struct Mark { var title: String; var level: Int; var page: Int; var top: Double }

    static func finish(_ data: Data, info: DocumentInfo, links: [Link] = [], marks: [Mark] = []) -> Data {
        var data = data
        if !info.producer.isEmpty || !links.isEmpty, let doc = PDFDocument(data: data) {
            for l in links {
                guard let page = doc.page(at: l.page) else { continue }
                let a = PDFAnnotation(bounds: l.rect, forType: .link, withProperties: nil)
                a.url = l.url
                let b = PDFBorder(); b.lineWidth = 0; a.border = b
                page.addAnnotation(a)
            }
            var attrs = doc.documentAttributes ?? [:]
            if !info.producer.isEmpty { attrs[PDFDocumentAttribute.producerAttribute] = info.producer }
            doc.documentAttributes = attrs
            data = doc.dataRepresentation() ?? data
        }
        // Bookmarks are written by our composer (PDFKit leaves a new outline out when saving).
        guard !marks.isEmpty, let f = try? PDFFile(data: data) else { return data }
        var root: [PDFOutlineItem] = []
        var path: [(level: Int, index: [Int])] = []
        for m in marks {
            let item = PDFOutlineItem(title: m.title, target: .page(m.page, view: [.name("XYZ"), .null, .real(m.top), .null]))
            while let last = path.last, last.level >= m.level { path.removeLast() }
            if let parent = path.last {
                func insert(_ list: inout [PDFOutlineItem], _ idx: ArraySlice<Int>) -> Int {
                    if idx.count == 1 { list[idx.first!].children.append(item); return list[idx.first!].children.count - 1 }
                    return insert(&list[idx.first!].children, idx.dropFirst())
                }
                let k = insert(&root, parent.index[...])
                path.append((m.level, parent.index + [k]))
            } else {
                root.append(item)
                path.append((m.level, [root.count - 1]))
            }
        }
        let c = PDFComposer()
        c.primary = f; c.keepStructure = true; c.attachmentSources = [f]; c.keepPrimaryInfo = true
        c.pages = (0..<f.pageCount).map { PDFComposer.Page(file: f, index: $0) }
        c.outline = root
        c.producer = info.producer
        return (try? c.write()) ?? data
    }

    // MARK: Images (T-A9.10–T-A9.16)

    public struct ImageInput {
        public var name: String
        public var data: Data
        public init(name: String, data: Data) { self.name = name; self.data = data }
    }

    public struct ImageLayout: Codable, Equatable, Sendable {
        public enum PageSizing: String, Codable, CaseIterable, Sendable {
            /// Each page as big as its picture at the picture's resolution (72 ppi when it has none).
            case picture
            /// Every page the chosen paper size.
            case paper
        }
        public enum Fit: String, Codable, CaseIterable, Sendable {
            /// Shrink pictures that don't fit; never enlarge.
            case reduce
            /// Shrink or enlarge to fill the cell's width or height.
            case fit
            /// Cover the whole cell (parts may be cut off).
            case fill
            /// Actual size.
            case off
        }
        public enum HAlign: String, Codable, CaseIterable, Sendable { case left, center, right }
        public enum VAlign: String, Codable, CaseIterable, Sendable { case top, middle, bottom }
        public var sizing: PageSizing = .picture
        public var setup = PageSetup()
        /// Turn a paper page to landscape for wide pictures.
        public var autoOrientation = true
        public var columns = 1, rows = 1
        /// Space between cells (points).
        public var spacing: Double = 12
        public var fit: Fit = .reduce
        public var keepAspect = true
        public var hAlign: HAlign = .center
        public var vAlign: VAlign = .middle
        /// A label printed with each picture: {file} (name with extension), {name}, {page}, {n} (picture number).
        public var label: String?
        public var labelBelow = true
        public var labelSize: Double = 10
        /// A bookmark per picture, titled like its label or file name.
        public var bookmarks = false
        public init() {}
    }

    public struct ImageResult { public var data: Data; public var failed: [String] }

    /// The pictures of one file: every page of a multi-page TIFF, the first frame of others, upright.
    static func frames(_ data: Data) -> [(image: CGImage, dpi: Double, jpeg: Bool)] {
        guard let src = CGImageSourceCreateWithData(data as CFData, nil) else { return [] }
        let type = CGImageSourceGetType(src) as String? ?? ""
        let count = type == UTType.tiff.identifier ? CGImageSourceGetCount(src) : min(1, CGImageSourceGetCount(src))
        var out: [(CGImage, Double, Bool)] = []
        for i in 0..<count {
            let props = CGImageSourceCopyPropertiesAtIndex(src, i, nil) as? [CFString: Any] ?? [:]
            let dpi = (props[kCGImagePropertyDPIWidth] as? NSNumber)?.doubleValue ?? 72
            let orientation = (props[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1
            if type == UTType.jpeg.identifier, orientation == 1, count == 1, let provider = CGDataProvider(data: data as CFData),
               let img = CGImage(jpegDataProviderSource: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent) {
                out.append((img, dpi > 1 ? dpi : 72, true)); continue      // the JPEG goes into the PDF as it is
            }
            if orientation != 1 {
                let w = (props[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue ?? 0, h = (props[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue ?? 0
                let opts: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                                             kCGImageSourceThumbnailMaxPixelSize: max(w, h)]
                if let img = CGImageSourceCreateThumbnailAtIndex(src, i, opts as CFDictionary) { out.append((img, dpi > 1 ? dpi : 72, false)); continue }
            }
            if let img = CGImageSourceCreateImageAtIndex(src, i, nil) { out.append((img, dpi > 1 ? dpi : 72, false)) }
        }
        return out
    }

    public static func images(_ inputs: [ImageInput], layout l: ImageLayout = ImageLayout(), info: DocumentInfo = DocumentInfo(),
                              progress: ((Int, Int) -> Bool)? = nil) throws -> ImageResult {
        var items: [(img: CGImage, dpi: Double, name: String)] = []
        var failed: [String] = []
        for (k, inp) in inputs.enumerated() {
            if let progress, !progress(k, inputs.count) { throw PageToolError.invalid(L("Stopped.")) }
            let f = frames(inp.data)
            if f.isEmpty { failed.append(inp.name) }
            for fr in f { items.append((fr.image, fr.dpi, inp.name)) }
        }
        guard !items.isEmpty else { throw PageToolError.invalid(L("None of the pictures could be read.")) }
        let out = NSMutableData()
        var mediaBox = CGRect(origin: .zero, size: l.setup.size)
        let ctx = CGContext(consumer: CGDataConsumer(data: out as CFMutableData)!, mediaBox: &mediaBox, auxiliary(info))!
        var marks: [Mark] = []
        let perPage = l.sizing == .picture ? 1 : max(1, l.columns) * max(1, l.rows)
        var index = 0, pageNo = 0
        while index < items.count {
            let group = Array(items[index..<min(items.count, index + perPage)])
            var size: CGSize
            var margins = l.setup.margins
            if l.sizing == .picture {
                let it = group[0]
                size = CGSize(width: Double(it.img.width) * 72 / it.dpi, height: Double(it.img.height) * 72 / it.dpi)
                margins = .init(0)
                if l.label != nil { size.height += l.labelSize * 2 }
            } else {
                size = l.setup.size
                if l.autoOrientation, perPage == 1, (group[0].img.width > group[0].img.height) != (size.width > size.height) { size = CGSize(width: size.height, height: size.width) }
            }
            var box = CGRect(origin: .zero, size: size)
            ctx.beginPage(mediaBox: &box)
            let cols = l.sizing == .picture ? 1 : max(1, l.columns), rows = l.sizing == .picture ? 1 : max(1, l.rows)
            let gap = l.sizing == .picture ? 0 : l.spacing
            let cw = (size.width - margins.left - margins.right - Double(cols - 1) * gap) / Double(cols)
            let ch = (size.height - margins.top - margins.bottom - Double(rows - 1) * gap) / Double(rows)
            for (k, it) in group.enumerated() {
                let c = k % cols, r = k / cols
                var cell = CGRect(x: margins.left + Double(c) * (cw + gap), y: size.height - margins.top - Double(r + 1) * ch - Double(r) * gap, width: cw, height: ch)
                let labelText = l.label.map { expandLabel($0, file: it.name, page: pageNo + 1, n: index + k + 1) }
                var labelRect: CGRect?
                if labelText != nil {
                    let lh = l.labelSize * 1.6
                    labelRect = l.labelBelow ? CGRect(x: cell.minX, y: cell.minY, width: cell.width, height: lh) : CGRect(x: cell.minX, y: cell.maxY - lh, width: cell.width, height: lh)
                    cell.size.height -= lh
                    if l.labelBelow { cell.origin.y += lh }
                }
                let natural = CGSize(width: Double(it.img.width) * 72 / it.dpi, height: Double(it.img.height) * 72 / it.dpi)
                var dw = natural.width, dh = natural.height
                let sx = cell.width / natural.width, sy = cell.height / natural.height
                switch l.fit {
                case .reduce: let s = min(1, min(sx, sy)); dw *= s; dh *= s
                case .fit:
                    if l.keepAspect { let s = min(sx, sy); dw *= s; dh *= s } else { dw = cell.width; dh = cell.height }
                case .fill:
                    if l.keepAspect { let s = max(sx, sy); dw *= s; dh *= s } else { dw = cell.width; dh = cell.height }
                case .off: break
                }
                let x: Double = l.hAlign == .left ? cell.minX : l.hAlign == .right ? cell.maxX - dw : cell.midX - dw / 2
                let y: Double = l.vAlign == .bottom ? cell.minY : l.vAlign == .top ? cell.maxY - dh : cell.midY - dh / 2
                ctx.saveGState()
                ctx.clip(to: cell)
                ctx.interpolationQuality = .high
                ctx.draw(it.img, in: CGRect(x: x, y: y, width: dw, height: dh))
                ctx.restoreGState()
                if let labelText, let lr = labelRect { drawText(labelText, in: lr, size: l.labelSize, context: ctx, centred: true) }
                if l.bookmarks { marks.append(Mark(title: labelText ?? it.name, level: 1, page: pageNo, top: min(size.height, cell.maxY + 4))) }
            }
            ctx.endPage()
            index += group.count; pageNo += 1
        }
        ctx.closePDF()
        return ImageResult(data: finish(out as Data, info: info, marks: marks), failed: failed)
    }

    static func expandLabel(_ t: String, file: String, page: Int, n: Int) -> String {
        t.replacingOccurrences(of: "{file}", with: file).replacingOccurrences(of: "{name}", with: (file as NSString).deletingPathExtension)
            .replacingOccurrences(of: "{page}", with: "\(page)").replacingOccurrences(of: "{n}", with: "\(n)")
    }

    /// One line (or a few wrapped lines) of text in a rectangle, PDF coordinates.
    static func drawText(_ s: String, in rect: CGRect, size: Double, context ctx: CGContext, centred: Bool = false, bold: Bool = false, font family: String = "Helvetica") {
        let font = NSFont(name: bold ? "\(family)-Bold" : family, size: size) ?? (bold ? NSFont.boldSystemFont(ofSize: size) : NSFont.systemFont(ofSize: size))
        let para = NSMutableParagraphStyle(); para.alignment = centred ? .center : .left; para.lineBreakMode = .byWordWrapping
        let a = NSAttributedString(string: s, attributes: [.font: font, .foregroundColor: NSColor.black, .paragraphStyle: para])
        let fs = CTFramesetterCreateWithAttributedString(a)
        let frame = CTFramesetterCreateFrame(fs, CFRange(location: 0, length: 0), CGPath(rect: rect, transform: nil), nil)
        ctx.saveGState(); ctx.textMatrix = .identity
        CTFrameDraw(frame, ctx)
        ctx.restoreGState()
    }

    // MARK: Flowing documents (T-A9.31–T-A9.35)

    public struct TextLayout: Codable, Equatable, Sendable {
        public var setup = PageSetup()
        public var columns = 1
        public var columnGap: Double = 18
        /// A line between columns.
        public var divider = false
        public var dividerWidth: Double = 0.5
        public var dividerColor = "808080"
        /// Bookmarks from the headings.
        public var bookmarks = true
        public init() {}
    }

    /// Lays out styled text on pages (columns, pictures, tables and links included) and writes the PDF. Headings
    /// (paragraphs with a header level, as HTML and Markdown give them) become bookmarks.
    public static func attributed(_ text: NSAttributedString, layout l: TextLayout = TextLayout(), info: DocumentInfo = DocumentInfo()) -> Data {
        let storage = NSTextStorage(attributedString: text)
        let lm = NSLayoutManager()
        storage.addLayoutManager(lm)
        let size = l.setup.size, m = l.setup.margins
        let cols = max(1, l.columns)
        let contentW = size.width - m.left - m.right, contentH = size.height - m.top - m.bottom
        let colW = max(36, (contentW - Double(cols - 1) * l.columnGap) / Double(cols))
        var containers: [NSTextContainer] = []
        var empties = 0
        repeat {
            let tc = NSTextContainer(size: CGSize(width: colW, height: max(36, contentH)))
            tc.lineFragmentPadding = 0
            lm.addTextContainer(tc); containers.append(tc)
            let r = lm.glyphRange(for: tc)
            empties = r.length == 0 ? empties + 1 : 0
        } while storage.length > 0 && NSMaxRange(lm.glyphRange(for: containers.last!)) < lm.numberOfGlyphs && empties < 3 && containers.count < 20_000
        while containers.count % cols != 0 { let tc = NSTextContainer(size: CGSize(width: colW, height: contentH)); lm.addTextContainer(tc); containers.append(tc) }
        let out = NSMutableData()
        var box = CGRect(origin: .zero, size: size)
        let ctx = CGContext(consumer: CGDataConsumer(data: out as CFMutableData)!, mediaBox: &box, auxiliary(info))!
        var links: [Link] = [], marks: [Mark] = []
        var markedParagraphs = Set<Int>()
        let pageCount = containers.count / cols
        for p in 0..<pageCount {
            ctx.beginPDFPage(nil)
            ctx.saveGState()
            ctx.translateBy(x: 0, y: size.height); ctx.scaleBy(x: 1, y: -1)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: true)
            for c in 0..<cols {
                let tc = containers[p * cols + c]
                let origin = CGPoint(x: m.left + Double(c) * (colW + l.columnGap), y: m.top)
                let gr = lm.glyphRange(for: tc)
                guard gr.length > 0 else { continue }
                lm.drawBackground(forGlyphRange: gr, at: origin)
                lm.drawGlyphs(forGlyphRange: gr, at: origin)
                let cr = lm.characterRange(forGlyphRange: gr, actualGlyphRange: nil)
                storage.enumerateAttribute(.link, in: cr) { v, range, _ in
                    guard let v else { return }
                    let url = (v as? URL) ?? (v as? String).flatMap(URL.init(string:))
                    guard let url, url.scheme != nil else { return }
                    let g = lm.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
                    lm.enumerateEnclosingRects(forGlyphRange: g, withinSelectedGlyphRange: NSRange(location: NSNotFound, length: 0), in: tc) { r, _ in
                        let rr = r.offsetBy(dx: origin.x, dy: origin.y)
                        links.append(Link(page: p, rect: CGRect(x: rr.minX, y: size.height - rr.maxY, width: rr.width, height: rr.height), url: url))
                    }
                }
                if l.bookmarks {
                    let ns = storage.string as NSString
                    var loc = cr.location
                    while loc < NSMaxRange(cr) {
                        let pr = ns.paragraphRange(for: NSRange(location: loc, length: 0))
                        if !markedParagraphs.contains(pr.location), pr.location >= cr.location,
                           let ps = storage.attribute(.paragraphStyle, at: pr.location, effectiveRange: nil) as? NSParagraphStyle, ps.headerLevel > 0 {
                            let title = ns.substring(with: pr).trimmingCharacters(in: .whitespacesAndNewlines)
                            if !title.isEmpty {
                                let g = lm.glyphIndexForCharacter(at: pr.location)
                                let frag = lm.lineFragmentRect(forGlyphAt: g, effectiveRange: nil)
                                marks.append(Mark(title: title, level: ps.headerLevel, page: p, top: size.height - (frag.minY + origin.y) + 2))
                                markedParagraphs.insert(pr.location)
                            }
                        }
                        loc = NSMaxRange(pr)
                    }
                }
            }
            NSGraphicsContext.restoreGraphicsState()
            if l.divider, cols > 1 {
                let v = UInt32(l.dividerColor, radix: 16) ?? 0x808080
                ctx.setStrokeColor(CGColor(srgbRed: CGFloat((v >> 16) & 255) / 255, green: CGFloat((v >> 8) & 255) / 255, blue: CGFloat(v & 255) / 255, alpha: 1))
                ctx.setLineWidth(l.dividerWidth)
                for c in 1..<cols {
                    let x = m.left + Double(c) * (colW + l.columnGap) - l.columnGap / 2
                    ctx.move(to: CGPoint(x: x, y: m.top)); ctx.addLine(to: CGPoint(x: x, y: size.height - m.bottom))
                }
                ctx.strokePath()
            }
            ctx.restoreGState()
            ctx.endPDFPage()
        }
        ctx.closePDF()
        return finish(out as Data, info: info, links: links, marks: l.bookmarks ? marks : [])
    }

    // MARK: Plain text (T-A9.31)

    public enum ParagraphRule: String, Codable, CaseIterable, Sendable {
        /// Guess from the text: prose with blank lines between paragraphs joins its lines; anything else keeps them.
        case auto
        /// Every line break starts a new line.
        case eachNewline
        /// Single line breaks join lines; a blank line starts a new paragraph.
        case blankLine
    }

    public struct TextOptions: Codable, Equatable, Sendable {
        public var rule: ParagraphRule = .auto
        public var fontName = "Helvetica"
        public var fontSize: Double = 11
        /// Use a fixed-width font (code, logs, tables made of spaces).
        public var monospaced = false
        public var tabWidth = 4
        public init() {}
    }

    /// The text of a file: byte-order marks first, then UTF-8, UTF-16 by its zero bytes, else Windows Latin 1.
    public static func decodeText(_ data: Data, encoding forced: String.Encoding? = nil) -> String {
        if let forced, let s = String(data: data, encoding: forced) { return s }
        let b = [UInt8](data.prefix(4))
        if b.starts(with: [0xEF, 0xBB, 0xBF]) { return String(decoding: data.dropFirst(3), as: UTF8.self) }
        if b.starts(with: [0xFF, 0xFE, 0, 0]), let s = String(data: data, encoding: .utf32LittleEndian) { return s }
        if b.starts(with: [0xFF, 0xFE]), let s = String(data: data.dropFirst(2), encoding: .utf16LittleEndian) { return s }
        if b.starts(with: [0xFE, 0xFF]), let s = String(data: data.dropFirst(2), encoding: .utf16BigEndian) { return s }
        if let s = String(data: data, encoding: .utf8) { return s }
        let sample = data.prefix(4096)
        let zeroEven = stride(from: 0, to: sample.count, by: 2).filter { sample[sample.startIndex + $0] == 0 }.count
        let zeroOdd = stride(from: 1, to: sample.count, by: 2).filter { sample[sample.startIndex + $0] == 0 }.count
        if zeroOdd > sample.count / 8, let s = String(data: data, encoding: .utf16LittleEndian) { return s }
        if zeroEven > sample.count / 8, let s = String(data: data, encoding: .utf16BigEndian) { return s }
        return String(data: data, encoding: .windowsCP1252) ?? String(decoding: data, as: UTF8.self)
    }

    public static func styledText(_ raw: String, options o: TextOptions = TextOptions()) -> NSAttributedString {
        var text = raw.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n").replacingOccurrences(of: "\u{0C}", with: "\n")
        var rule = o.rule
        if rule == .auto {
            let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
            let blank = lines.filter { $0.trimmingCharacters(in: .whitespaces).isEmpty }.count
            let long = lines.filter { $0.count > 50 }.count
            let filled = lines.count - blank
            rule = blank > 0 && filled > 0 && long * 2 >= filled && !text.contains("\t") ? .blankLine : .eachNewline
        }
        if rule == .blankLine {
            text = text.components(separatedBy: "\n\n").map { para in
                para.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.joined(separator: " ")
            }.filter { !$0.isEmpty }.joined(separator: "\n")
        }
        let font = (o.monospaced ? NSFont.monospacedSystemFont(ofSize: o.fontSize, weight: .regular) : NSFont(name: o.fontName, size: o.fontSize)) ?? NSFont.systemFont(ofSize: o.fontSize)
        let ps = NSMutableParagraphStyle()
        let tab = Double(o.tabWidth) * ("    " as NSString).size(withAttributes: [.font: font]).width / 4
        ps.tabStops = (1...40).map { NSTextTab(textAlignment: .left, location: tab * Double($0)) }
        ps.defaultTabInterval = tab
        if rule == .blankLine { ps.paragraphSpacing = o.fontSize * 0.6 }
        return NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: NSColor.black, .paragraphStyle: ps])
    }

    public static func text(_ raw: String, options o: TextOptions = TextOptions(), layout l: TextLayout = TextLayout(), info: DocumentInfo = DocumentInfo()) -> Data {
        var layout = l; layout.bookmarks = false
        return attributed(styledText(raw, options: o), layout: layout, info: info)
    }

    // MARK: Rich documents through the system's readers

    public enum RichKind: String, Codable, Sendable { case rtf, rtfd, doc, docx, odt, html, webArchive }

    /// RTF, Word, OpenDocument text and HTML read by macOS's own text system (a simple layout: no Office needed).
    /// Call on the main thread for HTML. The document's own paper size and margins are used when it has them.
    public static func richText(_ data: Data, kind: RichKind) throws -> (NSAttributedString, PageSetup?) {
        let type: NSAttributedString.DocumentType
        switch kind {
        case .rtf: type = .rtf
        case .rtfd: type = .rtfd
        case .doc: type = .docFormat
        case .docx: type = .officeOpenXML
        case .odt: type = .openDocument
        case .html: type = .html
        case .webArchive: type = .webArchive
        }
        var attrs: NSDictionary?
        var options: [NSAttributedString.DocumentReadingOptionKey: Any] = [.documentType: type]
        if kind == .html { options[.characterEncoding] = String.Encoding.utf8.rawValue }
        let s = try NSAttributedString(data: data, options: options, documentAttributes: &attrs)
        var setup: PageSetup?
        if let a = attrs as? [NSAttributedString.DocumentAttributeKey: Any], let paper = a[.paperSize] as? NSSize, paper.width > 100, paper.height > 100 {
            var p = PageSetup(paper: PaperSize(L("Document size"), min(paper.width, paper.height), max(paper.width, paper.height)), landscape: paper.width > paper.height)
            if let t = a[.topMargin] as? Double, let b = a[.bottomMargin] as? Double, let lm = a[.leftMargin] as? Double, let r = a[.rightMargin] as? Double {
                p.margins = .init(top: t, left: lm, bottom: b, right: r)
            }
            setup = p
        }
        return (s, setup)
    }

    // MARK: CSV tables (T-A9.36)

    public struct CSVOptions: Codable, Equatable, Sendable {
        /// nil detects the delimiter (comma, semicolon, tab or bar).
        public var delimiter: String?
        public var quote = "\""
        /// The first row is a header: bold, shaded and repeated on every page.
        public var headerRow = true
        public var fontName = "Helvetica"
        public var fontSize: Double = 9
        public var gridLines = true
        public init() {}
    }

    public static func parseCSV(_ text: String, delimiter: Character? = nil, quote: Character = "\"") -> [[String]] {
        let sep: Character = delimiter ?? {
            let firstLines = text.split(separator: "\n", maxSplits: 5).prefix(5)
            let candidates: [Character] = [",", ";", "\t", "|"]
            return candidates.max { a, b in
                let ca = firstLines.map { $0.filter { $0 == a }.count }, cb = firstLines.map { $0.filter { $0 == b }.count }
                func score(_ c: [Int]) -> Int { guard let f = c.first, f > 0 else { return 0 }; return c.allSatisfy { $0 == f } ? f * 10 : f }
                return score(ca) < score(cb)
            } ?? ","
        }()
        var rows: [[String]] = [], row: [String] = [], field = "", inQuotes = false
        var it = Array(text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n"))
        if it.first == "\u{FEFF}" { it.removeFirst() }
        var i = 0
        while i < it.count {
            let ch = it[i]
            if inQuotes {
                if ch == quote { if i + 1 < it.count, it[i + 1] == quote { field.append(quote); i += 1 } else { inQuotes = false } }
                else { field.append(ch) }
            } else if ch == quote, field.isEmpty { inQuotes = true }
            else if ch == sep { row.append(field); field = "" }
            else if ch == "\n" { row.append(field); rows.append(row); row = []; field = "" }
            else { field.append(ch) }
            i += 1
        }
        if !field.isEmpty || !row.isEmpty { row.append(field); rows.append(row) }
        return rows
    }

    public static func csv(_ text: String, options o: CSVOptions = CSVOptions(), setup: PageSetup = PageSetup(), info: DocumentInfo = DocumentInfo()) throws -> Data {
        let rows = parseCSV(text, delimiter: o.delimiter?.first, quote: o.quote.first ?? "\"").filter { !($0.count == 1 && $0[0].isEmpty) }
        guard !rows.isEmpty else { throw PageToolError.invalid(L("The file holds no rows.")) }
        let cols = rows.map(\.count).max() ?? 1
        let font = NSFont(name: o.fontName, size: o.fontSize) ?? NSFont.systemFont(ofSize: o.fontSize)
        let bold = NSFontManager.shared.convert(font, toHaveTrait: .boldFontMask)
        let pad = 3.0
        func attr(_ s: String, header: Bool) -> NSAttributedString {
            let ps = NSMutableParagraphStyle(); ps.lineBreakMode = .byWordWrapping
            if SheetBuilder.value(s) != .text(s) { ps.alignment = .right }
            return NSAttributedString(string: s, attributes: [.font: header ? bold : font, .foregroundColor: NSColor.black, .paragraphStyle: ps])
        }
        // Column widths: each column's widest line, shared out to fit the page.
        var size = setup.size
        let natural: [Double] = (0..<cols).map { c in
            rows.prefix(500).map { r in c < r.count ? attr(r[c], header: false).size().width + pad * 2 + 1 : 0 }.max() ?? 20
        }
        var contentW = size.width - setup.margins.left - setup.margins.right
        if natural.reduce(0, +) > contentW * 1.15, !setup.landscape, size.height > size.width {
            size = CGSize(width: size.height, height: size.width)          // wide tables turn the page
            contentW = size.width - setup.margins.left - setup.margins.right
        }
        var widths = natural.map { max(24, $0) }
        let total = widths.reduce(0, +)
        if total > contentW {
            // Narrow columns keep their width; wide ones share what is left.
            let fair = contentW / Double(cols)
            let small = widths.filter { $0 <= fair }.reduce(0, +)
            let largeTotal = widths.filter { $0 > fair }.reduce(0, +)
            let remaining = contentW - small
            widths = widths.map { $0 <= fair ? $0 : max(24, $0 / largeTotal * remaining) }
        }
        func height(_ row: [String], header: Bool) -> Double {
            (0..<cols).map { c -> Double in
                guard c < row.count, !row[c].isEmpty else { return o.fontSize * 1.3 }
                let fs = CTFramesetterCreateWithAttributedString(attr(row[c], header: header))
                return CTFramesetterSuggestFrameSizeWithConstraints(fs, CFRange(location: 0, length: 0), nil, CGSize(width: widths[c] - pad * 2, height: .greatestFiniteMagnitude), nil).height
            }.max()! + pad * 2
        }
        let out = NSMutableData()
        var box = CGRect(origin: .zero, size: size)
        let ctx = CGContext(consumer: CGDataConsumer(data: out as CFMutableData)!, mediaBox: &box, auxiliary(info))!
        let header = o.headerRow ? rows[0] : nil
        let body = o.headerRow ? Array(rows.dropFirst()) : rows
        let top = size.height - setup.margins.top, bottom = setup.margins.bottom
        var y = top
        var pageOpen = false
        func drawRow(_ row: [String], header isHeader: Bool, h: Double) {
            var x = setup.margins.left
            for c in 0..<cols {
                let cell = CGRect(x: x, y: y - h, width: widths[c], height: h)
                if isHeader { ctx.setFillColor(gray: 0.88, alpha: 1); ctx.fill(cell) }
                if o.gridLines { ctx.setStrokeColor(gray: 0.55, alpha: 1); ctx.setLineWidth(0.5); ctx.stroke(cell) }
                if c < row.count, !row[c].isEmpty {
                    let fs = CTFramesetterCreateWithAttributedString(attr(row[c], header: isHeader))
                    let frame = CTFramesetterCreateFrame(fs, CFRange(location: 0, length: 0), CGPath(rect: cell.insetBy(dx: pad, dy: pad), transform: nil), nil)
                    ctx.saveGState(); ctx.textMatrix = .identity; CTFrameDraw(frame, ctx); ctx.restoreGState()
                }
                x += widths[c]
            }
            y -= h
        }
        func newPage() {
            if pageOpen { ctx.endPDFPage() }
            ctx.beginPDFPage([kCGPDFContextMediaBox as String: box] as CFDictionary); pageOpen = true
            y = top
            if let header { drawRow(header, header: true, h: height(header, header: true)) }
        }
        newPage()
        for r in body {
            let h = min(height(r, header: false), top - bottom - 40)
            if y - h < bottom { newPage() }
            drawRow(r, header: false, h: h)
        }
        ctx.endPDFPage(); ctx.closePDF()
        return finish(out as Data, info: info)
    }

    // MARK: Which converter reads a file (T-A9.5)

    public enum SourceKind: String, Codable, CaseIterable, Sendable {
        case pdf, image, text, markdown, csv, rtf, html, email, epub, svg, zip
        /// Word, Excel, PowerPoint, OpenDocument and iWork files: converted by the office app installed.
        case office
        case unsupported
    }

    public static func kind(forExtension ext: String) -> SourceKind {
        switch ext.lowercased() {
        case "pdf": .pdf
        case "jpg", "jpeg", "jpe", "png", "tif", "tiff", "gif", "bmp", "heic", "heif", "webp", "jp2", "j2k", "jpf", "ico", "icns", "tga", "psd", "dng", "cr2", "nef", "arw": .image
        case "txt", "text", "log", "ini", "cfg", "conf", "json", "xml", "yaml", "yml", "swift", "c", "h", "m", "cpp", "py", "js", "ts", "java", "sh", "sql", "css": .text
        case "md", "markdown", "mdown", "mkd": .markdown
        case "csv", "tsv": .csv
        case "rtf", "rtfd": .rtf
        case "htm", "html", "xhtml", "webarchive", "mht", "mhtml": .html
        case "eml", "msg", "emlx": .email
        case "epub": .epub
        case "svg": .svg
        case "zip": .zip
        case "doc", "docx", "docm", "dot", "dotx", "dotm", "xls", "xlsx", "xlsm", "xlsb", "xlt", "xltx", "xltm", "ppt", "pptx", "pptm", "pot", "potx", "pps", "ppsx",
             "odt", "ods", "odp", "odg", "odf", "pages", "numbers", "key", "vsd", "vsdx", "pub", "wpd", "wps": .office
        default: .unsupported
        }
    }
}
