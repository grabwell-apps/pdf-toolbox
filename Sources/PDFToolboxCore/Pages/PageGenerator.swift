import CoreGraphics
import CoreText
import Foundation
import ImageIO

/// Pages the app makes itself: blank pages, contents pages, cover and separator sheets, pages from pictures and
/// from text. They are drawn with Core Graphics, so any script is shown with an embedded font; the result is a small
/// PDF whose pages are then used like pages of any other file.
public enum PageGenerator {
    public typealias Draw = (CGContext, CGSize) -> Void

    public static func pdf(_ pages: [(size: CGSize, draw: Draw)]) -> Data {
        let data = NSMutableData()
        guard let consumer = CGDataConsumer(data: data as CFMutableData) else { return Data() }
        var box = CGRect(origin: .zero, size: pages.first?.size ?? CGSize(width: 595, height: 842))
        guard let ctx = CGContext(consumer: consumer, mediaBox: &box, nil) else { return Data() }
        for p in pages {
            var b = CGRect(origin: .zero, size: p.size)
            let info = [kCGPDFContextMediaBox as String: Data(bytes: &b, count: MemoryLayout<CGRect>.size)] as CFDictionary
            ctx.beginPDFPage(info)
            p.draw(ctx, p.size)
            ctx.endPDFPage()
        }
        ctx.closePDF()
        return data as Data
    }

    public static func blank(_ size: CGSize, count: Int = 1) -> Data {
        pdf(Array(repeating: (size: size, draw: { _, _ in }), count: max(1, count)))
    }

    // MARK: text

    public struct TextStyle {
        public var fontName: String
        public var size: Double
        public var color: CGColor
        public var bold: Bool
        public init(fontName: String = "Helvetica", size: Double = 12, color: CGColor = CGColor(gray: 0, alpha: 1), bold: Bool = false) {
            self.fontName = fontName; self.size = size; self.color = color; self.bold = bold
        }
        func font() -> CTFont {
            let f = CTFontCreateWithName(fontName as CFString, size, nil)
            if bold, let b = CTFontCreateCopyWithSymbolicTraits(f, size, nil, .traitBold, .traitBold) { return b }
            return f
        }
    }

