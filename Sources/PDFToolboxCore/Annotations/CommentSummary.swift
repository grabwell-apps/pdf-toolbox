import Foundation
import CoreGraphics
import CoreText

/// Summarize Comments into a new PDF (T-A8.91): comments grouped and sorted, with or without the pages beside them.
public enum CommentSummary {
    public enum Layout: String, CaseIterable, Codable, Sendable {
        /// The page on the left, its comments on the right, numbered markers on the page.
        case pageAndComments
        /// Only the comments, page by page.
        case commentsOnly
    }
    public enum Sort: String, CaseIterable, Codable, Sendable { case page, type, author, date, subject, colour }

    public struct Options: Sendable {
        public var layout: Layout = .pageAndComments
        public var sort: Sort = .page
        public var includeReplies = true
        public var includeHidden = false
        /// Pages without comments are included in the page-and-comments layout.
        public var includePagesWithoutComments = false
        public var paper = CGSize(width: 612, height: 792)
        public var fontSize: Double = 9
        public init() {}
    }

    static func sorted(_ list: [Annotation], _ s: Sort) -> [Annotation] {
        list.sorted { a, b in
            switch s {
            case .page: return CommentList.visualOrder(a, b)
            case .type: return a.kindName == b.kindName ? CommentList.visualOrder(a, b) : a.kindName < b.kindName
            case .author: return a.author == b.author ? CommentList.visualOrder(a, b) : a.author.lowercased() < b.author.lowercased()
            case .date: return (a.modified ?? a.created ?? .distantPast) < (b.modified ?? b.created ?? .distantPast)
            case .subject: return a.subject == b.subject ? CommentList.visualOrder(a, b) : a.subject < b.subject
            case .colour: return (a.color?.hex ?? "") == (b.color?.hex ?? "") ? CommentList.visualOrder(a, b) : (a.color?.hex ?? "") < (b.color?.hex ?? "")
            }
        }
    }

