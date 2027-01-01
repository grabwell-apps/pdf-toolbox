import Foundation

/// How pages are laid out in a document window (map rows T-A1.13, T-A1.16).
public enum PageLayout: String, Codable, CaseIterable, Sendable {
    case singlePage, continuous, twoPages, twoPagesContinuous, twoPagesCover, twoPagesCoverContinuous, horizontal
    public var title: String {
        switch self {
        case .singlePage: return L("Single Page")
        case .continuous: return L("Continuous")
        case .twoPages: return L("Two Pages")
        case .twoPagesContinuous: return L("Two Pages Continuous")
        case .twoPagesCover: return L("Two Pages with Cover")
        case .twoPagesCoverContinuous: return L("Two Pages Continuous with Cover")
        case .horizontal: return L("Horizontal Scrolling")
        }
    }
    /// Whether facing pages start with page 1 alone (a book's cover).
    public var cover: Bool { self == .twoPagesCover || self == .twoPagesCoverContinuous }
    public var twoUp: Bool { [.twoPages, .twoPagesContinuous, .twoPagesCover, .twoPagesCoverContinuous].contains(self) }
    public var continuous: Bool { [.continuous, .twoPagesContinuous, .twoPagesCoverContinuous, .horizontal].contains(self) }

    /// The layout a PDF asks for in its catalogue (/PageLayout), if any.
    public static func fromDocument(_ name: String?) -> PageLayout? {
        switch name {
        case "SinglePage": return .singlePage
        case "OneColumn": return .continuous
        case "TwoPageLeft": return .twoPages
        case "TwoColumnLeft": return .twoPagesContinuous
        case "TwoPageRight": return .twoPagesCover
        case "TwoColumnRight": return .twoPagesCoverContinuous
        default: return nil
        }
    }
}

/// Zoom commands (T-A1.14).
public enum ZoomMode: String, Codable, CaseIterable, Sendable {
    case actualSize, fitPage, fitWidth, fitHeight, custom
    public var title: String {
        switch self {
        case .actualSize: return L("Actual Size")
        case .fitPage: return L("Fit Page")
        case .fitWidth: return L("Fit Width")
        case .fitHeight: return L("Fit Height")
        case .custom: return L("Custom")
        }
    }
    /// Scale factor that fits a page of `page` size into `view` (points), for the fit modes.
    public static func scale(_ mode: ZoomMode, page: CGSize, view: CGSize, margin: CGFloat = 12) -> CGFloat? {
        guard page.width > 0, page.height > 0 else { return nil }
        let w = max(1, view.width - margin * 2) / page.width
        let h = max(1, view.height - margin * 2) / page.height
        switch mode {
        case .actualSize: return 1
        case .fitPage: return min(w, h)
        case .fitWidth: return w
        case .fitHeight: return h
        case .custom: return nil
        }
    }
    /// Steps used by Zoom In / Zoom Out.
    public static let steps: [CGFloat] = [0.1, 0.25, 0.33, 0.5, 0.67, 0.75, 0.9, 1, 1.1, 1.25, 1.5, 1.75, 2, 2.5, 3, 4, 6, 8, 12, 16, 24, 32, 64]
    public static func next(after s: CGFloat, zoomIn: Bool) -> CGFloat {
        if zoomIn { return steps.first(where: { $0 > s + 0.001 }) ?? steps.last! }
        return steps.last(where: { $0 < s - 0.001 }) ?? steps.first!
    }
}

/// The page number shown over the page (T-A1.30).
public enum PageIndicator: String, Codable, CaseIterable, Sendable {
    case always, automatic, never
    public var title: String {
        switch self { case .always: return L("Always"); case .automatic: return L("While scrolling"); case .never: return L("Never") }
    }
    /// Seconds the indicator stays after scrolling stops, in automatic mode (our choice; the originals don't say).
    public static let fadeDelay: TimeInterval = 1.5
}
