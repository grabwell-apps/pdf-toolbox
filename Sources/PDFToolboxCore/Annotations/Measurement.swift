import Foundation
import CoreGraphics

/// Distance, perimeter and area measurements on pages, in a chosen scale (T-A8.74–T-A8.82).
public enum Measurement {
    /// Units offered, with points per unit on paper.
    public static let units: [(name: String, points: Double)] = [
        ("pt", 1), ("in", 72), ("mm", 72 / 25.4), ("cm", 72 / 2.54), ("m", 72 / 0.0254), ("km", 72 / 0.0000254),
        ("ft", 72 * 12), ("ft-in", 72 * 12), ("yd", 72 * 36), ("mi", 72 * 63360),
    ]

    public static func pointsPerUnit(_ u: String) -> Double { units.first { $0.name == u }?.points ?? 72 }

    /// A scale "paper 1 in = real 10 ft": real units per PDF point.
    public static func scale(paper: Double, paperUnit: String, real: Double, realUnit: String, precision: Int = 2) -> MeasureScale {
        let paperPoints = paper * pointsPerUnit(paperUnit)
        let factor = paperPoints > 0 ? real / paperPoints : 1
        return MeasureScale(ratio: "\(fmt(paper)) \(paperUnit) = \(fmt(real)) \(realUnit)", factor: factor, unit: realUnit, precision: precision)
    }

    /// Calibration (T-A8.79): a line of `points` length on the page is `real` units long.
    public static func calibrate(points: Double, real: Double, unit: String, precision: Int = 2) -> MeasureScale {
        let factor = points > 0 ? real / points : 1
        let paperInches = points / 72
        return MeasureScale(ratio: "\(fmt(paperInches)) in = \(fmt(real)) \(unit)", factor: factor, unit: unit, precision: precision)
    }

    static func fmt(_ v: Double) -> String {
        v == v.rounded() ? String(Int(v)) : String(format: "%.4g", v)
    }

    public static func length(_ pts: [CGPoint], closed: Bool = false) -> Double {
        guard pts.count >= 2 else { return 0 }
        var l = 0.0
        for i in 1..<pts.count { l += hypot(pts[i].x - pts[i - 1].x, pts[i].y - pts[i - 1].y) }
        if closed { l += hypot(pts[0].x - pts[pts.count - 1].x, pts[0].y - pts[pts.count - 1].y) }
        return l
    }

    /// Shoelace area in square points.
    public static func area(_ pts: [CGPoint]) -> Double {
        guard pts.count >= 3 else { return 0 }
        var s = 0.0
        for i in 0..<pts.count { let a = pts[i], b = pts[(i + 1) % pts.count]; s += a.x * b.y - b.x * a.y }
        return abs(s) / 2
    }

    public enum Kind: String, CaseIterable, Sendable { case distance, perimeter, area }

    /// The value of a measurement comment in its scale: distance, perimeter or area.
    public static func value(_ a: Annotation) -> (kind: Kind, value: Double)? {
        guard let m = a.measure else { return nil }
        switch a.kind {
        case .line?: return (.distance, length(a.points) * m.factor)
        case .polyLine?: return (.perimeter, length(a.points) * m.factor)
        case .polygon?: return (.area, area(a.points) * m.factor * m.factor)
        default: return nil
        }
    }

    /// A number in the scale's precision with the unit, e.g. "12.50 ft", "3' 4.5\"" for feet and inches, "4.20 sq m".
    public static func format(_ v: Double, scale m: MeasureScale, area: Bool = false, locale: Locale = .current) -> String {
        if m.unit == "ft-in", !area {
            let feet = floor(v), inches = (v - feet) * 12
            return "\(Int(feet))' \(number(inches, digits: max(0, m.precision - 1), locale: locale))\""
        }
        let u = m.unit == "ft-in" ? "ft" : m.unit
        return number(v, digits: m.precision, locale: locale) + " " + (area ? "sq " + u : u)
    }

    /// Localised decimal and group separators (T-A8.82).
    public static func number(_ v: Double, digits: Int, locale: Locale = .current) -> String {
        let f = NumberFormatter(); f.locale = locale; f.numberStyle = .decimal
        f.minimumFractionDigits = digits; f.maximumFractionDigits = digits
        return f.string(from: NSNumber(value: v)) ?? String(format: "%.\(digits)f", v)
    }

