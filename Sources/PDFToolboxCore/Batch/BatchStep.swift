import Foundation

/// One operation of a batch run or an automation (T-A14.2, T-A14.47). Each maps onto a tool of the app; passwords
/// are never stored in a step (they come from the run, asked when it starts).
public enum BatchStep: Equatable, Sendable {
    case compress(PDFOptimizer.Options)
    case makeSearchable(OCRProcessor.Options)
    /// Pages as typed ("" = every page), turned by 90, 180 or 270 degrees.
    case rotate(degrees: Int, pages: String)
    case deletePages(String)
    case keepPages(String)
    case reversePages
    case pageMark(PageMark)
    case removePageMarks
    case metadata(MetadataEdit)
    case removeHidden(Set<DocumentSanitizer.Kind>)
    case flattenComments
    case removeComments
    case standard(StandardsConvert.Options)
    /// Passwords from the run (`BatchContext.newPasswords`).
    case protect(Protection.Settings)
    /// Only for files opened with the permissions (owner) password.
    case removeProtection
    case split(everyPages: Int)
    /// Writes another format; must be the last step.
    case export(BatchExport)
    case repair
    /// Stops before each file with a message until the user continues (an instruction step with Pause, T-A14.45).
    case pause(String)

    /// Document properties set by a step; nil leaves a field as it is. Text may use the name-template fields
    /// ({name}, {date}…).
    public struct MetadataEdit: Codable, Equatable, Sendable {
        public var title: String?
        public var author: String?
        public var subject: String?
        public var keywords: String?
        public var clearAll = false
        public init() {}
    }

    /// The step's kind as stored in automation files.
    public var kind: String {
        switch self {
        case .compress: "compress"
        case .makeSearchable: "ocr"
        case .rotate: "rotate"
        case .deletePages: "deletePages"
        case .keepPages: "keepPages"
        case .reversePages: "reversePages"
        case .pageMark: "pageMark"
        case .removePageMarks: "removePageMarks"
        case .metadata: "metadata"
        case .removeHidden: "removeHidden"
        case .flattenComments: "flattenComments"
        case .removeComments: "removeComments"
        case .standard: "standard"
        case .protect: "protect"
        case .removeProtection: "removeProtection"
        case .split: "split"
        case .export: "export"
        case .repair: "repair"
        case .pause: "pause"
        }
    }

    /// What the step's result is called in output names ({tool}).
    public var suffix: String {
        switch self {
        case .compress: L("compressed")
        case .makeSearchable: L("searchable")
        case .rotate: L("rotated")
        case .deletePages, .keepPages: L("pages")
        case .reversePages: L("reversed")
        case .pageMark(let m): m.kind == .watermark ? L("watermarked") : L("marked")
        case .removePageMarks: L("unmarked")
        case .metadata: L("properties")
        case .removeHidden: L("sanitised")
        case .flattenComments: L("flattened")
        case .removeComments: L("no comments")
        case .standard: L("archive")
        case .protect: L("locked")
        case .removeProtection: L("unlocked")
        case .split: L("part")
        case .export(let e): e.format.rawValue
        case .repair: L("repaired")
        case .pause: L("processed")
        }
    }

    /// A line for lists and logs.
    public var title: String {
        switch self {
        case .compress: L("Reduce File Size")
        case .makeSearchable: L("Make Searchable (OCR)")
        case .rotate(let d, let p): String(format: L("Rotate %d° (%@)"), d, p.isEmpty ? L("all pages") : p)
        case .deletePages(let p): String(format: L("Delete Pages %@"), p)
        case .keepPages(let p): String(format: L("Keep Only Pages %@"), p)
        case .reversePages: L("Reverse Page Order")
        case .pageMark(let m):
            switch m.kind {
            case .watermark: L("Add Watermark")
            case .background: L("Add Background")
            case .pageNumbers: L("Add Page Numbers")
            case .bates: L("Add Bates Numbers")
            case .lineNumbers: L("Add Line Numbers")
            default: L("Add Header & Footer")
            }
        case .removePageMarks: L("Remove Watermarks, Headers and Footers")
        case .metadata: L("Set Document Properties")
        case .removeHidden: L("Remove Hidden Information")
        case .flattenComments: L("Flatten Comments")
        case .removeComments: L("Remove All Comments")
        case .standard(let o): o.standard.map { String(format: L("Convert to %@"), $0.title) } ?? L("Convert to PDF/A")
        case .protect: L("Protect with a Password")
        case .removeProtection: L("Remove Protection")
        case .split(let n): String(format: L("Split Every %d Pages"), n)
        case .export(let e): String(format: L("Export as %@"), e.format.title)
        case .repair: L("Repair")
        case .pause(let t): String(format: L("Pause: %@"), t.isEmpty ? L("(no message)") : String(t.prefix(40)))
        }
    }

