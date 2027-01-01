import Foundation

/// ASN.1 DER, the encoding of certificates and signatures (ITU-T X.690). Our own small writer and reader: enough for
/// X.509 certificates, CMS signed data, timestamps and revocation answers.
public enum DER {
    public static func tlv(_ tag: UInt8, _ content: Data) -> Data {
        var out = Data([tag])
        out.append(length(content.count))
        out.append(content)
        return out
    }
    static func length(_ n: Int) -> Data {
        if n < 0x80 { return Data([UInt8(n)]) }
        var bytes: [UInt8] = []
        var v = n
        while v > 0 { bytes.insert(UInt8(v & 0xff), at: 0); v >>= 8 }
        return Data([0x80 | UInt8(bytes.count)] + bytes)
    }
    public static func sequence(_ items: [Data]) -> Data { tlv(0x30, items.reduce(Data(), +)) }
    /// SET OF: DER sorts the encoded elements.
    public static func set(_ items: [Data]) -> Data {
        tlv(0x31, items.sorted { $0.lexicographicallyPrecedes($1) }.reduce(Data(), +))
    }
    public static func integer(_ v: Int) -> Data {
        var bytes: [UInt8] = []
        var x = v
        repeat { bytes.insert(UInt8(truncatingIfNeeded: x), at: 0); x >>= 8 } while x != 0 && x != -1
        if v >= 0, let f = bytes.first, f & 0x80 != 0 { bytes.insert(0, at: 0) }
        if v < 0, let f = bytes.first, f & 0x80 == 0 { bytes.insert(0xff, at: 0) }
        return tlv(0x02, Data(bytes))
    }
    /// A non-negative integer from big-endian bytes (serial numbers, RSA values).
    public static func unsignedInteger(_ bytes: Data) -> Data {
        var b = [UInt8](bytes.drop { $0 == 0 })
        if b.isEmpty { b = [0] }
        if b[0] & 0x80 != 0 { b.insert(0, at: 0) }
        return tlv(0x02, Data(b))
    }
    public static func boolean(_ v: Bool) -> Data { tlv(0x01, Data([v ? 0xff : 0])) }
    public static let null = Data([0x05, 0x00])
    public static func octetString(_ d: Data) -> Data { tlv(0x04, d) }
    public static func bitString(_ d: Data, unusedBits: UInt8 = 0) -> Data { tlv(0x03, Data([unusedBits]) + d) }
    public static func utf8(_ s: String) -> Data { tlv(0x0c, Data(s.utf8)) }
    public static func printable(_ s: String) -> Data { tlv(0x13, Data(s.utf8)) }
    public static func ia5(_ s: String) -> Data { tlv(0x16, Data(s.utf8)) }
    public static func oid(_ dotted: String) -> Data {
        let parts = dotted.split(separator: ".").compactMap { UInt64($0) }
        guard parts.count >= 2 else { return tlv(0x06, Data()) }
        var out: [UInt8] = [UInt8(parts[0] * 40 + parts[1])]
        for p in parts.dropFirst(2) {
            var chunk: [UInt8] = [UInt8(p & 0x7f)]
            var v = p >> 7
            while v > 0 { chunk.insert(UInt8(v & 0x7f) | 0x80, at: 0); v >>= 7 }
            out += chunk
        }
        return tlv(0x06, Data(out))
    }
    static let utcFormatter: DateFormatter = {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "yyMMddHHmmss'Z'"; return f
    }()
    static let generalizedFormatter: DateFormatter = {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "yyyyMMddHHmmss'Z'"; return f
    }()
    /// UTCTime up to 2049, GeneralizedTime after (RFC 5280 §4.1.2.5).
    public static func time(_ d: Date) -> Data {
        let year = Calendar(identifier: .gregorian).dateComponents(in: TimeZone(identifier: "UTC")!, from: d).year ?? 2000
        return year < 2050 ? tlv(0x17, Data(utcFormatter.string(from: d).utf8)) : tlv(0x18, Data(generalizedFormatter.string(from: d).utf8))
    }
    public static func generalizedTime(_ d: Date) -> Data { tlv(0x18, Data(generalizedFormatter.string(from: d).utf8)) }
    /// [n] EXPLICIT: the whole encoding inside a constructed context tag.
    public static func explicit(_ n: UInt8, _ inner: Data) -> Data { tlv(0xa0 | n, inner) }
    /// [n] IMPLICIT for a constructed type: the same content under a context tag.
    public static func implicitConstructed(_ n: UInt8, content: Data) -> Data { tlv(0xa0 | n, content) }
    public static func implicitPrimitive(_ n: UInt8, content: Data) -> Data { tlv(0x80 | n, content) }
    /// AlgorithmIdentifier; RSA algorithms carry NULL parameters, ECDSA and hashes in CMS usually none.
    public static func algorithm(_ oid: String, nullParams: Bool = false, params: Data? = nil) -> Data {
        sequence([DER.oid(oid)] + (params.map { [$0] } ?? (nullParams ? [null] : [])))
    }
}

