import Foundation
import PDFKit

/// Export from PDF to other formats: reading the pages once and writing each format from them.
public enum PDFExport {
    /// The contents of the chosen pages (all when nil). `password` opens protected files.
    public static func contents(_ data: Data, password: String? = nil, pages: [Int]? = nil, images: Bool = true,
                                progress: ((Int, Int) -> Bool)? = nil) throws -> [PageContents] {
        let f = try PDFFile(data: data)
        if f.needsPassword { guard let pw = password, f.authenticate(password: pw) else { throw PageToolError.invalid(L("The password is needed to read this document.")) } }
        guard let doc = PDFDocument(data: data) else { throw PageToolError.invalid(L("No pages could be read.")) }
        if doc.isLocked, let pw = password { doc.unlock(withPassword: pw) }
        let list = (pages ?? Array(0..<f.pageCount)).filter { $0 >= 0 && $0 < f.pageCount }
        var out: [PageContents] = []
        for (k, i) in list.enumerated() {
            if let progress, !progress(k, list.count) { throw PageToolError.invalid(L("Stopped.")) }
            out.append(PageContentsReader.read(f, page: i, pdfPage: doc.page(at: i), images: images))
        }
        return out
    }

    public static func word(_ data: Data, password: String? = nil, pages: [Int]? = nil, rebuild: DocumentRebuilder.Options = .init(),
                            options: DOCXWriter.Options = .init(), progress: ((Int, Int) -> Bool)? = nil) throws -> Data {
        let c = try contents(data, password: password, pages: pages, images: options.images && rebuild.keepImages, progress: progress)
        var flow = DocumentRebuilder.rebuild(c, options: rebuild)
        if flow.title.isEmpty, let f = try? PDFFile(data: data), let t = f.resolve(f.info?["Title"]).textValue { flow.title = t }
        return DOCXWriter.write(flow, options: options)
    }

    /// How pages and tables are laid out on sheets (the choices other converters offer).
    public enum SheetLayout: String, Codable, CaseIterable, Sendable { case sheetPerPage, oneSheet, sheetPerTable }

    public static func excel(_ data: Data, password: String? = nil, pages: [Int]? = nil, layout: SheetLayout = .sheetPerPage,
                             progress: ((Int, Int) -> Bool)? = nil) throws -> Data {
        let c = try contents(data, password: password, pages: pages, images: false, progress: progress)
        var o = DocumentRebuilder.Options(); o.detectHeadersAndFooters = false; o.keepImages = false
        let flow = DocumentRebuilder.rebuild(c, options: o)
        var sheets: [Sheet]
        switch layout {
        case .sheetPerPage: sheets = SheetBuilder.sheets(c, flow: flow, onePerPage: true)
        case .oneSheet: sheets = SheetBuilder.sheets(c, flow: flow, onePerPage: false)
        case .sheetPerTable:
            sheets = []
            for (k, page) in flow.pages.enumerated() {
                for (n, b) in page.blocks.enumerated() {
                    guard case .table(let t) = b else { continue }
                    var single = PageContents(width: c[k].width, height: c[k].height)
                    single.lines = c[k].lines.filter { t.rect.insetBy(dx: -2, dy: -2).contains(CGPoint(x: $0.rect.midX, y: $0.rect.midY)) }
                    var s = SheetBuilder.sheet(single, tables: [t], name: String(format: L("Table %d"), sheets.count + 1))
                    if s.name.isEmpty { s.name = "\(n)" }
                    sheets.append(s)
                }
            }
            if sheets.isEmpty { sheets = SheetBuilder.sheets(c, flow: flow, onePerPage: true) }
        }
        return XLSXBook.write(sheets)
    }

    public static func powerPoint(_ data: Data, password: String? = nil, pages: [Int]? = nil, progress: ((Int, Int) -> Bool)? = nil) throws -> Data {
        let c = try contents(data, password: password, pages: pages, images: true, progress: progress)
        var flow = DocumentRebuilder.rebuild(c)
        if flow.title.isEmpty, let f = try? PDFFile(data: data), let t = f.resolve(f.info?["Title"]).textValue { flow.title = t }
        return PPTXWriter.write(flow, pages: c)
    }

