import Foundation

public enum PDFError: Error, Equatable, CustomStringConvertible {
    case notPDF
    case syntax(String, at: Int)
    case missingObject(PDFRef)
    case noTrailer
    case badPassword
    case unsupportedEncryption(String)
    case unsupportedFilter(String)
    case damaged(String)
    public var description: String {
        switch self {
        case .notPDF: return "not a PDF file"
        case .syntax(let s, let at): return "syntax error at byte \(at): \(s)"
        case .missingObject(let r): return "object \(r) is missing"
        case .noTrailer: return "no trailer found"
        case .badPassword: return "the password isn’t right"
        case .unsupportedEncryption(let s): return "encryption not supported: \(s)"
        case .unsupportedFilter(let s): return "filter not supported: \(s)"
        case .damaged(let s): return "damaged: \(s)"
        }
    }
}

/// Reads PDF objects from bytes (ISO 32000-2 §7.2–7.3).
struct PDFLexer {
    let b: [UInt8]
    var i: Int
    /// Resolves an indirect /Length while reading a stream.
    var lengthResolver: ((PDFRef) -> Int?)?

    init(_ bytes: [UInt8], at: Int = 0) { b = bytes; i = max(0, min(at, bytes.count)) }

    static func isWhite(_ c: UInt8) -> Bool { c == 0 || c == 9 || c == 10 || c == 12 || c == 13 || c == 32 }
    static func isDelim(_ c: UInt8) -> Bool { c == 40 || c == 41 || c == 60 || c == 62 || c == 91 || c == 93 || c == 123 || c == 125 || c == 47 || c == 37 }
    static func isRegular(_ c: UInt8) -> Bool { !isWhite(c) && !isDelim(c) }

    var atEnd: Bool { i >= b.count }

    mutating func skipWhite() {
        while i < b.count {
            let c = b[i]
            if Self.isWhite(c) { i += 1 }
            else if c == 37 { while i < b.count, b[i] != 10, b[i] != 13 { i += 1 } }   // comment
            else { break }
        }
    }

    /// A run of regular characters (a keyword or number), without moving past it when `peek`.
    mutating func word(peek: Bool = false) -> String {
        skipWhite()
        var j = i
        while j < b.count, Self.isRegular(b[j]) { j += 1 }
        let w = String(decoding: b[i..<j], as: UTF8.self)
        if !peek { i = j }
        return w
    }

    mutating func expect(_ w: String) throws {
        let at = i
        guard word() == w else { throw PDFError.syntax("expected \(w)", at: at) }
    }

    mutating func parseObject(depth: Int = 0) throws -> PDFObject {
        guard depth < 256 else { throw PDFError.syntax("nesting too deep", at: i) }
        skipWhite()
        guard i < b.count else { throw PDFError.syntax("unexpected end", at: i) }
        let c = b[i]
        switch c {
        case 47: return .name(parseName())
        case 40: return try parseLiteralString()
        case 60:
            if i + 1 < b.count, b[i + 1] == 60 {
                i += 2
                let d = try parseDictBody(depth: depth)
                return try streamIfAny(d)
            }
            return try parseHexString()
        case 91:
            i += 1
            var arr: [PDFObject] = []
            while true {
                skipWhite()
                guard i < b.count else { throw PDFError.syntax("unclosed array", at: i) }
                if b[i] == 93 { i += 1; break }
                arr.append(try parseObject(depth: depth + 1))
            }
            return .array(Self.foldRefs(arr))
        default:
            let start = i
            let w = word()
            switch w {
            case "true": return .bool(true)
            case "false": return .bool(false)
            case "null": return .null
            case "": throw PDFError.syntax("unexpected character \(c)", at: start)
            default:
                if let n = Int(w) {
                    // "n g R" at the top level (inside arrays it is folded afterwards).
                    let save = i
                    let g = word()
                    if let gn = Int(g), word() == "R" { return .ref(PDFRef(n, gn)) }
                    i = save
                    return .int(n)
                }
                if let r = Self.real(w) { return .real(r) }
                throw PDFError.syntax("unknown keyword \(w)", at: start)
            }
        }
    }

    static func real(_ w: String) -> Double? {
        if let d = Double(w) { return d }
        // Tolerate forms like "--1" or "1.2.3" that some writers produce: take the leading number.
        let cleaned = w.drop(while: { $0 == "-" || $0 == "+" }).prefix { $0.isNumber || $0 == "." }
        guard !cleaned.isEmpty else { return nil }
        return Double(cleaned).map { w.hasPrefix("-") ? -$0 : $0 }
    }

    /// Inside arrays, "n g R" was read as three items; turn those into references.
    static func foldRefs(_ a: [PDFObject]) -> [PDFObject] { a }

    mutating func parseName() -> String {
        i += 1
        var out: [UInt8] = []
        while i < b.count, Self.isRegular(b[i]) {
            if b[i] == 35, i + 2 < b.count, let h = UInt8(String(decoding: b[(i + 1)...(i + 2)], as: UTF8.self), radix: 16) {
                out.append(h); i += 3
            } else { out.append(b[i]); i += 1 }
        }
        return String(decoding: out, as: UTF8.self)
    }

