import Foundation
import PDFKit
import NaturalLanguage

/// Search and redact (T-A7.6–T-A7.11): find words, lists, regular expressions and standard patterns in the page text,
/// list every hit with its context, and turn the chosen hits into redaction marks.
public enum RedactSearch {
    /// Pattern sets per locale (T-A7.8): each locale has phone numbers, card numbers, identity numbers, e-mail
    /// addresses and dates, plus patterns that hold everywhere.
    public enum Locale: String, CaseIterable, Codable, Sendable, Identifiable {
        case automatic, us, de, fr, uk, ca, jp
        public var id: String { rawValue }
        public var title: String {
            switch self {
            case .automatic: String(format: L("Automatic (%@)"), Self.current.title)
            case .us: L("English (US)")
            case .uk: L("English (UK)")
            case .de: L("Deutsch")
            case .fr: L("Français")
            case .ca: L("English (Canada)")
            case .jp: L("日本語")
            }
        }
        public static var current: Locale {
            let region = Foundation.Locale.current.region?.identifier
            switch Foundation.Locale.current.language.languageCode?.identifier {
            case "de": return .de
            case "fr": return region == "CA" ? .ca : .fr
            case "ja": return .jp
            default: return region == "GB" ? .uk : region == "CA" ? .ca : .us
            }
        }
        public var resolved: Locale { self == .automatic ? Self.current : self }
        public var patterns: [Pattern] { fixed + [.personNames, .organisations, .places] }
        var fixed: [Pattern] {
            switch resolved {
            case .us, .automatic: [.phoneUS, .creditCard, .usSSN, .email, .dateEN, .usRouting, .accountNumber, .iban, .web]
            case .uk: [.phoneUK, .creditCard, .ukNINO, .email, .dateEN, .accountNumber, .iban, .web]
            case .de: [.phoneDE, .creditCard, .dePension, .email, .dateDE, .iban, .web]
            case .fr: [.phoneFR, .creditCard, .frNIR, .frSIREN, .frSIRET, .email, .dateFR, .iban, .web]
            case .ca: [.phoneUS, .creditCard, .caSIN, .email, .dateEN, .accountNumber, .web]
            case .jp: [.phoneJP, .creditCard, .jpMyNumber, .email, .dateJP, .web]
            }
        }
    }

    public enum Pattern: String, CaseIterable, Codable, Sendable, Identifiable {
        case phoneUS, phoneUK, phoneDE, phoneFR, creditCard, usSSN, ukNINO, dePension, frNIR, frSIREN, frSIRET,
             email, web, dateEN, dateDE, dateFR, usRouting, accountNumber, iban, caSIN, phoneJP, jpMyNumber, dateJP,
             personNames, organisations, places
        public var id: String { rawValue }
        public var title: String {
            switch self {
            case .phoneUS, .phoneUK, .phoneDE, .phoneFR: L("Phone numbers")
            case .creditCard: L("Credit card numbers")
            case .usSSN: L("Social Security numbers")
            case .ukNINO: L("National Insurance numbers")
            case .dePension: L("Pension insurance numbers")
            case .frNIR: L("Social security numbers (NIR)")
            case .frSIREN: L("SIREN numbers")
            case .frSIRET: L("SIRET numbers")
            case .email: L("E-mail addresses")
            case .web: L("Web addresses")
            case .dateEN, .dateDE, .dateFR: L("Dates")
            case .usRouting: L("Bank routing numbers")
            case .accountNumber: L("Account numbers after a label")
            case .iban: L("Bank account numbers (IBAN)")
            case .caSIN: L("Social insurance numbers")
            case .phoneJP: L("Phone numbers")
            case .jpMyNumber: L("Individual numbers (My Number)")
            case .dateJP: L("Dates")
            case .personNames: L("Names of people (found by meaning)")
            case .organisations: L("Names of organisations (found by meaning)")
            case .places: L("Places (found by meaning)")
            }
        }
        public var example: String {
            switch self {
            case .phoneUS: "(555) 123-4567, 1-555-123-4567, 123-4567"
            case .phoneUK: "020 7946 0018, +44 20 7946 0018, 07700 900123"
            case .phoneDE: "030 12345678, +49 30 12345678, 0171 1234567"
            case .phoneFR: "01 23 45 67 89, +33 1 23 45 67 89"
            case .creditCard: "4111 1111 1111 1111, 3782 822463 10005"
            case .usSSN: "123-45-6789, 123 45 6789"
            case .ukNINO: "QQ 12 34 56 C"
            case .dePension: "12 150385 M 123"
            case .frNIR: "1 85 05 78 006 084 36"
            case .frSIREN: "732 829 320"
            case .frSIRET: "732 829 320 00074"
            case .email: "name@example.org"
            case .web: "https://example.org, www.example.org"
            case .dateEN: "12/31/2026, 2026-12-31, 31 December 2026, Dec 31st, 2026"
            case .dateDE: "31.12.2026, 31. Dezember 2026"
            case .dateFR: "31/12/2026, 1er janvier 2027"
            case .usRouting: "021000021"
            case .accountNumber: "Account No. 12345678, A/C: 987654321"
            case .iban: "DE89 3704 0044 0532 0130 00"
            case .caSIN: "046 454 286"
            case .phoneJP: "03-1234-5678, 090-1234-5678, +81 3 1234 5678"
            case .jpMyNumber: "1234 5678 9012"
            case .dateJP: "2026年12月31日, 令和8年12月31日, R8.12.31"
            case .personNames: L("Names in running text; check the hits, as this isn’t exact")
            case .organisations: L("Companies and organisations in running text")
            case .places: L("Cities, countries and other places in running text")
            }
        }

