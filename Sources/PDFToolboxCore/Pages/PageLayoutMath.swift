import Foundation

/// Paper sizes in points (1/72 inch), portrait.
public struct PaperSize: Equatable, Hashable, Sendable, Identifiable, Codable {
    public var name: String
    public var width: Double
    public var height: Double
    public var id: String { name }
    public init(_ name: String, _ w: Double, _ h: Double) { self.name = name; width = w; height = h }

    static func mm(_ v: Double) -> Double { (v * 72 / 25.4 * 100).rounded() / 100 }
    public static let all: [PaperSize] = [
        PaperSize("A0", mm(841), mm(1189)), PaperSize("A1", mm(594), mm(841)), PaperSize("A2", mm(420), mm(594)),
        PaperSize("A3", mm(297), mm(420)), PaperSize("A4", mm(210), mm(297)), PaperSize("A5", mm(148), mm(210)),
        PaperSize("A6", mm(105), mm(148)), PaperSize("B4", mm(250), mm(353)), PaperSize("B5", mm(176), mm(250)),
        PaperSize("Letter", 612, 792), PaperSize("Legal", 612, 1008), PaperSize("Tabloid", 792, 1224),
        PaperSize("Executive", 522, 756),
    ]
    public static func named(_ n: String) -> PaperSize? { all.first { $0.name.caseInsensitiveCompare(n) == .orderedSame } }
    public static let a4 = named("A4")!, letter = named("Letter")!
    public var landscape: PaperSize { PaperSize(name, max(width, height), min(width, height)) }
    public var portrait: PaperSize { PaperSize(name, min(width, height), max(width, height)) }
}

public struct PDFRect: Equatable, Sendable {
    public var x: Double, y: Double, w: Double, h: Double
    public init(_ x: Double, _ y: Double, _ w: Double, _ h: Double) { self.x = x; self.y = y; self.w = w; self.h = h }
    public var box: [Double] { [x, y, x + w, y + h] }
    public init(box b: [Double]) { x = b[0]; y = b[1]; w = b[2] - b[0]; h = b[3] - b[1] }
}

public enum PageLayoutMath {
    /// The size a page shows at: its crop box turned by its rotation.
    public static func displayedSize(box: [Double], rotation: Int) -> (w: Double, h: Double) {
        let w = box[2] - box[0], h = box[3] - box[1]
        return rotation % 180 == 0 ? (w, h) : (h, w)
    }

    /// The matrix (a b c d e f) that draws a page's Form XObject (BBox = its crop box) turned by `rotation` into
    /// `target`: scaled to fit (keeping its proportions) and centred, or at `scale` when given.
    public static func placement(box: [Double], rotation: Int, into target: PDFRect, scale fixed: Double? = nil,
                                 fill: Bool = false) -> [Double] {
        let r = ((rotation % 360) + 360) % 360
        let x0 = box[0], y0 = box[1], w = box[2] - box[0], h = box[3] - box[1]
        let (dw, dh) = displayedSize(box: box, rotation: r)
        let s = fixed ?? (fill ? max(target.w / dw, target.h / dh) : min(target.w / dw, target.h / dh))
        let ox = target.x + (target.w - dw * s) / 2, oy = target.y + (target.h - dh * s) / 2
        switch r {
        case 90: return [0, -s, s, 0, ox - s * y0, oy + s * (w + x0)]
        case 180: return [-s, 0, 0, -s, ox + s * (w + x0), oy + s * (h + y0)]
        case 270: return [0, s, -s, 0, ox + s * (h + y0), oy - s * x0]
        default: return [s, 0, 0, s, ox - s * x0, oy - s * y0]
        }
    }

    public static func cm(_ m: [Double]) -> String { m.map { PDFSerializer.number($0) }.joined(separator: " ") + " cm" }

    /// Maps a rectangle in displayed coordinates (origin bottom-left of the page as shown) back into the page's own
    /// coordinates, for crop boxes of rotated pages.
    public static func unrotate(_ r: PDFRect, box: [Double], rotation: Int) -> [Double] {
        let x0 = box[0], y0 = box[1], w = box[2] - box[0], h = box[3] - box[1]
        func map(_ X: Double, _ Y: Double) -> (Double, Double) {
            switch ((rotation % 360) + 360) % 360 {
            case 90: return (x0 + w - Y, y0 + X)
            case 180: return (x0 + w - X, y0 + h - Y)
            case 270: return (x0 + Y, y0 + h - X)
            default: return (x0 + X, y0 + Y)
            }
        }
        let a = map(r.x, r.y), b = map(r.x + r.w, r.y + r.h)
        return [min(a.0, b.0), min(a.1, b.1), max(a.0, b.0), max(a.1, b.1)]
    }

    // MARK: pages per sheet (T-A2.69, T-A2.70)

    public enum Order: String, CaseIterable, Codable, Sendable { case rows, columns }

