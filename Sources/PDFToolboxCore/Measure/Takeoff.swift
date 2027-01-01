import Foundation
import CoreGraphics

/// Measurement and takeoff (M15): what a measurement is beyond its shape and scale (kind, label, depth, slope,
/// rise or drop, units, caption, cutouts, count series, custom column values), and the values it gives. Our own
/// arithmetic from the drawn points; stored with the comment so it survives saving.
public struct TakeoffProps: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, CaseIterable, Sendable {
        case length, polylength, perimeter, area, volume, count, angle, radius, diameter
        public var title: String {
            switch self {
            case .length: L("Length"); case .polylength: L("Polylength"); case .perimeter: L("Perimeter")
            case .area: L("Area"); case .volume: L("Volume"); case .count: L("Count"); case .angle: L("Angle")
            case .radius: L("Radius"); case .diameter: L("Diameter")
            }
        }
    }
    public enum SlopeUnit: String, Codable, CaseIterable, Sendable {
        /// Rise per 12 of run (roofing "6/12" = 6).
        case pitch
        case degree
        /// Rise per 100 of run, in percent.
        case grade
    }
    public var kind: Kind
    /// Drawn on the markup (the Subject, which groups similar items, is the comment's own /Subj).
    public var label = ""
    /// Depth or height, in the scale's unit: gives volume and wall area.
    public var depth: Double?
    public var slopeUnit: SlopeUnit = .pitch
    public var slope: Double?
    /// A total vertical rise or drop added to a polylength (pipes between floors).
    public var riseDrop: Double?
    /// Units of the results, independent of the scale's unit (nil = the scale's unit).
    public var lengthUnit: String?
    public var areaUnit: String?
    public var volumeUnit: String?
    public var showSegments = false
    public var showCaption = true
    public var showCentroid = false
    /// Holes in an area or volume (page points).
    public var cutouts: [[CGPoint]] = []
    /// Count: the series this mark belongs to (all marks of one series are counted together).
    public var series: String?
    /// Values of the user's own list columns, by column name.
    public var columns: [String: String] = [:]
    /// Curved segments: control point for the segment that starts at point i (quadratic curve), by i.
    public var curves: [Int: CGPoint] = [:]
    /// The shape names a space (room, floor, zone) that groups the markups inside it (T-A8.247); the label is its name.
    public var isSpace = false

    public init(kind: Kind) { self.kind = kind }

    private enum K: String, CodingKey {
        case kind, label, depth, slopeUnit, slope, riseDrop, lengthUnit, areaUnit, volumeUnit, showSegments, showCaption, showCentroid, cutouts, series, columns, curves, isSpace
    }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: K.self)
        func v<T: Decodable>(_ k: K, _ d: T) -> T { ((try? c.decodeIfPresent(T.self, forKey: k)) ?? nil) ?? d }
        kind = v(.kind, Kind.length); label = v(.label, ""); depth = v(.depth, nil as Double?)
        slopeUnit = v(.slopeUnit, SlopeUnit.pitch); slope = v(.slope, nil as Double?); riseDrop = v(.riseDrop, nil as Double?)
        lengthUnit = v(.lengthUnit, nil as String?); areaUnit = v(.areaUnit, nil as String?); volumeUnit = v(.volumeUnit, nil as String?)
        showSegments = v(.showSegments, false); showCaption = v(.showCaption, true); showCentroid = v(.showCentroid, false)
        cutouts = v(.cutouts, [[CGPoint]]()); series = v(.series, nil as String?); columns = v(.columns, [String: String]())
        curves = v(.curves, [Int: CGPoint]()); isSpace = v(.isSpace, false)
    }

    /// The angle of the slope in radians (0 when none).
    public var slopeAngle: Double {
        guard let s = slope, s != 0 else { return 0 }
        switch slopeUnit {
        case .pitch: return atan(s / 12)
        case .degree: return s * .pi / 180
        case .grade: return atan(s / 100)
        }
    }
}

extension Annotation {
    /// The takeoff properties stored with the comment (nil for plain comments and M4-style measurements).
    public var takeoff: TakeoffProps? {
        get {
            guard let s = raw["GPDFTakeoff"]?.textValue, let d = s.data(using: .utf8) else { return nil }
            return try? JSONDecoder().decode(TakeoffProps.self, from: d)
        }
        set {
            guard let p = newValue, let d = try? JSONEncoder().encode(p), let s = String(data: d, encoding: .utf8) else { raw["GPDFTakeoff"] = nil; return }
            raw["GPDFTakeoff"] = .text(s)
        }
    }
}

