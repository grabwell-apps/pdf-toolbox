import CoreGraphics
import Foundation

/// Find and replace in the page's own text (T-A1.58, T-A8.112): each line holding a match is written again with the
/// new text, in the same font when it has the characters.
public enum PageTextReplace {
    public struct Hit: Equatable, Sendable, Identifiable {
        public var id: String { "\(page)-\(object)-\(line)-\(range.location)" }
        public var page: Int
        public var object: Int
        public var line: Int
        /// Range in the line's text (UTF-16).
        public var range: NSRange
        public var lineText: String
        public var replacement: String
        /// Where it is on the page (for highlighting).
        public var bounds: CGRect
        /// The line with the change, for the hit list ("…before [new] after…").
        public var preview: String {
            let ns = lineText as NSString
            return ns.substring(to: range.location) + replacement + ns.substring(from: range.location + range.length)
        }
        public var found: String { (lineText as NSString).substring(with: range) }
    }

    /// Every match on the pages, in reading order.
    public static func find(_ f: PDFFile, pages: [Int]? = nil, find: String, replaceWith template: String = "", options: TextMatchOptions) -> [Hit] {
        var out: [Hit] = []
        for p in pages ?? Array(0..<f.pageCount) {
            guard let m = try? PageObjects.read(f, page: p) else { continue }
            for o in m.objects where o.kind == .text {
                for (li, line) in o.lines.enumerated() {
                    let text = o.lineText(line)
                    for r in options.replacements(in: text, find: find, with: template) {
                        out.append(Hit(page: p, object: o.id, line: li, range: r.range, lineText: text, replacement: r.replacement,
                                       bounds: bounds(of: r.range, in: o, line: line)))
                    }
                }
            }
        }
        return out
    }

    /// The box of part of a line: the runs it covers, cut in proportion to the characters.
    static func bounds(of range: NSRange, in o: PageObject, line: [Int]) -> CGRect {
        var pos = 0
        var out = CGRect.null
        var lastEnd: CGFloat?
        var built = ""
        for i in line {
            let r = o.runs[i]
            // Same spacing rule as lineText.
            if let e = lastEnd, r.origin.x - e > CGFloat(r.fontSize) * 0.25, !built.hasSuffix(" "), !r.text.hasPrefix(" ") { built += " "; pos += 1 }
            let len = (r.text as NSString).length
            let lo = max(range.location, pos), hi = min(range.location + range.length, pos + len)
            if hi > lo, len > 0 {
                let a = CGFloat(lo - pos) / CGFloat(len), b = CGFloat(hi - pos) / CGFloat(len)
                let x0 = r.origin.x + (r.end.x - r.origin.x) * a, x1 = r.origin.x + (r.end.x - r.origin.x) * b
                out = out.union(CGRect(x: min(x0, x1), y: r.bounds.minY, width: abs(x1 - x0), height: r.bounds.height))
            }
            built += r.text; pos += len
            lastEnd = r.end.x
        }
        return out
    }

    /// Writes the chosen hits (all from `find`); several hits in one line are applied together.
    public static func replace(_ f: PDFFile, hits: [Hit], producer: String) throws -> (data: Data, replaced: Int, substitutions: [String]) {
        try PageJob.check(f, name: "", modify: true)
        guard !hits.isEmpty else { return (try PDFComposer.wholeDocument(f, producer: producer).write(), 0, []) }
        let c = PDFComposer.wholeDocument(f, producer: producer)
        var subs: [String] = []
        for (p, list) in Dictionary(grouping: hits, by: \.page).sorted(by: { $0.key < $1.key }) {
            let model = try PageObjects.read(f, page: p)
            var w = PageEditor.Writer(file: f, page: p, model: model, composer: c)
            var byObject: [Int: [Int: String]] = [:]
            for ((obj, line), hs) in Dictionary(grouping: list, by: { [$0.object, $0.line] }).map({ (($0.key[0], $0.key[1]), $0.value) }) {
                guard let o = model.objects.first(where: { $0.id == obj }), line < o.lines.count else { throw PageEditError.notFound }
                let current = o.lineText(o.lines[line])
                guard hs.allSatisfy({ $0.lineText == current }) else { throw PageEditError.notFound }
                let s = NSMutableString(string: current)
                for h in hs.sorted(by: { $0.range.location > $1.range.location }) { s.replaceCharacters(in: h.range, with: h.replacement) }
                byObject[obj, default: [:]][line] = s as String
            }
            for (obj, lines) in byObject.sorted(by: { $0.key < $1.key }) { try w.apply(.lines(object: obj, lines)) }
            try w.finish()
            for s in w.substitutions where !subs.contains(s) { subs.append(s) }
        }
        return (try c.write(), hits.count, subs)
    }
}
