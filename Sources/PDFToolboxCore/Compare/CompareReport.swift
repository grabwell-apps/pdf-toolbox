import AppKit
import CoreText
import Foundation
import PDFKit

/// Saving a comparison (T-A13.12, T-A13.14, T-A13.18, T-A13.44): both documents with the changes marked as comments,
/// or one report document with a summary page and the pages side by side, changes coloured.
public enum CompareReport {
    /// Colours (RRGGBB) per kind of change (T-A13.38).
    public struct Colours: Codable, Equatable, Sendable {
        public var inserted = "2EA043"
        public var deleted = "E5534B"
        public var replaced = "D29922"
        public var style = "A371F7"
        public var other = "388BFD"
        public init() {}
        public func hex(_ k: DocumentCompare.Kind) -> String {
            switch k {
            case .inserted, .pageInserted: inserted
            case .deleted, .pageDeleted: deleted
            case .replaced: replaced
            case .style: style
            case .picture, .comment, .appearance: other
            }
        }
    }

    /// Marks saved results so a later comparison can tell (T-A13.18): difference marks get names with this start,
    /// the report document these keywords.
    public static let markPrefix = "compare-"
    public static let reportKeywords = "comparison result"

    /// True for a file saved from a comparison (an annotated copy or a report).
    public static func isComparisonResult(_ f: PDFFile) -> Bool {
        if f.resolve(f.info?["Keywords"]).textValue?.contains(reportKeywords) == true { return true }
        return AnnotationReader.read(f).contains { $0.id.hasPrefix(markPrefix) }
    }

    /// The counts a summary shows.
    public static func summaryLines(_ r: DocumentCompare.Result, oldName: String, newName: String) -> [String] {
        var out = [String(format: L("Old: %@ (%d pages)"), oldName, r.oldPageCount), String(format: L("New: %@ (%d pages)"), newName, r.newPageCount)]
        if r.isEmpty { out.append(L("No differences were found.")); return out }
        out.append(String(format: L("%d differences"), r.changes.count + r.documentDifferences.count))
        for k in DocumentCompare.Kind.allCases where r.count(k) > 0 { out.append("\(k.title): \(r.count(k))") }
        if r.wordsMatched + r.wordsAdded + r.wordsDeleted > 0 {
            out.append(String(format: L("Words: %d matched, %d added, %d removed"), r.wordsMatched, r.wordsAdded, r.wordsDeleted))
        }
        if r.noResemblance { out.append(L("No resemblances were found: the two documents have no text in common.")) }
        if r.textless { out.append(L("Neither document has text; compare what the pages look like instead.")) }
        for d in r.documentDifferences { out.append("\(d.field): \(d.old.isEmpty ? "–" : d.old) → \(d.new.isEmpty ? "–" : d.new)") }
        return out
    }

    /// Both files with every change marked as a comment (old: what went; new: what came). The files' own content is
    /// unchanged (T-A13.18).
    public static func annotated(old: PDFFile, new: PDFFile, result r: DocumentCompare.Result, colours: Colours = Colours(),
                                 author: String, producer: String, subject: String = "", pageNotes: Bool = true) throws -> (old: Data, new: Data) {
        let oa = annotations(result: r, newSide: false, file: old, colours: colours, author: author, subject: subject, pageNotes: pageNotes)
        let na = annotations(result: r, newSide: true, file: new, colours: colours, author: author, subject: subject, pageNotes: pageNotes)
        let od = oa.isEmpty ? Data(old.bytes) : try AnnotationWriter.apply(.init(upserts: oa), to: old, producer: producer)
        let nd = na.isEmpty ? Data(new.bytes) : try AnnotationWriter.apply(.init(upserts: na), to: new, producer: producer)
        return (od, nd)
    }

    /// The consolidated report (T-A13.44, combined): the new version with every change marked (each mark says what
    /// was there before) and a note on the first page with the summary.
    public static func consolidated(old: PDFFile, new: PDFFile, result r: DocumentCompare.Result, oldName: String, newName: String,
                                    colours: Colours = Colours(), author: String, producer: String, subject: String = "") throws -> Data {
        var marks = annotations(result: r, newSide: true, file: new, colours: colours, author: author, subject: subject, pageNotes: false)
        marks.append(summaryNote(summaryLines(r, oldName: oldName, newName: newName), file: new, author: author, subject: subject, colours: colours))
        return try AnnotationWriter.apply(.init(upserts: marks), to: new, producer: producer)
    }

    /// A note at the top left of the first page holding the summary lines.
    public static func summaryNote(_ lines: [String], file: PDFFile, author: String, subject: String, colours: Colours) -> Annotation {
        let c = file.pageCount > 0 ? file.cropBox(0) : [0, 0, 612, 792]
        var a = Annotation(kind: .note, page: 0, rect: CGRect(x: c[0] + 8, y: c[3] - 30, width: 22, height: 22))
        a.contents = L("Comparison summary") + "\n" + lines.joined(separator: "\n")
        a.author = author; a.subject = subject.isEmpty ? L("Comparison") : subject
        a.color = AnnotColor(hex: colours.other) ?? .blue
        a.created = Date(); a.modified = a.created
        a.id = markPrefix + UUID().uuidString
        return a
    }

