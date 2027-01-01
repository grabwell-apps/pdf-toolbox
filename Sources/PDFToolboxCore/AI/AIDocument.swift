import Foundation
import PDFKit

/// The text of a document as the AI tools see it: page by page, with page numbers, cut into pieces that fit the
/// model, and found again by the words of a question. Our own simple word matching: nothing is indexed elsewhere.
public struct AIDocument: Sendable {
    public struct Page: Sendable, Equatable {
        public var number: Int        // 1-based, as shown to the user
        public var text: String
        public init(number: Int, text: String) { self.number = number; self.text = text }
    }
    /// A piece of text that fits the model, made of labelled parts (one per page, or notes on a range of pages).
    public struct Chunk: Sendable, Equatable {
        public struct Part: Sendable, Equatable { public var label: String; public var text: String }
        public var pages: ClosedRange<Int>
        public var parts: [Part]
        public var text: String { parts.map(\.text).joined(separator: "\n\n") }
        /// The text with each part under its page label, as the model reads it ("[Page 3]").
        public var labelledText: String { parts.map { "[\($0.label)]\n\($0.text)" }.joined(separator: "\n\n") }
        public var label: String { Self.label(pages) }
        public init(pages: ClosedRange<Int>, parts: [Part]) { self.pages = pages; self.parts = parts }
        /// One part labelled with the whole range (notes made from several pages).
        public init(pages: ClosedRange<Int>, text: String) { self.pages = pages; self.parts = [Part(label: Self.label(pages), text: text)] }
        public static func label(_ r: ClosedRange<Int>) -> String {
            r.lowerBound == r.upperBound ? "Page \(r.lowerBound)" : "Pages \(r.lowerBound)–\(r.upperBound)"
        }
    }

    public var title: String
    public var pages: [Page]
    /// Pages whose text came from reading the page picture (OCR) rather than from the file.
    public var readFromPictures: Set<Int> = []
    public init(title: String, pages: [Page]) { self.title = title; self.pages = pages }

