import Foundation

/// Serialises objects into PDF syntax and writes a complete file with a cross-reference table.
public enum PDFSerializer {
    static let nameSafe: Set<UInt8> = Set((0x21...0x7E).map(UInt8.init)).subtracting(Array("()<>[]{}/%#".utf8))

    public static func write(_ o: PDFObject, into out: inout Data) {
        switch o {
        case .null: out.append(contentsOf: Array("null".utf8))
        case .bool(let b): out.append(contentsOf: Array((b ? "true" : "false").utf8))
        case .int(let i): out.append(contentsOf: Array(String(i).utf8))
        case .real(let r): out.append(contentsOf: Array(number(r).utf8))
        case .string(let d, let hex): writeString(d, hex: hex, into: &out)
        case .name(let n): writeName(n, into: &out)
        case .array(let a):
            out.append(91)
            for (k, v) in a.enumerated() { if k > 0 { out.append(32) }; write(v, into: &out) }
            out.append(93)
        case .dict(let d): writeDict(d, into: &out)
        case .stream(let d, let data):
            var dd = d
            dd["Length"] = .int(data.count)
            writeDict(dd, into: &out)
            out.append(contentsOf: Array("\nstream\n".utf8))
            out.append(data)
            out.append(contentsOf: Array("\nendstream".utf8))
        case .ref(let r): out.append(contentsOf: Array("\(r.num) \(r.gen) R".utf8))
        }
    }

    public static func data(_ o: PDFObject) -> Data { var d = Data(); write(o, into: &d); return d }

    static func writeDict(_ d: PDFDict, into out: inout Data) {
        out.append(contentsOf: [60, 60])
        for (k, v) in d.pairs {
            writeName(k, into: &out)
            out.append(32)
            write(v, into: &out)
            out.append(32)
        }
        out.append(contentsOf: [62, 62])
    }

    static func writeName(_ n: String, into out: inout Data) {
        out.append(47)
        for b in n.utf8 {
            if nameSafe.contains(b) { out.append(b) }
            else { out.append(contentsOf: Array(String(format: "#%02X", b).utf8)) }
        }
    }

    static func writeString(_ d: Data, hex: Bool, into out: inout Data) {
        let binary = d.contains { $0 < 0x20 && $0 != 10 && $0 != 13 && $0 != 9 || $0 > 0x7E }
        if hex || binary {
            out.append(60)
            for b in d { out.append(contentsOf: Array(String(format: "%02X", b).utf8)) }
            out.append(62)
            return
        }
        out.append(40)
        for b in d {
            switch b {
            case 40, 41, 92: out.append(92); out.append(b)
            case 10: out.append(contentsOf: [92, 110])
            case 13: out.append(contentsOf: [92, 114])
            case 9: out.append(contentsOf: [92, 116])
            default: out.append(b)
            }
        }
        out.append(41)
    }

    /// A number without exponent, with at most 6 decimals and no trailing zeros.
    public static func number(_ r: Double) -> String {
        if !r.isFinite { return "0" }
        if r == r.rounded(), abs(r) < 1e15 { return String(Int(r)) }
        // Small numbers keep more decimals, so scale factors (real units per point) survive saving.
        var s = String(format: abs(r) < 0.1 ? "%.10f" : "%.6f", r)
        while s.hasSuffix("0") { s.removeLast() }
        if s.hasSuffix(".") { s.removeLast() }
        if s == "-0" { s = "0" }
        return s
    }

    /// A whole file: objects numbered 1…n (index 0 is object 1), a classic cross-reference table and the trailer.
    public static func file(objects: [PDFObject], trailer: PDFDict, version: String) -> Data {
        var out = Data("%PDF-\(version)\n%".utf8)
        out.append(contentsOf: [0xE2, 0xE3, 0xCF, 0xD3, 10])
        var offsets: [Int] = []
        for (k, o) in objects.enumerated() {
            offsets.append(out.count)
            out.append(contentsOf: Array("\(k + 1) 0 obj\n".utf8))
            write(o, into: &out)
            out.append(contentsOf: Array("\nendobj\n".utf8))
        }
        let xref = out.count
        out.append(contentsOf: Array("xref\n0 \(objects.count + 1)\n0000000000 65535 f\r\n".utf8))
        for o in offsets { out.append(contentsOf: Array(String(format: "%010d 00000 n\r\n", o).utf8)) }
        var t = trailer
        t["Size"] = .int(objects.count + 1)
        out.append(contentsOf: Array("trailer\n".utf8))
        writeDict(t, into: &out)
        out.append(contentsOf: Array("\nstartxref\n\(xref)\n%%EOF\n".utf8))
        return out
    }

