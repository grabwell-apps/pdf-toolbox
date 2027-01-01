import CoreGraphics

/// Window › Cascade, Tile Horizontally and Tile Vertically (T-A1.88): where each document window goes on the
/// screen's visible area.
public enum WindowArrangement: String, CaseIterable, Sendable {
    case cascade, tileHorizontally, tileVertically

    /// Frames for `count` windows inside `area` (AppKit coordinates, origin at the lower left).
    /// Cascade: windows two thirds of the area, each one step down and right of the last.
    /// Tile horizontally: windows stacked one above another, full width. Tile vertically: side by side, full height.
    public func frames(count: Int, in area: CGRect, step: CGFloat = 26) -> [CGRect] {
        guard count > 0, area.width > 0, area.height > 0 else { return [] }
        switch self {
        case .cascade:
            let w = max(area.width * 2 / 3, min(area.width, 480)), h = max(area.height * 2 / 3, min(area.height, 360))
            let maxSteps = max(1, Int(min((area.width - w) / step, (area.height - h) / step)) + 1)
            return (0..<count).map { i in
                let k = CGFloat(i % maxSteps)
                return CGRect(x: area.minX + k * step, y: area.maxY - h - k * step, width: w, height: h)
            }
        case .tileHorizontally:
            let h = area.height / CGFloat(count)
            return (0..<count).map { i in CGRect(x: area.minX, y: area.maxY - h * CGFloat(i + 1), width: area.width, height: h) }
        case .tileVertically:
            let w = area.width / CGFloat(count)
            return (0..<count).map { i in CGRect(x: area.minX + w * CGFloat(i), y: area.minY, width: w, height: area.height) }
        }
    }
}