/// Units of length, area and volume, converted through metres.
public enum TakeoffUnits {
    public static let length: [(name: String, metres: Double)] = [
        ("in", 0.0254), ("ft", 0.3048), ("ft-in", 0.3048), ("yd", 0.9144), ("mi", 1609.344),
        ("mm", 0.001), ("cm", 0.01), ("m", 1), ("km", 1000), ("pt", 0.0254 / 72),
    ]
    public static let area: [(name: String, sqMetres: Double)] = [
        ("sq in", 0.00064516), ("sq ft", 0.09290304), ("sq yd", 0.83612736), ("acre", 4046.8564224), ("sq mi", 2_589_988.110336),
        ("sq mm", 1e-6), ("sq cm", 1e-4), ("sq m", 1), ("ha", 10_000), ("sq km", 1e6),
    ]
    public static let volume: [(name: String, cuMetres: Double)] = [
        ("cu in", 1.6387064e-5), ("cu ft", 0.028316846592), ("cu yd", 0.764554857984), ("US gal", 0.003785411784),
        ("cu cm", 1e-6), ("L", 0.001), ("cu m", 1),
    ]
    public static func metres(_ unit: String) -> Double? { length.first { $0.name == unit }?.metres }

    /// A length in `from` units expressed in `to` units (unknown units pass through).
    public static func convert(length v: Double, from: String, to: String) -> Double {
        guard from != to, let a = metres(from), let b = metres(to) else { return v }
        return v * a / b
    }
    /// An area measured in square `from` (a length unit) expressed in `to` (an area unit name).
    public static func convert(area v: Double, fromLength from: String, to: String) -> Double {
        guard let m = metres(from), let t = area.first(where: { $0.name == to })?.sqMetres else { return v }
        return v * m * m / t
    }
    public static func convert(volume v: Double, fromLength from: String, to: String) -> Double {
        guard let m = metres(from), let t = volume.first(where: { $0.name == to })?.cuMetres else { return v }
        return v * m * m * m / t
    }
    public static func areaName(_ lengthUnit: String) -> String { "sq " + (lengthUnit == "ft-in" ? "ft" : lengthUnit) }
    public static func volumeName(_ lengthUnit: String) -> String { "cu " + (lengthUnit == "ft-in" ? "ft" : lengthUnit) }
}

/// Values of a measurement.
public struct TakeoffValues: Equatable, Sendable {
    public var kind: TakeoffProps.Kind
    /// The main value, in its unit (length, area, volume, degrees, or a count of 1 per mark).
    public var value: Double
    public var unit: String
    public var length: Double?
    public var area: Double?
    public var volume: Double?
    public var wallArea: Double?
    /// Each segment's length (polylength, perimeter), in the length unit.
    public var segments: [Double] = []
}

public enum Takeoff {
    /// The scale to use for a point on a page: the viewport holding it, else the measurement's own, else the page's.
    public static func scale(at p: CGPoint, viewports: [Viewport], fallback: MeasureScale) -> (MeasureScale, Double?) {
        if let v = viewports.last(where: { $0.rect.contains(p) }) { return (v.scale, v.yFactor) }
        return (fallback, nil)
    }

    /// Distance between two points in real units, with separate X and Y factors when `yFactor` is given.
    static func dist(_ a: CGPoint, _ b: CGPoint, _ fx: Double, _ fy: Double) -> Double {
        hypot((b.x - a.x) * fx, (b.y - a.y) * fy)
    }

    /// The points of a path with its curved segments flattened into short straight pieces.
    public static func flattened(_ pts: [CGPoint], curves: [Int: CGPoint], closed: Bool) -> [CGPoint] {
        guard !curves.isEmpty, pts.count >= 2 else { return pts }
        var out: [CGPoint] = [pts[0]]
        let n = closed ? pts.count : pts.count - 1
        for i in 0..<n {
            let a = pts[i], b = pts[(i + 1) % pts.count]
            if let c = curves[i] {
                for s in 1...24 {
                    let t = Double(s) / 24, u = 1 - t
                    out.append(CGPoint(x: u * u * a.x + 2 * u * t * c.x + t * t * b.x, y: u * u * a.y + 2 * u * t * c.y + t * t * b.y))
                }
            } else { out.append(b) }
        }
        if closed { out.removeLast() }
        return out
    }

