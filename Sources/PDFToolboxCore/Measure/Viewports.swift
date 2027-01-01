import Foundation
import CoreGraphics

/// A zone of a page with its own scale (ISO 32000-2 §12.9, the page's /VP array): drawings with details at another
/// scale, or a map with geographic coordinates.
public struct Viewport: Equatable, Sendable, Identifiable {
    public var id: String { "\(name)|\(rect.minX),\(rect.minY),\(rect.width),\(rect.height)" }
    public var name: String
    public var rect: CGRect
    public var scale: MeasureScale
    /// Real units per point along the y axis when it differs from x (separate X and Y scales); nil = same as x.
    public var yFactor: Double?
    public var geo: GeoFrame?
    public init(name: String, rect: CGRect, scale: MeasureScale, yFactor: Double? = nil, geo: GeoFrame? = nil) {
        self.name = name; self.rect = rect; self.scale = scale; self.yFactor = yFactor; self.geo = geo
    }
}

/// Geographic coordinates of a map viewport (/Measure /Subtype /GEO): pairs of points in the viewport (0–1 across
/// and up) and their latitude and longitude.
public struct GeoFrame: Equatable, Sendable {
    public var local: [CGPoint]
    public var latLon: [CGPoint]      // x = latitude, y = longitude (degrees)
    /// The coordinate system's EPSG code or description, as stored.
    public var system: String
    public init(local: [CGPoint], latLon: [CGPoint], system: String = "") { self.local = local; self.latLon = latLon; self.system = system }

    /// Latitude and longitude of a page point inside `rect`, from an affine fit of the stored point pairs.
    public func latLon(of p: CGPoint, in rect: CGRect) -> (lat: Double, lon: Double)? {
        guard rect.width > 0, rect.height > 0, let (a, b) = fit() else { return nil }
        let u = (p.x - rect.minX) / rect.width, v = (p.y - rect.minY) / rect.height
        return (a.0 * u + a.1 * v + a.2, b.0 * u + b.1 * v + b.2)
    }

    /// Least-squares affine maps (u, v) → latitude and (u, v) → longitude.
    func fit() -> ((Double, Double, Double), (Double, Double, Double))? {
        let n = min(local.count, latLon.count)
        guard n >= 3 else { return nil }
        // Normal equations for [u v 1] · k = target.
        var m = [[Double]](repeating: [0, 0, 0], count: 3), rl = [0.0, 0, 0], rn = [0.0, 0, 0]
        for i in 0..<n {
            let r = [Double(local[i].x), Double(local[i].y), 1]
            for j in 0..<3 { for k in 0..<3 { m[j][k] += r[j] * r[k] }; rl[j] += r[j] * latLon[i].x; rn[j] += r[j] * latLon[i].y }
        }
        guard let a = Self.solve(m, rl), let b = Self.solve(m, rn) else { return nil }
        return ((a[0], a[1], a[2]), (b[0], b[1], b[2]))
    }
    static func solve(_ m: [[Double]], _ r: [Double]) -> [Double]? {
        var a = m, b = r
        for c in 0..<3 {
            guard let p = (c..<3).max(by: { abs(a[$0][c]) < abs(a[$1][c]) }), abs(a[p][c]) > 1e-12 else { return nil }
            a.swapAt(c, p); b.swapAt(c, p)
            for r2 in 0..<3 where r2 != c {
                let f = a[r2][c] / a[c][c]
                for k in 0..<3 { a[r2][k] -= f * a[c][k] }
                b[r2] -= f * b[c]
            }
        }
        return (0..<3).map { b[$0] / a[$0][$0] }
    }
}

/// Distances and areas on the Earth (WGS 84) for map measurements.
public enum Geodesy {
    static let a = 6_378_137.0, f = 1 / 298.257223563
    static let b = a * (1 - f)

