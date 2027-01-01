import Foundation

/// An answer from the AI tools, with the pages it rests on.
public struct AIAnswer: Equatable, Sendable {
    public var text: String
    /// Pages the answer cites as "(p. 3)" or "(pp. 3–4)", in order of first mention.
    public var citedPages: [Int]
    /// Pages whose text was given to the model.
    public var sourcePages: [Int]
    public init(text: String, citedPages: [Int] = [], sourcePages: [Int] = []) { self.text = text; self.citedPages = citedPages; self.sourcePages = sourcePages }

    /// Page citations in an answer: "(p. 3)", "(pp. 3-5)", "(page 3)", "[p. 3, 7]".
    public static func citations(in text: String) -> [Int] {
        var out: [Int] = []
        let rx = try! NSRegularExpression(pattern: #"[\(\[](?:pp?\.|pages?)\s*([\d\s,–\-and]+)[\)\]]"#, options: [.caseInsensitive])
        for m in rx.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
            guard let r = Range(m.range(at: 1), in: text) else { continue }
            for part in text[r].replacingOccurrences(of: "and", with: ",").split(separator: ",") {
                let ends = part.split(whereSeparator: { $0 == "–" || $0 == "-" }).compactMap { Int($0.trimmingCharacters(in: .whitespaces)) }
                if ends.count == 2, ends[0] <= ends[1], ends[1] - ends[0] < 50 { out += Array(ends[0]...ends[1]) }
                else if let n = ends.first { out.append(n) }
            }
        }
        var seen = Set<Int>()
        return out.filter { seen.insert($0).inserted }
    }
}

/// What a summary looks like (one-click prompts, T-A15.61).
public enum SummaryKind: String, CaseIterable, Codable, Sendable {
    case brief, keyPoints, detailed, simple, outline
    public var title: String {
        switch self {
        case .brief: L("Short Summary")
        case .keyPoints: L("Key Points")
        case .detailed: L("Detailed Summary")
        case .simple: L("Explain Simply")
        case .outline: L("Outline")
        }
    }
    var ask: String {
        switch self {
        case .brief: "Summarise the document in one short paragraph of at most five sentences."
        case .keyPoints: "List the key points of the document as a bulleted list of at most eight short items."
        case .detailed: "Write a detailed summary of the document with a short heading for each main part."
        case .simple: "Explain what the document says in plain, simple words a newcomer would understand, in a short paragraph."
        case .outline: "Give an outline of the document's structure as a nested bulleted list of its parts."
        }
    }
}

/// Things pulled out of a document (T-A15.61 extraction).
public enum ExtractKind: String, CaseIterable, Codable, Sendable {
    case dates, people, tasks, figures, contacts, risks, keywords
    public var title: String {
        switch self {
        case .dates: L("Dates and Deadlines")
        case .people: L("Names and Organisations")
        case .tasks: L("Tasks and Action Items")
        case .figures: L("Facts and Figures")
        case .contacts: L("Contact Details")
        case .risks: L("Risks and Open Questions")
        case .keywords: L("Keywords")
        }
    }
    var ask: String {
        switch self {
        case .dates: "List every date and deadline in the text with what it is for, one per line as '- date: what'."
        case .people: "List the people and organisations named in the text, one per line as '- name: role or context'."
        case .tasks: "List the tasks, action items and obligations in the text, one per line as '- task (who, when if given)'."
        case .figures: "List the important numbers, amounts and facts in the text, one per line as '- figure: what it measures'."
        case .contacts: "List contact details in the text (addresses, phone numbers, e-mail addresses, web addresses), one per line with whose they are."
        case .risks: "List the risks, assumptions, open questions and statements that contradict each other in the text, one per line."
        case .keywords: "List the ten most important keywords or key phrases of the text, one per line."
        }
    }
}

/// Ways to rewrite selected text (T-A1.80 proofread and rewrite).
public enum RewriteStyle: String, CaseIterable, Codable, Sendable {
    case proofread, shorter, clearer, formal, friendly
    public var title: String {
        switch self {
        case .proofread: L("Proofread")
        case .shorter: L("Make Shorter")
        case .clearer: L("Make Clearer")
        case .formal: L("Make More Formal")
        case .friendly: L("Make Friendlier")
        }
    }
    var ask: String {
        switch self {
        case .proofread: "Correct spelling, grammar and punctuation in the text. Keep its wording otherwise. Reply with the corrected text only."
        case .shorter: "Rewrite the text to about half its length, keeping every important point. Reply with the rewritten text only."
        case .clearer: "Rewrite the text so it is easier to understand, keeping its meaning. Reply with the rewritten text only."
        case .formal: "Rewrite the text in a formal, professional tone. Reply with the rewritten text only."
        case .friendly: "Rewrite the text in a warm, friendly tone. Reply with the rewritten text only."
        }
    }
}