    /// Segment lengths of a path in real units.
    public static func segmentLengths(_ pts: [CGPoint], curves: [Int: CGPoint] = [:], closed: Bool, fx: Double, fy: Double) -> [Double] {
        guard pts.count >= 2 else { return [] }
        let n = closed ? pts.count : pts.count - 1
        return (0..<n).map { i in
            let a = pts[i], b = pts[(i + 1) % pts.count]
            let piece = flattened([a, b], curves: curves[i].map { [0: $0] } ?? [:], closed: false)
            var l = 0.0
            for j in 1..<piece.count { l += dist(piece[j - 1], piece[j], fx, fy) }
            return l
        }
    }

    public static func polygonArea(_ pts: [CGPoint], fx: Double, fy: Double) -> Double { Measurement.area(pts) * fx * fy }

    /// The angle at the vertex b between rays b→a and b→c, in degrees (0–180).
    public static func angle(_ a: CGPoint, _ b: CGPoint, _ c: CGPoint) -> Double {
        let v1 = CGVector(dx: a.x - b.x, dy: a.y - b.y), v2 = CGVector(dx: c.x - b.x, dy: c.y - b.y)
        let l = Double(hypot(v1.dx, v1.dy) * hypot(v2.dx, v2.dy))
        guard l > 0 else { return 0 }
        let c: Double = max(-1, min(1, Double(v1.dx * v2.dx + v1.dy * v2.dy) / l))
        return Foundation.acos(c) * 180 / Double.pi
    }

    /// The circle through three points (3-point radius), nil when they lie on one line.
    public static func circle(_ a: CGPoint, _ b: CGPoint, _ c: CGPoint) -> (centre: CGPoint, radius: Double)? {
        let d = 2 * (a.x * (b.y - c.y) + b.x * (c.y - a.y) + c.x * (a.y - b.y))
        guard abs(d) > 1e-9 else { return nil }
        let a2 = a.x * a.x + a.y * a.y, b2 = b.x * b.x + b.y * b.y, c2 = c.x * c.x + c.y * c.y
        let ux = (a2 * (b.y - c.y) + b2 * (c.y - a.y) + c2 * (a.y - b.y)) / d
        let uy = (a2 * (c.x - b.x) + b2 * (a.x - c.x) + c2 * (b.x - a.x)) / d
        let o = CGPoint(x: ux, y: uy)
        return (o, hypot(a.x - o.x, a.y - o.y))
    }

    public static func centroid(_ pts: [CGPoint]) -> CGPoint {
        let a = signedArea(pts)
        guard abs(a) > 1e-9 else {
            let n = Double(max(1, pts.count))
            return CGPoint(x: pts.map(\.x).reduce(0, +) / n, y: pts.map(\.y).reduce(0, +) / n)
        }
        var cx = 0.0, cy = 0.0
        for i in 0..<pts.count {
            let p = pts[i], q = pts[(i + 1) % pts.count], f = p.x * q.y - q.x * p.y
            cx += (p.x + q.x) * f; cy += (p.y + q.y) * f
        }
        return CGPoint(x: cx / (6 * a), y: cy / (6 * a))
    }
    static func signedArea(_ pts: [CGPoint]) -> Double {
        guard pts.count >= 3 else { return 0 }
        var s = 0.0
        for i in 0..<pts.count { let a = pts[i], b = pts[(i + 1) % pts.count]; s += a.x * b.y - b.x * a.y }
        return s / 2
    }

    public static func contains(_ poly: [CGPoint], _ p: CGPoint) -> Bool {
        guard poly.count >= 3 else { return false }
        var inside = false
        var j = poly.count - 1
        for i in 0..<poly.count {
            let a = poly[i], b = poly[j]
            if (a.y > p.y) != (b.y > p.y), p.x < (b.x - a.x) * (p.y - a.y) / (b.y - a.y) + a.x { inside.toggle() }
            j = i
        }
        return inside
    }

