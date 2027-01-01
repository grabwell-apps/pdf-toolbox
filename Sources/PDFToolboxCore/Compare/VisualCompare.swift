import CoreGraphics
import Foundation

/// Comparing what pages look like (T-A13.8, T-A13.9, T-A13.32): both pages are drawn at the same size, the picture is
/// split into a grid, and a cell counts as changed when enough of its pixels differ by more than the tolerance.
public enum VisualCompare {
    public struct Settings: Codable, Equatable, Sendable {
        /// Pixels per point when drawing.
        public var scale = 1.0
        /// Grid cell size in pixels.
        public var cell = 8
        /// Grey levels two pixels may differ by and still count as the same (0–255).
        public var tolerance = 48
        /// Differing pixels a cell needs to count as changed.
        public var minPixels = 3
        public init() {}
        /// Presets (T-A13.33).
        public static let printed = Settings()
        public static var scanned: Settings { var s = Settings(); s.cell = 12; s.tolerance = 80; s.minPixels = 12; return s }
    }

    public struct PageResult: Sendable {
        public var old: Int
        public var new: Int
        /// Share of the page that changed, 0–1.
        public var changed: Double
        /// Changed areas in the new page's coordinates.
        public var rects: [CGRect]
    }

    public static func compare(old: CGPDFDocument, new: CGPDFDocument, pairs: [(old: Int, new: Int)], settings s: Settings = Settings()) -> [PageResult] {
        pairs.compactMap { p in
            guard let ga = PageRender.gray(old, page: p.old, scale: s.scale), let gb = PageRender.gray(new, page: p.new, scale: s.scale),
                  let page = new.page(at: p.new + 1) else { return nil }
            let box = page.getBoxRect(.cropBox)
            let (frac, cells) = differences(ga, gb, s)
            // Cells in pixel space → page space (row 0 is the top of the page).
            let k = Double(s.cell) / s.scale
            let rects = merge(cells).map { r in
                CGRect(x: box.minX + Double(r.minX) * k, y: box.maxY - Double(r.maxY) * k, width: Double(r.width) * k, height: Double(r.height) * k)
            }
            return PageResult(old: p.old, new: p.new, changed: frac, rects: rects)
        }
    }

    /// Adds what the pages look like to a comparison: one change per page pair that differs, with its areas
    /// (T-A13.8). Pairs come from the text comparison; pages without text are paired by order.
    public static func add(_ pages: [PageResult], to r: inout DocumentCompare.Result) {
        var id = (r.changes.map(\.id).max() ?? -1) + 1
        for p in pages where !p.rects.isEmpty {
            var c = DocumentCompare.Change(id: id, kind: .appearance, oldPage: p.old, newPage: p.new)
            c.oldRects = [p.old: p.rects]; c.newRects = [p.new: p.rects]
            c.detail = String(format: L("Page %d looks different (%.1f%% changed)"), p.new + 1, p.changed * 100)
            r.changes.append(c); id += 1
        }
        r.changes.sort { ($0.newPage ?? $0.oldPage ?? 0, -(($0.newRects.values.first?.first ?? $0.oldRects.values.first?.first)?.maxY ?? 0), $0.id)
            < ($1.newPage ?? $1.oldPage ?? 0, -(($1.newRects.values.first?.first ?? $1.oldRects.values.first?.first)?.maxY ?? 0), $1.id) }
    }

    typealias Gray = (pixels: [UInt8], width: Int, height: Int)

    /// Changed share and the changed cells (column, row).
    static func differences(_ a: Gray, _ b: Gray, _ s: Settings) -> (Double, Set<CellPoint>) {
        let w = max(a.width, b.width), h = max(a.height, b.height)
        var cells = Set<CellPoint>()
        var counts: [CellPoint: Int] = [:]
        for y in 0..<h {
            for x in 0..<w {
                let pa = x < a.width && y < a.height ? Int(a.pixels[y * a.width + x]) : 255
                let pb = x < b.width && y < b.height ? Int(b.pixels[y * b.width + x]) : 255
                if abs(pa - pb) > s.tolerance { counts[CellPoint(x: x / s.cell, y: y / s.cell), default: 0] += 1 }
            }
        }
        for (c, n) in counts where n >= s.minPixels { cells.insert(c) }
        let total = max(1, ((w + s.cell - 1) / s.cell) * ((h + s.cell - 1) / s.cell))
        return (Double(cells.count) / Double(total), cells)
    }

    struct CellPoint: Hashable { var x: Int; var y: Int }

    /// Touching cells become one box each.
    static func merge(_ cells: Set<CellPoint>) -> [CGRect] {
        var left = cells
        var out: [CGRect] = []
        while let start = left.first {
            left.remove(start)
            var stack = [start]
            var minX = start.x, maxX = start.x, minY = start.y, maxY = start.y
            while let c = stack.popLast() {
                for dy in -1...1 { for dx in -1...1 {
                    let n = CellPoint(x: c.x + dx, y: c.y + dy)
                    if left.remove(n) != nil { stack.append(n); minX = min(minX, n.x); maxX = max(maxX, n.x); minY = min(minY, n.y); maxY = max(maxY, n.y) }
                } }
            }
            out.append(CGRect(x: minX, y: minY, width: maxX - minX + 1, height: maxY - minY + 1))
        }
        return out.sorted { ($0.minY, $0.minX) < ($1.minY, $1.minX) }
    }

    /// Both pages in one picture (T-A13.9): what only the old page has in red, what only the new page has in blue,
    /// what both have in black.
    public static func overlay(old: CGPDFDocument, new: CGPDFDocument, oldPage: Int, newPage: Int, scale: Double = 1.5) -> CGImage? {
        guard let a = PageRender.gray(old, page: oldPage, scale: scale), let b = PageRender.gray(new, page: newPage, scale: scale) else { return nil }
        let w = max(a.width, b.width), h = max(a.height, b.height)
        var px = [UInt8](repeating: 255, count: w * h * 4)
        for y in 0..<h {
            for x in 0..<w {
                let va = x < a.width && y < a.height ? a.pixels[y * a.width + x] : 255
                let vb = x < b.width && y < b.height ? b.pixels[y * b.width + x] : 255
                let o = (y * w + x) * 4
                px[o] = vb; px[o + 1] = min(va, vb); px[o + 2] = va; px[o + 3] = 255
            }
        }
        guard let provider = CGDataProvider(data: Data(px) as CFData) else { return nil }
        return CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4, space: CGColorSpaceCreateDeviceRGB(),
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue), provider: provider, decode: nil,
                       shouldInterpolate: true, intent: .defaultIntent)
    }
}