    /// The shortest distance in metres between two points on the WGS 84 ellipsoid (Vincenty's inverse formula;
    /// falls back to the great circle for nearly opposite points).
    public static func distance(_ p: (lat: Double, lon: Double), _ q: (lat: Double, lon: Double)) -> Double {
        let r = Double.pi / 180
        let L = (q.lon - p.lon) * r
        let U1 = atan((1 - f) * tan(p.lat * r)), U2 = atan((1 - f) * tan(q.lat * r))
        let sinU1 = sin(U1), cosU1 = cos(U1), sinU2 = sin(U2), cosU2 = cos(U2)
        var lambda = L, iter = 0
        var sinSigma = 0.0, cosSigma = 0.0, sigma = 0.0, cosSqAlpha = 0.0, cos2SigmaM = 0.0
        repeat {
            let sinL = sin(lambda), cosL = cos(lambda)
            sinSigma = sqrt(pow(cosU2 * sinL, 2) + pow(cosU1 * sinU2 - sinU1 * cosU2 * cosL, 2))
            if sinSigma == 0 { return 0 }
            cosSigma = sinU1 * sinU2 + cosU1 * cosU2 * cosL
            sigma = atan2(sinSigma, cosSigma)
            let sinAlpha = cosU1 * cosU2 * sinL / sinSigma
            cosSqAlpha = 1 - sinAlpha * sinAlpha
            cos2SigmaM = cosSqAlpha != 0 ? cosSigma - 2 * sinU1 * sinU2 / cosSqAlpha : 0
            let C = f / 16 * cosSqAlpha * (4 + f * (4 - 3 * cosSqAlpha))
            let prev = lambda
            lambda = L + (1 - C) * f * sinAlpha * (sigma + C * sinSigma * (cos2SigmaM + C * cosSigma * (-1 + 2 * cos2SigmaM * cos2SigmaM)))
            iter += 1
            if abs(lambda - prev) < 1e-12 { break }
        } while iter < 200
        if iter >= 200 { return greatCircle(p, q) }
        let uSq = cosSqAlpha * (a * a - b * b) / (b * b)
        let A = 1 + uSq / 16384 * (4096 + uSq * (-768 + uSq * (320 - 175 * uSq)))
        let B = uSq / 1024 * (256 + uSq * (-128 + uSq * (74 - 47 * uSq)))
        let dSigma = B * sinSigma * (cos2SigmaM + B / 4 * (cosSigma * (-1 + 2 * cos2SigmaM * cos2SigmaM)
            - B / 6 * cos2SigmaM * (-3 + 4 * sinSigma * sinSigma) * (-3 + 4 * cos2SigmaM * cos2SigmaM)))
        return b * A * (sigma - dSigma)
    }

    public static func greatCircle(_ p: (lat: Double, lon: Double), _ q: (lat: Double, lon: Double)) -> Double {
        let r = Double.pi / 180, R = 6_371_008.8
        let h = pow(sin((q.lat - p.lat) * r / 2), 2) + cos(p.lat * r) * cos(q.lat * r) * pow(sin((q.lon - p.lon) * r / 2), 2)
        return 2 * R * asin(min(1, sqrt(h)))
    }

    /// The area in square metres of a polygon of latitude/longitude corners (on a sphere of the Earth's authalic
    /// radius; close to the ellipsoid for areas of town and county size).
    public static func area(_ pts: [(lat: Double, lon: Double)]) -> Double {
        guard pts.count >= 3 else { return 0 }
        let r = Double.pi / 180, R = 6_371_007.2
        var s = 0.0
        for i in 0..<pts.count {
            let p = pts[i], q = pts[(i + 1) % pts.count]
            s += (q.lon - p.lon) * r * (2 + sin(p.lat * r) + sin(q.lat * r))
        }
        return abs(s * R * R / 2)
    }

    /// "51° 30′ 26.5″ N" style text.
    public static func dms(_ v: Double, positive: String, negative: String) -> String {
        let a = abs(v), d = floor(a), m = floor((a - d) * 60), s = ((a - d) * 60 - m) * 60
        return String(format: "%d° %d′ %.1f″ %@", Int(d), Int(m), s, v >= 0 ? positive : negative)
    }
}