    public static func attributed(_ s: String, _ style: TextStyle) -> NSAttributedString {
        NSAttributedString(string: s, attributes: [
            NSAttributedString.Key(kCTFontAttributeName as String): style.font(),
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): style.color,
        ])
    }

    /// Draws a single line; returns its width. `(x, y)` is the baseline start.
    @discardableResult
    public static func drawLine(_ s: String, _ style: TextStyle, at p: CGPoint, in ctx: CGContext, maxWidth: Double? = nil) -> Double {
        var line = CTLineCreateWithAttributedString(attributed(s, style))
        if let m = maxWidth, CTLineGetTypographicBounds(line, nil, nil, nil) > m,
           let trunc = CTLineCreateTruncatedLine(line, m, .end, CTLineCreateWithAttributedString(attributed("…", style))) {
            line = trunc
        }
        ctx.textPosition = p
        CTLineDraw(line, ctx)
        return CTLineGetTypographicBounds(line, nil, nil, nil)
    }

    public static func width(_ s: String, _ style: TextStyle) -> Double {
        CTLineGetTypographicBounds(CTLineCreateWithAttributedString(attributed(s, style)), nil, nil, nil)
    }

    /// Text flowed over as many pages as it needs (T-A2.48 text pages, cover sheets).
    public static func textPages(_ text: String, style: TextStyle, size: CGSize, margin: Double = 56) -> Data {
        let str = attributed(text, style)
        let setter = CTFramesetterCreateWithAttributedString(str)
        var pages: [(size: CGSize, draw: Draw)] = []
        var start = 0
        let frameRect = CGRect(x: margin, y: margin, width: size.width - 2 * margin, height: size.height - 2 * margin)
        repeat {
            let path = CGPath(rect: frameRect, transform: nil)
            let frame = CTFramesetterCreateFrame(setter, CFRange(location: start, length: 0), path, nil)
            let visible = CTFrameGetVisibleStringRange(frame)
            pages.append((size: size, draw: { ctx, _ in CTFrameDraw(frame, ctx) }))
            if visible.length == 0 { break }
            start += visible.length
        } while start < str.length
        return pdf(pages)
    }

    // MARK: contents pages (T-A2.08, T-A2.09)

    public struct TOCEntry {
        public var title: String
        public var level: Int
        public var pageLabel: String
        /// Output page the entry goes to (before the contents pages are inserted).
        public var target: Int
        public init(title: String, level: Int, pageLabel: String, target: Int) {
            self.title = title; self.level = level; self.pageLabel = pageLabel; self.target = target
        }
    }

    /// Contents pages listing the entries with dotted leaders and page labels. Returns the PDF and, for each page,
    /// the link areas ([x0 y0 x1 y1]) with the entry they belong to.
    public static func contentsPages(title: String, entries: [TOCEntry], size: CGSize, fontName: String = "Helvetica",
                                     fontSize: Double = 11, margin: Double = 56) -> (data: Data, links: [[(rect: [Double], entry: Int)]]) {
        let lineH = fontSize * 1.6
        let titleStyle = TextStyle(fontName: fontName, size: fontSize * 1.8, bold: true)
        let bodyStyle = TextStyle(fontName: fontName, size: fontSize)
        let dotStyle = TextStyle(fontName: fontName, size: fontSize, color: CGColor(gray: 0.55, alpha: 1))
        let indent = fontSize * 1.6
        let firstTop = size.height - margin - fontSize * 3.5
        let perFirst = max(1, Int((firstTop - margin) / lineH))
        let perOther = max(1, Int((size.height - 2 * margin) / lineH))
        var chunks: [[Int]] = []
        var i = 0
        while i < entries.count || chunks.isEmpty {
            let n = chunks.isEmpty ? perFirst : perOther
            chunks.append(Array(i..<min(entries.count, i + n)))
            i += n
            if entries.isEmpty { break }
        }
        var links: [[(rect: [Double], entry: Int)]] = []
        var pages: [(size: CGSize, draw: Draw)] = []
        for (k, chunk) in chunks.enumerated() {
            var pageLinks: [(rect: [Double], entry: Int)] = []
            var y = k == 0 ? firstTop : size.height - margin - fontSize
            var rows: [(Int, Double)] = []
            for e in chunk {
                rows.append((e, y))
                pageLinks.append((rect: [margin, y - fontSize * 0.35, size.width - margin, y + fontSize * 1.05], entry: e))
                y -= lineH
            }
            links.append(pageLinks)
            let isFirst = k == 0
            pages.append((size: size, draw: { ctx, sz in
                if isFirst { drawLine(title, titleStyle, at: CGPoint(x: margin, y: sz.height - margin - fontSize * 1.8), in: ctx) }
                for (e, y) in rows {
                    let entry = entries[e]
                    let x = margin + indent * Double(max(0, entry.level - 1))
                    let labelW = width(entry.pageLabel, bodyStyle)
                    let right = sz.width - margin
                    let titleW = drawLine(entry.title, bodyStyle, at: CGPoint(x: x, y: y), in: ctx, maxWidth: right - x - labelW - fontSize * 2)
                    drawLine(entry.pageLabel, bodyStyle, at: CGPoint(x: right - labelW, y: y), in: ctx)
                    let dotsFrom = x + titleW + fontSize * 0.5, dotsTo = right - labelW - fontSize * 0.5
                    let dotW = max(1, width(". ", dotStyle))
                    if dotsTo > dotsFrom {
                        drawLine(String(repeating: ". ", count: Int((dotsTo - dotsFrom) / dotW)), dotStyle,
                                 at: CGPoint(x: dotsFrom, y: y), in: ctx)
                    }
                }
            }))
        }
        return (pdf(pages), links)
    }

    // MARK: pictures (T-A2.46, T-A2.47)

    public enum ImageFit: String, CaseIterable, Codable, Sendable {
        /// The page takes the picture's size (at its resolution).
        case pageFromImage
        /// The picture is fitted inside the page, keeping its proportions.
        case fit
        /// The picture fills the page, cropping what goes over.
        case fill
    }

    /// One page per picture (every frame of a multi-page TIFF or animated file counts as a picture).
    public static func imagePages(_ images: [CGImage], dpi: [Double] = [], page size: CGSize, fit: ImageFit, margin: Double = 0) -> Data {
        var pages: [(size: CGSize, draw: Draw)] = []
        for (k, img) in images.enumerated() {
            let res = k < dpi.count && dpi[k] > 0 ? dpi[k] : 72
            let natural = CGSize(width: Double(img.width) * 72 / res, height: Double(img.height) * 72 / res)
            let pageSize = fit == .pageFromImage ? CGSize(width: natural.width + 2 * margin, height: natural.height + 2 * margin) : size
            pages.append((size: pageSize, draw: { ctx, sz in
                let area = CGRect(x: margin, y: margin, width: sz.width - 2 * margin, height: sz.height - 2 * margin)
                let s = fit == .fill ? max(area.width / natural.width, area.height / natural.height)
                    : fit == .fit ? min(area.width / natural.width, area.height / natural.height) : 1
                let w = natural.width * s, h = natural.height * s
                ctx.saveGState()
                ctx.clip(to: area)
                ctx.draw(img, in: CGRect(x: area.midX - w / 2, y: area.midY - h / 2, width: w, height: h))
                ctx.restoreGState()
            }))
        }
        return pdf(pages)
    }

    /// Every frame of a picture file, with its resolution (72 when the file doesn't say).
    public static func loadImages(_ url: URL) -> [(image: CGImage, dpi: Double)] {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return [] }
        return (0..<CGImageSourceGetCount(src)).compactMap { i in
            guard let img = CGImageSourceCreateImageAtIndex(src, i, nil) else { return nil }
            let props = CGImageSourceCopyPropertiesAtIndex(src, i, nil) as? [CFString: Any]
            let dpi = (props?[kCGImagePropertyDPIWidth] as? Double) ?? 72
            return (img, dpi)
        }
    }
}
