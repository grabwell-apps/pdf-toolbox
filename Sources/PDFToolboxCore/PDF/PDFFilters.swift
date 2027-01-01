import Foundation
import Compression

/// Stream filters (ISO 32000-2 §7.4). Image-only filters (DCT, JPX, CCITT, JBIG2) are never decoded here: their
/// bytes are copied as they are.
public enum PDFFilters {
    public static let imageFilters: Set<String> = ["DCTDecode", "DCT", "JPXDecode", "CCITTFaxDecode", "CCF", "JBIG2Decode"]

    /// The filters of a stream with their parameters, in order.
    public static func chain(_ d: PDFDict) -> [(String, PDFDict?)] {
        var names: [String] = [], parms: [PDFDict?] = []
        switch d["Filter"] {
        case .name(let n)?: names = [n]
        case .array(let a)?: names = a.compactMap(\.nameValue)
        default: break
        }
        switch d["DecodeParms"] ?? d["DP"] {
        case .dict(let p)?: parms = [p]
        case .array(let a)?: parms = a.map(\.dictValue)
        default: break
        }
        return names.enumerated().map { ($0.element, $0.offset < parms.count ? parms[$0.offset] : nil) }
    }

    /// Decodes every non-image filter. Throws when a filter isn't known; stops at the first image filter and
    /// returns `stoppedAt` so callers know the rest is still encoded.
    public static func decode(_ data: Data, dict: PDFDict) throws -> (data: Data, remaining: [(String, PDFDict?)]) {
        var d = data
        let c = chain(dict)
        for (n, (name, parms)) in c.enumerated() {
            if imageFilters.contains(name) { return (d, Array(c[n...])) }
            switch name {
            case "FlateDecode", "Fl": d = try predictor(inflate(d), parms)
            case "LZWDecode", "LZW": d = try predictor(lzw(d, earlyChange: parms?.int("EarlyChange") ?? 1), parms)
            case "ASCIIHexDecode", "AHx": d = asciiHex(d)
            case "ASCII85Decode", "A85": d = try ascii85(d)
            case "RunLengthDecode", "RL": d = runLength(d)
            case "Crypt": break   // identity crypt filter; decryption happens before filters
            default: throw PDFError.unsupportedFilter(name)
            }
        }
        return (d, [])
    }

    // MARK: Flate

    public static func inflate(_ data: Data) throws -> Data {
        var bytes = [UInt8](data)
        // Skip the two-byte zlib header when present; Compression works on raw deflate data.
        if bytes.count >= 2, bytes[0] & 0x0F == 8, (Int(bytes[0]) << 8 | Int(bytes[1])) % 31 == 0 { bytes.removeFirst(2) }
        if bytes.isEmpty { return Data() }
        return try stream(bytes, op: COMPRESSION_STREAM_DECODE)
    }

    public static func deflate(_ data: Data) -> Data {
        let raw = (try? stream([UInt8](data), op: COMPRESSION_STREAM_ENCODE)) ?? Data()
        var out = Data([0x78, 0x9C])
        out.append(raw)
        var a: UInt32 = 1, b: UInt32 = 0
        for byte in data { a = (a + UInt32(byte)) % 65521; b = (b + a) % 65521 }
        let adler = b << 16 | a
        out.append(contentsOf: [UInt8(adler >> 24), UInt8(adler >> 16 & 0xFF), UInt8(adler >> 8 & 0xFF), UInt8(adler & 0xFF)])
        return out
    }

    static func stream(_ input: [UInt8], op: compression_stream_operation) throws -> Data {
        let bufSize = 64 * 1024
        let dst = UnsafeMutablePointer<UInt8>.allocate(capacity: bufSize)
        defer { dst.deallocate() }
        var s = compression_stream(dst_ptr: dst, dst_size: bufSize, src_ptr: UnsafePointer(dst), src_size: 0, state: nil)
        guard compression_stream_init(&s, op, COMPRESSION_ZLIB) == COMPRESSION_STATUS_OK else { throw PDFError.damaged("zlib init") }
        defer { compression_stream_destroy(&s) }
        var out = Data()
        try input.withUnsafeBufferPointer { src in
            s.src_ptr = src.baseAddress ?? UnsafePointer(dst)
            s.src_size = src.count
            while true {
                s.dst_ptr = dst; s.dst_size = bufSize
                let status = compression_stream_process(&s, Int32(COMPRESSION_STREAM_FINALIZE.rawValue))
                out.append(dst, count: bufSize - s.dst_size)
                switch status {
                case COMPRESSION_STATUS_OK: if s.src_size == 0 && s.dst_size == bufSize && op == COMPRESSION_STREAM_DECODE { return }; continue
                case COMPRESSION_STATUS_END: return
                default:
                    // Truncated or slightly broken data: keep what was decoded (readers do the same).
                    if op == COMPRESSION_STREAM_DECODE && !out.isEmpty { return }
                    throw PDFError.damaged("bad Flate data")
                }
            }
        }
        return out
    }

    // MARK: predictors

