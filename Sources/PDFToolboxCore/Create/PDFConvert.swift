import Foundation
import AppKit
import PDFKit

extension PDFCreate {
    static let pageBreakMarker = "\u{E00F}GPDF-PAGE-BREAK\u{E00F}"

    /// HTML laid out on pages by the system's HTML reader (call on the main thread). Scripts never run; pictures and
    /// styles from the internet are left out unless allowed. CSS page breaks start new pages; headings become
    /// bookmarks; links stay links.
    public static func html(_ html: String, layout l: TextLayout = TextLayout(), info: DocumentInfo = DocumentInfo(), allowRemote: Bool = false) throws -> Data {
        var s = Sanitizer.clean(html, allowRemote: allowRemote)
        s = s.replacingOccurrences(of: #"<div[^>]*page-break-(after|before)\s*:\s*always[^>]*>\s*</div>"#, with: "<p>\(pageBreakMarker)</p>", options: [.regularExpression, .caseInsensitive])
        s = s.replacingOccurrences(of: #"(<[a-z0-9]+[^>]*style\s*=\s*["'][^"']*page-break-before\s*:\s*always[^>]*>)"#, with: "<p>\(pageBreakMarker)</p>$1", options: [.regularExpression, .caseInsensitive])
        let (attr, _) = try richText(Data(s.utf8), kind: .html)
        let m = NSMutableAttributedString(attributedString: attr)
        // A page break becomes a container break: the next column (one column: the next page).
        var r = (m.string as NSString).range(of: pageBreakMarker)
        while r.location != NSNotFound {
            m.replaceCharacters(in: r, with: "\u{0C}")
            r = (m.string as NSString).range(of: pageBreakMarker)
        }
        if m.string.hasPrefix("\u{0C}") { m.deleteCharacters(in: NSRange(location: 0, length: 1)) }
        var i = info
        if i.title.isEmpty, let t = html.range(of: #"(?<=<title>)[^<]*(?=</title>)"#, options: [.regularExpression, .caseInsensitive]) {
            i.title = String(html[t]).trimmingCharacters(in: .whitespacesAndNewlines)
            i.title = (try? NSAttributedString(data: Data(i.title.utf8), options: [.documentType: NSAttributedString.DocumentType.html, .characterEncoding: String.Encoding.utf8.rawValue], documentAttributes: nil).string) ?? i.title
        }
        return attributed(m, layout: l, info: i)
    }

    public static func markdown(_ md: String, options o: Markdown.Options = Markdown.Options(), layout l: TextLayout = TextLayout(), info: DocumentInfo = DocumentInfo()) throws -> Data {
        var i = info
        if i.title.isEmpty { i.title = o.title.isEmpty ? (Markdown.firstHeading(md) ?? "") : o.title }
        return try html(Markdown.document(md, options: o), layout: l, info: i, allowRemote: o.allowRemoteContent)
    }

    /// An e-mail message: header fields, body and the list of attachments; with `embedAttachments` the attached files
    /// travel inside the PDF too.
    public static func email(_ data: Data, layout l: TextLayout = TextLayout(), info: DocumentInfo = DocumentInfo(), allowRemote: Bool = false,
                             embedAttachments: Bool = true) throws -> Data {
        let m: MailMessage
        do { m = try MailMessage.parse(data) } catch { throw PageToolError.invalid(L("This file isn't an e-mail message that can be read.")) }
        var i = info
        if i.title.isEmpty { i.title = m.subject }
        if i.author.isEmpty, let from = m.header("From") { i.author = from }
        var pdf = try html(m.htmlDocument(allowRemote: allowRemote), layout: l, info: i, allowRemote: allowRemote)
        let files = m.attachments.filter { !$0.inline }
        if embedAttachments, !files.isEmpty {
            pdf = try attach(files.map { PDFComposer.NewAttachment(name: $0.name, data: $0.data, mimeType: $0.mimeType) }, to: pdf, producer: info.producer)
        }
        return pdf
    }

    public static func epub(_ data: Data, layout l: TextLayout = TextLayout(), info: DocumentInfo = DocumentInfo()) throws -> Data {
        let book = try EPUBReader.read(data)
        var i = info
        if i.title.isEmpty { i.title = book.title }
        if i.author.isEmpty { i.author = book.author }
        return try html(book.html, layout: l, info: i)
    }

    /// An SVG drawing as one vector page sized like the drawing (A4 when it gives no size).
    public static func svg(_ data: Data, info: DocumentInfo = DocumentInfo()) throws -> Data {
        guard let image = NSImage(data: data), image.isValid else { throw PageToolError.invalid(L("This SVG drawing can't be read.")) }
        var size = image.size
        if size.width < 1 || size.height < 1 { size = PaperSize.a4.size }
        let out = NSMutableData()
        var box = CGRect(origin: .zero, size: size)
        let ctx = CGContext(consumer: CGDataConsumer(data: out as CFMutableData)!, mediaBox: &box, auxiliary(info))!
        ctx.beginPDFPage(nil)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
        image.draw(in: box)
        NSGraphicsContext.restoreGraphicsState()
        ctx.endPDFPage(); ctx.closePDF()
        return finish(out as Data, info: info)
    }

    /// Files embedded in an existing PDF (attaching the source file, e-mail attachments, PDF/A-3 data).
    public static func attach(_ files: [PDFComposer.NewAttachment], to pdf: Data, producer: String) throws -> Data {
        let f = try PDFFile(data: pdf)
        let c = PDFComposer.wholeDocument(f, producer: producer)
        c.newAttachments = files
        return try c.write()
    }

    // MARK: Any file

    public struct ConvertOptions {
        public var layout = TextLayout()
        public var text = TextOptions()
        public var csv = CSVOptions()
        public var images = ImageLayout()
        public var markdown = Markdown.Options()
        public var allowRemoteContent = false
        public var embedMailAttachments = true
        public var info = DocumentInfo()
        /// Runs the installed office apps for Office and iWork files (nil = only macOS's own reader for Word and
        /// OpenDocument text).
        public weak var officeHost: OfficeHost?
        /// Only this app (nil = the first that works).
        public var officeRoute: OfficeConvert.Route?
        public var workFolder = FileManager.default.temporaryDirectory.appendingPathComponent("PDFToolboxOffice", isDirectory: true)
        public init() {}
    }

    /// One file to PDF by its kind. Office files are not handled here (they go to the office app installed); a ZIP
    /// gives one PDF per file inside it. Returns the PDFs made (name → data) and the names that could not be converted.
    public static func convert(name: String, data: Data, options o: ConvertOptions = ConvertOptions()) throws -> [(name: String, data: Data)] {
        let ext = (name as NSString).pathExtension.lowercased()
        let base = (name as NSString).deletingPathExtension
        var info = o.info
        if info.title.isEmpty { info.title = base }
        func one(_ d: Data) -> [(String, Data)] { [(base + ".pdf", d)] }
        switch kind(forExtension: ext) {
        case .pdf: return [(name, data)]
        case .image:
            var i = info; i.title = o.info.title
            return one(try images([ImageInput(name: name, data: data)], layout: o.images, info: i).data)
        case .text: return one(text(decodeText(data), options: o.text, layout: o.layout, info: info))
        case .markdown:
            var mo = o.markdown; mo.allowRemoteContent = o.allowRemoteContent || mo.allowRemoteContent
            var i = info; if o.info.title.isEmpty { i.title = "" }
            return one(try markdown(decodeText(data), options: mo, layout: o.layout, info: i))
        case .csv:
            var co = o.csv
            if ext == "tsv", co.delimiter == nil { co.delimiter = "\t" }
            return one(try csv(decodeText(data), options: co, setup: o.layout.setup, info: info))
        case .rtf:
            let (a, setup) = try richText(data, kind: ext == "rtfd" ? .rtfd : .rtf)
            var l = o.layout; if let setup { l.setup = setup }
            return one(attributed(a, layout: l, info: info))
        case .html:
            if ext == "webarchive" {
                let (a, _) = try richText(data, kind: .webArchive)
                return one(attributed(a, layout: o.layout, info: info))
            }
            var i = info; if o.info.title.isEmpty { i.title = "" }
            let page = try html(decodeText(data), layout: o.layout, info: i, allowRemote: o.allowRemoteContent)
            return one(page)
        case .email:
            if ext == "msg" { throw PageToolError.invalid(L("Outlook .msg messages can't be read yet. Save the message as .eml from your mail app and convert that.")) }
            var i = info; if o.info.title.isEmpty { i.title = "" }
            return one(try email(data, layout: o.layout, info: i, allowRemote: o.allowRemoteContent, embedAttachments: o.embedMailAttachments))
        case .epub:
            var i = info; if o.info.title.isEmpty { i.title = "" }
            return one(try epub(data, layout: o.layout, info: i))
        case .svg: return one(try svg(data, info: info))
        case .zip:
            var out: [(String, Data)] = []
            for e in try ZipArchive.read(data) where !e.name.hasSuffix("/") && !e.name.hasPrefix("__MACOSX/") && !(e.name as NSString).lastPathComponent.hasPrefix(".") {
                let k = kind(forExtension: (e.name as NSString).pathExtension)
                guard k != .unsupported, k != .office, k != .zip else { continue }
                if let made = try? convert(name: (e.name as NSString).lastPathComponent, data: e.data, options: o) { out += made }
            }
            guard !out.isEmpty else { throw PageToolError.invalid(L("No file in this archive could be converted.")) }
            return out
        case .office:
            var failure: OfficeConvert.Failure = .noApp(ext)
            if let host = o.officeHost {
                let fm = FileManager.default
                let folder = o.workFolder.appendingPathComponent(UUID().uuidString, isDirectory: true)
                try fm.createDirectory(at: folder, withIntermediateDirectories: true)
                defer { try? fm.removeItem(at: folder) }
                let input = folder.appendingPathComponent((name as NSString).lastPathComponent)
                try data.write(to: input)
                switch OfficeConvert.convert(input, host: host, only: o.officeRoute, workFolder: folder) {
                case .success(let r): return one(r.data)
                case .failure(let f): failure = f
                }
            }
            // Word and OpenDocument text through macOS's own reader (a simpler layout) when no app could do it.
            if !failure.isPermission, ["doc", "docx", "odt"].contains(ext), let (a, setup) = try? richText(data, kind: ext == "doc" ? .doc : ext == "odt" ? .odt : .docx) {
                var l = o.layout; if let setup { l.setup = setup }
                return one(attributed(a, layout: l, info: info))
            }
            throw failure
        case .unsupported: throw PageToolError.invalid(String(format: L("“%@” is a kind of file that can't be converted to PDF."), name))
        }
    }
}

extension PaperSize { var size: CGSize { CGSize(width: width, height: height) } }
