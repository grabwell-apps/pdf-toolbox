import AppKit
import Foundation
import PDFKit

/// Comparing two versions of a document (M11): words added, removed and replaced, style changes, pictures, comments,
/// whole pages added or removed, and document-level differences (pages, sizes, properties, bookmarks, fonts, form
/// values). Everything is found in the files themselves, on this Mac.
public enum DocumentCompare {
    public struct Options: Codable, Equatable, Sendable {
        /// Pages to compare on each side (nil = all).
        public var oldPages: [Int]?
        public var newPages: [Int]?
        public var ignoreCase = false
        /// Punctuation differences are found (T-A13.26).
        public var punctuation = true
        /// One-letter (spelling) differences are found (T-A13.26).
        public var spelling = true
        /// Font, size and colour changes of unchanged words (T-A13.6).
        public var styles = false
        /// Leave out the top and bottom of each page (T-A13.7).
        public var ignoreHeadersFooters = false
        public var headerFooterBand = 0.08
        public var pictures = true
        public var comments = true
        public var formValues = true
        /// Look-alike characters count as different: curly and straight quotes, dashes and hyphens, non-breaking
        /// spaces, soft hyphens, invisible characters, ligatures (off = they count as the same) (T-A13.26).
        public var exactCharacters = false
        public init() {}
        public init(from decoder: Decoder) throws {
            self.init()
            let c = try decoder.container(keyedBy: CodingKeys.self)
            func get<T: Decodable>(_ k: CodingKeys, _ into: inout T) { if let v = try? c.decode(T.self, forKey: k) { into = v } }
            get(.oldPages, &oldPages); get(.newPages, &newPages); get(.ignoreCase, &ignoreCase); get(.punctuation, &punctuation)
            get(.spelling, &spelling); get(.styles, &styles); get(.ignoreHeadersFooters, &ignoreHeadersFooters)
            get(.headerFooterBand, &headerFooterBand); get(.pictures, &pictures); get(.comments, &comments)
            get(.formValues, &formValues); get(.exactCharacters, &exactCharacters)
        }
    }

    public enum Region: String, Codable, Sendable { case body, header, footer }

    public struct Word: Sendable {
        public var text: String
        public var key: String
        public var page: Int
        public var rect: CGRect
        public var font: String
        public var size: Double
        public var colour: String
        public var region: Region
        public var punctuation: Bool
    }

    public enum Kind: String, Codable, CaseIterable, Sendable {
        case replaced, inserted, deleted, style, picture, comment, pageInserted, pageDeleted, appearance
        public var title: String {
            switch self {
            case .replaced: L("Replaced")
            case .inserted: L("Inserted")
            case .deleted: L("Deleted")
            case .style: L("Formatting")
            case .picture: L("Picture")
            case .comment: L("Comment")
            case .pageInserted: L("Page inserted")
            case .pageDeleted: L("Page deleted")
            case .appearance: L("Looks different")
            }
        }
    }

    public struct Change: Identifiable, Sendable {
        public var id: Int
        public var kind: Kind
        /// Page on each side where the change is (for an insertion, the old page where it would go, and so on).
        public var oldPage: Int?
        public var newPage: Int?
        public var oldRects: [Int: [CGRect]] = [:]
        public var newRects: [Int: [CGRect]] = [:]
        public var oldText = ""
        public var newText = ""
        public var region: Region = .body
        public var detail = ""

        public var summary: String {
            switch kind {
            case .replaced: return "“\(oldText)” → “\(newText)”"
            case .inserted: return "+ “\(newText)”"
            case .deleted: return "− “\(oldText)”"
            case .style, .picture, .comment, .appearance: return detail
            case .pageInserted: return String(format: L("Page %d is new"), (newPage ?? 0) + 1)
            case .pageDeleted: return String(format: L("Page %d was removed"), (oldPage ?? 0) + 1)
            }
        }
    }

    public struct DocumentDifference: Equatable, Sendable {
        public var field: String
        public var old: String
        public var new: String
    }

