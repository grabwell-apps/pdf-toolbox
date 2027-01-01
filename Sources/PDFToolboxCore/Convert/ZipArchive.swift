import Foundation

/// Zip archives (PKWARE APPNOTE): writing with deflate or stored entries, and reading stored or deflated entries.
/// Used for Office files (.docx, .xlsx, .pptx), e-books (.epub), XPS and ZIP files of documents.
public enum ZipArchive {
    public struct Entry: Equatable {
        public var name: String
        public var data: Data
        /// Stored entries are kept as they are (EPUB's "mimetype" must be stored and first).
        public var store: Bool
        public init(_ name: String, _ data: Data, store: Bool = false) { self.name = name; self.data = data; self.store = store }
        public init(_ name: String, _ text: String, store: Bool = false) { self.init(name, Data(text.utf8), store: store) }
    }

    public enum ReadError: Error, CustomStringConvertible {
        case notAZip, encrypted(String), unsupported(String), damaged(String)
        public var description: String {
            switch self {
            case .notAZip: return L("This isn’t a zip file.")
            case .encrypted(let n): return String(format: L("“%@” in the zip file is protected with a password."), n)
            case .unsupported(let n): return String(format: L("“%@” in the zip file is packed in a way this app can’t read."), n)
            case .damaged(let n): return String(format: L("“%@” in the zip file is damaged."), n)
            }
        }
    }

    // MARK: writing

    public static func archive(_ entries: [Entry], date: Date = Date()) -> Data {
        var out = Data(), central = Data()
        let (dosTime, dosDate) = dos(date)
        for e in entries {
            let name = Data(e.name.utf8), crc = StoredZip.crc32(e.data), offset = UInt32(out.count)
            var body = e.data, method = 0
            if !e.store, e.data.count > 64, let packed = deflate(e.data), packed.count < e.data.count { body = packed; method = 8 }
            out.le32(0x04034B50); out.le16(20); out.le16(0x0800); out.le16(method); out.le16(dosTime); out.le16(dosDate)
            out.le32(crc); out.le32(UInt32(body.count)); out.le32(UInt32(e.data.count)); out.le16(name.count); out.le16(0)
            out.append(name); out.append(body)
            central.le32(0x02014B50); central.le16(20); central.le16(20); central.le16(0x0800); central.le16(method)
            central.le16(dosTime); central.le16(dosDate)
            central.le32(crc); central.le32(UInt32(body.count)); central.le32(UInt32(e.data.count)); central.le16(name.count)
            central.le16(0); central.le16(0); central.le16(0); central.le16(0); central.le32(0); central.le32(offset)
            central.append(name)
        }
        let start = UInt32(out.count)
        out.append(central)
        out.le32(0x06054B50); out.le16(0); out.le16(0); out.le16(entries.count); out.le16(entries.count)
        out.le32(UInt32(central.count)); out.le32(start); out.le16(0)
        return out
    }

    /// Raw deflate (RFC 1951), as zip entries hold it.
    static func deflate(_ d: Data) -> Data? { try? (d as NSData).compressed(using: .zlib) as Data }
    static func inflate(_ d: Data) -> Data? { try? (d as NSData).decompressed(using: .zlib) as Data }

    static func dos(_ date: Date) -> (time: Int, date: Int) {
        let c = Calendar(identifier: .gregorian).dateComponents(in: TimeZone.current, from: date)
        let y = max(1980, c.year ?? 1980)
        return (((c.hour ?? 0) << 11) | ((c.minute ?? 0) << 5) | ((c.second ?? 0) / 2), ((y - 1980) << 9) | ((c.month ?? 1) << 5) | (c.day ?? 1))
    }

    // MARK: reading

    /// The entries' names in archive order (folders left out).
    public static func names(_ zip: Data) throws -> [String] { try directory(zip).map(\.name).filter { !$0.hasSuffix("/") } }

    /// Every file entry with its contents.
    public static func read(_ zip: Data) throws -> [Entry] {
        try directory(zip).filter { !$0.name.hasSuffix("/") }.map { Entry($0.name, try contents($0, zip)) }
    }

