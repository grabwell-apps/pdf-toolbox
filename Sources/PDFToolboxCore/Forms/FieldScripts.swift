import Foundation

/// The built-in field behaviours forms use for formatting, keystroke checks, validation and calculation. Forms
/// made by Acrobat and most other editors store them as calls to the standard AF* functions documented in Adobe's
/// public JavaScript reference; we recognise those calls and carry out the same documented behaviour natively, so
/// common forms work without running scripts. Anything else is `custom` and goes to the script host.
public enum FieldScript: Equatable, Sendable {
    /// sepStyle 0 "1,234.56", 1 "1234.56", 2 "1.234,56", 3 "1234,56", 4 "1'234.56";
    /// negStyle 0 minus, 1 red, 2 parentheses, 3 red parentheses.
    case number(decimals: Int, sepStyle: Int, negStyle: Int, currency: String, prepend: Bool)
    case percent(decimals: Int, sepStyle: Int, prepend: Bool)
    case date(String)
    case time(String)
    /// 0 ZIP, 1 ZIP+4, 2 phone, 3 social security number.
    case special(Int)
    /// Arbitrary mask: 9 digit, A letter, O letter or digit, X any character, other characters literal.
    case mask(String)
    case range(min: Double?, max: Double?)
    /// SUM, PRD, AVG, MIN, MAX over the named fields.
    case simple(op: String, fields: [String])
    /// Simplified field notation (e.g. "price * qty").
    case notation(String)
    /// A barcode field's value: the named fields as tab-delimited text (optionally names first) or XML.
    case barcode(fields: [String], xml: Bool, names: Bool)
    case custom(String)

    // MARK: Parsing the stored scripts

    public static let dateFormats = ["m/d", "m/d/yy", "mm/dd/yy", "mm/yy", "d-mmm", "d-mmm-yy", "dd-mmm-yy", "yy-mm-dd", "mmm-yy",
                              "mmmm-yy", "mmm d, yyyy", "mmmm d, yyyy", "m/d/yy h:MM tt", "m/d/yy HH:MM"]
    public static let timeFormats = ["HH:MM", "h:MM tt", "HH:MM:ss", "h:MM:ss tt"]

    /// Recognises the standard calls in a format, keystroke, validate or calculate script.
    public static func parse(_ js: String) -> FieldScript? {
        let s = js.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.isEmpty { return nil }
        if let b = BarcodeEncoder.parseScript(s) { return .barcode(fields: b.fields, xml: b.xml, names: b.names) }
        if let r = s.range(of: "BVCALC"), let e = s.range(of: "EVCALC"), r.upperBound <= e.lowerBound {
            return .notation(String(s[r.upperBound..<e.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines))
        }
        guard let (fn, args) = call(s) else { return .custom(js) }
        func i(_ k: Int) -> Int { k < args.count ? Int(Double(args[k]) ?? 0) : 0 }
        func b(_ k: Int) -> Bool { k < args.count && (args[k] == "true" || args[k] == "1") }
        func str(_ k: Int) -> String { k < args.count ? args[k] : "" }
        func d(_ k: Int) -> Double? { k < args.count ? Double(args[k]) : nil }
        switch fn {
        case "AFNumber_Format", "AFNumber_Keystroke":
            return .number(decimals: i(0), sepStyle: i(1), negStyle: i(2), currency: str(4), prepend: args.count > 5 ? b(5) : true)
        case "AFPercent_Format", "AFPercent_Keystroke": return .percent(decimals: i(0), sepStyle: i(1), prepend: b(2))
        case "AFDate_FormatEx", "AFDate_KeystrokeEx": return .date(str(0))
        case "AFDate_Format", "AFDate_Keystroke": return .date(dateFormats[min(max(i(0), 0), dateFormats.count - 1)])
        case "AFTime_FormatEx", "AFTime_KeystrokeEx": return .time(str(0))
        case "AFTime_Format", "AFTime_Keystroke": return .time(timeFormats[min(max(i(0), 0), timeFormats.count - 1)])
        case "AFSpecial_Format", "AFSpecial_Keystroke": return .special(i(0))
        case "AFSpecial_KeystrokeEx": return .mask(str(0))
        case "AFRange_Validate": return .range(min: b(0) ? d(1) : nil, max: b(2) ? d(3) : nil)
        case "AFSimple_Calculate":
            return .simple(op: str(0).uppercased(), fields: args.dropFirst().joined(separator: ",").split(separator: ",")
                .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty })
        default: return .custom(js)
        }
    }