    public struct Result: Sendable {
        public var changes: [Change] = []
        public var documentDifferences: [DocumentDifference] = []
        /// Old page → new page, for pages that belong together.
        public var pagePairs: [(old: Int, new: Int)] = []
        public var oldPageCount = 0
        public var newPageCount = 0
        public var textless = false
        /// Both have text but not one word in common: the files are unrelated.
        public var noResemblance = false
        /// Words (not punctuation) that match, were added and were removed (T-A13.14).
        public var wordsMatched = 0
        public var wordsAdded = 0
        public var wordsDeleted = 0
        public func count(_ k: Kind) -> Int { changes.filter { $0.kind == k }.count }
        public var isEmpty: Bool { changes.isEmpty && documentDifferences.isEmpty }
    }

    // MARK: words

    /// The text a word is compared by: look-alike characters made the same unless they must match exactly.
    static func key(_ text: String, _ o: Options) -> String {
        var t = text
        if !o.exactCharacters {
            var out = String.UnicodeScalarView()
            for u in t.unicodeScalars {
                switch u.value {
                case 0x00AD, 0x200B, 0x200C, 0x200D, 0x2060, 0xFEFF: continue
                case 0x2018, 0x2019, 0x201A, 0x201B, 0x2032, 0x00B4, 0x0060: out.append("'")
                case 0x201C, 0x201D, 0x201E, 0x201F, 0x2033, 0x00AB, 0x00BB: out.append("\"")
                case 0x2010, 0x2011, 0x2012, 0x2013, 0x2014, 0x2015, 0x2212, 0xFE58, 0xFE63, 0xFF0D: out.append("-")
                case 0x00A0, 0x2007, 0x202F: out.append(" ")
                default: out.append(u)
                }
            }
            // Ligatures (fi, fl, ffi…) and other compatibility forms as their letters.
            t = String(out).precomposedStringWithCompatibilityMapping
        }
        return o.ignoreCase ? t.lowercased() : t
    }

    static func colourHex(_ c: NSColor?) -> String {
        guard let c = c?.usingColorSpace(.sRGB) else { return "000000" }
        return String(format: "%02X%02X%02X", Int(c.redComponent * 255), Int(c.greenComponent * 255), Int(c.blueComponent * 255))
    }

    /// The words and punctuation of the pages, with where they are and how they look.
    public static func words(_ doc: PDFDocument, pages: [Int]? = nil, options o: Options) -> [Word] {
        var out: [Word] = []
        for i in pages ?? Array(0..<doc.pageCount) where i >= 0 && i < doc.pageCount {
            guard let page = doc.page(at: i), let attr = page.attributedString, attr.length > 0 else { continue }
            let ns = attr.string as NSString
            let box = page.bounds(for: .cropBox)
            func make(_ r: NSRange, punct: Bool) {
                let text = ns.substring(with: r)
                // characterBounds(at:) skips line breaks in its numbering; a selection of the range doesn't.
                var rect = page.selection(for: r)?.bounds(for: page) ?? .zero
                if rect.isNull || rect.isInfinite { rect = .zero }
                let a = attr.attributes(at: r.location, effectiveRange: nil)
                let font = (a[.font] as? NSFont)
                var name = font?.fontName ?? ""
                if name.count > 7, name[name.index(name.startIndex, offsetBy: 6)] == "+" { name = String(name.dropFirst(7)) }
                var region = Region.body
                if rect.height > 0 {
                    if rect.midY > box.maxY - box.height * o.headerFooterBand { region = .header }
                    else if rect.midY < box.minY + box.height * o.headerFooterBand { region = .footer }
                }
                out.append(Word(text: text, key: key(text, o), page: i, rect: rect, font: name,
                                size: Double(font?.pointSize ?? 0), colour: colourHex(a[.foregroundColor] as? NSColor), region: region, punctuation: punct))
            }
            var last = 0
            func gap(_ upTo: Int) {
                guard upTo > last else { return }
                for k in last..<upTo {
                    let r = NSRange(location: k, length: 1)
                    let ch = ns.substring(with: r)
                    if ch.unicodeScalars.allSatisfy({ CharacterSet.whitespacesAndNewlines.contains($0) || CharacterSet.controlCharacters.contains($0) }) { continue }
                    if (0xDC00...0xDFFF).contains(Int(ns.character(at: k))) { continue }
                    let full = ns.rangeOfComposedCharacterSequence(at: k)
                    guard full.location == k else { continue }
                    make(full, punct: true)
                }
            }
            ns.enumerateSubstrings(in: NSRange(location: 0, length: ns.length), options: [.byWords, .substringNotRequired]) { _, r, _, _ in
                gap(r.location)
                make(r, punct: false)
                last = NSMaxRange(r)
            }
            gap(ns.length)
        }
        return out.filter { !$0.key.isEmpty && !(o.ignoreHeadersFooters && $0.region != .body) && (o.punctuation || !$0.punctuation) }
    }