    /// The summary PDF. `source` is the document (to draw its pages); `markedText` gives the text under markup.
    public static func make(source: Data, password: String? = nil, comments all: [Annotation], fileName: String,
                            markedText: [String: String] = [:], options o: Options = Options(), locale: Locale = .current) -> Data {
        let doc = CGDataProvider(data: source as CFData).flatMap { CGPDFDocument($0) }
        if let d = doc, d.isEncrypted, let pw = password { _ = d.unlockWithPassword(pw) }
        let list = CommentList(all)
        var top = list.topLevel.filter { o.includeHidden || !($0.isHidden || $0.noView) }
        top = sorted(top, o.sort)
        let pageCount = doc?.numberOfPages ?? (top.map(\.page).max().map { $0 + 1 } ?? 0)
        var pages: [(size: CGSize, draw: PageGenerator.Draw)] = []
        let df = DateFormatter(); df.locale = locale; df.dateStyle = .medium; df.timeStyle = .short

        func entryText(_ a: Annotation, number: Int?) -> NSAttributedString {
            let s = NSMutableAttributedString()
            var head = Annotation(kind: .freeText, page: 0, rect: .zero); head.fontSize = o.fontSize; head.bold = true
            var body = head; body.bold = false
            var meta = body; meta.textColor = AnnotColor(0.4, 0.4, 0.4); meta.fontSize = o.fontSize * 0.9
            let n = number.map { "\($0). " } ?? ""
            s.append(AppearanceBuilder.attributed("\(n)\(a.kindName)", head))
            let st = list.status(a).map { " — \($0)" } ?? ""
            s.append(AppearanceBuilder.attributed("  \(a.author)\(a.modified.map { ", " + df.string(from: $0) } ?? "")\(st)\n", meta))
            if let t = markedText[a.id], !t.isEmpty { s.append(AppearanceBuilder.attributed("“\(t)”\n", meta)) }
            if a.kind == .stamp { s.append(AppearanceBuilder.attributed(Stamps.title(for: a.icon ?? "") + "\n", body)) }
            if !a.contents.isEmpty { s.append(AppearanceBuilder.attributed(a.contents + "\n", body)) }
            if o.includeReplies {
                for r in list.replies(to: a) { s.append(AppearanceBuilder.attributed("   ↳ \(r.author): \(r.contents)\n", meta)) }
            }
            s.append(AppearanceBuilder.attributed("\n", meta))
            return s
        }

        let margin = 36.0
        let paper = o.paper
        switch o.layout {
        case .commentsOnly:
            // One flowing text, split over as many pages as it needs.
            let text = NSMutableAttributedString()
            var title = Annotation(kind: .freeText, page: 0, rect: .zero); title.fontSize = 16; title.bold = true
            text.append(AppearanceBuilder.attributed("Summary of Comments on \(fileName)\n\n", title))
            var sub = title; sub.fontSize = 11
            var lastPage = -1
            for a in top {
                if o.sort == .page, a.page != lastPage { text.append(AppearanceBuilder.attributed("Page \(a.page + 1)\n", sub)); lastPage = a.page }
                text.append(entryText(a, number: nil))
            }
            if top.isEmpty { text.append(AppearanceBuilder.attributed("This document has no comments.", sub)) }
            let fs = CTFramesetterCreateWithAttributedString(text)
            var start = 0
            let box = CGRect(x: margin, y: margin, width: paper.width - 2 * margin, height: paper.height - 2 * margin)
            repeat {
                let frame = CTFramesetterCreateFrame(fs, CFRange(location: start, length: 0), CGPath(rect: box, transform: nil), nil)
                let vis = CTFrameGetVisibleStringRange(frame)
                pages.append((size: paper, draw: { ctx, _ in CTFrameDraw(frame, ctx) }))
                start += max(1, vis.length)
            } while start < text.length
        case .pageAndComments:
            let byPage = Dictionary(grouping: top, by: \.page)
            for pi in 0..<pageCount {
                let items = byPage[pi] ?? []
                if items.isEmpty && !o.includePagesWithoutComments { continue }
                let page = doc?.page(at: pi + 1)
                let pageRect = page?.getBoxRect(.cropBox) ?? CGRect(origin: .zero, size: paper)
                let leftW = (paper.width - 3 * margin) * 0.58
                let s = min(leftW / pageRect.width, (paper.height - 2 * margin - 20) / pageRect.height)
                let origin = CGPoint(x: margin, y: paper.height - margin - 20 - pageRect.height * s)
                let text = NSMutableAttributedString()
                for (n, a) in items.enumerated() { text.append(entryText(a, number: n + 1)) }
                let fs = CTFramesetterCreateWithAttributedString(text)
                let colX = margin * 2 + leftW
                let col = CGRect(x: colX, y: margin, width: paper.width - colX - margin, height: paper.height - 2 * margin - 20)
                var start = 0, first = true
                repeat {
                    let frame = CTFramesetterCreateFrame(fs, CFRange(location: start, length: 0), CGPath(rect: col, transform: nil), nil)
                    let vis = CTFrameGetVisibleStringRange(frame)
                    let showPage = first
                    pages.append((size: paper, draw: { ctx, _ in
                        var h = Annotation(kind: .freeText, page: 0, rect: .zero); h.fontSize = 11; h.bold = true
                        let line = CTLineCreateWithAttributedString(AppearanceBuilder.attributed("Page \(pi + 1)" + (showPage ? "" : " (continued)"), h))
                        ctx.textPosition = CGPoint(x: margin, y: paper.height - margin - 12)
                        CTLineDraw(line, ctx)
                        if showPage, let p = page {
                            ctx.saveGState()
                            ctx.translateBy(x: origin.x, y: origin.y); ctx.scaleBy(x: s, y: s)
                            ctx.translateBy(x: -pageRect.minX, y: -pageRect.minY)
                            ctx.clip(to: pageRect)
                            ctx.setFillColor(CGColor(gray: 1, alpha: 1)); ctx.fill(pageRect)
                            ctx.drawPDFPage(p)
                            ctx.restoreGState()
                            ctx.setStrokeColor(CGColor(gray: 0.6, alpha: 1)); ctx.setLineWidth(0.5)
                            ctx.stroke(CGRect(x: origin.x, y: origin.y, width: pageRect.width * s, height: pageRect.height * s))
                            // Numbered markers with connector lines to the comment column.
                            for (n, a) in items.enumerated() {
                                let c = CGPoint(x: origin.x + (a.rect.midX - pageRect.minX) * s, y: origin.y + (a.rect.maxY - pageRect.minY) * s)
                                ctx.setStrokeColor((a.color ?? .red).cg); ctx.setLineWidth(0.6)
                                ctx.stroke(CGRect(x: origin.x + (a.rect.minX - pageRect.minX) * s, y: origin.y + (a.rect.minY - pageRect.minY) * s,
                                                  width: max(2, a.rect.width * s), height: max(2, a.rect.height * s)))
                                ctx.setFillColor(CGColor(red: 0.85, green: 0.1, blue: 0.1, alpha: 1))
                                ctx.fillEllipse(in: CGRect(x: c.x - 6, y: c.y - 6, width: 12, height: 12))
                                var m = Annotation(kind: .freeText, page: 0, rect: .zero); m.fontSize = 7; m.bold = true; m.textColor = .white
                                let l = CTLineCreateWithAttributedString(AppearanceBuilder.attributed("\(n + 1)", m))
                                let w = CTLineGetTypographicBounds(l, nil, nil, nil)
                                ctx.textPosition = CGPoint(x: c.x - w / 2, y: c.y - 2.5)
                                CTLineDraw(l, ctx)
                            }
                        }
                        CTFrameDraw(frame, ctx)
                    }))
                    start += max(1, vis.length)
                    first = false
                } while start < text.length
            }
            if pages.isEmpty {
                pages.append((size: paper, draw: { ctx, _ in
                    var h = Annotation(kind: .freeText, page: 0, rect: .zero); h.fontSize = 12
                    let line = CTLineCreateWithAttributedString(AppearanceBuilder.attributed("This document has no comments.", h))
                    ctx.textPosition = CGPoint(x: margin, y: paper.height - margin - 12)
                    CTLineDraw(line, ctx)
                }))
            }
        }
        return PageGenerator.pdf(pages)
    }
}