    /// Splits "Fn(a, "b", new Array("x","y"))" into the name and flat argument texts (only when the whole script is
    /// that one call).
    static func call(_ s: String) -> (String, [String])? {
        var t = s
        while t.hasSuffix(";") { t.removeLast(); t = t.trimmingCharacters(in: .whitespaces) }
        guard let open = t.firstIndex(of: "("), t.hasSuffix(")") else { return nil }
        let name = t[..<open].trimmingCharacters(in: .whitespaces)
        guard name.hasPrefix("AF"), name.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "_" }) else { return nil }
        let inner = String(t[t.index(after: open)..<t.index(before: t.endIndex)])
        // Top-level arguments; quoted strings lose their quotes, array arguments are flattened into their items.
        var args: [String] = []
        var cur = "", quote: Character? = nil, escaped = false, depth = 0, inArray = false
        func push() {
            let v = cur.trimmingCharacters(in: .whitespaces)
            if !(inArray && v.isEmpty) { args.append(v) }
            cur = ""
        }
        for ch in inner {
            if let q = quote {
                if escaped { cur.append(ch); escaped = false } else if ch == "\\" { escaped = true } else if ch == q { quote = nil } else { cur.append(ch) }
                continue
            }
            switch ch {
            case "\"", "'": quote = ch
            case "(", "[":
                depth += 1
                // "new Array(" or "[": the items become arguments of their own.
                if cur.trimmingCharacters(in: .whitespaces) == "new Array" || ch == "[" { cur = ""; inArray = true }
            case ")", "]":
                depth -= 1
                if depth == 0 && inArray { push(); inArray = false; cur = "\u{1}" }
            case ",":
                if cur == "\u{1}" { cur = "" } else { push() }
            default:
                if cur == "\u{1}" { if ch == " " { continue }; cur = "" }
                cur.append(ch)
            }
        }
        if cur != "\u{1}" { push() }
        return (name, args)
    }

    // MARK: Numbers

    /// Reads a number the way the standard functions do: ignores currency and grouping, takes "," as the decimal
    /// mark for the comma styles.
    public static func number(from text: String, commaDecimal: Bool = false) -> Double? {
        var t = text.trimmingCharacters(in: .whitespaces)
        if t.isEmpty { return nil }
        var negative = false
        if t.hasPrefix("(") && t.hasSuffix(")") { negative = true; t = String(t.dropFirst().dropLast()) }
        let marks = t.filter { $0 == "." || $0 == "," }
        // Which mark is the decimal one: the last of two kinds; a lone mark is decimal unless it repeats or is
        // followed by exactly three digits where grouping is expected.
        var decimal: Character? = nil
        if Set(marks).count == 2 { decimal = marks.last }
        else if let m = marks.first {
            let after = t.split(separator: m, omittingEmptySubsequences: false).last.map { $0.filter(\.isNumber).count } ?? 0
            let expected: Character = commaDecimal ? "," : "."
            if marks.count > 1 { decimal = nil }
            else if m == expected || after != 3 { decimal = m }
        }
        var cleaned = ""
        for ch in t {
            if ch.isNumber { cleaned.append(ch) }
            else if ch == "-" && cleaned.isEmpty { negative.toggle() }
            else if ch == decimal { cleaned.append(".") }
        }
        guard let v = Double(cleaned) else { return nil }
        return negative ? -v : v
    }

    public static func formatNumber(_ v: Double, decimals: Int, sepStyle: Int) -> String {
        let fixed = String(format: "%.\(max(0, decimals))f", abs(v))
        let parts = fixed.split(separator: ".", omittingEmptySubsequences: false)
        var intPart = String(parts[0])
        let frac = parts.count > 1 ? String(parts[1]) : ""
        let group: String? = [0: ",", 2: ".", 4: "'"][sepStyle]
        if let g = group, intPart.count > 3 {
            var out = ""
            for (i, ch) in intPart.reversed().enumerated() { if i > 0 && i % 3 == 0 { out.append(contentsOf: g.reversed()) }; out.append(ch) }
            intPart = String(out.reversed())
        }
        let dec = sepStyle == 2 || sepStyle == 3 ? "," : "."
        return frac.isEmpty ? intPart : intPart + dec + frac
    }

    // MARK: Format event

    /// The text a field shows for `value` (the format event), and whether it is drawn in red.
    public func format(_ value: String) -> (text: String, red: Bool) {
        if value.isEmpty { return ("", false) }
        switch self {
        case .number(let dec, let sep, let neg, let cur, let pre):
            guard let v = FieldScript.number(from: value, commaDecimal: sep == 2 || sep == 3) else { return (value, false) }
            var s = FieldScript.formatNumber(v, decimals: dec, sepStyle: sep)
            if !cur.isEmpty { s = pre ? cur + s : s + cur }
            if v < 0 {
                switch neg {
                case 1: return (s, true)
                case 2: return ("(" + s + ")", false)
                case 3: return ("(" + s + ")", true)
                default: return ("-" + s, false)
                }
            }
            return (s, false)
        case .percent(let dec, let sep, let pre):
            guard let v = FieldScript.number(from: value, commaDecimal: sep == 2 || sep == 3) else { return (value, false) }
            let s = (v < 0 ? "-" : "") + FieldScript.formatNumber(abs(v) * 100, decimals: dec, sepStyle: sep)
            return (pre ? "%" + s : s + "%", false)
        case .date(let f):
            guard let d = FieldScript.parseDate(value, format: f) else { return (value, false) }
            return (FieldScript.formatDate(d, f), false)
        case .time(let f):
            guard let d = FieldScript.parseDate(value, format: f, timeOnly: true) else { return (value, false) }
            return (FieldScript.formatDate(d, f), false)
        case .special(let k):
            let digits = value.filter(\.isNumber)
            switch k {
            case 0: return (digits, false)
            case 1: return (digits.count == 9 ? String(digits.prefix(5)) + "-" + digits.suffix(4) : value, false)
            case 2:
                if digits.count == 10 { return ("(" + digits.prefix(3) + ") " + digits.dropFirst(3).prefix(3) + "-" + digits.suffix(4), false) }
                if digits.count == 7 { return (digits.prefix(3) + "-" + digits.suffix(4), false) }
                return (value, false)
            case 3: return (digits.count == 9 ? digits.prefix(3) + "-" + digits.dropFirst(3).prefix(2) + "-" + digits.suffix(4) : value, false)
            default: return (value, false)
            }
        case .mask(let m): return (FieldScript.applyMask(value, m) ?? value, false)
        default: return (value, false)
        }
    }

    // MARK: Keystroke event

    /// Whether typing `change` into `current` (replacing `selection`) is accepted while the user types.
    public func accepts(change: String, in current: String, selection: Range<String.Index>? = nil) -> Bool {
        let next = selection.map { current.replacingCharacters(in: $0, with: change) } ?? current + change
        switch self {
        case .number(_, let sep, _, _, _), .percent(_, let sep, _):
            let dec: Character = sep == 2 || sep == 3 ? "," : "."
            var seenDec = false
            for (i, ch) in next.enumerated() {
                if ch.isNumber { continue }
                if ch == "-" && i == 0 { continue }
                // Only the chosen decimal mark, once; grouping separators are refused while typing.
                if ch == dec { if seenDec { return false }; seenDec = true; continue }
                return false
            }
            return true
        case .special(let k):
            let limits = [5, 10, 14, 11]
            let allowed = CharacterSet(charactersIn: "0123456789-() .")
            return next.unicodeScalars.allSatisfy { allowed.contains($0) } && next.filter(\.isNumber).count <= [5, 9, 10, 9][min(max(k, 0), 3)]
                && next.count <= limits[min(max(k, 0), 3)]
        case .mask(let m):
            guard next.count <= m.count else { return false }
            for (ch, mc) in zip(next, m) where !FieldScript.maskAccepts(ch, mc) { return false }
            return true
        default: return true
        }
    }

    /// Checks the whole value when the user leaves the field (the committing keystroke). nil = fine, otherwise the
    /// message to show; the value is refused.
    public func commitError(_ value: String, fieldName: String) -> String? {
        if value.isEmpty { return nil }
        switch self {
        case .number(_, let sep, _, _, _), .percent(_, let sep, _):
            return FieldScript.number(from: value, commaDecimal: sep == 2 || sep == 3) == nil
                ? String(format: L("The value you entered doesn’t match the number format of the field “%@”."), fieldName) : nil
        case .date(let f):
            return FieldScript.parseDate(value, format: f) == nil
                ? String(format: L("“%@” isn’t a date this field can read. Enter it like this: %@"), value, f) : nil
        case .time(let f):
            return FieldScript.parseDate(value, format: f, timeOnly: true) == nil
                ? String(format: L("“%@” isn’t a time this field can read. Enter it like this: %@"), value, f) : nil
        case .special(let k):
            let need = [5, 9, 10, 9][min(max(k, 0), 3)]
            let n = value.filter(\.isNumber).count
            let ok = k == 2 ? (n == 10 || n == 7) : n == need
            return ok ? nil : String(format: L("The value you entered doesn’t match the format of the field “%@”."), fieldName)
        case .mask(let m):
            return FieldScript.applyMask(value, m) == nil ? String(format: L("The value you entered doesn’t match the format of the field “%@”."), fieldName) : nil
        default: return nil
        }
    }

    // MARK: Validate event

    /// nil when the value passes, otherwise the message (a range check).
    public func validationError(_ value: String) -> String? {
        guard case .range(let lo, let hi) = self, !value.isEmpty, let v = FieldScript.number(from: value) else { return nil }
        func s(_ x: Double) -> String { x == x.rounded() ? String(Int(x)) : String(x) }
        if let lo, let hi, v < lo || v > hi { return String(format: L("The value must be between %@ and %@."), s(lo), s(hi)) }
        if let lo, hi == nil, v < lo { return String(format: L("The value must be greater than or equal to %@."), s(lo)) }
        if let hi, lo == nil, v > hi { return String(format: L("The value must be less than or equal to %@."), s(hi)) }
        return nil
    }

    // MARK: Calculate event

    /// The result of a built-in calculation. `value` gives a field's numeric value (nil for empty or not a number;
    /// a group name gives every field under it).
    public func calculate(_ value: (String) -> [Double]) -> Double? {
        switch self {
        case .simple(let op, let fields):
            // Empty fields and text that isn't a number count as 0 (also in the average's count and in MIN/MAX);
            // sum, product and average are rounded to 6 decimals.
            let vals = fields.flatMap(value)
            func r6(_ x: Double) -> Double { (x * 1e6).rounded() / 1e6 }
            switch op {
            case "SUM": return r6(vals.reduce(0, +))
            case "PRD": return vals.isEmpty ? 0 : r6(vals.reduce(1, *))
            case "AVG": return vals.isEmpty ? 0 : r6(vals.reduce(0, +) / Double(vals.count))
            case "MIN": return vals.min() ?? 0
            case "MAX": return vals.max() ?? 0
            default: return nil
            }
        case .notation(let expr):
            return withoutActuallyEscaping(value) { v in
                var p = NotationParser(expr, value: { v($0).first ?? 0 })
                return p.parse()
            }
        default: return nil
        }
    }

    /// Field names a calculation reads (for ordering and for recalculating when one changes).
    public var inputs: [String] {
        switch self {
        case .simple(_, let f): return f
        case .notation(let e): return NotationParser.names(in: e)
        case .barcode(let f, _, _): return f
        default: return []
        }
    }

    // MARK: Masks

    static func maskAccepts(_ ch: Character, _ m: Character) -> Bool {
        switch m {
        case "9": return ch.isNumber
        case "A": return ch.isLetter
        case "O": return ch.isLetter || ch.isNumber
        case "X", "*": return true
        default: return ch == m
        }
    }

    /// Fits a value to a mask (literal characters may be left out by the user); nil when it doesn't fit.
    static func applyMask(_ value: String, _ mask: String) -> String? {
        var out = "", chars = Array(value)[...]
        for m in mask {
            if "9AOX*".contains(m) {
                guard let c = chars.first, maskAccepts(c, m) else { return nil }
                out.append(c); chars = chars.dropFirst()
            } else {
                out.append(m)
                if chars.first == m { chars = chars.dropFirst() }
            }
        }
        return chars.isEmpty ? out : nil
    }

    // MARK: Dates

    static let months = ["january", "february", "march", "april", "may", "june", "july", "august", "september", "october", "november", "december"]
    static let days = ["sunday", "monday", "tuesday", "wednesday", "thursday", "friday", "saturday"]

    static func tokens(_ f: String) -> [String] {
        var out: [String] = []
        for ch in f {
            if let last = out.last, last.first == ch, ch.isLetter { out[out.count - 1].append(ch) } else { out.append(String(ch)) }
        }
        return out
    }

    public static func formatDate(_ d: Date, _ f: String) -> String {
        var cal = Calendar(identifier: .gregorian); cal.timeZone = .current
        let c = cal.dateComponents([.year, .month, .day, .hour, .minute, .second, .weekday], from: d)
        var out = ""
        for t in tokens(f) {
            let h = c.hour ?? 0
            switch t {
            case "d": out += "\(c.day ?? 1)"
            case "dd": out += String(format: "%02d", c.day ?? 1)
            case "ddd": out += String(days[(c.weekday ?? 1) - 1].prefix(3)).capitalized
            case "dddd": out += days[(c.weekday ?? 1) - 1].capitalized
            case "m": out += "\(c.month ?? 1)"
            case "mm": out += String(format: "%02d", c.month ?? 1)
            case "mmm": out += String(months[(c.month ?? 1) - 1].prefix(3)).capitalized
            case "mmmm": out += months[(c.month ?? 1) - 1].capitalized
            case "yy": out += String(format: "%02d", (c.year ?? 0) % 100)
            case "yyyy": out += String(format: "%04d", c.year ?? 0)
            case "H": out += "\(h)"
            case "HH": out += String(format: "%02d", h)
            case "h": out += "\(h % 12 == 0 ? 12 : h % 12)"
            case "hh": out += String(format: "%02d", h % 12 == 0 ? 12 : h % 12)
            case "M": out += "\(c.minute ?? 0)"
            case "MM": out += String(format: "%02d", c.minute ?? 0)
            case "s": out += "\(c.second ?? 0)"
            case "ss": out += String(format: "%02d", c.second ?? 0)
            case "t": out += h < 12 ? "a" : "p"
            case "tt": out += h < 12 ? "am" : "pm"
            default: out += t
            }
        }
        return out
    }

    /// Reads a date typed in the field's format; falls back to common orders (month first, as the standard
    /// functions do), month names, and ISO dates.
    public static func parseDate(_ text: String, format f: String, timeOnly: Bool = false) -> Date? {
        let lower = text.lowercased().trimmingCharacters(in: .whitespaces)
        if lower.isEmpty { return nil }
        // Pull out numbers and month names in order.
        var nums: [Int] = [], monthName: Int? = nil, pm: Bool? = nil
        var cur = "", word = ""
        func flush() {
            if let n = Int(cur) { nums.append(n) }; cur = ""
            if !word.isEmpty {
                if let m = months.firstIndex(where: { $0.hasPrefix(word) && word.count >= 3 }) { monthName = m + 1 }
                else if word == "pm" || word == "p" { pm = true } else if word == "am" || word == "a" { pm = false }
                word = ""
            }
        }
        for ch in lower {
            if ch.isNumber { if !word.isEmpty { flush() }; cur.append(ch) }
            else if ch.isLetter { if !cur.isEmpty { flush() }; word.append(ch) }
            else { flush() }
        }
        flush()
        let toks = tokens(f).filter { $0.first?.isLetter == true && !["t", "tt", "ddd", "dddd"].contains($0) }
        var y: Int? = nil, mo: Int? = monthName, d: Int? = nil, h = 0, mi = 0, s = 0
        var it = nums.makeIterator()
        var usedFormat = false
        if timeOnly || toks.allSatisfy({ "HhMs".contains($0.first!) }) {
            h = it.next() ?? 0; mi = it.next() ?? 0; s = it.next() ?? 0
            if let pm { if pm && h < 12 { h += 12 } else if !pm && h == 12 { h = 0 } }
            guard h < 24, mi < 60, s < 60, !nums.isEmpty else { return nil }
            var c = DateComponents(); c.year = 2000; c.month = 1; c.day = 1; c.hour = h; c.minute = mi; c.second = s
            return Calendar(identifier: .gregorian).date(from: c)
        }
        let numericToks = toks.filter { !($0 == "mmm" || $0 == "mmmm") }
        if nums.count >= numericToks.filter({ !"HhMs".contains($0.first!) }).count {
            usedFormat = true
            for t in numericToks {
                guard let v = it.next() else { break }
                switch t.first! {
                case "y": y = v
                case "m": mo = v
                case "d": d = v
                case "H", "h": h = v
                case "M": mi = v
                case "s": s = v
                default: break
                }
            }
        }
        if !usedFormat || mo == nil || d == nil {
            // Common orders: yyyy-mm-dd, then month first.
            if nums.count >= 3, nums[0] > 31 { y = nums[0]; mo = nums[1]; d = nums[2] }
            else if monthName != nil, nums.count >= 1 { d = nums[0]; y = nums.count > 1 ? nums[1] : nil }
            else if nums.count >= 2 { mo = nums[0]; d = nums[1]; y = nums.count > 2 ? nums[2] : nil }
        }
        if let pm { if pm && h < 12 { h += 12 } else if !pm && h == 12 { h = 0 } }
        let now = Calendar(identifier: .gregorian).component(.year, from: Date())
        var year = y ?? now
        // A four-digit year format wants four digits; otherwise 00–49 are 2000s and 50–99 are 1900s.
        if let y, y < 100, usedFormat, toks.contains("yyyy") { return nil }
        if year < 100 { year += year < 50 ? 2000 : 1900 }
        guard let m = mo, let day = d, (1...12).contains(m), (1...31).contains(day), h < 24, mi < 60, s < 60 else { return nil }
        var c = DateComponents(); c.year = year; c.month = m; c.day = day; c.hour = h; c.minute = mi; c.second = s
        let cal = Calendar(identifier: .gregorian)
        guard let date = cal.date(from: c), cal.component(.day, from: date) == day else { return nil }
        return date
    }
}