    /// The flowing document for text-like formats, its title taken from the document info when the pages have none.
    public static func flow(_ data: Data, password: String? = nil, pages: [Int]? = nil, images: Bool = true, headersAndFooters: Bool = true,
                            progress: ((Int, Int) -> Bool)? = nil) throws -> (FlowDocument, [PageContents]) {
        let c = try contents(data, password: password, pages: pages, images: images, progress: progress)
        var o = DocumentRebuilder.Options(); o.keepImages = images; o.detectHeadersAndFooters = headersAndFooters
        var flow = DocumentRebuilder.rebuild(c, options: o)
        if let f = try? PDFFile(data: data) {
            if f.needsPassword, let pw = password { _ = f.authenticate(password: pw) }
            if let t = f.resolve(f.info?["Title"]).textValue, !t.isEmpty { flow.title = t }
        }
        return (flow, c)
    }

    public static func text(_ data: Data, password: String? = nil, pages: [Int]? = nil, options: FlowExport.TextOptions = .init(),
                            encoding: String.Encoding = .utf8, progress: ((Int, Int) -> Bool)? = nil) throws -> Data {
        let (flow, c) = try self.flow(data, password: password, pages: pages, images: false, headersAndFooters: !options.includeHeadersAndFooters, progress: progress)
        let s = FlowExport.plainText(flow, pages: c, options: options)
        return s.data(using: encoding, allowLossyConversion: true) ?? Data(s.utf8)
    }

    public static func rtf(_ data: Data, password: String? = nil, pages: [Int]? = nil, images: Bool = true, pageBreaks: Bool = true,
                           progress: ((Int, Int) -> Bool)? = nil) throws -> Data {
        let (flow, _) = try self.flow(data, password: password, pages: pages, images: images, progress: progress)
        return FlowExport.rtf(flow, images: images, pageBreaks: pageBreaks)
    }

    public static func html(_ data: Data, password: String? = nil, pages: [Int]? = nil, options: FlowExport.HTMLOptions = .init(), imageBase: String = "image",
                            progress: ((Int, Int) -> Bool)? = nil) throws -> (html: String, files: [FlowExport.SideFile]) {
        let (flow, _) = try self.flow(data, password: password, pages: pages, images: options.pictures != .none, progress: progress)
        return FlowExport.html(flow, options: options, imageBase: imageBase)
    }

    public static func markdown(_ data: Data, password: String? = nil, pages: [Int]? = nil, pictures: FlowExport.HTMLOptions.Pictures = .files, imageBase: String = "image",
                                progress: ((Int, Int) -> Bool)? = nil) throws -> (markdown: String, files: [FlowExport.SideFile]) {
        let (flow, _) = try self.flow(data, password: password, pages: pages, images: pictures != .none, progress: progress)
        return FlowExport.markdown(flow, pictures: pictures, imageBase: imageBase)
    }

    public static func xml(_ data: Data, password: String? = nil, pages: [Int]? = nil, progress: ((Int, Int) -> Bool)? = nil) throws -> String {
        let (flow, _) = try self.flow(data, password: password, pages: pages, images: true, progress: progress)
        return FlowExport.xml(flow)
    }

    public static func epub(_ data: Data, password: String? = nil, pages: [Int]? = nil, options: FlowExport.EPUBOptions = .init(),
                            progress: ((Int, Int) -> Bool)? = nil) throws -> Data {
        let (flow, _) = try self.flow(data, password: password, pages: pages, images: options.pictures, progress: progress)
        var o = options
        if o.author.isEmpty, let f = try? PDFFile(data: data), let a = f.resolve(f.info?["Author"]).textValue { o.author = a }
        return FlowExport.epub(flow, options: o)
    }

    /// Tables as CSV: one string per table, or all tables in one with a blank line between them.
    public static func csv(_ data: Data, password: String? = nil, pages: [Int]? = nil, oneFile: Bool = true, separator: Character = ",",
                           progress: ((Int, Int) -> Bool)? = nil) throws -> [String] {
        let (flow, _) = try self.flow(data, password: password, pages: pages, images: false, headersAndFooters: false, progress: progress)
        let tables = FlowExport.csvTables(flow, separator: separator)
        guard !tables.isEmpty else { throw PageToolError.invalid(L("No tables were found on these pages.")) }
        return oneFile ? [tables.joined(separator: "\r\n")] : tables
    }
}