/// The AI tasks over a document. Every request goes to the given engine (the Mac's own model in the app).
public enum AITasks {
    /// Tokens kept free for the answer.
    static let answerReserve = 900

    static func base(_ language: String?) -> String {
        var s = "You are a careful assistant that works only from the document text you are given. Never invent facts that are not in the text. If the text doesn't contain the answer, say so plainly."
        if let l = language, !l.isEmpty { s += " Answer in \(l)." }
        return s
    }

    /// How many tokens of document text fit one request next to the instructions and `extra` text.
    static func textBudget(_ engine: AIEngine, _ instructions: String, _ extra: String) -> Int {
        max(300, engine.contextTokens - answerReserve - AITokens.estimate(instructions) - AITokens.estimate(extra) - 60)
    }

    static func labelled(_ chunks: [AIDocument.Chunk]) -> String {
        chunks.map(\.labelledText).joined(separator: "\n\n")
    }

    // MARK: summaries (long documents are summarised part by part, then the parts together)

    public static func summarise(_ doc: AIDocument, kind: SummaryKind, engine: AIEngine, language: String? = nil,
                                 progress: (@Sendable (Int, Int) -> Void)? = nil, partial: (@Sendable (String) -> Void)? = nil) async throws -> AIAnswer {
        guard doc.hasText else { throw AIError.noText }
        let ins = base(language) + " " + kind.ask
        let budget = textBudget(engine, ins, "")
        var notes = doc.chunks(budget: budget)
        let pages = doc.pages.filter { !$0.text.isEmpty }.map(\.number)
        if notes.count == 1 {
            let a = try await engine.respond(instructions: ins, prompt: labelled(notes), partial: partial)
            return AIAnswer(text: a.trimmingCharacters(in: .whitespacesAndNewlines), sourcePages: pages)
        }
        // Part by part: each part becomes notes with its pages, then the notes are summarised the same way until they fit.
        let noteIns = base(language) + " Write concise notes (at most 120 words) of the main points of this part of a longer document."
        var round = 0
        while notes.count > 1 {
            round += 1
            var made: [AIDocument.Chunk] = []
            for (i, c) in notes.enumerated() {
                try Task.checkCancellation()
                progress?(i, notes.count)
                let n = try await engine.respond(instructions: noteIns, prompt: labelled([c]))
                made.append(AIDocument.Chunk(pages: c.pages, text: n.trimmingCharacters(in: .whitespacesAndNewlines)))
            }
            progress?(notes.count, notes.count)
            // Join the notes into as few pieces as fit.
            var joined: [AIDocument.Chunk] = [], cur: [AIDocument.Chunk] = [], used = 0
            for m in made {
                let t = AITokens.estimate(m.text) + 8
                if used + t > budget, !cur.isEmpty {
                    joined.append(AIDocument.Chunk(pages: cur.first!.pages.lowerBound...cur.last!.pages.upperBound, text: labelled(cur))); cur = []; used = 0
                }
                cur.append(m); used += t
            }
            if !cur.isEmpty { joined.append(AIDocument.Chunk(pages: cur.first!.pages.lowerBound...cur.last!.pages.upperBound, text: labelled(cur))) }
            if joined.count >= notes.count && round > 1 { throw AIError.tooLong }
            notes = joined
        }
        let final = try await engine.respond(instructions: ins + " The text below is made of notes on each part of the document.", prompt: notes[0].text, partial: partial)
        return AIAnswer(text: final.trimmingCharacters(in: .whitespacesAndNewlines), sourcePages: pages)
    }

    // MARK: questions (the parts that match the question are given, with their pages)

    public struct Turn: Equatable, Sendable {
        public var question: String
        public var answer: String
        public init(question: String, answer: String) { self.question = question; self.answer = answer }
    }

    public static func ask(_ question: String, in doc: AIDocument, history: [Turn] = [], engine: AIEngine, language: String? = nil,
                           partial: (@Sendable (String) -> Void)? = nil) async throws -> AIAnswer {
        guard doc.hasText else { throw AIError.noText }
        let q = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { throw AIError.failed(L("Type a question first.")) }
        let ins = base(language) + " Each part of the text starts with its page in square brackets. After each statement, cite the page it comes from as (p. N)."
        // The last turns, shortened, so follow-up questions make sense.
        let past = history.suffix(3).map { "Q: \($0.question)\nA: \(String($0.answer.prefix(400)))" }.joined(separator: "\n")
        let extra = (past.isEmpty ? "" : "Earlier in this conversation:\n" + past + "\n\n") + "Question: " + q
        let budget = textBudget(engine, ins, extra)
        let parts = doc.relevant(to: q + " " + (history.last?.question ?? ""), budget: budget, chunkBudget: min(700, budget))
        guard !parts.isEmpty else { throw AIError.noText }
        let prompt = "Document text:\n" + labelled(parts) + "\n\n" + extra
        let a = try await engine.respond(instructions: ins, prompt: prompt, partial: partial).trimmingCharacters(in: .whitespacesAndNewlines)
        let shown = Set(parts.flatMap { Array($0.pages) })
        return AIAnswer(text: a, citedPages: AIAnswer.citations(in: a).filter { shown.contains($0) }, sourcePages: shown.sorted())
    }

