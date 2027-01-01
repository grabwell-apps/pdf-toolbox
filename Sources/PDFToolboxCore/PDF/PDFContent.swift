import Foundation

/// Reads page content streams (ISO 32000-2 §7.8.2) as a list of operators with their operands. Inline images
/// (BI … ID … EI) come back as one "BI" operator whose operands are the image dictionary and its data.
public enum PDFContent {
    public struct Op: Equatable, Sendable {
        public var name: String
        public var operands: [PDFObject]
        public init(_ name: String, _ operands: [PDFObject]) { self.name = name; self.operands = operands }
    }

    public static func tokenize(_ data: Data) -> [Op] {
        var lx = PDFLexer([UInt8](data))
        var ops: [Op] = []
        var stack: [PDFObject] = []
        while true {
            lx.skipWhite()
            if lx.atEnd { break }
            let c = lx.b[lx.i]
            if PDFLexer.isRegular(c) && !(c >= 48 && c <= 57) && c != 45 && c != 43 && c != 46 {
                let w = lx.word()
                switch w {
                case "true": stack.append(.bool(true)); continue
                case "false": stack.append(.bool(false)); continue
                case "null": stack.append(.null); continue
                case "BI":
                    ops.append(inlineImage(&lx))
                    stack = []
                    continue
                default:
                    ops.append(Op(w, stack))
                    stack = []
                    continue
                }
            }
            if c == 41 || c == 62 || c == 93 || c == 125 || c == 123 { lx.i += 1; continue }   // stray closers, braces
            let at = lx.i
            if let o = try? lx.parseObject(), lx.i > at {
                // "n g R" can't appear in content; the lexer only folds it when followed by R, so this is safe.
                stack.append(o)
            } else {
                lx.i = at + 1
            }
        }
        return ops
    }

    /// Reads "key value … ID <data> EI" after BI.
    static func inlineImage(_ lx: inout PDFLexer) -> Op {
        var d = PDFDict()
        while true {
            lx.skipWhite()
            if lx.atEnd { return Op("BI", [.dict(d), .string(Data(), hex: false)]) }
            if lx.b[lx.i] == 47 {
                let k = lx.parseName()
                let at = lx.i
                if let v = try? lx.parseObject() { d[k] = v } else { lx.i = at + 1 }
                continue
            }
            let w = lx.word()
            if w == "ID" || w.isEmpty { break }
        }
        // One white-space byte follows ID; the data runs to an EI that stands alone.
        if lx.i < lx.b.count, PDFLexer.isWhite(lx.b[lx.i]) { lx.i += 1 }
        let start = lx.i
        var j = start
        let b = lx.b
        var end = b.count
        while j + 1 < b.count {
            if b[j] == 69, b[j + 1] == 73, j > start, PDFLexer.isWhite(b[j - 1]), j + 2 >= b.count || PDFLexer.isWhite(b[j + 2]) || PDFLexer.isDelim(b[j + 2]) {
                end = j - 1
                break
            }
            j += 1
        }
        let bytes = Data(b[start..<max(start, min(end, b.count))])
        lx.i = min(b.count, end == b.count ? b.count : j + 2)
        return Op("BI", [.dict(d), .string(bytes, hex: false)])
    }

    /// Writes operators back as content.
    public static func serialize(_ ops: [Op]) -> Data {
        var out = Data()
        for op in ops {
            if op.name == "BI", op.operands.count == 2, let d = op.operands[0].dictValue {
                out.append(Data("BI".utf8))
                for (k, v) in d.pairs { out.append(Data(" /\(k) ".utf8)); PDFSerializer.write(v, into: &out) }
                out.append(Data(" ID ".utf8))
                out.append(op.operands[1].stringData ?? Data())
                out.append(Data("\nEI\n".utf8))
                continue
            }
            for o in op.operands { PDFSerializer.write(o, into: &out); out.append(32) }
            out.append(Data(op.name.utf8))
            out.append(10)
        }
        return out
    }

    /// Removes text drawn invisibly (render mode 3, as OCR layers are) and returns the content, or nil when
    /// there was none. Text objects that mix visible and invisible text keep their visible parts.
    public static func removingInvisibleText(_ data: Data) -> Data? {
        let ops = tokenize(data)
        var out: [Op] = []
        var removed = false
        var mode = 0, savedModes: [Int] = []
        var inText = false
        var block: [Op] = []
        let shows: Set<String> = ["Tj", "TJ", "'", "\""]
        for op in ops {
            switch op.name {
            case "q": savedModes.append(mode)
            case "Q": mode = savedModes.popLast() ?? mode
            case "Tr": mode = op.operands.first?.intValue ?? mode
            default: break
            }
            if op.name == "BT" { inText = true; block = [op]; continue }
            if inText {
                if op.name == "ET" {
                    block.append(op)
                    out += block
                    inText = false
                    continue
                }
                if shows.contains(op.name), mode == 3 {
                    removed = true
                    // ' and " also move to the next line: keep that for any text that follows.
                    if op.name == "'" { block.append(Op("T*", [])) }
                    if op.name == "\"", op.operands.count == 3 { block += [Op("Tw", [op.operands[0]]), Op("Tc", [op.operands[1]]), Op("T*", [])] }
                    continue
                }
                block.append(op)
                continue
            }
            out.append(op)
        }
        if inText { out += block }
        return removed ? serialize(out) : nil
    }

    /// A 2-D affine matrix [a b c d e f].
    public typealias Matrix = [Double]
    public static let identity: Matrix = [1, 0, 0, 1, 0, 0]
    /// `m` then `n` (m × n in the standard's row-vector convention).
    public static func concat(_ m: Matrix, _ n: Matrix) -> Matrix {
        [m[0] * n[0] + m[1] * n[2], m[0] * n[1] + m[1] * n[3],
         m[2] * n[0] + m[3] * n[2], m[2] * n[1] + m[3] * n[3],
         m[4] * n[0] + m[5] * n[2] + n[4], m[4] * n[1] + m[5] * n[3] + n[5]]
    }
    static func matrix(_ ops: [PDFObject]) -> Matrix? {
        let v = ops.compactMap(\.numberValue)
        return v.count == 6 ? v : nil
    }
}