/// One parsed DER element. `raw` is the whole encoding (tag, length and content), kept for hashing and re-use.
public struct DERNode {
    public let tag: UInt8
    public let content: Data
    public let raw: Data
    public var isConstructed: Bool { tag & 0x20 != 0 }
    public var contextNumber: UInt8? { tag & 0xc0 == 0x80 ? tag & 0x1f : nil }

    /// Parses one element from the start of `data`; nil when it is malformed or truncated.
    public static func parse(_ data: Data) -> DERNode? {
        parse(data, at: data.startIndex).map(\.0)
    }
    static func parse(_ data: Data, at i0: Data.Index) -> (DERNode, Data.Index)? {
        var i = i0
        guard i < data.endIndex else { return nil }
        let tag = data[i]; i += 1
        guard tag & 0x1f != 0x1f, i < data.endIndex else { return nil }   // high tag numbers aren't used here
        var len = Int(data[i]); i += 1
        if len & 0x80 != 0 {
            let n = len & 0x7f
            guard n > 0, n <= 4, i + n <= data.endIndex else { return nil }
            len = 0
            for _ in 0..<n { len = (len << 8) | Int(data[i]); i += 1 }
        }
        guard len >= 0, i + len <= data.endIndex else { return nil }
        let content = data.subdata(in: i..<(i + len))
        let raw = data.subdata(in: i0..<(i + len))
        return (DERNode(tag: tag, content: content, raw: raw), i + len)
    }
    /// The elements inside a constructed element (or inside an OCTET/BIT STRING that wraps DER).
    public var children: [DERNode] {
        var out: [DERNode] = []
        var i = content.startIndex
        while i < content.endIndex, let (n, next) = DERNode.parse(content, at: i) { out.append(n); i = next }
        return out
    }
    public subscript(_ k: Int) -> DERNode? { let c = children; return k < c.count ? c[k] : nil }
    /// The first child with context tag [n].
    public func context(_ n: UInt8) -> DERNode? { children.first { $0.contextNumber == n } }