    /// What a measurement comment gives: its main value and the other figures, in the units chosen.
    public static func values(_ a: Annotation, props given: TakeoffProps? = nil, viewports: [Viewport] = []) -> TakeoffValues? {
        let p = given ?? a.takeoff ?? defaultProps(a)
        guard let p else { return nil }
        let base = a.measure ?? MeasureScale()
        let anchor = centre(a)
        let (scale, yf) = scale(at: anchor, viewports: viewports, fallback: base)
        let fx = scale.factor, fy = yf ?? scale.factor
        let u = scale.unit == "ft-in" ? "ft" : scale.unit
        let lu = p.lengthUnit ?? scale.unit, au = p.areaUnit ?? TakeoffUnits.areaName(u), vu = p.volumeUnit ?? TakeoffUnits.volumeName(u)
        let cosSlope = cos(p.slopeAngle)
        func L(_ v: Double) -> Double { TakeoffUnits.convert(length: v, from: u, to: lu == "ft-in" ? "ft" : lu) }
        func A(_ v: Double) -> Double { TakeoffUnits.convert(area: v, fromLength: u, to: au) }
        func V(_ v: Double) -> Double { TakeoffUnits.convert(volume: v, fromLength: u, to: vu) }
        let pts = a.points
        switch p.kind {
        case .length, .polylength, .perimeter:
            let closed = p.kind == .perimeter
            var segs = segmentLengths(pts, curves: p.curves, closed: closed, fx: fx, fy: fy).map { $0 / cosSlope }
            var total = segs.reduce(0, +)
            if p.kind == .polylength, let r = p.riseDrop { total += abs(r) } else if p.kind == .length, let r = p.riseDrop { total += abs(r) }
            segs = segs.map(L)
            var v = TakeoffValues(kind: p.kind, value: L(total), unit: lu, length: L(total), segments: segs)
            if closed, pts.count >= 3 { v.area = A(polygonArea(flattened(pts, curves: p.curves, closed: true), fx: fx, fy: fy) / cosSlope) }
            if let d = p.depth { v.wallArea = A(total * d) }
            return v
        case .area, .volume:
            let shape = flattened(pts, curves: p.curves, closed: true)
            var area = polygonArea(shape, fx: fx, fy: fy)
            for c in p.cutouts { area -= polygonArea(c, fx: fx, fy: fy) }
            area = max(0, area) / cosSlope
            let perimeter = segmentLengths(pts, curves: p.curves, closed: true, fx: fx, fy: fy).reduce(0, +)
            var v = TakeoffValues(kind: p.kind, value: A(area), unit: au, length: L(perimeter), area: A(area))
            if let d = p.depth { v.volume = V(area * d); v.wallArea = A(perimeter * d) }
            if p.kind == .volume { v.value = v.volume ?? 0; v.unit = vu }
            return v
        case .count:
            return TakeoffValues(kind: .count, value: 1, unit: "")
        case .angle:
            guard pts.count >= 3 else { return nil }
            return TakeoffValues(kind: .angle, value: angle(pts[0], pts[1], pts[2]), unit: "°")
        case .radius, .diameter:
            var r: Double
            if pts.count >= 3, let c = circle(pts[0], pts[1], pts[2]) { r = c.radius * fx }
            else if pts.count >= 2 { r = dist(pts[0], pts[1], fx, fy) }
            else { r = Double(min(a.rect.width, a.rect.height)) / 2 * fx }
            if p.kind == .diameter && pts.count == 2 { r /= 2 }   // a diameter is drawn across the circle
            var v = TakeoffValues(kind: p.kind, value: L(p.kind == .diameter ? 2 * r : r), unit: lu, length: L(2 * .pi * r), area: A(.pi * r * r))
            if let d = p.depth { v.volume = V(.pi * r * r * d) }
            return v
        }
    }

    /// The kind an M4-style measurement already has (line = length, polyline = polylength, polygon = area).
    public static func defaultProps(_ a: Annotation) -> TakeoffProps? {
        guard a.measure != nil else { return nil }
        switch a.kind {
        case .line?: return TakeoffProps(kind: .length)
        case .polyLine?: return TakeoffProps(kind: .polylength)
        case .polygon?: return TakeoffProps(kind: .area)
        case .circle?: return TakeoffProps(kind: .diameter)
        default: return nil
        }
    }