    /// Questions a reader might ask about the document, to start a chat (suggested questions).
    public static func suggestQuestions(_ doc: AIDocument, count: Int = 3, engine: AIEngine, language: String? = nil) async throws -> [String] {
        guard doc.hasText else { throw AIError.noText }
        let ins = base(language) + " Suggest \(count) short questions a reader might ask about this document, one per line, without numbers."
        let parts = doc.relevant(to: "", budget: textBudget(engine, ins, ""), chunkBudget: 700)
        let a = try await engine.respond(instructions: ins, prompt: labelled(parts))
        return lines(a).prefix(count).map { $0 }
    }

    // MARK: selected text

    /// Explains a passage, with the rest of its page for context (AI Read Mode's Explain, T-A1.80).
    public static func explain(_ selection: String, pageText: String = "", engine: AIEngine, language: String? = nil) async throws -> String {
        let sel = selection.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !sel.isEmpty else { throw AIError.failed(L("Select some text first.")) }
        let ins = base(language) + " Explain the selected passage in plain words: what it means and why it matters in its context. Keep it short."
        var ctx = pageText
        let room = textBudget(engine, ins, sel)
        if AITokens.estimate(ctx) > room { ctx = String(ctx.prefix(room * 3)) }
        let prompt = (ctx.isEmpty ? "" : "Context:\n" + ctx + "\n\n") + "Selected passage:\n" + sel
        return try await engine.respond(instructions: ins, prompt: prompt).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public static func rewrite(_ text: String, style: RewriteStyle, engine: AIEngine, language: String? = nil) async throws -> String {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { throw AIError.failed(L("Select some text first.")) }
        if AITokens.estimate(t) > textBudget(engine, style.ask, "") { throw AIError.tooLong }
        var ins = "You rewrite text exactly as asked. " + style.ask
        if let l = language, !l.isEmpty, style != .proofread { ins += " Write in \(l)." }
        return try await engine.respond(instructions: ins, prompt: t).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: extraction and study

    public static func extract(_ kind: ExtractKind, from doc: AIDocument, engine: AIEngine, language: String? = nil,
                               progress: (@Sendable (Int, Int) -> Void)? = nil) async throws -> [String] {
        guard doc.hasText else { throw AIError.noText }
        let ins = base(language) + " " + kind.ask + " After each line add the page as (p. N). If there are none, reply with 'None'."
        let chunks = doc.chunks(budget: textBudget(engine, ins, ""))
        var out: [String] = [], seen = Set<String>()
        for (i, c) in chunks.enumerated() {
            try Task.checkCancellation()
            progress?(i, chunks.count)
            let a = try await engine.respond(instructions: ins, prompt: labelled([c]))
            for l in lines(a) where !l.lowercased().hasPrefix("none") {
                let key = l.lowercased().replacingOccurrences(of: #"\s*[\(\[]p+\..*$"#, with: "", options: .regularExpression)
                if seen.insert(key).inserted { out.append(l) }
            }
        }
        progress?(chunks.count, chunks.count)
        return out
    }

    public struct QuizQuestion: Equatable, Sendable {
        public var question: String
        public var answer: String
        public var page: Int?
    }

    /// Questions with their answers, to test understanding (study tools, T-A15.63).
    public static func quiz(_ doc: AIDocument, count: Int = 5, engine: AIEngine, language: String? = nil) async throws -> [QuizQuestion] {
        guard doc.hasText else { throw AIError.noText }
        let ins = base(language) + " Write \(count) questions that test understanding of the text, each followed by its answer. Use exactly this form for each:\nQ: question\nA: answer (p. N)"
        let parts = doc.relevant(to: "", budget: textBudget(engine, ins, ""), chunkBudget: 700)
        let a = try await engine.respond(instructions: ins, prompt: labelled(parts))
        var out: [QuizQuestion] = [], q: String?
        for l in a.components(separatedBy: .newlines).map({ $0.trimmingCharacters(in: .whitespaces) }) {
            if l.uppercased().hasPrefix("Q:") { q = String(l.dropFirst(2)).trimmingCharacters(in: .whitespaces) }
            else if l.uppercased().hasPrefix("A:"), let qq = q {
                let ans = String(l.dropFirst(2)).trimmingCharacters(in: .whitespaces)
                out.append(QuizQuestion(question: qq, answer: ans, page: AIAnswer.citations(in: ans).first))
                q = nil
            }
        }
        return Array(out.prefix(count))
    }

    /// Non-empty lines without list marks.
    static func lines(_ s: String) -> [String] {
        s.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: #"^([-*•]|\d+[.)])\s*"#, with: "", options: .regularExpression) }
            .filter { !$0.isEmpty }
    }
}
