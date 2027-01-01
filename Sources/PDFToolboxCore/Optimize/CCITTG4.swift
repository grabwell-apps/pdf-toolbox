import Foundation

/// Our own CCITT Group 4 (ITU-T T.6) encoder for 1-bit pictures: lossless, read by every PDF reader. Used when
/// chosen, and in place of JBIG2 when that engine isn't built. Output suits /CCITTFaxDecode with /K -1 and the
/// default /BlackIs1 false, so ink (black) decodes to 0, as in a DeviceGray picture or a stencil mask.
enum CCITTG4 {

    static func encode(_ b: Bitonal) -> Data {
        var w = BitWriter()
        let width = b.width
        var ref = [Bool](repeating: false, count: width)   // the imaginary white line above the first
        var line = [Bool](repeating: false, count: width)
        for y in 0..<b.height {
            for x in 0..<width { line[x] = b.ink(x, y) }
            encodeLine(line, reference: ref, into: &w)
            swap(&ref, &line)
        }
        w.put("000000000001"); w.put("000000000001")   // end of facsimile block
        return w.finish()
    }

    /// The first position at or after `from` where the colour differs from the pixel before it (white before 0).
    @inline(__always)
    static func nextChange(_ row: [Bool], from: Int) -> Int {
        var p = max(0, from)
        let n = row.count
        while p < n {
            let before = p == 0 ? false : row[p - 1]
            if row[p] != before { return p }
            p += 1
        }
        return n
    }

    static func encodeLine(_ line: [Bool], reference ref: [Bool], into w: inout BitWriter) {
        let n = line.count
        var a0 = -1
        var colour = false   // white
        while a0 < n {
            let start = a0 + 1
            // a1: the next pixel of the other colour on this line.
            var a1 = start
            while a1 < n && line[a1] == colour { a1 += 1 }
            // b1: the next change on the reference line, to the right of a0, to the other colour; b2 the one after.
            var b1 = nextChange(ref, from: start)
            while b1 < n && ref[b1] == colour { b1 = nextChange(ref, from: b1 + 1) }
            let b2 = b1 < n ? nextChange(ref, from: b1 + 1) : n
            if b2 < a1 {
                w.put("0001")   // pass
                a0 = b2
                continue
            }
            let d = a1 - b1
            if abs(d) <= 3 {
                w.put(vertical[d + 3])
                a0 = a1
                colour.toggle()
                continue
            }
            var a2 = a1
            while a2 < n && line[a2] != colour { a2 += 1 }
            w.put("001")   // horizontal
            putRun(a1 - max(0, a0), black: colour, &w)
            putRun(a2 - a1, black: !colour, &w)
            a0 = a2
        }
    }

    static let vertical = ["0000010", "000010", "010", "1", "011", "000011", "0000011"]   // VL3…V0…VR3

    static func putRun(_ length: Int, black: Bool, _ w: inout BitWriter) {
        var len = length
        while len >= 2560 { w.put(extendedMakeUp[2560]!); len -= 2560 }
        if len >= 64 {
            let m = len / 64 * 64
            w.put(m >= 1792 ? extendedMakeUp[m]! : (black ? blackMakeUp : whiteMakeUp)[m / 64 - 1])
            len -= m
        }
        w.put((black ? blackTerminating : whiteTerminating)[len])
    }

    // T.4 code tables.
    static let whiteTerminating = [
        "00110101", "000111", "0111", "1000", "1011", "1100", "1110", "1111", "10011", "10100", "00111", "01000",
        "001000", "000011", "110100", "110101", "101010", "101011", "0100111", "0001100", "0001000", "0010111",
        "0000011", "0000100", "0101000", "0101011", "0010011", "0100100", "0011000", "00000010", "00000011",
        "00011010", "00011011", "00010010", "00010011", "00010100", "00010101", "00010110", "00010111", "00101000",
        "00101001", "00101010", "00101011", "00101100", "00101101", "00000100", "00000101", "00001010", "00001011",
        "01010010", "01010011", "01010100", "01010101", "00100100", "00100101", "01011000", "01011001", "01011010",
        "01011011", "01001010", "01001011", "00110010", "00110011", "00110100",
    ]
    static let blackTerminating = [
        "0000110111", "010", "11", "10", "011", "0011", "0010", "00011", "000101", "000100", "0000100", "0000101",
        "0000111", "00000100", "00000111", "000011000", "0000010111", "0000011000", "0000001000", "00001100111",
        "00001101000", "00001101100", "00000110111", "00000101000", "00000010111", "00000011000", "000011001010",
        "000011001011", "000011001100", "000011001101", "000001101000", "000001101001", "000001101010",
        "000001101011", "000011010010", "000011010011", "000011010100", "000011010101", "000011010110",
        "000011010111", "000001101100", "000001101101", "000011011010", "000011011011", "000001010100",
        "000001010101", "000001010110", "000001010111", "000001100100", "000001100101", "000001010010",
        "000001010011", "000000100100", "000000110111", "000000111000", "000000100111", "000000101000",
        "000001011000", "000001011001", "000000101011", "000000101100", "000001011010", "000001100110",
        "000001100111",
    ]
    static let whiteMakeUp = [   // 64, 128, … 1728
        "11011", "10010", "010111", "0110111", "00110110", "00110111", "01100100", "01100101", "01101000",
        "01100111", "011001100", "011001101", "011010010", "011010011", "011010100", "011010101", "011010110",
        "011010111", "011011000", "011011001", "011011010", "011011011", "010011000", "010011001", "010011010",
        "011000", "010011011",
    ]
    static let blackMakeUp = [
        "0000001111", "000011001000", "000011001001", "000001011011", "000000110011", "000000110100",
        "000000110101", "0000001101100", "0000001101101", "0000001001010", "0000001001011", "0000001001100",
        "0000001001101", "0000001110010", "0000001110011", "0000001110100", "0000001110101", "0000001110110",
        "0000001110111", "0000001010010", "0000001010011", "0000001010100", "0000001010101", "0000001011010",
        "0000001011011", "0000001100100", "0000001100101",
    ]
    static let extendedMakeUp: [Int: String] = [
        1792: "00000001000", 1856: "00000001100", 1920: "00000001101", 1984: "000000010010", 2048: "000000010011",
        2112: "000000010100", 2176: "000000010101", 2240: "000000010110", 2304: "000000010111", 2368: "000000011100",
        2432: "000000011101", 2496: "000000011110", 2560: "000000011111",
    ]

    struct BitWriter {
        var bytes: [UInt8] = []
        var acc: UInt8 = 0, used = 0
        mutating func put(_ code: String) {
            for c in code.utf8 {
                acc = acc << 1 | (c == 49 ? 1 : 0)
                used += 1
                if used == 8 { bytes.append(acc); acc = 0; used = 0 }
            }
        }
        mutating func finish() -> Data {
            if used > 0 { bytes.append(acc << UInt8(8 - used)); acc = 0; used = 0 }
            return Data(bytes)
        }
    }

    /// The decode parameters a /CCITTFaxDecode stream made by `encode` needs.
    static func params(width: Int, height: Int) -> PDFDict {
        var p = PDFDict()
        p["K"] = .int(-1); p["Columns"] = .int(width); p["Rows"] = .int(height)
        return p
    }
}
