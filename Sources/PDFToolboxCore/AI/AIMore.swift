import Foundation
import NaturalLanguage

extension AITasks {
    // MARK: key sentences (Key Points as highlights, W2 / T-A2.92)

    public struct KeySentence: Equatable, Sendable {
        public var page: Int
        public var text: String
        public init(page: Int, text: String) { self.page = page; self.text = text }
    }

    /// The most important sentences, quoted exactly. Only sentences found word for word on a page of the part they
    /// came from are kept, so every highlight lands on real text.
    public static func keySentences(_ doc: AIDocument, perPart: Int = 3, engine: AIEngine,
                                    progress: (@Sendable (Int, Int) -> Void)? = nil) async throws -> [KeySentence] {
        guard doc.hasText else { throw AIError.noText }
        let ins = "You pick the most important sentences of a document. Copy each sentence exactly as written, character for character. Reply with at most \(perPart) lines. Start each line with the page number from the square-bracket label, a colon and the sentence, for example:\n2: The rent is paid every month."
        let chunks = doc.chunks(budget: textBudget(engine, ins, ""))
        var out: [KeySentence] = [], seen = Set<String>()
        for (i, c) in chunks.enumerated() {
            try Task.checkCancellation()
            progress?(i, chunks.count)
            let a = try await engine.respond(instructions: ins, prompt: labelled([c]))
            let pages = doc.pages.filter { c.pages.contains($0.number) }
            for l in lines(a) {
                var page: Int?, sentence = l
                if let m = l.range(of: #"^(?:p(?:age)?\.?\s*)?(\d+|n)\s*[:.)\-–]\s*"#, options: [.regularExpression, .caseInsensitive]) {
                    page = Int(l[m].filter(\.isNumber)); sentence = String(l[m.upperBound...])
                }
                // A page given at the end instead: "… — [Page 2]" or "(p. 2)".
                if let m = sentence.range(of: #"\s*[—–-]?\s*[\[(](?:page|p\.)\s*(\d+)[\])]\s*$"#, options: [.regularExpression, .caseInsensitive]) {
                    page = page ?? Int(sentence[m].filter(\.isNumber)); sentence = String(sentence[..<m.lowerBound])
                }
                sentence = sentence.trimmingCharacters(in: CharacterSet(charactersIn: " \"“”'‘’"))
                guard sentence.count >= 12 else { continue }
                // Prefer the page the model named; otherwise any page of the part holding it.
                let order = pages.sorted { ($0.number == page ? 0 : 1) < ($1.number == page ? 0 : 1) }
                guard let hit = order.first(where: { found(sentence, in: $0.text) }) else { continue }
                if seen.insert(normalised(sentence)).inserted { out.append(KeySentence(page: hit.number, text: sentence)) }
            }
        }
        progress?(chunks.count, chunks.count)
        return out
    }

    static func normalised(_ s: String) -> String {
        s.lowercased().replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression).trimmingCharacters(in: .whitespaces)
    }
    static func found(_ sentence: String, in text: String) -> Bool { normalised(text).contains(normalised(sentence)) }

    // MARK: custom prompts (T-A2.92)

    /// Runs a saved prompt on the document: the whole text when it fits, otherwise the parts that match the prompt.
    public static func run(prompt: String, on doc: AIDocument, engine: AIEngine, language: String? = nil,
                           partial: (@Sendable (String) -> Void)? = nil) async throws -> AIAnswer {
        guard doc.hasText else { throw AIError.noText }
        let p = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !p.isEmpty else { throw AIError.failed(L("The prompt is empty.")) }
        let ins = base(language) + " Each part of the text starts with its page in square brackets. Cite pages as (p. N) where it helps."
        let extra = "Task: " + p
        let budget = textBudget(engine, ins, extra)
        let all = doc.chunks(budget: budget)
        let parts = all.count == 1 ? all : doc.relevant(to: p, budget: budget, chunkBudget: min(700, budget))
        guard !parts.isEmpty else { throw AIError.noText }
        let a = try await engine.respond(instructions: ins, prompt: "Document text:\n" + labelled(parts) + "\n\n" + extra, partial: partial)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let shown = Set(parts.flatMap { Array($0.pages) })
        return AIAnswer(text: a, citedPages: AIAnswer.citations(in: a).filter { shown.contains($0) }, sourcePages: shown.sorted())
    }

    // MARK: help (AI help with a "go to tool" button, W1)

    public struct HelpTopic: Equatable, Sendable {
        public var title: String
        public var text: String
        /// The menu command that does what the topic describes, when there is one.
        public var tool: String?
        public init(title: String, text: String, tool: String? = nil) { self.title = title; self.text = text; self.tool = tool }
    }
    public struct HelpAnswer: Equatable, Sendable {
        public var text: String
        /// The topics the answer came from, best first.
        public var topics: [Int]
        public var tool: String?
    }

    /// Answers a question about using the app from its own Help text only.
    public static func answerHelp(_ question: String, topics: [HelpTopic], engine: AIEngine, appName: String,
                                  partial: (@Sendable (String) -> Void)? = nil) async throws -> HelpAnswer {
        let q = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { throw AIError.failed(L("Type a question first.")) }
        // Each topic is one "page", so the matching and the labels work as for documents.
        let doc = AIDocument(title: "Help", pages: topics.enumerated().map { .init(number: $0.offset + 1, text: $0.element.title + "\n" + $0.element.text) })
        let ins = "You answer questions about using the Mac app \(appName), only from its Help text. Answer in one to four short sentences or steps that name the menus to use. If the Help text doesn't cover it, say so. End the answer with the number of the topic you used, like (Topic 2)."
        let budget = textBudget(engine, ins, q)
        let parts = doc.relevant(to: q, budget: budget, chunkBudget: min(600, budget))
        guard !parts.isEmpty else { return HelpAnswer(text: L("The Help doesn’t cover that."), topics: [], tool: nil) }
        let help = parts.flatMap(\.parts).map { "Topic " + $0.label.filter(\.isNumber) + ":\n" + $0.text }.joined(separator: "\n\n")
        let a = try await engine.respond(instructions: ins, prompt: "Help text:\n" + help + "\n\nQuestion: " + q, partial: partial)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let shown = parts.flatMap { Array($0.pages) }
        var used = AIAnswer.citations(in: a.replacingOccurrences(of: "Topic ", with: "p. ")).filter { shown.contains($0) }
        if used.isEmpty {
            // No topic cited: the topics shown, those whose titles share most words with the question first.
            let qw = Set(AIDocument.words(q))
            used = shown.sorted { Set(AIDocument.words(topics[$0 - 1].title)).intersection(qw).count > Set(AIDocument.words(topics[$1 - 1].title)).intersection(qw).count }
        }
        let tool = used.lazy.compactMap { topics.indices.contains($0 - 1) ? topics[$0 - 1].tool : nil }.first
        // The topic marker is for us; the reader sees "From Help: <topic>" instead.
        let shownText = a.replacingOccurrences(of: #"\s*\((?:Topic|p\.)\s*\d+\)"#, with: "", options: .regularExpression)
        return HelpAnswer(text: shownText, topics: used.map { $0 - 1 }, tool: tool)
    }
}