    static func predictor(_ data: Data, _ p: PDFDict?) throws -> Data {
        guard let p, let pred = p.int("Predictor"), pred > 1 else { return data }
        let colors = p.int("Colors") ?? 1, bpc = p.int("BitsPerComponent") ?? 8, cols = p.int("Columns") ?? 1
        let bpp = max(1, (colors * bpc + 7) / 8)
        let rowLen = (colors * bpc * cols + 7) / 8
        let src = [UInt8](data)
        if pred == 2 {   // TIFF predictor 2, 8-bit components only
            guard bpc == 8 else { return data }
            var out = src
            var r = 0
            while r + rowLen <= out.count {
                for x in stride(from: bpp, to: rowLen, by: 1) { out[r + x] = out[r + x] &+ out[r + x - bpp] }
                r += rowLen
            }
            return Data(out)
        }
        var out: [UInt8] = []
        out.reserveCapacity(src.count)
        var prev = [UInt8](repeating: 0, count: rowLen)
        var i = 0
        while i < src.count {
            let type = src[i]; i += 1
            var row = [UInt8](repeating: 0, count: rowLen)
            let n = min(rowLen, src.count - i)
            for x in 0..<n { row[x] = src[i + x] }
            i += rowLen
            for x in 0..<rowLen {
                let a: UInt8 = x >= bpp ? row[x - bpp] : 0
                let b = prev[x]
                let c: UInt8 = x >= bpp ? prev[x - bpp] : 0
                switch type {
                case 1: row[x] = row[x] &+ a
                case 2: row[x] = row[x] &+ b
                case 3: row[x] = row[x] &+ UInt8((Int(a) + Int(b)) / 2)
                case 4:
                    let pa = abs(Int(b) - Int(c)), pb = abs(Int(a) - Int(c)), pc = abs(Int(a) + Int(b) - 2 * Int(c))
                    row[x] = row[x] &+ (pa <= pb && pa <= pc ? a : (pb <= pc ? b : c))
                default: break
                }
            }
            out.append(contentsOf: row.prefix(n))
            prev = row
        }
        return Data(out)
    }

    // MARK: other filters

    static func asciiHex(_ data: Data) -> Data {
        var out = Data(), hi: UInt8? = nil
        for c in data {
            if c == 62 { break }
            guard let v = PDFLexer.hexValue(c) else { continue }
            if let h = hi { out.append(h << 4 | v); hi = nil } else { hi = v }
        }
        if let h = hi { out.append(h << 4) }
        return out
    }

    static func ascii85(_ data: Data) throws -> Data {
        var out = Data(), group: [UInt32] = []
        var bytes = [UInt8](data)
        if bytes.starts(with: [60, 126]) { bytes.removeFirst(2) }   // optional "<~"
        for c in bytes {
            if c == 126 { break }                                   // "~>"
            if PDFLexer.isWhite(c) { continue }
            if c == 122 && group.isEmpty { out.append(contentsOf: [0, 0, 0, 0]); continue }   // "z"
            guard c >= 33 && c <= 117 else { throw PDFError.damaged("bad ASCII85") }
            group.append(UInt32(c - 33))
            if group.count == 5 {
                let v = group.reduce(UInt32(0)) { $0 &* 85 &+ $1 }
                out.append(contentsOf: [UInt8(v >> 24), UInt8(v >> 16 & 0xFF), UInt8(v >> 8 & 0xFF), UInt8(v & 0xFF)])
                group = []
            }
        }
        if !group.isEmpty {
            let n = group.count
            while group.count < 5 { group.append(84) }
            let v = group.reduce(UInt32(0)) { $0 &* 85 &+ $1 }
            let all = [UInt8(v >> 24), UInt8(v >> 16 & 0xFF), UInt8(v >> 8 & 0xFF), UInt8(v & 0xFF)]
            out.append(contentsOf: all.prefix(n - 1))
        }
        return out
    }

    static func runLength(_ data: Data) -> Data {
        let b = [UInt8](data)
        var out = Data(), i = 0
        while i < b.count {
            let n = Int(b[i]); i += 1
            if n == 128 { break }
            if n < 128 {
                let end = min(b.count, i + n + 1)
                out.append(contentsOf: b[i..<end]); i = end
            } else if i < b.count {
                out.append(contentsOf: [UInt8](repeating: b[i], count: 257 - n)); i += 1
            }
        }
        return out
    }

    static func lzw(_ data: Data, earlyChange: Int) throws -> Data {
        let b = [UInt8](data)
        var table: [[UInt8]] = (0..<256).map { [UInt8($0)] } + [[], []]
        var codeLen = 9, bitPos = 0
        var out: [UInt8] = []
        var prev: [UInt8]? = nil
        func next() -> Int? {
            guard bitPos + codeLen <= b.count * 8 else { return nil }
            var v = 0
            for _ in 0..<codeLen {
                v = v << 1 | Int(b[bitPos >> 3] >> (7 - UInt8(bitPos & 7)) & 1)
                bitPos += 1
            }
            return v
        }
        while let code = next() {
            if code == 256 { table = (0..<256).map { [UInt8($0)] } + [[], []]; codeLen = 9; prev = nil; continue }
            if code == 257 { break }
            var entry: [UInt8]
            if code < table.count { entry = table[code] }
            else if code == table.count, let p = prev { entry = p + [p[0]] }
            else { throw PDFError.damaged("bad LZW code") }
            out.append(contentsOf: entry)
            if let p = prev { table.append(p + [entry[0]]) }
            prev = entry
            let limit = (1 << codeLen) - earlyChange
            if table.count >= limit && codeLen < 12 { codeLen += 1 }
        }
        return Data(out)
    }
}