/// Simplified field notation: + - * / and parentheses over numbers and field names (names with spaces or
/// operators are written with a backslash before each such character).
struct NotationParser {
    var chars: [Character]
    var i = 0
    let value: (String) -> Double
    init(_ s: String, value: @escaping (String) -> Double) { chars = Array(s); self.value = value }

    mutating func parse() -> Double? {
        let v = expr()
        skip()
        return i >= chars.count ? v : nil
    }
    mutating func skip() { while i < chars.count, chars[i] == " " || chars[i] == "\n" || chars[i] == "\t" { i += 1 } }
    mutating func expr() -> Double? {
        guard var l = term() else { return nil }
        while true {
            skip()
            guard i < chars.count, chars[i] == "+" || chars[i] == "-" else { return l }
            let op = chars[i]; i += 1
            guard let r = term() else { return nil }
            l = op == "+" ? l + r : l - r
        }
    }
    mutating func term() -> Double? {
        guard var l = factor() else { return nil }
        while true {
            skip()
            guard i < chars.count, chars[i] == "*" || chars[i] == "/" else { return l }
            let op = chars[i]; i += 1
            guard let r = factor() else { return nil }
            l = op == "*" ? l * r : (r == 0 ? 0 : l / r)
        }
    }
    mutating func factor() -> Double? {
        skip()
        guard i < chars.count else { return nil }
        if chars[i] == "(" { i += 1; let v = expr(); skip(); if i < chars.count, chars[i] == ")" { i += 1 }; return v }
        if chars[i] == "-" { i += 1; return factor().map { -$0 } }
        if chars[i].isNumber || chars[i] == "." {
            var s = ""
            while i < chars.count, chars[i].isNumber || chars[i] == "." { s.append(chars[i]); i += 1 }
            return Double(s)
        }
        let name = Self.readName(chars, &i)
        return name.isEmpty ? nil : value(name)
    }
    static func readName(_ chars: [Character], _ i: inout Int) -> String {
        var name = ""
        while i < chars.count {
            let c = chars[i]
            if c == "\\", i + 1 < chars.count { name.append(chars[i + 1]); i += 2; continue }
            if "+-*/() \n\t".contains(c) { break }
            name.append(c); i += 1
        }
        return name
    }
    static func names(in s: String) -> [String] {
        let chars = Array(s)
        var i = 0, out: [String] = []
        while i < chars.count {
            let c = chars[i]
            if "+-*/() \n\t".contains(c) || c.isNumber || c == "." { i += 1; continue }
            let n = readName(chars, &i)
            if !n.isEmpty { out.append(n) }
        }
        return out
    }
}
