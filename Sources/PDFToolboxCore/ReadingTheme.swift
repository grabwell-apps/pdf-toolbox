import Foundation

/// Page colours for reading (T-A1.59, T-A1.60). Only the view changes, never the file. Each theme is a colour matrix
/// applied to the rendered pages: out = M · (r, g, b) + bias, per channel, clamped to 0…1.
public enum ReadingTheme: String, Codable, CaseIterable, Sendable {
    case normal, dark, sepia, dimmed, invert, whiteOnBlack, yellowOnBlack, greenOnBlack, custom
    public var title: String {
        switch self {
        case .normal: return L("Normal")
        case .dark: return L("Dark (keeps colours)")
        case .sepia: return L("Sepia")
        case .dimmed: return L("Dimmed")
        case .invert: return L("Invert All")
        case .whiteOnBlack: return L("White on Black")
        case .yellowOnBlack: return L("Yellow on Black")
        case .greenOnBlack: return L("Green on Black")
        case .custom: return L("Custom Colours")
        }
    }

    static let lum = [0.2126, 0.7152, 0.0722]

    /// Row-major 3×3 matrix plus bias. `text` and `paper` are used by `.custom`. Nil for `.normal`.
    public func matrix(text: RGB = .black, paper: RGB = .white) -> (m: [Double], bias: [Double])? {
        switch self {
        case .normal: return nil
        case .dimmed: return ([0.8, 0, 0, 0, 0.8, 0, 0, 0, 0.8], [0, 0, 0])
        case .sepia: return ([0.354, 0.692, 0.170, 0.314, 0.617, 0.151, 0.245, 0.481, 0.118], [0.06, 0.04, 0])
        case .invert: return ([-1, 0, 0, 0, -1, 0, 0, 0, -1], [1, 1, 1])
        case .dark:
            // Brightness inverted, hue kept: invert, then turn the hue half way round (chroma reflected around
            // luminance). Works out to out = 1 + c − 2·luminance(c) per channel.
            var m: [Double] = []
            for i in 0..<3 { for j in 0..<3 { m.append((i == j ? 1 : 0) - 2 * Self.lum[j]) } }
            return (m, [1, 1, 1])
        case .whiteOnBlack: return Self.duotone(text: .white, paper: .black)
        case .yellowOnBlack: return Self.duotone(text: RGB(r: 1, g: 1, b: 0), paper: .black)
        case .greenOnBlack: return Self.duotone(text: RGB(r: 0.2, g: 1, b: 0.2), paper: .black)
        case .custom: return Self.duotone(text: text, paper: paper)
        }
    }

    /// Maps luminance onto the line from the text colour (dark input) to the paper colour (light input).
    static func duotone(text: RGB, paper: RGB) -> (m: [Double], bias: [Double]) {
        var m: [Double] = [], bias: [Double] = []
        for (t, p) in [(text.r, paper.r), (text.g, paper.g), (text.b, paper.b)] {
            m += lum.map { $0 * (p - t) }
            bias.append(t)
        }
        return (m, bias)
    }

    /// Applies the theme to one colour (tests and the preview swatch in Settings).
    public func apply(_ c: RGB, text: RGB = .black, paper: RGB = .white) -> RGB {
        guard let (m, b) = matrix(text: text, paper: paper) else { return c }
        func ch(_ i: Int) -> Double { min(1, max(0, m[i * 3] * c.r + m[i * 3 + 1] * c.g + m[i * 3 + 2] * c.b + b[i])) }
        return RGB(r: ch(0), g: ch(1), b: ch(2))
    }
}

public struct RGB: Codable, Equatable, Sendable {
    public var r: Double, g: Double, b: Double
    public init(r: Double, g: Double, b: Double) { self.r = r; self.g = g; self.b = b }
    public static let black = RGB(r: 0, g: 0, b: 0)
    public static let white = RGB(r: 1, g: 1, b: 1)
    public var luminance: Double { 0.2126 * r + 0.7152 * g + 0.0722 * b }
}