    public var oid: String? {
        guard tag == 0x06, let first = content.first else { return nil }
        var parts = [UInt64(first) / 40, UInt64(first) % 40]
        var v: UInt64 = 0
        for b in content.dropFirst() {
            v = (v << 7) | UInt64(b & 0x7f)
            if b & 0x80 == 0 { parts.append(v); v = 0 }
        }
        return parts.map(String.init).joined(separator: ".")
    }
    public var int: Int? {
        guard tag == 0x02, !content.isEmpty, content.count <= 8 else { return nil }
        var v = Int(Int8(bitPattern: content.first!))
        for b in content.dropFirst() { v = (v << 8) | Int(b) }
        return v
    }
    /// The bytes of an INTEGER without a leading sign byte.
    public var unsignedBytes: Data { Data(content.drop { $0 == 0 }) }
    public var bool: Bool? { tag == 0x01 ? content.first.map { $0 != 0 } : nil }
    public var bitStringBytes: Data? { tag == 0x03 && !content.isEmpty ? Data(content.dropFirst()) : nil }
    public var string: String? {
        switch tag {
        case 0x0c, 0x13, 0x16, 0x14, 0x1a: return String(data: content, encoding: .utf8) ?? String(data: content, encoding: .isoLatin1)
        case 0x1e: return String(data: content, encoding: .utf16BigEndian)
        default: return nil
        }
    }
    public var date: Date? {
        guard let s = String(data: content, encoding: .ascii) else { return nil }
        if tag == 0x17 { return DER.utcFormatter.date(from: s) }
        if tag == 0x18 {
            // Fractions of a second may follow the seconds.
            let cleaned = s.replacingOccurrences(of: #"\.\d+"#, with: "", options: .regularExpression)
            return DER.generalizedFormatter.date(from: cleaned)
        }
        return nil
    }
}

/// Object identifiers used by certificates, CMS and timestamps.
public enum OID {
    public static let sha1 = "1.3.14.3.2.26", sha256 = "2.16.840.1.101.3.4.2.1", sha384 = "2.16.840.1.101.3.4.2.2", sha512 = "2.16.840.1.101.3.4.2.3"
    public static let rsaEncryption = "1.2.840.113549.1.1.1"
    public static let sha1WithRSA = "1.2.840.113549.1.1.5", sha256WithRSA = "1.2.840.113549.1.1.11", sha384WithRSA = "1.2.840.113549.1.1.12", sha512WithRSA = "1.2.840.113549.1.1.13"
    public static let ecPublicKey = "1.2.840.10045.2.1", ecdsaSHA256 = "1.2.840.10045.4.3.2", ecdsaSHA384 = "1.2.840.10045.4.3.3", ecdsaSHA512 = "1.2.840.10045.4.3.4"
    public static let p256 = "1.2.840.10045.3.1.7", p384 = "1.3.132.0.34"
    public static let data = "1.2.840.113549.1.7.1", signedData = "1.2.840.113549.1.7.2"
    public static let contentType = "1.2.840.113549.1.9.3", messageDigest = "1.2.840.113549.1.9.4", signingTime = "1.2.840.113549.1.9.5"
    public static let signingCertificateV2 = "1.2.840.113549.1.9.16.2.47", timeStampToken = "1.2.840.113549.1.9.16.2.14"
    public static let tstInfo = "1.2.840.113549.1.9.16.1.4"
    public static let adobeRevocationInfo = "1.2.840.113583.1.1.8"
    public static let commonName = "2.5.4.3", country = "2.5.4.6", locality = "2.5.4.7", state = "2.5.4.8"
    public static let organization = "2.5.4.10", organizationalUnit = "2.5.4.11", email = "1.2.840.113549.1.9.1"
    public static let basicConstraints = "2.5.29.19", keyUsage = "2.5.29.15", extKeyUsage = "2.5.29.37"
    public static let subjectKeyIdentifier = "2.5.29.14", authorityKeyIdentifier = "2.5.29.35", crlDistributionPoints = "2.5.29.31"
    public static let authorityInfoAccess = "1.3.6.1.5.5.7.1.1", ocsp = "1.3.6.1.5.5.7.48.1", caIssuers = "1.3.6.1.5.5.7.48.2"
    public static let ekuEmailProtection = "1.3.6.1.5.5.7.3.4", ekuTimeStamping = "1.3.6.1.5.5.7.3.8"
    public static let ekuDocumentSigning = "1.3.6.1.4.1.311.10.3.12", ekuAdobeAuthenticDocuments = "1.2.840.113583.1.1.5"
    public static let ocspBasic = "1.3.6.1.5.5.7.48.1.1", ocspNonce = "1.3.6.1.5.5.7.48.1.2"
}