/// Reading and writing a page's viewports.
public enum Viewports {
    public static func read(_ file: PDFFile, page: Int) -> [Viewport] {
        let pages = file.pages
        guard pages.indices.contains(page), let vp = file.array(pages[page].dict["VP"]) else { return [] }
        return vp.compactMap { o in
            guard let d = file.dict(o), let box = file.array(d["BBox"])?.compactMap({ file.resolve($0).numberValue }), box.count == 4 else { return nil }
            let rect = CGRect(x: min(box[0], box[2]), y: min(box[1], box[3]), width: abs(box[2] - box[0]), height: abs(box[3] - box[1]))
            let name = file.resolve(d["Name"]).textValue ?? ""
            guard let m = file.dict(d["Measure"]) else { return nil }
            if file.resolve(m["Subtype"]).nameValue == "GEO" {
                let nums: (PDFObject?) -> [Double] = { file.array($0)?.compactMap { file.resolve($0).numberValue } ?? [] }
                let g = nums(m["GPTS"]), l = nums(m["LPTS"])
                func pairs(_ a: [Double]) -> [CGPoint] { stride(from: 0, to: a.count - 1, by: 2).map { CGPoint(x: a[$0], y: a[$0 + 1]) } }
                var sys = ""
                if let gcs = file.dict(m["GCS"]) {
                    if let e = file.resolve(gcs["EPSG"]).intValue { sys = "EPSG:\(e)" } else { sys = file.resolve(gcs["WKT"]).textValue ?? "" }
                }
                let local = l.isEmpty ? [CGPoint(x: 0, y: 0), CGPoint(x: 0, y: 1), CGPoint(x: 1, y: 1), CGPoint(x: 1, y: 0)] : pairs(l)
                return Viewport(name: name, rect: rect, scale: MeasureScale(ratio: L("Map"), factor: 1, unit: "m", precision: 2),
                                geo: GeoFrame(local: local, latLon: pairs(g), system: sys))
            }
            let s = AnnotationReader.measure(m, file)
            var yf: Double?
            if let y = file.array(m["Y"])?.first.flatMap({ file.dict($0) }), let c = file.resolve(y["C"]).numberValue { yf = c }
            return Viewport(name: name, rect: rect, scale: s, yFactor: yf)
        }
    }

    static func dict(_ v: Viewport) -> PDFDict {
        var m = AnnotationWriter.measureDict(v.scale)
        if let y = v.yFactor {
            let d = Int(pow(10, Double(v.scale.precision)))
            m["Y"] = .array([.dict(PDFDict([("Type", .name("NumberFormat")), ("U", .text(v.scale.unit)), ("C", .real(y)), ("D", .int(d)), ("F", .name("D"))]))])
        }
        if let g = v.geo {
            var gcs = PDFDict([("Type", .name("GEOGCS"))])
            if g.system.hasPrefix("EPSG:"), let e = Int(g.system.dropFirst(5)) { gcs["EPSG"] = .int(e) } else if !g.system.isEmpty { gcs["WKT"] = .text(g.system) }
            m = PDFDict([("Type", .name("Measure")), ("Subtype", .name("GEO")), ("Bounds", .array([0, 0, 0, 1, 1, 1, 1, 0].map { .real($0) })),
                         ("GCS", .dict(gcs)), ("GPTS", .array(g.latLon.flatMap { [.real($0.x), .real($0.y)] })),
                         ("LPTS", .array(g.local.flatMap { [.real($0.x), .real($0.y)] }))])
        }
        return PDFDict([("Type", .name("Viewport")), ("BBox", .rect([v.rect.minX, v.rect.minY, v.rect.maxX, v.rect.maxY])),
                        ("Name", .text(v.name)), ("Measure", .dict(m))])
    }

    /// The file with the page's viewports replaced (added as an update; the rest of the file stays as it was).
    public static func write(_ file: PDFFile, page: Int, viewports: [Viewport], producer: String) throws -> Data {
        let f = try AnnotationWriter.writable(file, producer: producer)
        let pages = f.pages
        guard pages.indices.contains(page), let ref = pages[page].ref else { throw PageToolError.invalid(L("The page couldn’t be changed.")) }
        var d = pages[page].dict
        d["VP"] = viewports.isEmpty ? nil : .array(viewports.map { .dict(dict($0)) })
        let u = try PDFIncrementalUpdate(file: f)
        u.replace(ref, with: .dict(d))
        return u.data()
    }
}

