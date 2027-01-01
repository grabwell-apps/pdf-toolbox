import Foundation
import CoreGraphics

/// Convex-polygon geometry for redaction: overlap tests and cutting paths so only what lies outside a mark is kept.
/// Marks are convex quadrilaterals (rectangles, or four-corner shapes from text quads).
enum RedactGeometry {
    typealias Poly = [CGPoint]

    static func apply(_ m: PDFContent.Matrix, _ p: CGPoint) -> CGPoint {
        CGPoint(x: m[0] * p.x + m[2] * p.y + m[4], y: m[1] * p.x + m[3] * p.y + m[5])
    }
    static func invert(_ m: PDFContent.Matrix) -> PDFContent.Matrix? {
        let det = m[0] * m[3] - m[1] * m[2]
        guard abs(det) > 1e-12 else { return nil }
        let a = m[3] / det, b = -m[1] / det, c = -m[2] / det, d = m[0] / det
        return [a, b, c, d, -(m[4] * a + m[5] * c), -(m[4] * b + m[5] * d)]
    }

    /// Counter-clockwise order, so "inside" is to the left of every edge.
    static func ccw(_ p: Poly) -> Poly {
        var area = 0.0
        for i in p.indices { let a = p[i], b = p[(i + 1) % p.count]; area += a.x * b.y - b.x * a.y }
        return area < 0 ? p.reversed() : p
    }
    static func bounds(_ p: Poly) -> CGRect {
        guard let f = p.first else { return .null }
        var r = CGRect(origin: f, size: .zero)
        for q in p.dropFirst() { r = r.union(CGRect(origin: q, size: .zero)) }
        return r
    }
    static func rect(_ r: CGRect) -> Poly {
        [CGPoint(x: r.minX, y: r.minY), CGPoint(x: r.maxX, y: r.minY), CGPoint(x: r.maxX, y: r.maxY), CGPoint(x: r.minX, y: r.maxY)]
    }

    /// Whether two convex polygons overlap by more than `tolerance` (separating axis test); touching doesn't count.
    static func overlaps(_ a: Poly, _ b: Poly, tolerance: Double = 0.01) -> Bool {
        guard a.count >= 2, b.count >= 2 else { return false }
        for poly in [a, b] {
            for i in poly.indices {
                let p = poly[i], q = poly[(i + 1) % poly.count]
                let nx = -(q.y - p.y), ny = q.x - p.x
                let len = (nx * nx + ny * ny).squareRoot()
                guard len > 1e-12 else { continue }
                func range(_ s: Poly) -> (Double, Double) {
                    var lo = Double.infinity, hi = -Double.infinity
                    for v in s { let d = (v.x * nx + v.y * ny) / len; lo = min(lo, d); hi = max(hi, d) }
                    return (lo, hi)
                }
                let (a0, a1) = range(a), (b0, b1) = range(b)
                if a1 <= b0 + tolerance || b1 <= a0 + tolerance { return false }
            }
        }
        return true
    }

    /// Whether `p` lies inside the convex polygon (counter-clockwise), at least `margin` from its edges when positive.
    static func inside(_ p: CGPoint, _ poly: Poly, margin: Double = 0) -> Bool {
        for i in poly.indices {
            let a = poly[i], b = poly[(i + 1) % poly.count]
            let ex = b.x - a.x, ey = b.y - a.y
            let len = (ex * ex + ey * ey).squareRoot()
            guard len > 1e-12 else { continue }
            if (ex * (p.y - a.y) - ey * (p.x - a.x)) / len < margin { return false }
        }
        return true
    }

    /// A half-plane: points with a·x + b·y + c ≥ 0 are kept.
    struct HalfPlane { var a: Double, b: Double, c: Double
        func value(_ p: CGPoint) -> Double { a * p.x + b * p.y + c }
    }

