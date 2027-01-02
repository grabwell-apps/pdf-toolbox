import Foundation
import PDFKit

/// One comparison of two documents, as the Compare window, batch compare and the command line run it: text for
/// pages without any first (when asked), then text and content, what the pages look like, or both.
public struct CompareJob {
    public var old: Data, new: Data
    public var oldPassword: String?, newPassword: String?
    public var settings: CompareSettings
    /// Recognises text for pages without any; nil = the files' own text only.
    public var engine: OCREngine?
    public var ocrOptions = OCRProcessor.Options()
    public var producer = "Compare"

    public enum Outcome {
        /// Both documents as compared (with recognised text added), the result and a note for the user.
        case done(Data, Data, DocumentCompare.Result, String?)
        case stopped
        case failed(String)
    }

    public init(old: Data, new: Data, oldPassword: String? = nil, newPassword: String? = nil, settings: CompareSettings, engine: OCREngine? = nil) {
        self.old = old; self.new = new; self.oldPassword = oldPassword; self.newPassword = newPassword; self.settings = settings; self.engine = engine
    }

    public func run(stopped: () -> Bool = { false }) -> Outcome {
        var a = old, b = new
        var note: String?
        if let engine, settings.scanText != .fileOnly {
            var o = ocrOptions
            o.mode = settings.scanText == .always ? .redoAll : .skipText
            o.addTextLayer = true; o.straightenPages = false
            for (i, pw) in [(0, oldPassword), (1, newPassword)] {
                if stopped() { return .stopped }
                let d = i == 0 ? a : b
                guard let f = try? PDFFile(data: d) else { continue }
                if f.needsPassword, let pw { f.authenticate(password: pw) }
                if settings.scanText == .automatic, OCRProcessor.pagesWithText(d, password: pw).count == f.pageCount { continue }
                if let made = try? OCRProcessor.makeSearchable(f, data: d, password: pw, options: o, engine: engine, producer: producer, progress: { _, _ in !stopped() }) {
                    if i == 0 { a = made.data } else { b = made.data }
                } else { note = L("Text couldn’t be recognised on some pages.") }
            }
        } else if settings.scanText != .fileOnly { note = L("Text recognition isn’t available for the chosen languages.") }
        if stopped() { return .stopped }
        guard let da = PDFDocument(data: a), let db = PDFDocument(data: b) else { return .failed(L("A document couldn’t be opened.")) }
        if da.isLocked, let pw = oldPassword { da.unlock(withPassword: pw) }
        if db.isLocked, let pw = newPassword { db.unlock(withPassword: pw) }
        if da.isLocked || db.isLocked { return .failed(L("A document needs its password to be opened.")) }
        let fa = try? PDFFile(data: a), fb = try? PDFFile(data: b)
        if let fa, fa.needsPassword, let pw = oldPassword { fa.authenticate(password: pw) }
        if let fb, fb.needsPassword, let pw = newPassword { fb.authenticate(password: pw) }
        var r = DocumentCompare.compare(old: da, new: db, oldFile: fa, newFile: fb, options: settings.options)
        if stopped() { return .stopped }
        if settings.mode == .visual { r.changes.removeAll { ![.pageInserted, .pageDeleted].contains($0.kind) } }
        if settings.mode != .text, let ga = PageRender.document(a, password: oldPassword), let gb = PageRender.document(b, password: newPassword) {
            VisualCompare.add(VisualCompare.compare(old: ga, new: gb, pairs: r.pagePairs, settings: settings.visualInForce), to: &r)
        }
        if stopped() { return .stopped }
        return .done(a, b, r, note)
    }

    /// One page per page pair: old in red, new in blue, both in black (T-A13.10, T-A13.37).
    public static func overlay(old a: Data, new b: Data, oldPassword: String? = nil, newPassword: String? = nil, pairs: [(old: Int, new: Int)]) -> Data? {
        guard let ga = PageRender.document(a, password: oldPassword), let gb = PageRender.document(b, password: newPassword), !pairs.isEmpty else { return nil }
        let data = NSMutableData()
        guard let consumer = CGDataConsumer(data: data as CFMutableData), let ctx = CGContext(consumer: consumer, mediaBox: nil, nil) else { return nil }
        var made = 0
        for p in pairs {
            guard let img = VisualCompare.overlay(old: ga, new: gb, oldPage: p.old, newPage: p.new, scale: 2),
                  let page = gb.page(at: p.new + 1) else { continue }
            var box = page.getBoxRect(.cropBox); box.origin = .zero
            ctx.beginPage(mediaBox: &box)
            ctx.interpolationQuality = .high
            ctx.draw(img, in: box)
            ctx.endPage()
            made += 1
        }
        ctx.closePDF()
        return made > 0 ? data as Data : nil
    }
}