    /// The marks for one side: each change as a highlight, strikeout or box, and one note per changed page.
    public static func annotations(result r: DocumentCompare.Result, newSide: Bool, file: PDFFile, colours: Colours = Colours(),
                                   author: String, subject: String = "", pageNotes: Bool = true) -> [Annotation] {
        func marks(_ newSide: Bool) -> [Annotation] {
            var out: [Annotation] = []
            for c in r.changes {
                let rects = newSide ? c.newRects : c.oldRects
                for (page, rs) in rects where !rs.isEmpty {
                    let colour = AnnotColor(hex: colours.hex(c.kind)) ?? .red
                    var a: Annotation
                    switch c.kind {
                    case .inserted, .deleted, .replaced, .style:
                        a = Annotation(kind: !newSide && c.kind == .deleted ? .strikeOut : .highlight, page: page, rect: .zero)
                        a.quads = rs.map { Annotation.quad($0) }
                        a.updateRect()
                    default:
                        a = Annotation(kind: .square, page: page, rect: rs.reduce(CGRect.null) { $0.union($1) }.insetBy(dx: -2, dy: -2))
                        a.borderWidth = 2
                    }
                    a.color = colour
                    a.opacity = c.kind == .deleted && !newSide ? 1 : 0.5
                    a.author = author
                    // A subject shared by one run ("Differences 31-12-2026") groups its marks in the comments list (T-A13.42).
                    a.subject = subject.isEmpty ? c.kind.title : subject + " – " + c.kind.title
                    a.contents = c.summary
                    a.created = Date(); a.modified = a.created
                    a.id = markPrefix + UUID().uuidString
                    out.append(a)
                }
            }
            return out
        }
        /// One note per changed page saying what changed there.
        func notes(_ newSide: Bool, file: PDFFile) -> [Annotation] {
            guard pageNotes else { return [] }
            var byPage: [Int: [DocumentCompare.Change]] = [:]
            for c in r.changes { for p in (newSide ? c.newRects : c.oldRects).keys { byPage[p, default: []].append(c) } }
            return byPage.keys.sorted().compactMap { p in
                guard p < file.pageCount, let list = byPage[p] else { return nil }
                let c = file.cropBox(p)
                let box = CGRect(x: c[0], y: c[1], width: c[2] - c[0], height: c[3] - c[1])
                var lines: [String] = []
                if list.contains(where: { $0.kind == .pageInserted }) { lines.append(L("This page is new.")) }
                if list.contains(where: { $0.kind == .pageDeleted }) { lines.append(L("This page was removed in the new version.")) }
                let places = list.filter { ![.pageInserted, .pageDeleted].contains($0.kind) }.count
                if places > 0 { lines.append(String(format: L("Content changed in %d places."), places)) }
                for k in DocumentCompare.Kind.allCases where ![.pageInserted, .pageDeleted].contains(k) {
                    let n = list.filter { $0.kind == k }.count
                    if n > 0 { lines.append("\(k.title): \(n)") }
                }
                var a = Annotation(kind: .note, page: p, rect: CGRect(x: box.minX + 8, y: box.maxY - 30, width: 22, height: 22))
                a.contents = L("Changes on this page:") + "\n" + lines.joined(separator: "\n")
                a.author = author; a.subject = subject.isEmpty ? L("Comparison") : subject
                a.color = AnnotColor(hex: colours.other) ?? .blue
                a.created = Date(); a.modified = a.created
                a.id = markPrefix + UUID().uuidString
                return a
            }
        }
        return marks(newSide) + notes(newSide, file: file)
    }