    // MARK: comparing

    public static func compare(old: PDFDocument, new: PDFDocument, oldFile: PDFFile? = nil, newFile: PDFFile? = nil, options o: Options = Options()) -> Result {
        var r = Result()
        r.oldPageCount = old.pageCount; r.newPageCount = new.pageCount
        let a = words(old, pages: o.oldPages, options: o), b = words(new, pages: o.newPages, options: o)
        r.textless = a.isEmpty && b.isEmpty
        let edits = SequenceDiff.edits(a.map(\.key), b.map(\.key))
        r.noResemblance = !a.isEmpty && !b.isEmpty && !edits.contains { $0.kind == .equal }
        var id = 0
        func rects(_ ws: ArraySlice<Word>) -> [Int: [CGRect]] {
            var out: [Int: [CGRect]] = [:]
            for w in ws where w.rect.width > 0 {
                // Words on one line join into one area.
                if var list = out[w.page], let last = list.last, abs(last.midY - w.rect.midY) < max(2, w.rect.height * 0.4), w.rect.minX - last.maxX < w.rect.height * 1.5 {
                    list[list.count - 1] = last.union(w.rect); out[w.page] = list
                } else { out[w.page, default: []].append(w.rect) }
            }
            return out
        }
        func join(_ ws: ArraySlice<Word>) -> String {
            var s = ""
            for w in ws { s += (s.isEmpty || w.punctuation ? "" : " ") + w.text }
            return s
        }
        // Equal words tell which pages belong together.
        var pairVotes: [Int: [Int: Int]] = [:]
        var matchedOld: [Int: Int] = [:], matchedNew: [Int: Int] = [:]
        var totalOld: [Int: Int] = [:], totalNew: [Int: Int] = [:]
        // Punctuation doesn't count here: a full stop matched at the end doesn't keep a removed page.
        for w in a where !w.punctuation { totalOld[w.page, default: 0] += 1 }
        for w in b where !w.punctuation { totalNew[w.page, default: 0] += 1 }
        for e in edits where e.kind == .equal {
            for (i, j) in zip(e.old, e.new) {
                pairVotes[a[i].page, default: [:]][b[j].page, default: 0] += 1
                if !a[i].punctuation { matchedOld[a[i].page, default: 0] += 1; matchedNew[b[j].page, default: 0] += 1 }
                if o.styles, a[i].region == b[j].region {
                    var what: [String] = []
                    if a[i].font != b[j].font, !a[i].font.isEmpty, !b[j].font.isEmpty { what.append(String(format: L("font %@ → %@"), a[i].font, b[j].font)) }
                    if abs(a[i].size - b[j].size) > 0.5 { what.append(String(format: L("size %.1f → %.1f pt"), a[i].size, b[j].size)) }
                    if a[i].colour != b[j].colour { what.append(String(format: L("colour #%@ → #%@"), a[i].colour, b[j].colour)) }
                    guard !what.isEmpty else { continue }
                    let detail = what.joined(separator: ", ")
                    // Neighbouring words with the same change are one change.
                    if let k = r.changes.indices.last, r.changes[k].kind == .style, r.changes[k].newPage == b[j].page, r.changes[k].detail.hasSuffix(detail) {
                        r.changes[k].oldText += " " + a[i].text; r.changes[k].newText += " " + b[j].text
                        r.changes[k].oldRects[a[i].page, default: []].append(a[i].rect); r.changes[k].newRects[b[j].page, default: []].append(b[j].rect)
                        r.changes[k].detail = String(format: L("“%@”: %@"), r.changes[k].newText, detail)
                    } else {
                        var c = Change(id: id, kind: .style, oldPage: a[i].page, newPage: b[j].page)
                        c.oldText = a[i].text; c.newText = b[j].text; c.region = b[j].region
                        c.oldRects = [a[i].page: [a[i].rect]]; c.newRects = [b[j].page: [b[j].rect]]
                        c.detail = String(format: L("“%@”: %@"), b[j].text, detail)
                        r.changes.append(c); id += 1
                    }
                }
            }
        }
        // A page counts as wholly removed or new when (almost) none of its words have a match: a few common words
        // ("the", "of") paired by chance don't keep a removed page.
        func whole(_ total: Int, _ matched: Int) -> Bool { matched == 0 || (total >= 20 && Double(matched) < Double(total) * 0.1) }
        let wholeOld = Set(totalOld.keys.filter { whole(totalOld[$0]!, matchedOld[$0, default: 0]) })
        let wholeNew = Set(totalNew.keys.filter { whole(totalNew[$0]!, matchedNew[$0, default: 0]) })
        for e in edits {
            switch e.kind {
            case .equal: r.wordsMatched += e.old.filter { !a[$0].punctuation }.count
            default:
                r.wordsDeleted += e.old.filter { !a[$0].punctuation }.count
                r.wordsAdded += e.new.filter { !b[$0].punctuation }.count
            }
        }
        for e in edits where e.kind != .equal {
            let ow = a[e.old], nw = b[e.new]
            // A one-letter difference is left out when spelling differences aren't wanted.
            if !o.spelling, e.kind == .replace, ow.count == 1, nw.count == 1, SequenceDiff.smallDistance(ow.first!.key, nw.first!.key) <= 1 { continue }
            // Words of a page that is wholly new or removed are reported as that page.
            let ow2 = ow.filter { !wholeOld.contains($0.page) }, nw2 = nw.filter { !wholeNew.contains($0.page) }
            if ow2.isEmpty && nw2.isEmpty { continue }
            let kind: Kind = !ow2.isEmpty && !nw2.isEmpty ? .replaced : ow2.isEmpty ? .inserted : .deleted
            var c = Change(id: id, kind: kind)
            c.oldPage = ow2.first?.page ?? (e.old.lowerBound > 0 ? a[e.old.lowerBound - 1].page : a.first?.page)
            c.newPage = nw2.first?.page ?? (e.new.lowerBound > 0 ? b[e.new.lowerBound - 1].page : b.first?.page)
            c.oldText = join(ArraySlice(ow2)); c.newText = join(ArraySlice(nw2))
            c.oldRects = rects(ArraySlice(ow2)); c.newRects = rects(ArraySlice(nw2))
            c.region = (nw2.first ?? ow2.first)?.region ?? .body
            r.changes.append(c); id += 1
        }
        // Page pairs: each old page goes with the new page it shares most words with, in order.
        var used = Set<Int>()
        var pairs: [(Int, Int)] = []
        for p in (o.oldPages ?? Array(0..<old.pageCount)) {
            guard !wholeOld.contains(p) else { continue }
            if let best = pairVotes[p]?.filter({ !used.contains($0.key) && !wholeNew.contains($0.key) }).max(by: { $0.value < $1.value })?.key, best >= (pairs.last?.1 ?? -1) {
                pairs.append((p, best)); used.insert(best)
            }
        }
        // Pages without text are paired by order between the pairs found.
        let oldList = o.oldPages ?? Array(0..<old.pageCount), newList = o.newPages ?? Array(0..<new.pageCount)
        var full: [(Int, Int)] = []
        var ni = 0
        for p in oldList {
            if let pr = pairs.first(where: { $0.0 == p }) { full.append(pr); ni = (newList.firstIndex(of: pr.1) ?? ni) + 1; continue }
            guard totalOld[p, default: 0] == 0 else { continue }
            while ni < newList.count, used.contains(newList[ni]) || totalNew[newList[ni], default: 0] > 0 { ni += 1 }
            if ni < newList.count { full.append((p, newList[ni])); used.insert(newList[ni]); ni += 1 }
        }
        r.pagePairs = full.map { (old: $0.0, new: $0.1) }
        for p in wholeOld.sorted() where !full.contains(where: { $0.0 == p }) {
            var c = Change(id: id, kind: .pageDeleted, oldPage: p); c.oldRects = [p: [old.page(at: p)?.bounds(for: .cropBox) ?? .zero]]
            c.oldText = join(ArraySlice(a.filter { $0.page == p }.prefix(12)))
            r.changes.append(c); id += 1
        }
        for p in wholeNew.sorted() where !full.contains(where: { $0.1 == p }) {
            var c = Change(id: id, kind: .pageInserted, newPage: p); c.newRects = [p: [new.page(at: p)?.bounds(for: .cropBox) ?? .zero]]
            c.newText = join(ArraySlice(b.filter { $0.page == p }.prefix(12)))
            r.changes.append(c); id += 1
        }
        // Pictures and comments on pages that belong together.
        if let of = oldFile, let nf = newFile {
            for (p, q) in full {
                if o.pictures {
                    let pa = PageImages.placements(of, page: p), pb = PageImages.placements(nf, page: q)
                    let ka = Set(pa.map(\.key)), kb = Set(pb.map(\.key))
                    for x in pa where !kb.contains(x.key) {
                        var c = Change(id: id, kind: .picture, oldPage: p, newPage: q); c.oldRects = [p: [x.rect]]
                        c.detail = L("A picture was removed or changed"); r.changes.append(c); id += 1
                    }
                    for x in pb where !ka.contains(x.key) {
                        var c = Change(id: id, kind: .picture, oldPage: p, newPage: q); c.newRects = [q: [x.rect]]
                        c.detail = L("A picture was added or changed"); r.changes.append(c); id += 1
                    }
                    for x in pa where kb.contains(x.key) {
                        if let y = pb.first(where: { $0.key == x.key }), abs(y.rect.minX - x.rect.minX) > 2 || abs(y.rect.minY - x.rect.minY) > 2 || abs(y.rect.width - x.rect.width) > 2 {
                            var c = Change(id: id, kind: .picture, oldPage: p, newPage: q); c.oldRects = [p: [x.rect]]; c.newRects = [q: [y.rect]]
                            c.detail = L("A picture was moved or resized"); r.changes.append(c); id += 1
                        }
                    }
                }
                if o.comments {
                    let ca = AnnotationReader.read(of, page: p).filter { $0.isComment && !$0.isReply }
                    let cb = AnnotationReader.read(nf, page: q).filter { $0.isComment && !$0.isReply }
                    func key(_ x: Annotation) -> String { x.subtype + "|" + x.contents }
                    let kb = Set(cb.map(key)), ka = Set(ca.map(key))
                    for x in ca where !kb.contains(key(x)) {
                        var c = Change(id: id, kind: .comment, oldPage: p, newPage: q); c.oldRects = [p: [x.rect]]
                        c.detail = String(format: L("Comment removed: %@ %@"), L(x.kindName), x.contents.isEmpty ? "" : "“\(x.contents.prefix(80))”")
                        r.changes.append(c); id += 1
                    }
                    for x in cb where !ka.contains(key(x)) {
                        var c = Change(id: id, kind: .comment, oldPage: p, newPage: q); c.newRects = [q: [x.rect]]
                        c.detail = String(format: L("Comment added: %@ %@"), L(x.kindName), x.contents.isEmpty ? "" : "“\(x.contents.prefix(80))”")
                        r.changes.append(c); id += 1
                    }
                }
            }
            r.documentDifferences = documentDifferences(of, nf, old: old, new: new, pairs: full, options: o)
        }
        // In reading order of the new document, then the old.
        r.changes.sort { ($0.newPage ?? $0.oldPage ?? 0, -(($0.newRects.values.first?.first ?? $0.oldRects.values.first?.first)?.maxY ?? 0), $0.id)
                       < ($1.newPage ?? $1.oldPage ?? 0, -(($1.newRects.values.first?.first ?? $1.oldRects.values.first?.first)?.maxY ?? 0), $1.id) }
        for k in r.changes.indices { r.changes[k].id = k }
        return r
    }

