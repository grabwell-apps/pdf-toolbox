import Foundation

/// Finding a drawing's scale in its own text (T-A8.79): a ratio note such as "SCALE 1:100", an architectural note
/// such as 1/4" = 1'-0", or a plain one such as "1 cm = 2 m". The caller offers what is found; nothing is applied
/// without the user's say.
public enum ScaleDetect {
    public struct Found: Equatable, Sendable {
        /// The words on the page the scale was read from.
        public var text: String
        public var scale: MeasureScale
    }

    /// Ratios drawings commonly use (a bare "1:N" without the word "scale" counts only when N is one of these,
    /// so times such as 1:30 aren't taken for scales).
    static let common: Set<Int> = [2, 5, 10, 20, 25, 50, 75, 100, 125, 150, 200, 250, 300, 400, 500, 750, 1000, 1250, 1500, 2000, 2500,
                                   5000, 10000, 20000, 25000, 50000, 100000]

    /// Scales found in a page's text, in reading order, each once. `metricUnit` is the real unit for ratios
    /// (metres by default).
    public static func find(in text: String, metricUnit: String = "m", precision: Int = 2) -> [Found] {
        var out: [(Int, Found)] = []
        let ns = text as NSString
        func add(_ at: Int, _ words: String, _ s: MeasureScale) {
            guard s.factor > 0, s.factor.isFinite, !out.contains(where: { abs($0.1.scale.factor - s.factor) < 1e-12 * max(1, s.factor) }) else { return }
            out.append((at, Found(text: words.trimmingCharacters(in: .whitespacesAndNewlines), scale: s)))
        }
        // Ratio notes.
        if let re = try? NSRegularExpression(pattern: #"(?i)(scale\s*[\:=]?\s*)?(?<![\d.\:])1\s*\:\s*(\d{1,6})(?![\d\:]|[.,]\d)"#) {
            for m in re.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
                guard let n = Int(ns.substring(with: m.range(at: 2))), n >= 1 else { continue }
                let labelled = m.range(at: 1).location != NSNotFound
                guard labelled || common.contains(n) else { continue }
                let perPoint = Double(n) * Measurement.pointsPerUnit("pt") / Measurement.pointsPerUnit(metricUnit)
                add(m.range.location, ns.substring(with: m.range), MeasureScale(ratio: "1:\(n)", factor: perPoint, unit: metricUnit, precision: precision))
            }
        }
        // Inch-to-feet notes: 1/4" = 1'-0", 3/32" = 1'0", 1" = 20', 1 1/2" = 1'-0".
        let inch = #"(?:"|”|″|''|\s?in\.?)"#, foot = #"(?:'|’|′|\s?ft\.?)"#
        if let re = try? NSRegularExpression(pattern: #"(\d+\s+\d+/\d+|\d+/\d+|\d+(?:\.\d+)?)\s*"# + inch + #"\s*=\s*(\d+(?:\.\d+)?)\s*"# + foot + #"(?:\s*-?\s*(\d+(?:\.\d+)?)\s*"# + inch + ")?") {
            for m in re.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
                guard let paper = number(ns.substring(with: m.range(at: 1))), paper > 0, let ft = Double(ns.substring(with: m.range(at: 2))) else { continue }
                let inches = m.range(at: 3).location != NSNotFound ? Double(ns.substring(with: m.range(at: 3))) ?? 0 : 0
                let real = ft + inches / 12
                guard real > 0 else { continue }
                let words = ns.substring(with: m.range)
                var s = Measurement.scale(paper: paper, paperUnit: "in", real: real, realUnit: "ft", precision: precision)
                s.ratio = words.trimmingCharacters(in: .whitespaces)
                add(m.range.location, words, s)
            }
        }
        // Plain notes: 1 cm = 2 m, 10 mm = 1 m.
        let units = "mm|cm|m|km|in|ft|yd|mi"
        if let re = try? NSRegularExpression(pattern: #"(?<![\w.])(\d+(?:[.,]\d+)?)\s*(mm|cm|in)\s*=\s*(\d+(?:[.,]\d+)?)\s*("# + units + #")\b"#) {
            for m in re.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
                guard let p = number(ns.substring(with: m.range(at: 1))), let r = number(ns.substring(with: m.range(at: 3))), p > 0, r > 0 else { continue }
                let s = Measurement.scale(paper: p, paperUnit: ns.substring(with: m.range(at: 2)), real: r, realUnit: ns.substring(with: m.range(at: 4)), precision: precision)
                add(m.range.location, ns.substring(with: m.range), s)
            }
        }
        return out.sorted { $0.0 < $1.0 }.map(\.1)
    }

    /// Scales offered next to the user's own (the four the products mapped ship with).
    public static var presets: [MeasureScale] {
        var a = Measurement.scale(paper: 0.125, paperUnit: "in", real: 1, realUnit: "ft-in", precision: 2); a.ratio = "1/8\" = 1'-0\""
        var b = Measurement.scale(paper: 0.25, paperUnit: "in", real: 1, realUnit: "ft-in", precision: 2); b.ratio = "1/4\" = 1'-0\""
        let c = Measurement.scale(paper: 1, paperUnit: "mm", real: 1, realUnit: "m", precision: 2)
        let d = Measurement.scale(paper: 1, paperUnit: "cm", real: 100, realUnit: "m", precision: 2)
        return [a, b, c, d]
    }

    /// A scale typed by hand: "1:50", "1/4\" = 1'-0\"", "1 cm = 2 m" (nil when it isn't one).
    public static func typed(_ text: String, metricUnit: String = "m", precision: Int = 2) -> MeasureScale? {
        let t = text.trimmingCharacters(in: .whitespaces)
        return find(in: t.contains(":") ? "scale " + t : t, metricUnit: metricUnit, precision: precision).first?.scale
    }

    /// "1 1/2", "3/32", "0.25", "2,5" as a number.
    static func number(_ s: String) -> Double? {
        let t = s.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".")
        let parts = t.split(separator: " ")
        if parts.count == 2, let w = Double(parts[0]), let f = number(String(parts[1])) { return w + f }
        if t.contains("/") {
            let f = t.split(separator: "/")
            guard f.count == 2, let a = Double(f[0]), let b = Double(f[1]), b != 0 else { return nil }
            return a / b
        }
        return Double(t)
    }
}
