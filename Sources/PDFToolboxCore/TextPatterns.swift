import Foundation

/// "Looks like" searches (T-A1.108): phone numbers, e-mail and web addresses, dates, card and identity numbers.
/// Also used later by redaction's pattern search (M10).
public enum TextPattern: String, CaseIterable, Sendable {
    case phone, email, web, date, creditCard, usSSN, ukNINO, iban

    public var title: String {
        switch self {
        case .phone: return L("Phone Numbers")
        case .email: return L("E-mail Addresses")
        case .web: return L("Web Addresses")
        case .date: return L("Dates")
        case .creditCard: return L("Credit Card Numbers")
        case .usSSN: return L("US Social Security Numbers")
        case .ukNINO: return L("UK National Insurance Numbers")
        case .iban: return L("Bank Account Numbers (IBAN)")
        }
    }

    /// The ranges in `text` that look like this pattern.
    public func matches(in text: String) -> [NSRange] {
        let all = NSRange(text.startIndex..., in: text)
        func regex(_ p: String, _ check: ((String) -> Bool)? = nil) -> [NSRange] {
            guard let re = try? NSRegularExpression(pattern: p, options: [.caseInsensitive]) else { return [] }
            return re.matches(in: text, range: all).map(\.range).filter { r in check.map { $0((text as NSString).substring(with: r)) } ?? true }
        }
        func detect(_ t: NSTextCheckingResult.CheckingType, _ keep: (NSTextCheckingResult) -> Bool = { _ in true }) -> [NSRange] {
            guard let d = try? NSDataDetector(types: t.rawValue) else { return [] }
            return d.matches(in: text, range: all).filter(keep).map(\.range)
        }
        switch self {
        case .phone: return detect(.phoneNumber)
        case .email: return regex(#"[A-Z0-9._%+-]+@[A-Z0-9.-]+\.[A-Z]{2,}"#)
        case .web: return detect(.link) { $0.url?.scheme?.hasPrefix("http") == true || ($0.url?.scheme == nil) }
        case .date: return detect(.date)
        case .creditCard: return regex(#"\b(?:\d[ -]?){12,18}\d\b"#) { Self.luhn($0) }
        case .usSSN: return regex(#"\b(?!000|666|9\d\d)\d{3}-(?!00)\d{2}-(?!0000)\d{4}\b"#)
        case .ukNINO: return regex(#"\b[A-CEGHJ-PR-TW-Z][A-CEGHJ-NPR-TW-Z] ?\d{2} ?\d{2} ?\d{2} ?[A-D]\b"#)
        case .iban: return regex(#"\b[A-Z]{2}\d{2}(?: ?[A-Z0-9]{4}){2,7}(?: ?[A-Z0-9]{1,3})?\b"#) { Self.ibanValid($0) }
        }
    }

    /// The card-number check digit.
    static func luhn(_ s: String) -> Bool {
        let d = s.compactMap(\.wholeNumberValue)
        guard (13...19).contains(d.count) else { return false }
        var sum = 0
        for (i, x) in d.reversed().enumerated() { sum += i % 2 == 1 ? (x * 2 > 9 ? x * 2 - 9 : x * 2) : x }
        return sum % 10 == 0
    }

    /// The IBAN check (mod 97).
    static func ibanValid(_ s: String) -> Bool {
        let t = s.replacingOccurrences(of: " ", with: "").uppercased()
        guard t.count >= 15, t.count <= 34 else { return false }
        let moved = t.dropFirst(4) + t.prefix(4)
        var rem = 0
        for c in moved {
            let v: Int
            if let n = c.wholeNumberValue { v = n } else if let a = c.asciiValue, a >= 65, a <= 90 { v = Int(a) - 55 } else { return false }
            for digit in String(v) { rem = (rem * 10 + digit.wholeNumberValue!) % 97 }
        }
        return rem == 1
    }
}