    /// The caption a measurement shows: the label, the main value and, when asked, the other figures.
    public static func caption(_ a: Annotation, viewports: [Viewport] = [], precision: Int? = nil, locale: Locale = .current) -> String {
        guard let p = a.takeoff ?? defaultProps(a), let v = values(a, props: p, viewports: viewports) else { return "" }
        guard p.showCaption else { return p.label }
        let digits = precision ?? a.measure?.precision ?? 2
        func f(_ x: Double, _ u: String) -> String {
            if u == "ft-in" { return Measurement.format(x, scale: MeasureScale(unit: "ft-in", precision: digits), locale: locale) }
            return Measurement.number(x, digits: digits, locale: locale) + (u.isEmpty ? "" : (u == "°" ? "°" : " " + u))
        }
        var parts: [String] = []
        if !p.label.isEmpty { parts.append(fillColumns(p.label, props: p)) }
        if p.kind != .count { parts.append(f(v.value, v.unit)) }
        if p.kind == .area, let vol = v.volume { parts.append(f(vol, p.volumeUnit ?? "")) }
        if p.showSegments, v.segments.count > 1 { parts.append("(" + v.segments.map { f($0, "") }.joined(separator: " + ") + ")") }
        return parts.joined(separator: " ")
    }

    /// A label with column names in angle brackets ("<Material> - <Cost>") filled in from the markup's own columns
    /// (T-A8.260); names it doesn't have stay as typed.
    public static func fillColumns(_ label: String, props p: TakeoffProps) -> String {
        guard label.contains("<") else { return label }
        var out = label
        for (k, v) in p.columns { out = out.replacingOccurrences(of: "<\(k)>", with: v) }
        return out
    }

    // MARK: totals

    public struct Total: Equatable, Sendable {
        public var kind: TakeoffProps.Kind
        public var subject: String
        public var unit: String
        public var value: Double
        public var count: Int
    }

    /// Totals per kind and subject (and unit), for the list's header and the Totals panel.
    public static func totals(_ list: [Annotation], viewports: (Int) -> [Viewport] = { _ in [] }) -> [Total] {
        var out: [String: Total] = [:]
        var order: [String] = []
        for a in list {
            guard let v = values(a, viewports: viewports(a.page)) else { continue }
            let key = "\(v.kind.rawValue)|\(a.subject)|\(v.unit)"
            if out[key] == nil { out[key] = Total(kind: v.kind, subject: a.subject, unit: v.unit, value: 0, count: 0); order.append(key) }
            out[key]!.value += v.value; out[key]!.count += 1
        }
        return order.map { out[$0]! }
    }

    /// Total, average, smallest and largest of the selected measurements, per kind and unit (T-A8.305).
    public struct Stats: Equatable, Sendable {
        public var kind: TakeoffProps.Kind
        public var unit: String
        public var count: Int
        public var total: Double
        public var average: Double { count > 0 ? total / Double(count) : 0 }
        public var minimum: Double
        public var maximum: Double
    }

    public static func stats(_ list: [Annotation], viewports: (Int) -> [Viewport] = { _ in [] }) -> [Stats] {
        var out: [String: Stats] = [:]
        var order: [String] = []
        for a in list {
            guard let v = values(a, viewports: viewports(a.page)), v.kind != .count else { continue }
            let key = "\(v.kind.rawValue)|\(v.unit)"
            if var s = out[key] {
                s.count += 1; s.total += v.value; s.minimum = min(s.minimum, v.value); s.maximum = max(s.maximum, v.value); out[key] = s
            } else {
                out[key] = Stats(kind: v.kind, unit: v.unit, count: 1, total: v.value, minimum: v.value, maximum: v.value); order.append(key)
            }
        }
        return order.map { out[$0]! }
    }

    // MARK: spaces

    public struct Space: Equatable, Sendable {
        public var id: String
        public var name: String
        public var page: Int
        public var points: [CGPoint]
        public init(id: String, name: String, page: Int, points: [CGPoint]) { self.id = id; self.name = name; self.page = page; self.points = points }
    }

    /// The point that decides which viewport and which space a markup belongs to: the middle of a line,
    /// the centroid of a shape, the centre of a box.
    public static func centre(_ a: Annotation) -> CGPoint {
        a.points.count >= 3 ? centroid(a.points) : (a.points.first.map { p in
            a.points.count == 2 ? CGPoint(x: (p.x + a.points[1].x) / 2, y: (p.y + a.points[1].y) / 2) : p
        } ?? CGPoint(x: a.rect.midX, y: a.rect.midY))
    }