    /// The label a measurement shows on the page.
    public static func label(_ a: Annotation, locale: Locale = .current) -> String {
        guard let m = a.measure, let (k, v) = value(a) else { return "" }
        return format(v, scale: m, area: k == .area, locale: locale)
    }

    /// Measurements as CSV (T-A8.80): page, kind, value, unit, scale, author, label; perimeter and area rows carry
    /// the other figure in "Alt. Value" (area for a closed shape's perimeter, perimeter for an area).
    public static func csv(_ list: [Annotation]) -> String {
        var rows = ["Page,Kind,Value,Unit,Alt. Value,Scale,Author,Label"]
        for a in list {
            guard let m = a.measure, let (k, v) = value(a) else { continue }
            var alt = ""
            if k == .area { alt = String(format: "%.\(m.precision)f %@", length(a.points, closed: true) * m.factor, m.unit) }
            if k == .perimeter, a.points.count >= 3 { alt = String(format: "%.\(m.precision)f sq %@", area(a.points) * m.factor * m.factor, m.unit) }
            let unit = k == .area ? "sq " + m.unit : m.unit
            rows.append([String(a.page + 1), k.rawValue.capitalized, String(format: "%.\(m.precision)f", v), unit, alt, m.ratio, a.author, a.contents]
                .map(CommentExport.csvField).joined(separator: ","))
        }
        return rows.joined(separator: "\n") + "\n"
    }
}

/// The adding machine with a paper tape (T-A8.83): digits, + − × ÷, subtotal, total, grand total, tax and memory.
public struct AddingMachine: Sendable {
    public private(set) var tape: [String] = []
    public private(set) var accumulator: Double = 0
    public private(set) var grandTotal: Double = 0
    public private(set) var memory: Double = 0
    public var taxRate: Double = 0
    public var digits = 2
    private var pendingOp: Character? = nil
    private var pendingValue: Double? = nil
    public init() {}

    func f(_ v: Double) -> String { String(format: "%.\(digits)f", v) }

    /// Enters a number with + or − (adding-machine style) or × ÷ (applies to the next number).
    public mutating func enter(_ v: Double, _ op: Character) {
        switch op {
        case "+": apply(v); accumulator += value(v); tape.append("\(f(value(v))) +")
        case "-": apply(v); accumulator -= value(v); tape.append("\(f(value(v))) −")
        case "*", "/": pendingOp = op; pendingValue = v; tape.append("\(f(v)) \(op == "*" ? "×" : "÷")")
        default: break
        }
        if op == "+" || op == "-" { pendingOp = nil; pendingValue = nil }
    }

    private func value(_ v: Double) -> Double {
        guard let op = pendingOp, let p = pendingValue else { return v }
        return op == "*" ? p * v : (v != 0 ? p / v : 0)
    }
    private mutating func apply(_ v: Double) { if pendingOp != nil { tape.append("\(f(v)) =") } }

    public mutating func subtotal() -> Double { tape.append("\(f(accumulator)) ◇"); return accumulator }
    public mutating func total() -> Double {
        let t = accumulator
        tape.append("\(f(t)) ✱"); grandTotal += t; accumulator = 0
        return t
    }
    public mutating func grand() -> Double { tape.append("\(f(grandTotal)) G✱"); let g = grandTotal; grandTotal = 0; return g }
    public mutating func addTax() { let t = accumulator * taxRate / 100; accumulator += t; tape.append("\(f(t)) +TAX") }
    public mutating func subtractTax() {
        let net = accumulator / (1 + taxRate / 100), t = accumulator - net
        accumulator = net; tape.append("\(f(t)) −TAX")
    }
    public mutating func memoryAdd() { memory += accumulator; tape.append("\(f(accumulator)) M+") }
    public mutating func memorySubtract() { memory -= accumulator; tape.append("\(f(accumulator)) M−") }
    public mutating func memoryRecall() -> Double { memory }
    public mutating func memoryClear() { memory = 0 }
    public mutating func squareRoot() { accumulator = accumulator >= 0 ? accumulator.squareRoot() : 0; tape.append("\(f(accumulator)) √") }
    public mutating func changeSign() { accumulator = -accumulator }
    public mutating func clear() { accumulator = 0; pendingOp = nil; pendingValue = nil; tape.append("0 C") }
    public mutating func clearTape() { tape.removeAll() }
}
