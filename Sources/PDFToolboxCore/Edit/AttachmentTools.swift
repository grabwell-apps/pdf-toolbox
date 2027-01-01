import Foundation

/// Files attached to the document, and portfolios (T-A8.197–T-A8.199, T-A8.288).
public enum AttachmentTools {
    public struct Item: Equatable, Sendable, Identifiable {
        public var id: String { name }
        public var name: String
        public var description: String
        public var size: Int?
        public var modified: Date?
        public var data: Data?
        public var mayOpen: Bool { AttachmentSafety.mayOpen(name) }
    }

    /// Document-level attached files, by name.
    public static func list(_ f: PDFFile, withData: Bool = false) -> [Item] {
        f.nameTreeEntries(f.dict(f.dict(f.catalog["Names"])?["EmbeddedFiles"])).map { name, v in
            let fs = f.dict(v)
            let ef = f.dict(fs?["EF"])
            let stream = ef?["UF"] ?? ef?["F"]
            let params = stream.flatMap { o -> PDFDict? in if case .stream(let d, _) = f.resolve(o) { return f.dict(d["Params"]) }; return nil }
            let data = withData ? stream.flatMap { try? f.streamData(f.resolve($0)) } : nil
            var modified: Date?
            if let m = params.flatMap({ f.resolve($0["ModDate"]).textValue }) { modified = PDFDate.parse(m) }
            return Item(name: name, description: fs.flatMap { f.resolve($0["Desc"]).textValue } ?? "",
                        size: params.flatMap { f.resolve($0["Size"]).intValue } ?? data?.count, modified: modified, data: data)
        }
    }

    /// Adds, removes and re-describes attached files in one pass. Big files are refused above `limit` bytes each.
    public static func apply(_ f: PDFFile, add: [PDFComposer.NewAttachment] = [], remove: Set<String> = [], descriptions: [String: String] = [:],
                             producer: String) throws -> Data {
        try PageJob.check(f, name: "", modify: true)
        let c = PDFComposer.wholeDocument(f, producer: producer)
        c.dropAttachmentNames = remove
        c.attachmentDescriptions = descriptions
        c.newAttachments = add
        return try c.write()
    }

    // MARK: portfolios

    public enum PortfolioView: String, CaseIterable, Codable, Sendable {
        case details = "D", tile = "T", hidden = "H"
        public var label: String { switch self { case .details: return L("Details"); case .tile: return L("Tiles"); case .hidden: return L("Cover page only") } }
    }
    public static func isPortfolio(_ f: PDFFile) -> Bool { f.dict(f.catalog["Collection"]) != nil }

    /// A portfolio: a cover page listing the files, the files attached, and the catalogue entry that makes readers
    /// show them as a collection (T-A8.199). The first file opens first when `openFirst`.
    public static func portfolio(files: [(name: String, data: Data)], view: PortfolioView = .details, title: String = L("Portfolio"),
                                 openFirst: Bool = false, producer: String) throws -> Data {
        guard !files.isEmpty else { throw PageEditError.notFound }
        let c = PDFComposer()
        c.producer = producer
        // The cover page: the title and the list of files, for readers that don't show portfolios.
        let font = EditFont.choose("Helvetica", for: title + files.map(\.name).joined()).map(\.font) ?? EditFont.named("Arial")
        var ops: [PDFContent.Op] = []
        var resources = PDFDict()
        if let font {
            ops += [PDFContent.Op("BT", []), PDFContent.Op("rg", [.int(0), .int(0), .int(0)])]
            var y = 720.0
            func line(_ s: String, size: Double) {
                guard let g = font.shape(s) else { return }
                ops += [PDFContent.Op("Tf", [.name("F1"), PageEditor.num(size)]), PDFContent.Op("Tm", [.int(1), .int(0), .int(0), .int(1), .int(72), PageEditor.num(y)]),
                        PDFContent.Op("TJ", [font.tj(g)])]
                y -= size * 1.6
            }
            line(title, size: 22)
            y -= 8
            line(L("This PDF is a portfolio. Open it in an app that shows portfolios, or open the attached files:"), size: 10)
            y -= 4
            for f in files.prefix(36) { line("•  " + f.name, size: 11) }
            if files.count > 36 { line(String(format: L("…and %d more"), files.count - 36), size: 11) }
            ops.append(PDFContent.Op("ET", []))
            if let fo = font.object(c) { resources["Font"] = .dict(PDFDict([("F1", .ref(c.add(fo)))])) }
        }
        c.pages = [PDFComposer.Page(generated: PDFComposer.Generated(mediaBox: [0, 0, 612, 792], content: PDFContent.serialize(ops), resources: resources))]
        c.newAttachments = files.map { PDFComposer.NewAttachment(name: $0.name, data: $0.data, mimeType: mime($0.name), modified: Date()) }
        var coll = PDFDict([("Type", .name("Collection")), ("View", .name(view.rawValue))])
        if openFirst, let first = files.first { coll["D"] = .text(first.name) }
        c.catalogExtras["Collection"] = .dict(coll)
        c.catalogExtras["PageMode"] = .name("UseAttachments")
        return try c.write()
    }
    static func mime(_ name: String) -> String? {
        switch (name as NSString).pathExtension.lowercased() {
        case "pdf": return "application/pdf"
        case "txt": return "text/plain"
        case "png": return "image/png"
        case "jpg", "jpeg": return "image/jpeg"
        case "docx": return "application/vnd.openxmlformats-officedocument.wordprocessingml.document"
        case "xlsx": return "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet"
        default: return nil
        }
    }

    /// The PDF files of a portfolio (or any file's attached PDFs) joined into one document, one bookmark per file;
    /// other files are listed as left out (T-A8.199).
    public static func flatten(_ f: PDFFile, producer: String) throws -> (data: Data, leftOut: [String]) {
        var inputs: [PageInput] = []
        var left: [String] = []
        for it in list(f, withData: true) {
            guard let d = it.data, let g = try? PDFFile(data: d), g.pageCount > 0, (g.security?.isAuthenticated ?? true) else { left.append(it.name); continue }
            inputs.append(PageInput(file: g, name: (it.name as NSString).deletingPathExtension))
        }
        guard !inputs.isEmpty else { throw PageEditError.notFound }
        var o = MergeOptions()
        o.bookmarks = .perFileWithInner
        return (try PageTools.merge(inputs, options: o, producer: producer), left)
    }
}