    /// The outside of a convex polygon as disjoint convex regions: region i is outside edge i and inside edges 0..<i.
    static func outsideRegions(_ poly: Poly) -> [[HalfPlane]] {
        let p = ccw(poly)
        var inner: [HalfPlane] = []
        var regions: [[HalfPlane]] = []
        for i in p.indices {
            let a = p[i], b = p[(i + 1) % p.count]
            // Inside (left of a→b): (b-a) × (x-a) ≥ 0.
            let ex = b.x - a.x, ey = b.y - a.y
            guard ex * ex + ey * ey > 1e-18 else { continue }
            let insideH = HalfPlane(a: -ey, b: ex, c: ey * a.x - ex * a.y)
            let outsideH = HalfPlane(a: ey, b: -ex, c: -(ey * a.x - ex * a.y))
            regions.append(inner + [outsideH])
            inner.append(insideH)
        }
        return regions
    }

    /// Sutherland–Hodgman: the part of a closed polygon on the kept side of a half-plane.
    static func clip(_ poly: Poly, _ h: HalfPlane) -> Poly {
        guard !poly.isEmpty else { return [] }
        var out: Poly = []
        for i in poly.indices {
            let cur = poly[i], nxt = poly[(i + 1) % poly.count]
            let vc = h.value(cur), vn = h.value(nxt)
            if vc >= 0 { out.append(cur) }
            if (vc >= 0) != (vn >= 0) {
                let t = vc / (vc - vn)
                out.append(CGPoint(x: cur.x + (nxt.x - cur.x) * t, y: cur.y + (nxt.y - cur.y) * t))
            }
        }
        return out
    }

    /// The parts of a closed polygon outside a convex mark, one polygon per outside region (empty ones dropped).
    static func cutFill(_ poly: Poly, outside regions: [[HalfPlane]]) -> [Poly] {
        regions.compactMap { planes in
            var p = poly
            for h in planes { p = clip(p, h); if p.count < 3 { return nil } }
            return p
        }
    }

    /// The parts of a polyline outside a convex mark (Cyrus–Beck per segment), joined into runs.
    /// Points within `margin` of the mark's edge count as outside, so lines already cut along the edge stay as they are.
    static func cutStroke(_ line: Poly, mark: Poly, margin: Double = 0.005) -> [Poly] {
        let m = ccw(mark)
        var runs: [Poly] = []
        var current: Poly = []
        func flush() { if current.count >= 2 { runs.append(current) }; current = [] }
        for i in 0..<(max(0, line.count - 1)) {
            let a = line[i], b = line[i + 1]
            // Interval of t in [0,1] inside the mark.
            var t0 = 0.0, t1 = 1.0, hit = true
            for j in m.indices {
                let p = m[j], q = m[(j + 1) % m.count]
                let ex = q.x - p.x, ey = q.y - p.y
                let len = max(1e-12, (ex * ex + ey * ey).squareRoot())
                let fa = (ex * (a.y - p.y) - ey * (a.x - p.x)) / len - margin
                let fb = (ex * (b.y - p.y) - ey * (b.x - p.x)) / len - margin
                if fa < 0 && fb < 0 { hit = false; break }
                if fa < 0 || fb < 0 {
                    let t = fa / (fa - fb)
                    if fa < 0 { t0 = max(t0, t) } else { t1 = min(t1, t) }
                }
            }
            func at(_ t: Double) -> CGPoint { CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t) }
            if !hit || t0 >= t1 - 1e-9 {
                if current.isEmpty { current = [a] }
                current.append(b)
                continue
            }
            if t0 > 1e-9 { if current.isEmpty { current = [a] }; current.append(at(t0)) }
            flush()
            if t1 < 1 - 1e-9 { current = [at(t1), b] }
        }
        flush()
        return runs
    }

    /// Points of a cubic Bézier, for cutting curves.
    static func flatten(_ p0: CGPoint, _ p1: CGPoint, _ p2: CGPoint, _ p3: CGPoint, steps: Int = 24) -> Poly {
        (1...steps).map { k in
            let t = Double(k) / Double(steps), u = 1 - t
            let a = u * u * u, b = 3 * u * u * t, c = 3 * u * t * t, d = t * t * t
            return CGPoint(x: a * p0.x + b * p1.x + c * p2.x + d * p3.x, y: a * p0.y + b * p1.y + c * p2.y + d * p3.y)
        }
    }
}