    mutating func parseLiteralString() throws -> PDFObject {
        i += 1
        var out = Data()
        var depth = 1
        while i < b.count {
            let c = b[i]
            if c == 92 {   // backslash
                i += 1
                guard i < b.count else { break }
                let e = b[i]
                switch e {
                case 110: out.append(10); i += 1
                case 114: out.append(13); i += 1
                case 116: out.append(9); i += 1
                case 98: out.append(8); i += 1
                case 102: out.append(12); i += 1
                case 40, 41, 92: out.append(e); i += 1
                case 13: i += 1; if i < b.count, b[i] == 10 { i += 1 }   // line continuation
                case 10: i += 1
                case 48...55:
                    var v = 0, n = 0
                    while n < 3, i < b.count, (48...55).contains(b[i]) { v = v * 8 + Int(b[i] - 48); i += 1; n += 1 }
                    out.append(UInt8(v & 0xFF))
                default: out.append(e); i += 1
                }
                continue
            }
            if c == 40 { depth += 1 }
            if c == 41 { depth -= 1; if depth == 0 { i += 1; return .string(out, hex: false) } }
            out.append(c); i += 1
        }
        throw PDFError.syntax("unclosed string", at: i)
    }

    mutating func parseHexString() throws -> PDFObject {
        i += 1
        var out = Data()
        var hi: UInt8? = nil
        while i < b.count {
            let c = b[i]; i += 1
            if c == 62 { if let h = hi { out.append(h << 4) }; return .string(out, hex: true) }
            guard let v = Self.hexValue(c) else { continue }
            if let h = hi { out.append(h << 4 | v); hi = nil } else { hi = v }
        }
        throw PDFError.syntax("unclosed hex string", at: i)
    }
    static func hexValue(_ c: UInt8) -> UInt8? {
        switch c { case 48...57: return c - 48; case 65...70: return c - 55; case 97...102: return c - 87; default: return nil }
    }

    mutating func parseDictBody(depth: Int) throws -> PDFDict {
        var d = PDFDict()
        while true {
            skipWhite()
            guard i < b.count else { throw PDFError.syntax("unclosed dictionary", at: i) }
            if b[i] == 62, i + 1 < b.count, b[i + 1] == 62 { i += 2; return d }
            guard b[i] == 47 else {
                // Skip junk between entries rather than failing the whole file.
                let at = i
                _ = try? parseObject(depth: depth + 1)
                if i == at { i += 1 }
                continue
            }
            let k = parseName()
            skipWhite()
            if i < b.count, b[i] == 62, i + 1 < b.count, b[i + 1] == 62 { d[k] = .null; continue }
            d[k] = try parseObject(depth: depth + 1)
        }
    }

    mutating func streamIfAny(_ d: PDFDict) throws -> PDFObject {
        let save = i
        guard word(peek: true) == "stream" else { return .dict(d) }
        _ = word()
        // The keyword is followed by CRLF or LF (a lone CR is tolerated).
        if i < b.count, b[i] == 13 { i += 1 }
        if i < b.count, b[i] == 10 { i += 1 }
        let start = i
        var len: Int? = nil
        switch d["Length"] {
        case .int(let n)?: len = n
        case .ref(let r)?: len = lengthResolver?(r)
        default: break
        }
        if let n = len, n >= 0, start + n <= b.count, Self.endstreamFollows(b, start + n) {
            i = start + n
        } else {
            // Wrong or missing length: find "endstream" instead.
            guard let e = Self.find(b, Array("endstream".utf8), from: start) else { i = save; throw PDFError.syntax("stream without endstream", at: start) }
            var end = e
            if end > start, b[end - 1] == 10 { end -= 1 }
            if end > start, b[end - 1] == 13 { end -= 1 }
            i = end
        }
        let data = Data(b[start..<i])
        skipWhite()
        _ = word()   // endstream
        return .stream(d, data)
    }

    static func endstreamFollows(_ b: [UInt8], _ at: Int) -> Bool {
        var j = at
        while j < b.count, isWhite(b[j]) { j += 1 }
        let kw = Array("endstream".utf8)
        return j + kw.count <= b.count && Array(b[j..<(j + kw.count)]) == kw
    }

    static func find(_ b: [UInt8], _ pat: [UInt8], from: Int, to: Int? = nil) -> Int? {
        let end = min(to ?? b.count, b.count) - pat.count
        guard from <= end, let first = pat.first else { return nil }
        var j = from
        while j <= end {
            if b[j] == first {
                var k = 1
                while k < pat.count, b[j + k] == pat[k] { k += 1 }
                if k == pat.count { return j }
            }
            j += 1
        }
        return nil
    }
    static func findLast(_ b: [UInt8], _ pat: [UInt8], before: Int) -> Int? {
        var j = min(before, b.count) - pat.count
        while j >= 0 {
            if b[j] == pat[0], Array(b[j..<(j + pat.count)]) == pat { return j }
            j -= 1
        }
        return nil
    }

    /// Reads "n g obj <object> endobj" starting at the current position.
    mutating func parseIndirect() throws -> (PDFRef, PDFObject) {
        let at = i
        guard let n = Int(word()), let g = Int(word()), word() == "obj" else { throw PDFError.syntax("expected n g obj", at: at) }
        skipWhite()
        // An empty object ("n g obj endobj") is null.
        if word(peek: true) == "endobj" { _ = word(); return (PDFRef(n, g), .null) }
        let o = try parseObject()
        return (PDFRef(n, g), o)
    }
}