    /// One entry's contents, or nil when the archive has no such entry.
    public static func read(_ name: String, from zip: Data) throws -> Data? {
        guard let d = try directory(zip).first(where: { $0.name == name }) else { return nil }
        return try contents(d, zip)
    }

    struct DirEntry { var name: String; var method: Int; var flags: Int; var crc: UInt32; var packed: Int; var size: Int; var offset: Int }

    static func directory(_ z: Data) throws -> [DirEntry] {
        let b = [UInt8](z)
        guard b.count >= 22 else { throw ReadError.notAZip }
        // The end record is in the last 64 KB + 22 bytes (after an optional comment).
        var end = -1
        var i = b.count - 22
        while i >= max(0, b.count - 65_557) {
            if b.u32(i) == 0x06054B50 { end = i; break }
            i -= 1
        }
        guard end >= 0 else { throw ReadError.notAZip }
        let count = b.u16(end + 10), dirStart = Int(b.u32(end + 16))
        var out: [DirEntry] = []
        var p = dirStart
        for _ in 0..<count {
            guard p + 46 <= b.count, b.u32(p) == 0x02014B50 else { throw ReadError.damaged("") }
            let flags = b.u16(p + 8), method = b.u16(p + 10), crc = b.u32(p + 16)
            let packed = Int(b.u32(p + 20)), size = Int(b.u32(p + 24))
            let n = b.u16(p + 28), x = b.u16(p + 30), c = b.u16(p + 32)
            let offset = Int(b.u32(p + 42))
            guard p + 46 + n <= b.count else { throw ReadError.damaged("") }
            let raw = Data(b[(p + 46)..<(p + 46 + n)])
            let name = (flags & 0x0800) != 0 ? String(decoding: raw, as: UTF8.self) : String(data: raw, encoding: .isoLatin1) ?? String(decoding: raw, as: UTF8.self)
            out.append(DirEntry(name: name, method: method, flags: flags, crc: crc, packed: packed, size: size, offset: offset))
            p += 46 + n + x + c
        }
        return out
    }

    static func contents(_ e: DirEntry, _ z: Data) throws -> Data {
        if e.flags & 1 != 0 { throw ReadError.encrypted(e.name) }
        let b = z.startIndex
        guard e.offset + 30 <= z.count, z.u32at(b + e.offset) == 0x04034B50 else { throw ReadError.damaged(e.name) }
        let n = Int(z.u16at(b + e.offset + 26)), x = Int(z.u16at(b + e.offset + 28))
        let start = b + e.offset + 30 + n + x
        guard start + e.packed <= z.endIndex else { throw ReadError.damaged(e.name) }
        let body = z.subdata(in: start..<(start + e.packed))
        let data: Data
        switch e.method {
        case 0: data = body
        case 8:
            if body.isEmpty { data = Data() } else {
                guard let d = inflate(body) else { throw ReadError.damaged(e.name) }
                data = d
            }
        default: throw ReadError.unsupported(e.name)
        }
        guard data.count == e.size, StoredZip.crc32(data) == e.crc else { throw ReadError.damaged(e.name) }
        return data
    }
}

extension Data {
    mutating func le16(_ v: Int) { append(UInt8(v & 0xFF)); append(UInt8((v >> 8) & 0xFF)) }
    mutating func le32(_ v: UInt32) { for s in [0, 8, 16, 24] { append(UInt8((v >> UInt32(s)) & 0xFF)) } }
    func u16at(_ i: Index) -> UInt16 { UInt16(self[i]) | UInt16(self[i + 1]) << 8 }
    func u32at(_ i: Index) -> UInt32 { UInt32(self[i]) | UInt32(self[i + 1]) << 8 | UInt32(self[i + 2]) << 16 | UInt32(self[i + 3]) << 24 }
}

private extension Array where Element == UInt8 {
    func u16(_ i: Int) -> Int { Int(self[i]) | Int(self[i + 1]) << 8 }
    func u32(_ i: Int) -> UInt32 { UInt32(self[i]) | UInt32(self[i + 1]) << 8 | UInt32(self[i + 2]) << 16 | UInt32(self[i + 3]) << 24 }
}