    /// Steps that change the PDF (and so would break a signature).
    public var modifies: Bool {
        switch self { case .export, .pause: false; default: true }
    }
}

/// Formats a batch can write besides PDF.
public struct BatchExport: Codable, Equatable, Sendable {
    public enum Format: String, Codable, CaseIterable, Sendable {
        case docx, xlsx, pptx, txt, rtf, epub, xml, png, jpeg, tiff
        public var title: String {
            switch self {
            case .docx: "Word"
            case .xlsx: "Excel"
            case .pptx: "PowerPoint"
            case .txt: L("Text")
            case .rtf: "RTF"
            case .epub: "EPUB"
            case .xml: "XML"
            case .png: "PNG"
            case .jpeg: "JPEG"
            case .tiff: "TIFF"
            }
        }
        public var fileExtension: String { self == .jpeg ? "jpg" : self == .tiff ? "tif" : rawValue }
        public var isPicture: Bool { [.png, .jpeg, .tiff].contains(self) }
    }
    public var format: Format
    public var dpi: Double = 150
    public init(_ format: Format) { self.format = format }
}

// MARK: storing steps

extension BatchStep: Codable {
    private enum Keys: String, CodingKey { case kind, settings }
    public struct UnknownStep: Error { public let kind: String }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        let kind = try c.decode(String.self, forKey: .kind)
        func s<T: Decodable>(_ t: T.Type) throws -> T { try c.decode(T.self, forKey: .settings) }
        switch kind {
        case "compress": self = .compress(try s(PDFOptimizer.Options.self))
        case "ocr": self = .makeSearchable(try s(OCRProcessor.Options.self))
        case "rotate": let r = try s(Rotate.self); self = .rotate(degrees: r.degrees, pages: r.pages)
        case "deletePages": self = .deletePages(try s(String.self))
        case "keepPages": self = .keepPages(try s(String.self))
        case "reversePages": self = .reversePages
        case "pageMark": self = .pageMark(try s(PageMark.self))
        case "removePageMarks": self = .removePageMarks
        case "metadata": self = .metadata(try s(MetadataEdit.self))
        case "removeHidden": self = .removeHidden(try s(Set<DocumentSanitizer.Kind>.self))
        case "flattenComments": self = .flattenComments
        case "removeComments": self = .removeComments
        case "standard": self = .standard(try s(StandardsConvert.Options.self))
        case "protect": self = .protect(try s(Protection.Settings.self))
        case "removeProtection": self = .removeProtection
        case "split": self = .split(everyPages: try s(Int.self))
        case "export": self = .export(try s(BatchExport.self))
        case "repair": self = .repair
        case "pause": self = .pause(try s(String.self))
        default: throw UnknownStep(kind: kind)
        }
    }
    private struct Rotate: Codable { var degrees: Int; var pages: String }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Keys.self)
        try c.encode(kind, forKey: .kind)
        switch self {
        case .compress(let o): try c.encode(o, forKey: .settings)
        case .makeSearchable(let o): try c.encode(o, forKey: .settings)
        case .rotate(let d, let p): try c.encode(Rotate(degrees: d, pages: p), forKey: .settings)
        case .deletePages(let p), .keepPages(let p): try c.encode(p, forKey: .settings)
        case .pageMark(let m): try c.encode(m, forKey: .settings)
        case .metadata(let m): try c.encode(m, forKey: .settings)
        case .removeHidden(let k): try c.encode(k.sorted { $0.rawValue < $1.rawValue }, forKey: .settings)
        case .standard(let o): try c.encode(o, forKey: .settings)
        case .protect(let o): try c.encode(o, forKey: .settings)
        case .split(let n): try c.encode(n, forKey: .settings)
        case .pause(let t): try c.encode(t, forKey: .settings)
        case .export(let e): try c.encode(e, forKey: .settings)
        case .reversePages, .removePageMarks, .flattenComments, .removeComments, .removeProtection, .repair: break
        }
    }
}