        static let monthsEN = "january|february|march|april|may|june|july|august|september|october|november|december|jan|feb|mar|apr|jun|jul|aug|sept|sep|oct|nov|dec"
        static let monthsDE = "januar|jänner|februar|märz|april|mai|juni|juli|august|september|oktober|november|dezember|jan|feb|mär|apr|jun|jul|aug|sep|okt|nov|dez"
        static let monthsFR = "janvier|février|fevrier|mars|avril|mai|juin|juillet|août|aout|septembre|octobre|novembre|décembre|decembre|janv|févr|avr|juil|sept|oct|nov|déc"

        public func matches(in text: String) -> [NSRange] {
            func re(_ p: String, group: Int = 0, _ check: ((String) -> Bool)? = nil) -> [NSRange] {
                guard let r = try? NSRegularExpression(pattern: p, options: [.caseInsensitive]) else { return [] }
                return r.matches(in: text, range: NSRange(text.startIndex..., in: text)).map { $0.range(at: group) }
                    .filter { r in check.map { $0((text as NSString).substring(with: r)) } ?? true }
            }
            let digits = { (s: String) in s.filter(\.isNumber) }
            switch self {
            case .phoneUS: return re(#"(?<![\d-])(?:(?:\+?1[ .-]?)?(?:\(\d{3}\) ?|\d{3}([ .-]))\d{3}[ .-]\d{4}|\d{3}-\d{4})(?![\d-])"#)
            case .phoneUK: return re(#"(?<!\d)(?:\+44 ?\(?0?\)? ?|0)(?:\d{2} ?\d{4} ?\d{4}|\d{3} ?\d{3} ?\d{4}|\d{4} ?\d{6}|\d{4} ?\d{3} ?\d{3})(?!\d)"#)
            case .phoneDE: return re(#"(?<!\d)(?:\+49 ?(?:\(0\) ?)?|0)\d{2,5}(?:[ /-]?\d){4,9}(?!\d)"#)
            case .phoneFR: return re(#"(?<!\d)(?:(?:\+33|0033) ?(?:\(0\) ?)?|0)[1-9](?:[ .-]?\d{2}){4}(?!\d)"#)
            case .creditCard: return re(#"(?<!\d)(?:\d{4}([ -]?)\d{4}\1\d{4}\1\d{4}|\d{4}([ -]?)\d{6}\2\d{5}|\d{13,19})(?!\d)"#) { TextPattern.luhn($0) }
            case .usSSN: return TextPattern.usSSN.matches(in: text) + re(#"\b(?!000|666|9\d\d)\d{3} (?!00)\d{2} (?!0000)\d{4}\b"#)
            case .ukNINO: return TextPattern.ukNINO.matches(in: text)
            case .dePension: return re(#"\b\d{2} ?[0-3]\d[01]\d\d{2} ?[A-Z] ?\d{3}\b"#)
            case .frNIR: return re(#"(?<!\d)[12] ?\d{2} ?(?:0[1-9]|1[0-2]|[2-9]\d) ?(?:\d{2}|2[AB]) ?\d{3} ?\d{3}(?: ?\d{2})?(?!\d)"#)
            case .frSIREN: return re(#"(?<!\d)\d{3} ?\d{3} ?\d{3}(?! ?\d)"#) { Self.luhnPlain(digits($0)) }
            case .frSIRET: return re(#"(?<!\d)\d{3} ?\d{3} ?\d{3} ?\d{5}(?!\d)"#) { Self.luhnPlain(digits($0)) }
            case .email: return re(#"[A-Z0-9._%+-]+@[A-Z0-9-]+(?:\.[A-Z0-9-]+)*\.[A-Z]{2,}"#)
            case .web: return TextPattern.web.matches(in: text)
            case .dateEN:
                let m = Self.monthsEN
                return re(#"\b(?:\d{1,2}[/.-]\d{1,2}[/.-](?:\d{4}|\d{2})|\d{4}-\d{1,2}-\d{1,2}|\d{1,2}(?:st|nd|rd|th)? (?:of )?(?:\#(m))\.?,? \d{4}|(?:\#(m))\.? \d{1,2}(?:st|nd|rd|th)?,? \d{4}|(?:\#(m))\.? \d{4})\b"#)
            case .dateDE:
                return re(#"\b(?:\d{1,2}\.\s?\d{1,2}\.\s?(?:\d{4}|\d{2})|\d{4}-\d{1,2}-\d{1,2}|\d{1,2}\.\s?(?:\#(Self.monthsDE))\.?\s\d{4})(?!\w)"#)
            case .dateFR:
                return re(#"\b(?:\d{1,2}[/.-]\d{1,2}[/.-](?:\d{4}|\d{2})|\d{4}-\d{1,2}-\d{1,2}|(?:1er|\d{1,2}) (?:\#(Self.monthsFR))\.? \d{4})(?!\w)"#)
            case .usRouting: return re(#"(?<!\d)(?:0[0-9]|1[0-2]|2[1-9]|3[0-2]|6[1-9]|7[0-2]|80)\d{7}(?!\d)"#) { Self.abaValid(digits($0)) }
            case .accountNumber: return re(#"\b(?:account|acct|a/c)\.?(?: ?(?:no\.?|number|#))? ?:? ?(\d{6,17})\b"#, group: 1)
            case .iban: return TextPattern.iban.matches(in: text)
            case .caSIN: return re(#"(?<!\d)[0-79]\d{2}([ -]?)\d{3}\1\d{3}(?!\d)"#) { Self.luhnPlain(digits($0)) }
            case .phoneJP: return re(#"(?<!\d)(?:\+81[ -]?\d{1,4}|0\d{1,4})[ -]\d{1,4}[ -]\d{4}(?!\d)"#)
            case .jpMyNumber: return re(#"(?<!\d)\d{4} ?\d{4} ?\d{4}(?!\d)"#) { Self.myNumberValid(digits($0)) }
            case .dateJP: return re(#"(?:\d{4}|(?:明治|大正|昭和|平成|令和)(?:\d{1,2}|元))年\d{1,2}月\d{1,2}日|\b[MTSHR]\d{1,2}\.\d{1,2}\.\d{1,2}\b"#)
            case .personNames: return Self.names(text, .personalName)
            case .organisations: return Self.names(text, .organizationName)
            case .places: return Self.names(text, .placeName)
            }
        }

        /// Names found by meaning with the system's on-device language tagger; runs of name words become one hit.
        static func names(_ text: String, _ kind: NLTag) -> [NSRange] {
            let tagger = NLTagger(tagSchemes: [.nameType])
            tagger.string = text
            var out: [NSRange] = []
            tagger.enumerateTags(in: text.startIndex..<text.endIndex, unit: .word, scheme: .nameType,
                                 options: [.omitWhitespace, .omitPunctuation, .joinNames]) { tag, r in
                if tag == kind { out.append(NSRange(r, in: text)) }
                return true
            }
            return out
        }

        /// Japan's individual number check digit.
        static func myNumberValid(_ d: String) -> Bool {
            let n = d.compactMap(\.wholeNumberValue)
            guard n.count == 12 else { return false }
            var sum = 0
            for k in 1...11 { sum += n[11 - k] * (k <= 6 ? k + 1 : k - 5) }
            let r = sum % 11
            return n[11] == (r <= 1 ? 0 : 11 - r)
        }

        static func luhnPlain(_ d: String) -> Bool {
            let n = d.compactMap(\.wholeNumberValue)
            guard !n.isEmpty else { return false }
            var sum = 0
            for (i, x) in n.reversed().enumerated() { sum += i % 2 == 1 ? (x * 2 > 9 ? x * 2 - 9 : x * 2) : x }
            return sum % 10 == 0
        }
        static func abaValid(_ d: String) -> Bool {
            let n = d.compactMap(\.wholeNumberValue)
            guard n.count == 9 else { return false }
            return (3 * (n[0] + n[3] + n[6]) + 7 * (n[1] + n[4] + n[7]) + (n[2] + n[5] + n[8])) % 10 == 0
        }
    }

    public struct Query: Codable, Equatable, Sendable {
        /// Words or phrases, one per entry (a list loaded from a file goes here too).
        public var terms: [String] = []
        public var matchCase = false
        public var wholeWords = false
        /// Terms are regular expressions.
        public var regex = false
        /// A hit inside a word marks the whole word (T-A7.10).
        public var wholeWordAroundHit = false
        public var patterns: Set<Pattern> = []
        public var pages: [Int]? = nil
        public init() {}
        public var isEmpty: Bool { terms.allSatisfy { $0.trimmingCharacters(in: .whitespaces).isEmpty } && patterns.isEmpty }
    }

    public struct Hit: Identifiable, Equatable, Sendable {
        public var id: String { "\(page):\(range.location):\(range.length)" }
        public var page: Int
        public var range: NSRange
        public var text: String
        /// The words around the hit, for the results list.
        public var context: String
        /// What found it (the term or the pattern's name).
        public var source: String
        /// One rectangle per line of the hit, in page coordinates.
        public var rects: [CGRect]
    }

    public enum SearchError: LocalizedError {
        case badExpression(String), tooLong
        public var errorDescription: String? {
            switch self {
            case .badExpression(let t): String(format: L("“%@” isn’t a valid regular expression."), t)
            case .tooLong: L("A search term can be at most 4,096 characters long.")
            }
        }
    }

    /// The ranges in a page's text that the query finds (no geometry), with what found each.
    public static func ranges(in text: String, query: Query) throws -> [(NSRange, String)] {
        var out: [(NSRange, String)] = []
        let ns = text as NSString
        let all = NSRange(location: 0, length: ns.length)
        for raw in query.terms {
            let term = query.regex ? raw : raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !term.isEmpty else { continue }
            guard term.count <= 4096 else { throw SearchError.tooLong }
            // Spaces in a phrase match any run of white space (line ends included).
            var p = query.regex ? term : term.split(whereSeparator: \.isWhitespace).map { NSRegularExpression.escapedPattern(for: String($0)) }.joined(separator: "\\s+")
            if query.wholeWords { p = "(?<![\\p{L}\\p{N}_])(?:\(p))(?![\\p{L}\\p{N}_])" }
            let re: NSRegularExpression
            do { re = try NSRegularExpression(pattern: p, options: query.matchCase ? [] : [.caseInsensitive]) }
            catch { throw SearchError.badExpression(raw) }
            for m in re.matches(in: text, range: all) where m.range.length > 0 { out.append((m.range, raw)) }
        }
        for pat in Pattern.allCases where query.patterns.contains(pat) {
            for r in pat.matches(in: text) where r.length > 0 { out.append((r, pat.title)) }
        }
        if query.wholeWordAroundHit {
            out = out.map { r, s in (wordRange(around: r, in: ns), s) }
        }
        // Overlapping hits become one; the first finder names it.
        out.sort { $0.0.location < $1.0.location || ($0.0.location == $1.0.location && $0.0.length > $1.0.length) }
        var merged: [(NSRange, String)] = []
        for h in out {
            if let last = merged.last, NSMaxRange(last.0) > h.0.location {
                merged[merged.count - 1].0 = NSUnionRange(last.0, h.0)
            } else { merged.append(h) }
        }
        return merged
    }

    static func wordRange(around r: NSRange, in s: NSString) -> NSRange {
        let letters = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "_-'’"))
        func isWord(_ i: Int) -> Bool { i >= 0 && i < s.length && UnicodeScalar(s.character(at: i)).map(letters.contains) == true }
        var a = r.location, b = NSMaxRange(r)
        while isWord(a - 1) { a -= 1 }
        while isWord(b) { b += 1 }
        return NSRange(location: a, length: b - a)
    }

    /// Every hit in the document, page by page. `progress` is told each page and may return false to stop.
    public static func find(_ doc: PDFDocument, query: Query, progress: ((Int) -> Bool)? = nil) throws -> [Hit] {
        var hits: [Hit] = []
        let pages = query.pages ?? Array(0..<doc.pageCount)
        for i in pages where i < doc.pageCount {
            if let progress, !progress(i) { break }
            guard let page = doc.page(at: i), let text = page.string, !text.isEmpty else { continue }
            let ns = text as NSString
            for (r, src) in try ranges(in: text, query: query) {
                guard let sel = page.selection(for: r) else { continue }
                let rects = sel.selectionsByLine().map { $0.bounds(for: page) }.filter { $0.width > 0 && $0.height > 0 }
                guard !rects.isEmpty else { continue }
                let a = max(0, r.location - 30), b = min(ns.length, NSMaxRange(r) + 30)
                let ctx = ns.substring(with: NSRange(location: a, length: b - a)).replacingOccurrences(of: "\n", with: " ")
                hits.append(Hit(page: i, range: r, text: ns.substring(with: r), context: (a > 0 ? "…" : "") + ctx + (b < ns.length ? "…" : ""),
                                source: src, rects: rects))
            }
        }
        return hits
    }

    /// Marks for the chosen hits; `padding` widens each rectangle (points).
    public static func marks(_ hits: [Hit], look: RedactionLook, padding: Double = 0.5) -> [RedactionMark] {
        hits.flatMap { h in h.rects.map { RedactionMark(page: h.page, rect: $0.insetBy(dx: -padding, dy: -padding), look: look) } }
    }
}

/// Redaction code sets (T-A7.47): a set of short reasons, one of which an overlay can show. The two US sets are
/// the exemptions written in the Freedom of Information Act (5 U.S.C. 552(b)) and the Privacy Act (5 U.S.C. 552a).
public struct RedactionCodeSet: Codable, Equatable, Sendable, Identifiable {
    public var id: String { name }
    public var name: String
    public var codes: [String]
    public init(name: String, codes: [String]) { self.name = name; self.codes = codes }

    public static let builtIn: [RedactionCodeSet] = [
        RedactionCodeSet(name: L("US FOIA Exemption Codes"),
                         codes: ["(b)(1)(A)", "(b)(1)(B)", "(b)(2)", "(b)(3)(A)", "(b)(3)(B)", "(b)(4)", "(b)(5)", "(b)(6)", "(b)(7)(A)",
                                 "(b)(7)(B)", "(b)(7)(C)", "(b)(7)(D)", "(b)(7)(E)", "(b)(7)(F)", "(b)(8)", "(b)(9)"]),
        RedactionCodeSet(name: L("US Privacy Act Exemption Codes"),
                         codes: ["(b)", "(d)(5)", "(j)(1)", "(j)(2)", "(k)(1)", "(k)(2)", "(k)(3)", "(k)(4)", "(k)(5)", "(k)(6)", "(k)(7)"]),
    ]
}
