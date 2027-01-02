import Foundation

/// What the Make Searchable and Reduce File Size windows remember (the last choices become the next defaults).
public struct OCRSettings: Codable, Equatable, Sendable {
    /// The recognised text of a run as plain text: pages in order, one line per line, a blank line between pages.
    public static func plainText(_ lines: [Int: [OCRLine]]) -> String {
        lines.keys.sorted().map { (lines[$0] ?? []).map(\.text).joined(separator: "\n") }.joined(separator: "\n\n") + "\n"
    }
    /// A file name next to `url` that isn't taken: "Name.txt", then "Name 2.txt"…
    public static func freeURL(next url: URL, ext: String, exists: (URL) -> Bool = { FileManager.default.fileExists(atPath: $0.path) }) -> URL {
        let base = url.deletingPathExtension()
        var u = base.appendingPathExtension(ext)
        var n = 2
        while exists(u) { u = base.deletingLastPathComponent().appendingPathComponent("\(base.lastPathComponent) \(n)").appendingPathExtension(ext); n += 1 }
        return u
    }

    public var options = OCRProcessor.Options()
    /// Which Tesseract language data to download.
    public var pack: TessdataStore.Pack = .fast
    /// Offer "Make Searchable" on documents that look scanned.
    public var offerOnScans = true
    /// Also save the recognised text as a text file next to the document.
    public var saveTextFile = false
    /// Start the review of doubtful words when a run leaves some (T-A4.92).
    public var reviewAfterOCR = false
    /// Named sets of languages (T-A4.79) and area templates of the OCR workspace (T-A4.72).
    public var languageGroups: [OCRLanguageGroup] = []
    public var areaTemplates: [OCRAreaTemplate] = []
    /// The OCR workspace analyses and recognises pages as they are added (T-A4.66).
    public var workspaceAutoProcess = true
    public init() {}
    public init(from decoder: Decoder) throws {
        self.init()
        let c = try decoder.container(keyedBy: CodingKeys.self)
        if let v = try? c.decode(OCRProcessor.Options.self, forKey: .options) { options = v }
        if let v = try? c.decode(TessdataStore.Pack.self, forKey: .pack) { pack = v }
        if let v = try? c.decode(Bool.self, forKey: .offerOnScans) { offerOnScans = v }
        if let v = try? c.decode(Bool.self, forKey: .saveTextFile) { saveTextFile = v }
        if let v = try? c.decode(Bool.self, forKey: .reviewAfterOCR) { reviewAfterOCR = v }
        if let v = try? c.decode([OCRLanguageGroup].self, forKey: .languageGroups) { languageGroups = v }
        if let v = try? c.decode([OCRAreaTemplate].self, forKey: .areaTemplates) { areaTemplates = v }
        if let v = try? c.decode(Bool.self, forKey: .workspaceAutoProcess) { workspaceAutoProcess = v }
    }
}

public struct CompressSettings: Codable, Equatable, Sendable {
    public var preset: PDFOptimizer.Preset = .medium
    /// Custom settings, used when `custom` is on.
    public var options = PDFOptimizer.Options()
    public var custom = false
    /// Aim for a size instead of a preset (megabytes).
    public var targetMB: Double?
    /// Reduce files larger than this (megabytes) whenever they are saved, with these settings; nil = off. Only
    /// turned on when the user agrees (T-A3.59).
    public var reduceOnSaveAboveMB: Double?
    /// The offer to turn that on was answered "Not Now".
    public var reduceOnSaveDeclined = false
    public static let reduceOnSaveThresholdMB = 10.0
    public init() {}
    /// A preset's picture settings, with the clean-up list, black-and-white and scanned-page choices kept from
    /// `options` (the dialog shows those for every preset). Lossless never turns scans black and white or layered.
    public var effectiveOptions: PDFOptimizer.Options {
        if custom { return options }
        var o = PDFOptimizer.Options(preset: preset)
        o.removeMetadata = options.removeMetadata; o.removeThumbnails = options.removeThumbnails
        o.removePrivateData = options.removePrivateData; o.removeJavaScript = options.removeJavaScript
        o.removeAttachments = options.removeAttachments; o.removeAlternateImages = options.removeAlternateImages
        o.monochrome = options.monochrome
        o.subsetFonts = options.subsetFonts
        o.scans = preset == .lossless ? .keep : options.scans
        return o
    }
    public init(from decoder: Decoder) throws {
        self.init()
        let c = try decoder.container(keyedBy: CodingKeys.self)
        if let v = try? c.decode(PDFOptimizer.Preset.self, forKey: .preset) { preset = v }
        if let v = try? c.decode(PDFOptimizer.Options.self, forKey: .options) { options = v }
        if let v = try? c.decode(Bool.self, forKey: .custom) { custom = v }
        targetMB = try? c.decode(Double.self, forKey: .targetMB)
        reduceOnSaveAboveMB = try? c.decode(Double.self, forKey: .reduceOnSaveAboveMB)
        if let v = try? c.decode(Bool.self, forKey: .reduceOnSaveDeclined) { reduceOnSaveDeclined = v }
    }
}

/// What the Optimize Scanned Pages window remembers (T-A3.45). Defaults: layered compression where
/// it helps, straightening on, text recognition on.
public struct ScanOptimizeSettings: Codable, Equatable, Sendable {
    public var recognizeText = true
    public var scans: PDFOptimizer.ScanMode = .automatic
    public var monochrome: PDFOptimizer.Monochrome = .lossless
    /// Small size (0) ↔ high quality (1): background resolution and picture quality of layered pages.
    public var quality: Double = 0.5
    public var cleanup = ScanCleanup.Options()
    public init() {}

    /// The compression part: only scanned pages and black-and-white pictures change; other pictures stay.
    public var compression: PDFOptimizer.Options {
        var o = PDFOptimizer.Options()
        o.downsample = false; o.recompressJPEG = false
        o.removeThumbnails = false; o.removePrivateData = false; o.removeAlternateImages = false
        o.scans = scans; o.monochrome = monochrome
        let q = max(0, min(1, quality))
        o.scanBackgroundPPI = 72 + q * 128
        o.jpegQuality = 0.35 + q * 0.5
        return o
    }

    public init(from decoder: Decoder) throws {
        self.init()
        let c = try decoder.container(keyedBy: CodingKeys.self)
        if let v = try? c.decode(Bool.self, forKey: .recognizeText) { recognizeText = v }
        if let v = try? c.decode(PDFOptimizer.ScanMode.self, forKey: .scans) { scans = v }
        if let v = try? c.decode(PDFOptimizer.Monochrome.self, forKey: .monochrome) { monochrome = v }
        if let v = try? c.decode(Double.self, forKey: .quality) { quality = v }
        if let v = try? c.decode(ScanCleanup.Options.self, forKey: .cleanup) { cleanup = v }
    }
}
