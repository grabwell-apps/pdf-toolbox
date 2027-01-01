import CoreGraphics
import Foundation

/// Where pictures are drawn on a page, with a key that is the same for the same picture data (so two versions of a
/// document can tell a moved picture from a changed one).
public enum PageImages {
    public struct Placement: Equatable, Sendable {
        public var key: Int
        public var rect: CGRect
    }

    public static func placements(_ f: PDFFile, page i: Int) -> [Placement] {
        guard i >= 0, i < f.pageCount, let content = try? f.pageContent(i) else { return [] }
        var out: [Placement] = []
        var keys: [Int: Int] = [:]
        func key(_ r: PDFRef) -> Int {
            if let k = keys[r.num] { return k }
            var h = Hasher()
            if case .stream(let d, let raw) = f.object(r) {
                h.combine(raw)
                for k in ["Width", "Height", "BitsPerComponent"] { h.combine(d.int(k) ?? 0) }
            }
            let k = h.finalize(); keys[r.num] = k; return k
        }
        func walk(_ data: Data, resources: PDFDict?, ctm start: PDFContent.Matrix, depth: Int) {
            var ctm = start, stack: [PDFContent.Matrix] = []
            for op in PDFContent.tokenize(data) {
                switch op.name {
                case "q": stack.append(ctm)
                case "Q": ctm = stack.popLast() ?? ctm
                case "cm": if let m = PDFContent.matrix(op.operands) { ctm = PDFContent.concat(m, ctm) }
                case "BI":
                    var h = Hasher()
                    if op.operands.count > 1, case .string(let d, _) = op.operands[1] { h.combine(d) }
                    out.append(Placement(key: h.finalize(), rect: unitBox(ctm)))
                case "Do":
                    guard let n = op.operands.first?.nameValue, let x = f.dict(resources?["XObject"])?[n], let r = x.refValue,
                          case .stream(let d, _) = f.object(r) else { continue }
                    if d.name("Subtype") == "Image" { out.append(Placement(key: key(r), rect: unitBox(ctm))) }
                    else if d.name("Subtype") == "Form", depth < 8, let inner = try? f.streamData(ref: r) {
                        let m = (f.array(d["Matrix"]) ?? []).compactMap { f.resolve($0).numberValue }
                        walk(inner, resources: f.dict(d["Resources"]) ?? resources, ctm: m.count == 6 ? PDFContent.concat(m, ctm) : ctm, depth: depth + 1)
                    }
                default: break
                }
            }
        }
        func unitBox(_ m: PDFContent.Matrix) -> CGRect {
            let pts = [(0.0, 0.0), (1.0, 0.0), (0.0, 1.0), (1.0, 1.0)].map { CGPoint(x: m[0] * $0.0 + m[2] * $0.1 + m[4], y: m[1] * $0.0 + m[3] * $0.1 + m[5]) }
            let xs = pts.map(\.x), ys = pts.map(\.y)
            return CGRect(x: xs.min()!, y: ys.min()!, width: xs.max()! - xs.min()!, height: ys.max()! - ys.min()!)
        }
        walk(content, resources: f.dict(f.pages[i].dict["Resources"]), ctm: PDFContent.identity, depth: 0)
        return out.filter { $0.rect.width > 1 && $0.rect.height > 1 }
    }
}