    static func documentDifferences(_ a: PDFFile, _ b: PDFFile, old: PDFDocument, new: PDFDocument, pairs: [(Int, Int)], options o: Options) -> [DocumentDifference] {
        var out: [DocumentDifference] = []
        func add(_ f: String, _ x: String, _ y: String) { if x != y { out.append(DocumentDifference(field: f, old: x, new: y)) } }
        add(L("Pages"), "\(a.pageCount)", "\(b.pageCount)")
        for (p, q) in pairs {
            let sa = old.page(at: p)?.bounds(for: .cropBox).size ?? .zero, sb = new.page(at: q)?.bounds(for: .cropBox).size ?? .zero
            if abs(sa.width - sb.width) > 1 || abs(sa.height - sb.height) > 1 {
                add(String(format: L("Size of page %d / %d"), p + 1, q + 1), String(format: "%.0f × %.0f pt", sa.width, sa.height), String(format: "%.0f × %.0f pt", sb.width, sb.height))
            }
        }
        for (k, t) in [("Title", L("Title")), ("Author", L("Author")), ("Subject", L("Subject")), ("Keywords", L("Keywords")), ("Creator", L("Application"))] {
            add(t, a.resolve(a.info?[k]).textValue ?? "", b.resolve(b.info?[k]).textValue ?? "")
        }
        add(L("Bookmarks"), "\(a.outline.count)", "\(b.outline.count)")
        func fonts(_ f: PDFFile) -> Set<String> {
            var s = Set<String>()
            for i in 0..<f.pageCount {
                for (_, v) in f.dict(f.dict(f.pages[i].dict["Resources"])?["Font"])?.pairs ?? [] {
                    if var n = f.dict(v)?.name("BaseFont") {
                        if n.count > 7, n[n.index(n.startIndex, offsetBy: 6)] == "+" { n = String(n.dropFirst(7)) }
                        s.insert(n)
                    }
                }
            }
            return s
        }
        let fa = fonts(a), fb = fonts(b)
        if fa != fb {
            add(L("Fonts added"), "", fb.subtracting(fa).sorted().joined(separator: ", "))
            add(L("Fonts removed"), fa.subtracting(fb).sorted().joined(separator: ", "), "")
        }
        if o.formValues {
            let va = Dictionary(FormReader.read(a).fields.map { ($0.name, $0.value.text) }, uniquingKeysWith: { x, _ in x })
            let vb = Dictionary(FormReader.read(b).fields.map { ($0.name, $0.value.text) }, uniquingKeysWith: { x, _ in x })
            for name in Set(va.keys).union(vb.keys).sorted() {
                let x = va[name], y = vb[name]
                if x != y { add(String(format: L("Field “%@”"), name), x ?? L("(no field)"), y ?? L("(no field)")) }
            }
        }
        return out.filter { !($0.old.isEmpty && $0.new.isEmpty) }
    }
}