/// Helpers for Translate (the translating itself is Apple's on-device Translation, in the app).
public enum AITranslate {
    /// The language of a text (BCP 47 code), or nil when it can't be told.
    public static func detectLanguage(_ text: String) -> String? {
        let r = NLLanguageRecognizer()
        r.processString(String(text.prefix(4000)))
        guard let l = r.dominantLanguage, l != .undetermined else { return nil }
        return l.rawValue
    }

    /// A page's text cut at paragraph ends into pieces of at most `maxCharacters`, so each request stays small and the
    /// paragraphs survive.
    public static func pieces(_ text: String, maxCharacters: Int = 1500) -> [String] {
        var out: [String] = [], cur = ""
        for para in text.components(separatedBy: "\n\n").map({ $0.trimmingCharacters(in: .whitespacesAndNewlines) }) where !para.isEmpty {
            var p = para
            while p.count > maxCharacters {
                if !cur.isEmpty { out.append(cur); cur = "" }
                let head = String(p.prefix(maxCharacters))
                let cut = head.lastIndex(where: { ".!?。".contains($0) }).map { head.index(after: $0) } ?? head.lastIndex(of: " ") ?? head.endIndex
                out.append(String(head[..<cut]).trimmingCharacters(in: .whitespaces))
                p = String(p[cut...]).trimmingCharacters(in: .whitespaces)
            }
            if cur.count + p.count + 2 > maxCharacters, !cur.isEmpty { out.append(cur); cur = "" }
            cur += (cur.isEmpty ? "" : "\n\n") + p
        }
        if !cur.isEmpty { out.append(cur) }
        return out
    }

    /// The translated pages as a web page with one page break per page, for "Open as New PDF".
    public static func html(title: String, language: String, pages: [(number: Int, text: String)], rightToLeft: Bool = false) -> String {
        func esc(_ s: String) -> String {
            s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
        }
        var h = "<!doctype html><html lang=\"\(esc(language))\"\(rightToLeft ? " dir=\"rtl\"" : "")><head><meta charset=\"utf-8\"><title>\(esc(title))</title>"
        h += "<style>body{font-family:-apple-system,Helvetica,sans-serif;font-size:11pt;line-height:1.45;margin:0}p{margin:0 0 .7em}.pg{color:#888;font-size:8pt;margin-bottom:1em}</style></head><body>"
        for (i, p) in pages.enumerated() {
            if i > 0 { h += "<div style=\"page-break-after:always\"></div>" }
            h += "<div><div class=\"pg\">\(p.number)</div>"
            for para in p.text.components(separatedBy: "\n\n") where !para.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                h += "<p>" + esc(para).replacingOccurrences(of: "\n", with: "<br>") + "</p>"
            }
            h += "</div>"
        }
        return h + "</body></html>"
    }

    public static func isRightToLeft(_ code: String) -> Bool {
        ["ar", "he", "fa", "ur", "ps", "yi"].contains(String(code.prefix(2)))
    }
}