/// The user's own columns in the measurement list (T-A8.242, T-A8.243): text, number, choice (with an optional
/// value), check mark, date, or a formula over other columns.
public struct TakeoffColumn: Codable, Equatable, Sendable, Identifiable {
    public enum Kind: String, Codable, CaseIterable, Sendable { case text, number, choice, checkmark, date, formula }
    public struct Choice: Codable, Equatable, Sendable { public var name: String; public var value: Double?
        public init(name: String, value: Double? = nil) { self.name = name; self.value = value } }
    public var id = UUID()
    public var name: String
    public var kind: Kind
    public var choices: [Choice] = []
    public var formula = ""
    public init(name: String, kind: Kind, choices: [Choice] = [], formula: String = "") { self.name = name; self.kind = kind; self.choices = choices; self.formula = formula }
}

/// Arithmetic over column values: + − × ÷ ^, brackets, numbers, column names (in square brackets when they have
/// spaces), and round(x, digits), min, max, abs. Our own small evaluator.
public enum TakeoffFormula {
    public enum Problem: Error, Equatable { case syntax(String), unknownColumn(String), divideByZero }

    public static func evaluate(_ expr: String, values: [String: Double]) throws -> Double {
        var p = Parser(chars: Array(expr), values: Dictionary(uniqueKeysWithValues: values.map { ($0.key.lowercased(), $0.value) }))
        let v = try p.expression()
        p.skip()
        guard p.i == p.chars.count else { throw Problem.syntax(String(p.chars[p.i...])) }
        return v
    }

    /// The names a formula uses (to check for unknown columns and loops).
    public static func names(in expr: String) -> [String] {
        var out: [String] = []
        var p = Parser(chars: Array(expr), values: [:], collect: true)
        _ = try? p.expression()
        out = p.used
        return out
    }

    struct Parser {
        var chars: [Character]
        var values: [String: Double]
        var collect = false
        var used: [String] = []
        var i = 0
        mutating func skip() { while i < chars.count, chars[i].isWhitespace { i += 1 } }
        mutating func eat(_ c: Character) -> Bool { skip(); if i < chars.count, chars[i] == c { i += 1; return true }; return false }
        mutating func expression() throws -> Double {
            var v = try term()
            while true {
                if eat("+") { v += try term() } else if eat("-") || eat("−") { v -= try term() } else { return v }
            }
        }
        mutating func term() throws -> Double {
            var v = try power()
            while true {
                if eat("*") || eat("×") { v *= try power() }
                else if eat("/") || eat("÷") { let d = try power(); if d == 0 && !collect { throw Problem.divideByZero }; v = d == 0 ? 0 : v / d }
                else { return v }
            }
        }
        mutating func power() throws -> Double {
            let b = try unary()
            if eat("^") { return pow(b, try power()) }
            return b
        }
        mutating func unary() throws -> Double {
            if eat("-") || eat("−") { return -(try unary()) }
            if eat("+") { return try unary() }
            return try primary()
        }
        mutating func primary() throws -> Double {
            skip()
            guard i < chars.count else { throw Problem.syntax(L("The formula ends too early.")) }
            if eat("(") { let v = try expression(); guard eat(")") else { throw Problem.syntax(L("A bracket isn’t closed.")) }; return v }
            if eat("[") {
                var name = ""
                while i < chars.count, chars[i] != "]" { name.append(chars[i]); i += 1 }
                guard i < chars.count else { throw Problem.syntax(L("A column name isn’t closed with ].")) }
                i += 1
                return try lookup(name.trimmingCharacters(in: .whitespaces))
            }
            if chars[i].isNumber || chars[i] == "." {
                var s = ""
                while i < chars.count, chars[i].isNumber || chars[i] == "." { s.append(chars[i]); i += 1 }
                guard let v = Double(s) else { throw Problem.syntax(s) }
                return v
            }
            if chars[i].isLetter {
                var name = ""
                while i < chars.count, chars[i].isLetter || chars[i].isNumber || chars[i] == "_" { name.append(chars[i]); i += 1 }
                let fn = name.lowercased()
                if ["round", "min", "max", "abs"].contains(fn), eat("(") {
                    var args = [try expression()]
                    while eat(",") { args.append(try expression()) }
                    guard eat(")") else { throw Problem.syntax(L("A bracket isn’t closed.")) }
                    switch fn {
                    case "round": let d = args.count > 1 ? pow(10, args[1].rounded()) : 1; return (args[0] * d).rounded() / d
                    case "min": return args.min() ?? 0
                    case "max": return args.max() ?? 0
                    default: return abs(args[0])
                    }
                }
                return try lookup(name)
            }
            throw Problem.syntax(String(chars[i]))
        }
        mutating func lookup(_ name: String) throws -> Double {
            if collect { used.append(name); return 1 }
            guard let v = values[name.lowercased()] else { throw Problem.unknownColumn(name) }
            return v
        }
    }
}

