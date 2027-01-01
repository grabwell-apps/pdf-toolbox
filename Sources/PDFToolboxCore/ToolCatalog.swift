import Foundation

/// The tools of the Tools window (T-A15.2), grouped by category. Each tool names the milestone that builds it;
/// the window shows only tools that are built (`available`), so nothing is a dead button.
public struct ToolInfo: Identifiable, Equatable, Sendable {
    public enum Category: String, CaseIterable, Sendable {
        case view, organise, optimise, convert, edit, protect, sign, review
        public var title: String {
            switch self {
            case .view: return L("View and Read"); case .organise: return L("Organise Pages"); case .optimise: return L("Optimise")
            case .convert: return L("Convert"); case .edit: return L("Edit and Mark"); case .protect: return L("Protect and Redact")
            case .sign: return L("Fill and Sign"); case .review: return L("Review and Compare")
            }
        }
    }
    public let id: String
    public let title: String
    public let summary: String
    public let category: Category
    /// SF Symbol name for the tile.
    public let symbol: String
    public let milestone: Int
    /// Extra words command search should match.
    public let keywords: [String]
}

public enum ToolCatalog {
    /// The highest milestone built into this version.
    public static var builtMilestone = 1

    public static let all: [ToolInfo] = [
        t("open", "Open PDF", "View, search, print and read PDFs aloud.", .view, "doc.text.magnifyingglass", 1, ["view", "read"]),
        t("openURL", "Open from Web Address", "Download a PDF from a link and open it.", .view, "link", 1, ["url", "download"]),
        t("slideshow", "Slideshow", "Show a PDF full screen, one page at a time.", .view, "play.rectangle", 1, ["present", "presentation"]),
        t("merge", "Merge", "Combine PDFs into one, with bookmarks and a table of contents.", .organise, "square.stack.3d.up", 2, ["combine", "join"]),
        t("split", "Split", "Split by page count, bookmarks, size or text.", .organise, "scissors", 2, ["divide", "separate"]),
        t("extract", "Extract Pages", "Copy chosen pages into a new PDF.", .organise, "doc.on.doc", 2, []),
        t("organise", "Organise Pages", "Reorder, rotate, delete and insert pages.", .organise, "square.grid.3x3", 2, ["reorder", "rotate", "delete"]),
        t("nup", "Pages per Sheet and Booklet", "Put several pages on one sheet, or make a booklet.", .organise, "rectangle.split.2x2", 2, ["n-up", "booklet"]),
        t("protect", "Protect with Password", "Add an open password and choose permissions.", .protect, "lock", 3, ["encrypt", "password", "security"]),
        t("unlock", "Remove Password", "Remove protection when you know the password.", .protect, "lock.open", 3, ["decrypt"]),
        t("metadata", "Document Properties", "Edit title, author, keywords and other properties.", .edit, "info.circle", 3, ["metadata", "xmp"]),
        t("annotate", "Annotate", "Highlight, comment, draw and stamp.", .edit, "highlighter", 4, ["comment", "markup"]),
        t("forms", "Forms", "Fill in forms from a table, collect form data, or create form fields.", .sign, "list.bullet.rectangle", 5, ["fields", "fill"]),
        t("sign", "Sign", "Sign with a drawn signature or a certificate.", .sign, "signature", 6, ["signature", "certificate"]),
        t("ocr", "Recognise Text (OCR)", "Make scanned pages searchable.", .optimise, "text.viewfinder", 7, ["ocr", "scan"]),
        t("compress", "Compress", "Make PDFs smaller.", .optimise, "arrow.down.right.and.arrow.up.left", 7, ["reduce", "size", "optimise"]),
        t("watermark", "Watermark", "Add text or picture watermarks.", .edit, "drop", 8, []),
        t("pageNumbers", "Page Numbers, Headers and Footers", "Number pages and add headers, footers and Bates numbers.", .edit, "number", 8, ["bates", "header", "footer"]),
        t("toImages", "PDF to Images", "Save pages as PNG, JPEG, TIFF or HEIC.", .convert, "photo", 9, ["png", "jpg", "jpeg"]),
        t("fromImages", "Images to PDF", "Turn pictures and scans into a PDF.", .convert, "photo.on.rectangle", 9, []),
        t("toOffice", "PDF to Word, Excel or PowerPoint", "Convert PDFs into editable Office files.", .convert, "doc.richtext", 9, ["docx", "xlsx", "pptx", "word"]),
        t("fromOffice", "Office to PDF", "Convert Word, Excel, PowerPoint and other documents to PDF.", .convert, "doc.badge.arrow.up", 9, ["docx", "word"]),
        t("pdfa", "PDF/A and PDF/UA", "Make archive and accessible PDFs, and check them.", .convert, "archivebox", 9, ["archive"]),
        t("redact", "Redact", "Remove sensitive text and pictures for good.", .protect, "rectangle.fill.on.rectangle.fill", 10, ["redaction", "sanitize"]),
        t("compare", "Compare", "Show the differences between two PDFs.", .review, "rectangle.split.2x1", 11, ["diff"]),
        t("edit", "Edit Text and Images", "Change text and pictures on the page.", .edit, "character.cursor.ibeam", 12, []),
        t("batch", "Batch Actions", "Run a series of tools on many files, or watch a folder.", .review, "gearshape.2", 13, ["automate", "watch folder"]),
        t("ai", "Summarise and Ask", "Summarise or ask questions about a PDF, on this Mac.", .review, "sparkles", 14, ["ai", "summary", "translate"]),
        t("measure", "Measure and Takeoff", "Measure lengths, areas, volumes, counts and angles to scale, and total them up.", .review, "ruler", 15, ["scale", "quantity", "estimate", "area"]),
    ]

    static func t(_ id: String, _ title: String, _ summary: String, _ c: ToolInfo.Category, _ symbol: String, _ m: Int,
                  _ k: [String]) -> ToolInfo {
        ToolInfo(id: id, title: L(title), summary: L(summary), category: c, symbol: symbol, milestone: m, keywords: k)
    }

    public static var available: [ToolInfo] { all.filter { $0.milestone <= builtMilestone && !hidden.contains($0.id) } }
    /// Tools this Mac can't offer right now (the AI tools without an on-device model or with AI turned off).
    public static var hidden: Set<String> = []

    public static func grouped(_ tools: [ToolInfo] = available) -> [(ToolInfo.Category, [ToolInfo])] {
        ToolInfo.Category.allCases.compactMap { c in
            let t = tools.filter { $0.category == c }
            return t.isEmpty ? nil : (c, t)
        }
    }
}
