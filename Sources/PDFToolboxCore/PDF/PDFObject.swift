import Foundation

/// A reference to an indirect object: object number and generation.
public struct PDFRef: Hashable, Sendable, CustomStringConvertible {
    public var num: Int
    public var gen: Int
    public init(_ num: Int, _ gen: Int = 0) { self.num = num; self.gen = gen }
    public var description: String { "\(num) \(gen) R" }
}

/// A PDF dictionary that keeps its keys in the order they were read or set.
public struct PDFDict: Equatable, Sendable {
    public private(set) var keys: [String] = []
    private var values: [String: PDFObject] = [:]
    public init() {}
    public init(_ pairs: [(String, PDFObject)]) { for (k, v) in pairs { self[k] = v } }

    public subscript(_ key: String) -> PDFObject? {
        get { values[key] }
        set {
            if let v = newValue, v != .null {
                if values[key] == nil { keys.append(key) }
                values[key] = v
            } else if values[key] != nil {
                values[key] = nil
                keys.removeAll { $0 == key }
            }
        }
    }
    public var pairs: [(String, PDFObject)] { keys.map { ($0, values[$0]!) } }
    public var isEmpty: Bool { keys.isEmpty }
    public static func == (a: PDFDict, b: PDFDict) -> Bool { a.values == b.values }

    public func name(_ k: String) -> String? { self[k]?.nameValue }
    public func int(_ k: String) -> Int? { self[k]?.intValue }
}

/// One PDF value (ISO 32000-2 §7.3).
public indirect enum PDFObject: Equatable, Sendable {
    case null
    case bool(Bool)
    case int(Int)
    case real(Double)
    /// A string's bytes; `hex` remembers how it was written so output can keep the style.
    case string(Data, hex: Bool)
    case name(String)
    case array([PDFObject])
    case dict(PDFDict)
    /// A stream: its dictionary and its bytes as stored in the file (still encoded by its /Filter).
    case stream(PDFDict, Data)
    case ref(PDFRef)

    public var intValue: Int? {
        switch self { case .int(let i): return i; case .real(let r): return Int(r); default: return nil }
    }
    public var numberValue: Double? {
        switch self { case .int(let i): return Double(i); case .real(let r): return r; default: return nil }
    }
    public var nameValue: String? { if case .name(let n) = self { return n }; return nil }
    public var boolValue: Bool? { if case .bool(let b) = self { return b }; return nil }
    public var arrayValue: [PDFObject]? { if case .array(let a) = self { return a }; return nil }
    public var dictValue: PDFDict? {
        switch self { case .dict(let d): return d; case .stream(let d, _): return d; default: return nil }
    }
    public var refValue: PDFRef? { if case .ref(let r) = self { return r }; return nil }
    public var stringData: Data? { if case .string(let d, _) = self { return d }; return nil }

    /// A text string as Swift text: UTF-16 with a byte-order mark, UTF-8 with its mark, or PDFDocEncoding.
    public var textValue: String? {
        guard let d = stringData else { return nil }
        return PDFText.decode(d)
    }
    public static func text(_ s: String) -> PDFObject { .string(PDFText.encode(s), hex: false) }
    public static func rect(_ r: [Double]) -> PDFObject { .array(r.map { .real($0) }) }
}

/// Text strings (ISO 32000-2 §7.9.2.2).
public enum PDFText {
    /// PDFDocEncoding characters 0x18–0x1F and 0x80–0xAD that differ from Latin-1.
    static let docEncodingHigh: [UInt8: UInt16] = [
        0x18: 0x02D8, 0x19: 0x02C7, 0x1A: 0x02C6, 0x1B: 0x02D9, 0x1C: 0x02DD, 0x1D: 0x02DB, 0x1E: 0x02DA, 0x1F: 0x02DC,
        0x80: 0x2022, 0x81: 0x2020, 0x82: 0x2021, 0x83: 0x2026, 0x84: 0x2014, 0x85: 0x2013, 0x86: 0x0192, 0x87: 0x2044,
        0x88: 0x2039, 0x89: 0x203A, 0x8A: 0x2212, 0x8B: 0x2030, 0x8C: 0x201E, 0x8D: 0x201C, 0x8E: 0x201D, 0x8F: 0x2018,
        0x90: 0x2019, 0x91: 0x201A, 0x92: 0x2122, 0x93: 0xFB01, 0x94: 0xFB02, 0x95: 0x0141, 0x96: 0x0152, 0x97: 0x0160,
        0x98: 0x0178, 0x99: 0x017D, 0x9A: 0x0131, 0x9B: 0x0142, 0x9C: 0x0153, 0x9D: 0x0161, 0x9E: 0x017E, 0xA0: 0x20AC,
    ]
    public static func decode(_ d: Data) -> String {
        let b = [UInt8](d)
        if b.count >= 2, b[0] == 0xFE, b[1] == 0xFF {
            var u: [UInt16] = []
            var i = 2
            while i + 1 < b.count { u.append(UInt16(b[i]) << 8 | UInt16(b[i + 1])); i += 2 }
            return String(decoding: u, as: UTF16.self)
        }
        if b.count >= 3, b[0] == 0xEF, b[1] == 0xBB, b[2] == 0xBF { return String(decoding: b[3...], as: UTF8.self) }
        return String(String.UnicodeScalarView(b.compactMap { Unicode.Scalar(docEncodingHigh[$0] ?? UInt16($0)) }))
    }
    /// PDFDocEncoding when every character fits in plain ASCII, otherwise UTF-16BE with a byte-order mark.
    public static func encode(_ s: String) -> Data {
        if s.unicodeScalars.allSatisfy({ $0.value >= 0x20 && $0.value < 0x7F || $0 == "\n" || $0 == "\r" || $0 == "\t" }) {
            return Data(s.utf8)
        }
        var out = Data([0xFE, 0xFF])
        for u in s.utf16 { out.append(UInt8(u >> 8)); out.append(UInt8(u & 0xFF)) }
        return out
    }
}