    /// One document: a summary page, then each pair of pages side by side with the changes coloured; pages only in
    /// one version stand alone with a label (T-A13.12, T-A13.44).
    public static func sideBySide(old: PDFDocument, new: PDFDocument, result r: DocumentCompare.Result, oldName: String, newName: String,
                                  colours: Colours = Colours()) -> Data {
        let data = NSMutableData()
        var media = CGRect(x: 0, y: 0, width: 842, height: 595)
        guard let consumer = CGDataConsumer(data: data as CFMutableData),
              let ctx = CGContext(consumer: consumer, mediaBox: &media, [kCGPDFContextTitle: String(format: L("Compare result %@"), newName), kCGPDFContextKeywords: reportKeywords] as CFDictionary) else { return Data() }
        func text(_ s: String, size: CGFloat, bold: Bool = false, colour: NSColor = .black, in rect: CGRect) {
            let font = CTFontCreateWithName((bold ? "Helvetica-Bold" : "Helvetica") as CFString, size, nil)
            let a = NSAttributedString(string: s, attributes: [.font: font, .foregroundColor: colour])
            let fs = CTFramesetterCreateWithAttributedString(a)
            let frame = CTFramesetterCreateFrame(fs, CFRange(location: 0, length: 0), CGPath(rect: rect, transform: nil), nil)
            CTFrameDraw(frame, ctx)
        }
        // Summary page.
        ctx.beginPDFPage([kCGPDFContextMediaBox: media] as CFDictionary)
        text(L("Comparison"), size: 22, bold: true, in: CGRect(x: 40, y: 520, width: 760, height: 40))
        text(summaryLines(r, oldName: oldName, newName: newName).joined(separator: "\n"), size: 12, in: CGRect(x: 40, y: 40, width: 360, height: 470))
        var ly = 470.0
        for k in [DocumentCompare.Kind.inserted, .deleted, .replaced, .style, .picture] {
            let c = NSColor(hex: colours.hex(k))
            ctx.setFillColor(c.cgColor); ctx.fill(CGRect(x: 440, y: ly, width: 14, height: 14))
            text(k == .picture ? L("Pictures and comments") : k.title, size: 12, in: CGRect(x: 462, y: ly - 3, width: 300, height: 18))
            ly -= 22
        }
        let list = r.changes.prefix(30).map { "\($0.newPage.map { String($0 + 1) } ?? "–") · \($0.kind.title): \($0.summary.prefix(70))" }.joined(separator: "\n")
        text(list, size: 9, colour: .darkGray, in: CGRect(x: 440, y: 40, width: 380, height: ly - 50))
        ctx.endPDFPage()

        func draw(_ page: PDFPage, at origin: CGPoint, scale: CGFloat, changes: [(CGRect, String)]) {
            let box = page.bounds(for: .cropBox)
            ctx.saveGState()
            ctx.translateBy(x: origin.x, y: origin.y); ctx.scaleBy(x: scale, y: scale)
            ctx.translateBy(x: -box.minX, y: -box.minY)
            page.draw(with: .cropBox, to: ctx)
            for (r, hex) in changes {
                ctx.setFillColor(NSColor(hex: hex).withAlphaComponent(0.35).cgColor); ctx.fill(r)
                ctx.setStrokeColor(NSColor(hex: hex).cgColor); ctx.setLineWidth(0.8 / scale); ctx.stroke(r)
            }
            ctx.restoreGState()
            ctx.setStrokeColor(NSColor.lightGray.cgColor); ctx.setLineWidth(0.5)
            ctx.stroke(CGRect(x: origin.x, y: origin.y, width: box.width * scale, height: box.height * scale))
        }
        func changes(old side: Bool, page: Int) -> [(CGRect, String)] {
            r.changes.flatMap { c in (side ? c.oldRects[page] : c.newRects[page])?.map { ($0, colours.hex(c.kind)) } ?? [] }
        }
        var pagesDone = Set<Int>(), newDone = Set<Int>()
        // In the new document's order; a removed page goes right after the pair before it.
        var keyed: [(key: Double, old: Int?, new: Int?)] = r.pagePairs.map { (Double($0.new), $0.old, $0.new) }
        for c in r.changes where c.kind == .pageDeleted {
            guard let p = c.oldPage else { continue }
            let before = r.pagePairs.filter { $0.old < p }.map(\.new).max()
            keyed.append(((before.map(Double.init) ?? -1) + 0.5 + Double(p) / 100_000, p, nil))
        }
        for c in r.changes where c.kind == .pageInserted { if let p = c.newPage { keyed.append((Double(p), nil, p)) } }
        let order = keyed.sorted { $0.key < $1.key }.map { ($0.old, $0.new) }
        for (op, np) in order {
            if let op, pagesDone.contains(op) { continue }
            if let np, newDone.contains(np) { continue }
            ctx.beginPDFPage([kCGPDFContextMediaBox: media] as CFDictionary)
            let half = (media.width - 60) / 2
            for (side, idx, x, name) in [(true, op, 20.0, oldName), (false, np, 40 + half, newName)] {
                guard let idx, let page = (side ? old : new).page(at: idx) else {
                    text(side ? L("(not in the old version)") : L("(not in the new version)"), size: 12, colour: .gray, in: CGRect(x: x, y: media.height / 2, width: half, height: 20))
                    continue
                }
                let box = page.bounds(for: .cropBox)
                let scale = min(half / box.width, (media.height - 60) / box.height)
                text("\(name) · " + String(format: L("page %d"), idx + 1), size: 9, colour: .darkGray, in: CGRect(x: x, y: media.height - 26, width: half, height: 14))
                draw(page, at: CGPoint(x: x, y: media.height - 34 - box.height * scale), scale: scale, changes: changes(old: side, page: idx))
            }
            if let op { pagesDone.insert(op) }
            if let np { newDone.insert(np) }
            ctx.endPDFPage()
        }
        ctx.closePDF()
        return data as Data
    }
}

extension NSColor {
    public convenience init(hex: String) {
        let c = AnnotColor(hex: hex) ?? .black
        self.init(srgbRed: c.r, green: c.g, blue: c.b, alpha: 1)
    }
}