    /// A whole file with its small objects packed into compressed object streams and a compressed cross-reference
    /// stream (PDF 1.5). Streams, and objects that must stay outside (the encryption dictionary), are written as
    /// usual. Not for encrypted output: there each object's strings are encrypted on their own.
    public static func packedFile(objects: [PDFObject], trailer: PDFDict, version: String, perStream: Int = 100) -> Data {
        let v = version < "1.5" ? "1.5" : version
        var out = Data("%PDF-\(v)\n%".utf8)
        out.append(contentsOf: [0xE2, 0xE3, 0xCF, 0xD3, 10])
        // Entries: (type, field2, field3) per object number 1…n, then the object streams and the xref stream.
        var entries = [(Int, Int, Int)](repeating: (0, 0, 0), count: objects.count + 1)
        entries[0] = (0, 0, 65535)
        var packable: [Int] = []
        for (k, o) in objects.enumerated() {
            if case .stream = o { continue }
            if case .null = o { continue }
            packable.append(k + 1)
        }
        // Loose objects first (streams and nulls).
        let packSet = Set(packable)
        for (k, o) in objects.enumerated() {
            let num = k + 1
            if packSet.contains(num) { continue }
            entries[num] = (1, out.count, 0)
            out.append(contentsOf: Array("\(num) 0 obj\n".utf8))
            write(o, into: &out)
            out.append(contentsOf: Array("\nendobj\n".utf8))
        }
        var nextNum = objects.count + 1
        var start = 0
        while start < packable.count {
            let chunk = Array(packable[start..<min(start + perStream, packable.count)])
            start += perStream
            var head = Data(), body = Data()
            for (i, num) in chunk.enumerated() {
                head.append(contentsOf: Array("\(num) \(body.count) ".utf8))
                write(objects[num - 1], into: &body)
                body.append(10)
                entries[num] = (2, nextNum, i)
            }
            var d = PDFDict()
            d["Type"] = .name("ObjStm"); d["N"] = .int(chunk.count); d["First"] = .int(head.count); d["Filter"] = .name("FlateDecode")
            let packed = PDFFilters.deflate(head + body)
            entries.append((1, out.count, 0))
            out.append(contentsOf: Array("\(nextNum) 0 obj\n".utf8))
            write(.stream(d, packed), into: &out)
            out.append(contentsOf: Array("\nendobj\n".utf8))
            nextNum += 1
        }
        // The cross-reference stream describes itself too.
        let xrefNum = nextNum
        let xrefOffset = out.count
        entries.append((1, xrefOffset, 0))
        let maxOffset = entries.map(\.1).max() ?? 0
        var w2 = 1
        while (1 << (8 * w2)) <= maxOffset { w2 += 1 }
        var rows = Data()
        for (t, a, b) in entries {
            rows.append(UInt8(t))
            for i in stride(from: w2 - 1, through: 0, by: -1) { rows.append(UInt8((a >> (8 * i)) & 0xFF)) }
            rows.append(UInt8((b >> 8) & 0xFF)); rows.append(UInt8(b & 0xFF))
        }
        var t = trailer
        t["Type"] = .name("XRef"); t["Size"] = .int(entries.count); t["W"] = .array([.int(1), .int(w2), .int(2)])
        t["Filter"] = .name("FlateDecode")
        out.append(contentsOf: Array("\(xrefNum) 0 obj\n".utf8))
        write(.stream(t, PDFFilters.deflate(rows)), into: &out)
        out.append(contentsOf: Array("\nendobj\nstartxref\n\(xrefOffset)\n%%EOF\n".utf8))
        return out
    }
}