    /// The cell rectangles of one sheet, in reading order.
    public static func cells(sheet: PaperSize, rows: Int, cols: Int, margin: Double, gap: Double, order: Order, rightToLeft: Bool) -> [PDFRect] {
        let R = max(1, rows), C = max(1, cols)
        let cw = (sheet.width - 2 * margin - Double(C - 1) * gap) / Double(C)
        let ch = (sheet.height - 2 * margin - Double(R - 1) * gap) / Double(R)
        var out: [PDFRect] = []
        for k in 0..<(R * C) {
            let (row, col) = order == .rows ? (k / C, k % C) : (k % R, k / R)
            let c = rightToLeft ? C - 1 - col : col
            out.append(PDFRect(margin + Double(c) * (cw + gap), sheet.height - margin - Double(row + 1) * ch - Double(row) * gap, cw, ch))
        }
        return out
    }

    /// Rows × columns for a pages-per-sheet count, laid out to suit the sheet's orientation.
    public static func grid(for count: Int, landscape: Bool) -> (rows: Int, cols: Int) {
        let g: (Int, Int)
        switch count {
        case 2: g = (1, 2); case 3: g = (1, 3); case 4: g = (2, 2); case 6: g = (2, 3); case 8: g = (2, 4)
        case 9: g = (3, 3); case 12: g = (3, 4); case 16: g = (4, 4)
        default:
            let c = Int(Double(count).squareRoot().rounded(.up))
            g = ((count + c - 1) / c, c)
        }
        return landscape ? (min(g.0, g.1), max(g.0, g.1)) : (max(g.0, g.1), min(g.0, g.1))
    }

    // MARK: booklets (T-A2.71)

    /// The sheet sides of a booklet: each side has a left and a right page (-1 = blank). Long documents can be cut
    /// into signatures of `sheetsPerSignature` folded sheets (0 = one signature).
    public static func bookletSides(pageCount n: Int, sheetsPerSignature: Int = 0, rightToLeft: Bool = false) -> [(left: Int, right: Int)] {
        let chunk = sheetsPerSignature > 0 ? sheetsPerSignature * 4 : max(4, (n + 3) / 4 * 4)
        var sides: [(Int, Int)] = []
        var start = 0
        while start < n {
            let len = min(chunk, n - start)
            let order = PageOrder.booklet(len, rightToLeft: rightToLeft).map { $0 < 0 ? -1 : $0 + start }
            var i = 0
            while i + 1 < order.count { sides.append((order[i], order[i + 1])); i += 2 }
            start += chunk
        }
        return sides.map { (left: $0.0, right: $0.1) }
    }

    // MARK: posters and tiles (T-A2.35, T-A2.36)

    /// Tiles covering a page of displayed size w × h (after `scale`), each at most `tile` big, overlapping by
    /// `overlap`. Returns rectangles in the scaled page's displayed coordinates, row by row from the top.
    public static func posterTiles(w: Double, h: Double, scale: Double, tile: (w: Double, h: Double), overlap: Double) -> [PDFRect] {
        let W = w * scale, H = h * scale
        let stepX = max(1, tile.w - overlap), stepY = max(1, tile.h - overlap)
        let cols = max(1, Int(((W - overlap) / stepX).rounded(.up))), rows = max(1, Int(((H - overlap) / stepY).rounded(.up)))
        var out: [PDFRect] = []
        for r in 0..<rows {
            for c in 0..<cols {
                let x = Double(c) * stepX
                let top = H - Double(r) * stepY
                let y = max(0, top - tile.h)
                out.append(PDFRect(x, y, min(tile.w, W - x), top - y))
            }
        }
        return out
    }

    /// Cut lines at the given distances (from the left and from the bottom of the displayed page) into a grid of
    /// rectangles, row by row from the top.
    public static func tiles(w: Double, h: Double, verticalCuts: [Double], horizontalCuts: [Double]) -> [PDFRect] {
        let xs = [0] + verticalCuts.filter { $0 > 0 && $0 < w }.sorted() + [w]
        let ys = [0] + horizontalCuts.filter { $0 > 0 && $0 < h }.sorted() + [h]
        var out: [PDFRect] = []
        for r in stride(from: ys.count - 2, through: 0, by: -1) {
            for c in 0..<(xs.count - 1) { out.append(PDFRect(xs[c], ys[r], xs[c + 1] - xs[c], ys[r + 1] - ys[r])) }
        }
        return out
    }

    // MARK: margins and sizes (T-A2.65, T-A2.66)

    /// A box grown (positive) or shrunk (negative) by margins left, bottom, right, top.
    public static func grow(_ box: [Double], left: Double, bottom: Double, right: Double, top: Double) -> [Double] {
        [box[0] - left, box[1] - bottom, box[2] + right, box[3] + top]
    }
}