    /// The text of a PDF, page by page. Pages without text are asked of `readPicture` (on-device OCR) when given.
    public static func read(_ doc: PDFDocument, title: String, pages range: [Int]? = nil, readPicture: ((PDFPage) -> String?)? = nil) -> AIDocument {
        var out = AIDocument(title: title, pages: [])
        for i in range ?? Array(0..<doc.pageCount) {
            guard let p = doc.page(at: i) else { continue }
            var t = (p.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if t.isEmpty, let read = readPicture, let r = read(p)?.trimmingCharacters(in: .whitespacesAndNewlines), !r.isEmpty {
                t = r; out.readFromPictures.insert(i + 1)
            }
            out.pages.append(Page(number: i + 1, text: Self.tidy(t)))
        }
        return out
    }

    /// Joins hyphenated line ends and collapses runs of blank space, so the model sees sentences.
    static func tidy(_ s: String) -> String {
        var t = s.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        t = t.replacingOccurrences(of: #"(\p{L})-\n(\p{Ll})"#, with: "$1$2", options: .regularExpression)
        t = t.replacingOccurrences(of: #"[ \t\u00A0]+"#, with: " ", options: .regularExpression)
        t = t.replacingOccurrences(of: #"\n{3,}"#, with: "\n\n", options: .regularExpression)
        return t
    }

    public var hasText: Bool { pages.contains { !$0.text.isEmpty } }
    public var fullText: String { pages.map(\.text).joined(separator: "\n\n") }
    public var tokenEstimate: Int { AITokens.estimate(fullText) }

    /// Pieces of at most `budget` tokens, each made of whole pages where possible (a long page is cut at paragraph or
    /// sentence ends), each labelled with its pages.
    public func chunks(budget: Int) -> [Chunk] {
        let budget = max(10, budget)
        var out: [Chunk] = []
        var cur: [Chunk.Part] = [], first = 0, last = 0, used = 0
        func flush() {
            if !cur.isEmpty { out.append(Chunk(pages: first...last, parts: cur)) }
            cur = []; used = 0
        }
        for p in pages where !p.text.isEmpty {
            let pieces = Self.split(p.text, budget: max(5, budget - 4))
            for piece in pieces {
                let n = AITokens.estimate(piece) + 4
                if used + n > budget { flush() }
                if cur.isEmpty { first = p.number }
                // Pieces of one page stay one part.
                if let l = cur.last, l.label == Chunk.label(p.number...p.number) { cur[cur.count - 1].text += "\n\n" + piece }
                else { cur.append(Chunk.Part(label: Chunk.label(p.number...p.number), text: piece)) }
                used += n; last = p.number
            }
        }
        flush()
        return out
    }

    /// A page's text cut into parts of at most `budget` tokens, at paragraph, then sentence, then word ends.
    static func split(_ text: String, budget: Int) -> [String] {
        if AITokens.estimate(text) <= budget { return [text] }
        var parts: [String] = [], cur = ""
        let units = text.components(separatedBy: "\n\n").flatMap { para -> [String] in
            if AITokens.estimate(para) <= budget { return [para] }
            var sentences: [String] = []
            para.enumerateSubstrings(in: para.startIndex..., options: .bySentences) { s, _, _, _ in if let s { sentences.append(s) } }
            return sentences.flatMap { s -> [String] in
                guard AITokens.estimate(s) > budget else { return [s] }
                // A sentence longer than the budget: cut by words.
                var out: [String] = [], c = ""
                for w in s.split(separator: " ") {
                    if AITokens.estimate(c + " " + w) > budget, !c.isEmpty { out.append(c); c = "" }
                    c += (c.isEmpty ? "" : " ") + w
                }
                if !c.isEmpty { out.append(c) }
                return out
            }
        }
        for u in units {
            if !cur.isEmpty && AITokens.estimate(cur + "\n\n" + u) > budget { parts.append(cur); cur = "" }
            cur += (cur.isEmpty ? "" : "\n\n") + u
        }
        if !cur.isEmpty { parts.append(cur) }
        return parts
    }

    // MARK: finding the parts that answer a question

    /// Words that carry meaning (lowercased, accents folded, short and common words left out).
    static func words(_ s: String) -> [String] {
        let folded = s.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
        var out: [String] = []
        folded.enumerateSubstrings(in: folded.startIndex..., options: .byWords) { w, _, _, _ in
            guard let w, w.count > 2 || w.unicodeScalars.contains(where: { $0.value >= 0x3040 }), !stop.contains(w) else { return }
            out.append(w)
        }
        return out
    }
    static let stop: Set<String> = ["the", "and", "for", "are", "was", "were", "this", "that", "with", "from", "what", "which",
                                    "who", "whom", "how", "why", "when", "where", "does", "did", "has", "have", "had", "not",
                                    "but", "you", "your", "its", "can", "could", "would", "should", "will", "about", "into",
                                    "than", "then", "there", "their", "they", "them", "these", "those", "any", "all", "may"]

    /// The chunks that best match `question`, best first, as many as fit `budget` tokens; when nothing matches, the
    /// first chunks (the start of the document usually says what it is about).
    public func relevant(to question: String, budget: Int, chunkBudget: Int) -> [Chunk] {
        let all = chunks(budget: chunkBudget)
        guard !all.isEmpty else { return [] }
        let q = Set(Self.words(question))
        let docs = all.map { Self.words($0.text) }
        let n = Double(all.count)
        var df: [String: Int] = [:]
        for d in docs { for w in Set(d) where q.contains(w) { df[w, default: 0] += 1 } }
        let avg = Double(docs.map(\.count).reduce(0, +)) / n
        // A BM25-style score: rare question words count more, long chunks don't win by length alone.
        let scored: [(Int, Double)] = docs.enumerated().map { i, d in
            var tf: [String: Int] = [:]
            for w in d where q.contains(w) { tf[w, default: 0] += 1 }
            let s = tf.reduce(0.0) { acc, kv in
                let idf = log(1 + (n - Double(df[kv.key] ?? 0) + 0.5) / (Double(df[kv.key] ?? 0) + 0.5))
                let f = Double(kv.value)
                return acc + idf * f * 2.2 / (f + 1.2 * (0.25 + 0.75 * Double(d.count) / max(1, avg)))
            }
            return (i, s)
        }
        let order = scored.contains { $0.1 > 0 } ? scored.sorted { $0.1 != $1.1 ? $0.1 > $1.1 : $0.0 < $1.0 }.map(\.0) : Array(all.indices)
        var picked: [Int] = [], used = 0
        for i in order {
            let t = AITokens.estimate(all[i].labelledText)
            if used + t > budget { if picked.isEmpty { continue } else { break } }
            picked.append(i); used += t
        }
        // Nothing fits whole: the best piece, shortened.
        if picked.isEmpty, let best = order.first {
            var c = all[best]
            c.parts = [Chunk.Part(label: c.parts.first?.label ?? c.label, text: String(c.text.prefix(budget * 3)))]
            return [c]
        }
        // In document order, so the model reads them as they come.
        return picked.sorted().map { all[$0] }
    }
}