extension Takeoff {
    /// The built-in number columns of a measurement, for formulas (Length, Area, Volume, Wall Area, Count, Measurement).
    public static func numbers(_ a: Annotation, columns: [TakeoffColumn], viewports: [Viewport] = []) -> [String: Double] {
        var out: [String: Double] = [:]
        if let v = values(a, viewports: viewports) {
            out["Measurement"] = v.value
            if let l = v.length { out["Length"] = l }
            if let x = v.area { out["Area"] = x }
            if let x = v.volume { out["Volume"] = x }
            if let x = v.wallArea { out["Wall Area"] = x; out["WallArea"] = x }
            out["Count"] = v.kind == .count ? 1 : 0
            if let d = a.takeoff?.depth { out["Depth"] = d }
        }
        let p = a.takeoff
        for c in columns {
            let raw = p?.columns[c.name] ?? ""
            switch c.kind {
            case .number: if let v = Double(raw) { out[c.name] = v }
            case .choice: if let v = c.choices.first(where: { $0.name == raw })?.value { out[c.name] = v }
            case .checkmark: out[c.name] = raw == "1" ? 1 : 0
            default: break
            }
        }
        // Formulas last, in order, so a formula can use an earlier one.
        for c in columns where c.kind == .formula {
            if let v = try? TakeoffFormula.evaluate(c.formula, values: out) { out[c.name] = v }
        }
        return out
    }

    /// Measurements as CSV with spaces, subjects, labels, every figure and the user's columns (T-A8.250).
    public static func csv(_ list: [Annotation], columns: [TakeoffColumn] = [], spaces: [Space] = [], viewports: (Int) -> [Viewport] = { _ in [] }) -> String {
        var head = ["Page", "Space", "Subject", "Label", "Kind", "Measurement", "Unit", "Length", "Area", "Volume", "Wall Area", "Depth", "Slope", "Author"]
        head += columns.map(\.name)
        var rows = [head.map(CommentExport.csvField).joined(separator: ",")]
        func n(_ v: Double?) -> String { v.map { String(format: "%.4f", $0) } ?? "" }
        for a in list {
            guard let v = values(a, viewports: viewports(a.page)) else { continue }
            let p = a.takeoff ?? defaultProps(a)
            let nums = numbers(a, columns: columns, viewports: viewports(a.page))
            var r = [String(a.page + 1), spacePath(of: a, in: spaces), a.subject, p?.label ?? "", v.kind.title, n(v.value), v.unit,
                     n(v.length), n(v.area), n(v.volume), n(v.wallArea), n(p?.depth),
                     p?.slope.map { "\(Measurement.fmt($0)) \(p!.slopeUnit.rawValue)" } ?? "", a.author]
            r += columns.map { c in c.kind == .formula ? n(nums[c.name]) : (p?.columns[c.name] ?? "") }
            rows.append(r.map(CommentExport.csvField).joined(separator: ","))
        }
        return rows.joined(separator: "\n") + "\n"
    }
}

extension Takeoff {
    /// Map measurements (T-A8.266): for a markup inside a map viewport, its length in metres on the ground and,
    /// for closed shapes, its area in square metres; nil outside map viewports.
    public static func mapValues(_ a: Annotation, viewports: [Viewport]) -> (metres: Double, squareMetres: Double?)? {
        let c = centre(a)
        guard let v = viewports.last(where: { $0.geo != nil && $0.rect.contains(c) }), let g = v.geo, a.points.count >= 2 else { return nil }
        let ll = a.points.compactMap { g.latLon(of: $0, in: v.rect) }
        guard ll.count == a.points.count else { return nil }
        let closed = a.kind == .polygon
        var m = 0.0
        for i in 0..<(closed ? ll.count : ll.count - 1) { m += Geodesy.distance(ll[i], ll[(i + 1) % ll.count]) }
        return (m, closed ? Geodesy.area(ll) : nil)
    }
}