    /// The spaces in a list of comments: shapes marked as spaces, named by their label.
    public static func spaces(in list: [Annotation]) -> [Space] {
        list.compactMap { a in
            guard let p = a.takeoff, p.isSpace, a.points.count >= 3 else { return nil }
            return Space(id: a.id, name: p.label.isEmpty ? a.subject : p.label, page: a.page, points: a.points)
        }
    }

    /// The spaces a markup lies in, outermost first ("Floor 1 > Room 1"), judged by its centre.
    public static func spaces(of a: Annotation, in spaces: [Space]) -> [Space] {
        let c = centre(a)
        return spaces.filter { $0.id != a.id && $0.page == a.page && contains($0.points, c) }
            .sorted { abs(signedArea($0.points)) > abs(signedArea($1.points)) }
    }
    public static func spacePath(of a: Annotation, in s: [Space]) -> String { spaces(of: a, in: s).map(\.name).joined(separator: " > ") }

    // MARK: making shapes

    /// Copies of points moved by a real-world distance in a direction, `count` times (Multiply).
    public static func multiply(_ pts: [CGPoint], dx: Double, dy: Double, count: Int, scale: MeasureScale, within page: CGRect? = nil) -> [[CGPoint]] {
        guard scale.factor > 0, count > 0 else { return [] }
        let sx = dx / scale.factor, sy = dy / scale.factor
        var out: [[CGPoint]] = []
        for n in 1...count {
            let moved = pts.map { CGPoint(x: $0.x + sx * Double(n), y: $0.y + sy * Double(n)) }
            if let r = page, !moved.allSatisfy({ r.contains($0) }) { break }   // only as many as fit
            out.append(moved)
        }
        return out
    }

    /// A rectangle of real width × height, rotated by `degrees`, with its first corner at `origin` (Sketch to Scale).
    public static func rectangle(origin: CGPoint, width: Double, height: Double, degrees: Double = 0, scale: MeasureScale) -> [CGPoint] {
        let w = width / scale.factor, h = height / scale.factor, r = degrees * .pi / 180
        return [(0.0, 0.0), (w, 0), (w, h), (0, h)].map { x, y in
            CGPoint(x: origin.x + x * cos(r) - y * sin(r), y: origin.y + x * sin(r) + y * cos(r))
        }
    }
    /// A path from typed segment lengths and directions in degrees (Sketch to Scale polyline / polygon).
    public static func path(origin: CGPoint, segments: [(length: Double, degrees: Double)], scale: MeasureScale) -> [CGPoint] {
        var pts = [origin], p = origin
        for s in segments {
            let l = s.length / scale.factor, r = s.degrees * .pi / 180
            p = CGPoint(x: p.x + l * cos(r), y: p.y + l * sin(r)); pts.append(p)
        }
        return pts
    }

    /// A parallel copy of a closed shape moved out (positive) or in (negative) by a real distance (Offset).
    public static func offset(_ pts: [CGPoint], by realDistance: Double, scale: MeasureScale) -> [CGPoint] {
        guard pts.count >= 3, scale.factor > 0 else { return pts }
        let d = realDistance / scale.factor * (signedArea(pts) > 0 ? 1 : -1)
        let n = pts.count
        func normal(_ a: CGPoint, _ b: CGPoint) -> CGVector {
            let l = hypot(b.x - a.x, b.y - a.y); return l > 0 ? CGVector(dx: (b.y - a.y) / l, dy: -(b.x - a.x) / l) : .zero
        }
        return (0..<n).map { i in
            let prev = pts[(i - 1 + n) % n], cur = pts[i], next = pts[(i + 1) % n]
            let n1 = normal(prev, cur), n2 = normal(cur, next)
            var bis = CGVector(dx: n1.dx + n2.dx, dy: n1.dy + n2.dy)
            let bl = hypot(bis.dx, bis.dy)
            guard bl > 1e-9 else { return CGPoint(x: cur.x + n1.dx * d, y: cur.y + n1.dy * d) }
            bis = CGVector(dx: bis.dx / bl, dy: bis.dy / bl)
            let cosHalf = max(0.2, bis.dx * n1.dx + bis.dy * n1.dy)
            return CGPoint(x: cur.x + bis.dx * d / cosHalf, y: cur.y + bis.dy * d / cosHalf)
        }
    }
}
