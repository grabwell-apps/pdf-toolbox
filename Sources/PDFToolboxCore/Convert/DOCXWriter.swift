import Foundation

/// Text that can go into XML: escaped, with characters XML can't hold left out.
enum XMLText {
    static func esc(_ s: String) -> String {
        var out = ""
        out.reserveCapacity(s.utf8.count)
        for u in s.unicodeScalars {
            switch u {
            case "&": out += "&amp;"
            case "<": out += "&lt;"
            case ">": out += "&gt;"
            case "\"": out += "&quot;"
            case "\t", "\n", "\r": out.unicodeScalars.append(u)
            default:
                let v = u.value
                if v < 0x20 || (v >= 0xD800 && v <= 0xDFFF) || v == 0xFFFE || v == 0xFFFF { continue }
                out.unicodeScalars.append(u)
            }
        }
        return out
    }
}

/// Writes a Word document (.docx, Office Open XML) from a rebuilt PDF.
public enum DOCXWriter {
    public struct Options {
        /// Keep each PDF page's end as a page break in Word.
        public var pageBreaks = true
        public var headersAndFooters = true
        public var images = true
        public var creator = ""
        public init() {}
    }

    static let wNS = "xmlns:w=\"http://schemas.openxmlformats.org/wordprocessingml/2006/main\" xmlns:r=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships\" xmlns:wp=\"http://schemas.openxmlformats.org/drawingml/2006/wordprocessingDrawing\" xmlns:a=\"http://schemas.openxmlformats.org/drawingml/2006/main\" xmlns:pic=\"http://schemas.openxmlformats.org/drawingml/2006/picture\""
    static let xmlHead = "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?>\n"

    public static func write(_ doc: FlowDocument, options o: Options = Options(), date: Date = Date()) -> Data {
        var w = Writer(doc: doc, options: o)
        let body = w.body()
        var entries: [ZipArchive.Entry] = []
        entries.append(.init("[Content_Types].xml", w.contentTypes()))
        entries.append(.init("_rels/.rels", xmlHead + """
        <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="word/document.xml"/><Relationship Id="rId2" Type="http://schemas.openxmlformats.org/package/2006/relationships/metadata/core-properties" Target="docProps/core.xml"/><Relationship Id="rId3" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/extended-properties" Target="docProps/app.xml"/></Relationships>
        """))
        entries.append(.init("word/document.xml", xmlHead + "<w:document \(wNS)><w:body>\(body)</w:body></w:document>"))
        entries.append(.init("word/_rels/document.xml.rels", w.documentRels()))
        entries.append(.init("word/styles.xml", w.styles()))
        entries.append(.init("word/numbering.xml", w.numbering()))
        entries.append(.init("word/settings.xml", xmlHead + "<w:settings \(wNS)><w:defaultTabStop w:val=\"720\"/><w:compat><w:compatSetting w:name=\"compatibilityMode\" w:uri=\"http://schemas.microsoft.com/office/word\" w:val=\"15\"/></w:compat></w:settings>"))
        for (i, xml) in w.headerParts.enumerated() { entries.append(.init("word/header\(i + 1).xml", xml)) }
        for (i, xml) in w.footerParts.enumerated() { entries.append(.init("word/footer\(i + 1).xml", xml)) }
        for (i, m) in w.media.enumerated() { entries.append(.init("word/media/image\(i + 1).\(m.ext)", m.data, store: m.ext == "jpeg")) }
        let iso = ISO8601DateFormatter().string(from: date)
        entries.append(.init("docProps/core.xml", xmlHead + """
        <cp:coreProperties xmlns:cp="http://schemas.openxmlformats.org/package/2006/metadata/core-properties" xmlns:dc="http://purl.org/dc/elements/1.1/" xmlns:dcterms="http://purl.org/dc/terms/" xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance"><dc:title>\(XMLText.esc(doc.title))</dc:title><dc:creator>\(XMLText.esc(o.creator))</dc:creator><dcterms:created xsi:type="dcterms:W3CDTF">\(iso)</dcterms:created><dcterms:modified xsi:type="dcterms:W3CDTF">\(iso)</dcterms:modified></cp:coreProperties>
        """))
        entries.append(.init("docProps/app.xml", xmlHead + "<Properties xmlns=\"http://schemas.openxmlformats.org/officeDocument/2006/extended-properties\"><Application>\(XMLText.esc(AppInfo.name))</Application><Pages>\(max(1, doc.pages.count))</Pages></Properties>"))
        return ZipArchive.archive(entries, date: date)
    }

    struct Writer {
        let doc: FlowDocument
        let options: Options
        var media: [(data: Data, ext: String)] = []
        var mediaIndex: [Data: Int] = [:]
        var headerParts: [String] = [], footerParts: [String] = []
        var drawingID = 1

        init(doc: FlowDocument, options: Options) { self.doc = doc; self.options = options }

        static func twips(_ pt: Double) -> Int { Int((pt * 20).rounded()) }
        static func emu(_ pt: Double) -> Int { Int((pt * 12700).rounded()) }

        mutating func body() -> String {
            var out = ""
            // Header and footer: the first page that has them sets them for the document.
            var headerRef = "", footerRef = ""
            if options.headersAndFooters {
                if let p = doc.pages.first(where: { !$0.header.isEmpty }) {
                    headerParts.append(Self.xmlHead + "<w:hdr \(DOCXWriter.wNS)>" + p.header.map { paragraphXML($0, field: true) }.joined() + "</w:hdr>")
                    headerRef = "<w:headerReference w:type=\"default\" r:id=\"rIdHdr1\"/>"
                }
                if let p = doc.pages.first(where: { !$0.footer.isEmpty }) {
                    footerParts.append(Self.xmlHead + "<w:ftr \(DOCXWriter.wNS)>" + p.footer.map { paragraphXML($0, field: true) }.joined() + "</w:ftr>")
                    footerRef = "<w:footerReference w:type=\"default\" r:id=\"rIdFtr1\"/>"
                }
            }
            func sectPr(_ p: FlowPage) -> String {
                let landscape = p.width > p.height
                let m = p.margins
                return "<w:sectPr>\(headerRef)\(footerRef)<w:pgSz w:w=\"\(Self.twips(p.width))\" w:h=\"\(Self.twips(p.height))\"\(landscape ? " w:orient=\"landscape\"" : "")/>"
                    + "<w:pgMar w:top=\"\(Self.twips(m.top))\" w:right=\"\(Self.twips(m.right))\" w:bottom=\"\(Self.twips(m.bottom))\" w:left=\"\(Self.twips(m.left))\" w:header=\"\(Self.twips(min(36, m.top / 2)))\" w:footer=\"\(Self.twips(min(36, m.bottom / 2)))\" w:gutter=\"0\"/></w:sectPr>"
            }
            for (k, page) in doc.pages.enumerated() {
                var parts: [String] = []
                for b in page.blocks {
                    switch b {
                    case .paragraph(let p): parts.append(paragraphXML(p, contentWidth: page.width - page.margins.left - page.margins.right))
                    case .table(let t): parts.append(tableXML(t)); parts.append("<w:p><w:pPr><w:spacing w:before=\"0\" w:after=\"0\"/></w:pPr></w:p>")
                    case .image(let im): if options.images, let x = imageParagraph(im, maxWidth: page.width - page.margins.left - page.margins.right) { parts.append(x) }
                    }
                }
                if parts.isEmpty { parts.append("<w:p/>") }
                out += parts.joined()
                let last = k == doc.pages.count - 1
                if !last {
                    let next = doc.pages[k + 1]
                    if abs(next.width - page.width) > 1 || abs(next.height - page.height) > 1 {
                        // A new page size needs its own section; the break comes with it.
                        out += "<w:p><w:pPr>\(sectPr(page))</w:pPr></w:p>"
                    } else if options.pageBreaks {
                        out += "<w:p><w:r><w:br w:type=\"page\"/></w:r></w:p>"
                    }
                }
            }
            out += sectPr(doc.pages.last ?? FlowPage(width: 595, height: 842))
            return out
        }

        func runXML(_ r: PageContents.Run, text: String? = nil) -> String {
            let t = text ?? r.text
            guard !t.isEmpty else { return "" }
            var rpr = "<w:rFonts w:ascii=\"\(XMLText.esc(r.font.family))\" w:hAnsi=\"\(XMLText.esc(r.font.family))\" w:cs=\"\(XMLText.esc(r.font.family))\"/>"
            if r.font.bold { rpr += "<w:b/><w:bCs/>" }
            if r.font.italic { rpr += "<w:i/><w:iCs/>" }
            if r.hexColor != "000000" { rpr += "<w:color w:val=\"\(r.hexColor)\"/>" }
            let half = max(2, Int((r.font.size * 2).rounded()))
            rpr += "<w:sz w:val=\"\(half)\"/><w:szCs w:val=\"\(half)\"/>"
            if t.unicodeScalars.contains(where: { (0x0590...0x08FF).contains($0.value) || (0xFB1D...0xFEFC).contains($0.value) }) { rpr += "<w:rtl/>" }
            // Tabs are their own element.
            let pieces = t.components(separatedBy: "\t").map { "<w:t xml:space=\"preserve\">\(XMLText.esc($0))</w:t>" }
            return "<w:r><w:rPr>\(rpr)</w:rPr>\(pieces.joined(separator: "<w:tab/>"))</w:r>"
        }

        func paragraphXML(_ p: FlowParagraph, contentWidth: Double = 0, field: Bool = false) -> String {
            var ppr = ""
            switch p.kind {
            case .heading(let n): ppr += "<w:pStyle w:val=\"Heading\(n)\"/>"
            case .listItem(let level, let ordered, _): ppr += "<w:pStyle w:val=\"ListParagraph\"/><w:numPr><w:ilvl w:val=\"\(level)\"/><w:numId w:val=\"\(ordered ? 2 : 1)\"/></w:numPr>"
            case .body: break
            }
            let before = Self.twips(min(p.spaceBefore, 48)), size = p.runs.first?.font.size ?? doc.bodySize
            var spacing = "<w:spacing w:before=\"\(before)\" w:after=\"0\""
            if p.lineSpacing > 0 { spacing += " w:line=\"\(max(200, min(600, Int((240 * p.lineSpacing / (size * 1.17)).rounded()))))\" w:lineRule=\"auto\"" }
            ppr += spacing + "/>"
            if case .listItem = p.kind {} else if p.indent > 2 || abs(p.firstLineIndent) > 2 {
                let first = p.firstLineIndent >= 0 ? "w:firstLine=\"\(Self.twips(p.firstLineIndent))\"" : "w:hanging=\"\(Self.twips(-p.firstLineIndent))\""
                ppr += "<w:ind w:left=\"\(Self.twips(min(p.indent, max(0, contentWidth - 36))))\" \(first)/>"
            }
            switch p.alignment { case .center: ppr += "<w:jc w:val=\"center\"/>"; case .right: ppr += "<w:jc w:val=\"right\"/>"; case .justified: ppr += "<w:jc w:val=\"both\"/>"; case .left: break }
            var runs = ""
            for r in p.runs {
                if field, let range = r.text.range(of: #"\d+"#, options: .regularExpression) {
                    // A page number in a running header or footer becomes Word's page field.
                    runs += runXML(r, text: String(r.text[..<range.lowerBound]))
                    var num = r; num.text = String(r.text[range])
                    runs += "<w:fldSimple w:instr=\" PAGE \">\(runXML(num))</w:fldSimple>"
                    runs += runXML(r, text: String(r.text[range.upperBound...]))
                } else { runs += runXML(r) }
            }
            return "<w:p><w:pPr>\(ppr)</w:pPr>\(runs)</w:p>"
        }

        mutating func tableXML(_ t: FlowTable) -> String {
            let border = t.bordered ? "<w:tblBorders>" + ["top", "left", "bottom", "right", "insideH", "insideV"].map { "<w:\($0) w:val=\"single\" w:sz=\"4\" w:space=\"0\" w:color=\"000000\"/>" }.joined() + "</w:tblBorders>" : ""
            var x = "<w:tbl><w:tblPr><w:tblStyle w:val=\"TableGrid\"/><w:tblW w:w=\"\(Self.twips(t.columnWidths.reduce(0, +)))\" w:type=\"dxa\"/>\(border)<w:tblLayout w:type=\"fixed\"/><w:tblCellMar><w:left w:w=\"72\" w:type=\"dxa\"/><w:right w:w=\"72\" w:type=\"dxa\"/></w:tblCellMar></w:tblPr><w:tblGrid>"
            for w in t.columnWidths { x += "<w:gridCol w:w=\"\(Self.twips(w))\"/>" }
            x += "</w:tblGrid>"
            for (r, row) in t.rows.enumerated() {
                x += "<w:tr><w:trPr><w:trHeight w:val=\"\(Self.twips(t.rowHeights[r]))\" w:hRule=\"atLeast\"/></w:trPr>"
                for (c, cell) in row.enumerated() {
                    x += "<w:tc><w:tcPr><w:tcW w:w=\"\(Self.twips(t.columnWidths[c]))\" w:type=\"dxa\"/>"
                    if cell.columnSpan > 1 { x += "<w:gridSpan w:val=\"\(cell.columnSpan)\"/>" }
                    if let f = cell.fill { x += "<w:shd w:val=\"clear\" w:color=\"auto\" w:fill=\"\(String(format: "%02X%02X%02X", Int((f.r * 255).rounded()), Int((f.g * 255).rounded()), Int((f.b * 255).rounded())))\"/>" }
                    x += "</w:tcPr>"
                    if cell.paragraphs.isEmpty { x += "<w:p/>" }
                    for var p in cell.paragraphs { p.spaceBefore = 0; p.indent = 0; p.firstLineIndent = 0; x += paragraphXML(p) }
                    x += "</w:tc>"
                }
                x += "</w:tr>"
            }
            return x + "</w:tbl>"
        }

        mutating func imageParagraph(_ im: PageContents.PlacedImage, maxWidth: Double) -> String? {
            guard let data = im.data else { return nil }
            let index: Int
            if let i = mediaIndex[data] { index = i } else {
                media.append((data, im.isJPEG ? "jpeg" : "png")); index = media.count; mediaIndex[data] = index
            }
            var w = im.rect.width, h = im.rect.height
            if w > maxWidth, maxWidth > 0 { h *= maxWidth / w; w = maxWidth }
            let id = drawingID; drawingID += 1
            let cx = Self.emu(w), cy = Self.emu(h)
            return "<w:p><w:r><w:drawing><wp:inline distT=\"0\" distB=\"0\" distL=\"0\" distR=\"0\"><wp:extent cx=\"\(cx)\" cy=\"\(cy)\"/><wp:docPr id=\"\(id)\" name=\"Picture \(id)\"/>"
                + "<a:graphic><a:graphicData uri=\"http://schemas.openxmlformats.org/drawingml/2006/picture\"><pic:pic><pic:nvPicPr><pic:cNvPr id=\"\(id)\" name=\"image\(index)\"/><pic:cNvPicPr/></pic:nvPicPr>"
                + "<pic:blipFill><a:blip r:embed=\"rIdImg\(index)\"/><a:stretch><a:fillRect/></a:stretch></pic:blipFill><pic:spPr><a:xfrm><a:off x=\"0\" y=\"0\"/><a:ext cx=\"\(cx)\" cy=\"\(cy)\"/></a:xfrm><a:prstGeom prst=\"rect\"><a:avLst/></a:prstGeom></pic:spPr></pic:pic></a:graphicData></a:graphic></wp:inline></w:drawing></w:r></w:p>"
        }

        func contentTypes() -> String {
            var x = DOCXWriter.xmlHead + "<Types xmlns=\"http://schemas.openxmlformats.org/package/2006/content-types\"><Default Extension=\"rels\" ContentType=\"application/vnd.openxmlformats-package.relationships+xml\"/><Default Extension=\"xml\" ContentType=\"application/xml\"/><Default Extension=\"png\" ContentType=\"image/png\"/><Default Extension=\"jpeg\" ContentType=\"image/jpeg\"/>"
            x += "<Override PartName=\"/word/document.xml\" ContentType=\"application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml\"/>"
            x += "<Override PartName=\"/word/styles.xml\" ContentType=\"application/vnd.openxmlformats-officedocument.wordprocessingml.styles+xml\"/>"
            x += "<Override PartName=\"/word/settings.xml\" ContentType=\"application/vnd.openxmlformats-officedocument.wordprocessingml.settings+xml\"/>"
            x += "<Override PartName=\"/word/numbering.xml\" ContentType=\"application/vnd.openxmlformats-officedocument.wordprocessingml.numbering+xml\"/>"
            for i in headerParts.indices { x += "<Override PartName=\"/word/header\(i + 1).xml\" ContentType=\"application/vnd.openxmlformats-officedocument.wordprocessingml.header+xml\"/>" }
            for i in footerParts.indices { x += "<Override PartName=\"/word/footer\(i + 1).xml\" ContentType=\"application/vnd.openxmlformats-officedocument.wordprocessingml.footer+xml\"/>" }
            x += "<Override PartName=\"/docProps/core.xml\" ContentType=\"application/vnd.openxmlformats-package.core-properties+xml\"/><Override PartName=\"/docProps/app.xml\" ContentType=\"application/vnd.openxmlformats-officedocument.extended-properties+xml\"/></Types>"
            return x
        }

        func documentRels() -> String {
            var x = DOCXWriter.xmlHead + "<Relationships xmlns=\"http://schemas.openxmlformats.org/package/2006/relationships\">"
            x += "<Relationship Id=\"rIdStyles\" Type=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships/styles\" Target=\"styles.xml\"/>"
            x += "<Relationship Id=\"rIdSettings\" Type=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships/settings\" Target=\"settings.xml\"/>"
            x += "<Relationship Id=\"rIdNumbering\" Type=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships/numbering\" Target=\"numbering.xml\"/>"
            if !headerParts.isEmpty { x += "<Relationship Id=\"rIdHdr1\" Type=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships/header\" Target=\"header1.xml\"/>" }
            if !footerParts.isEmpty { x += "<Relationship Id=\"rIdFtr1\" Type=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships/footer\" Target=\"footer1.xml\"/>" }
            for (i, m) in media.enumerated() { x += "<Relationship Id=\"rIdImg\(i + 1)\" Type=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships/image\" Target=\"media/image\(i + 1).\(m.ext)\"/>" }
            return x + "</Relationships>"
        }

        func styles() -> String {
            let fam = XMLText.esc(doc.bodyFamily), half = max(2, Int((doc.bodySize * 2).rounded()))
            var x = DOCXWriter.xmlHead + "<w:styles \(DOCXWriter.wNS)><w:docDefaults><w:rPrDefault><w:rPr><w:rFonts w:ascii=\"\(fam)\" w:hAnsi=\"\(fam)\" w:cs=\"\(fam)\" w:eastAsia=\"\(fam)\"/><w:sz w:val=\"\(half)\"/><w:szCs w:val=\"\(half)\"/><w:lang w:val=\"en-GB\"/></w:rPr></w:rPrDefault><w:pPrDefault><w:pPr><w:spacing w:after=\"0\" w:line=\"240\" w:lineRule=\"auto\"/></w:pPr></w:pPrDefault></w:docDefaults>"
            x += "<w:style w:type=\"paragraph\" w:default=\"1\" w:styleId=\"Normal\"><w:name w:val=\"Normal\"/><w:qFormat/></w:style>"
            for n in 1...6 {
                x += "<w:style w:type=\"paragraph\" w:styleId=\"Heading\(n)\"><w:name w:val=\"heading \(n)\"/><w:basedOn w:val=\"Normal\"/><w:next w:val=\"Normal\"/><w:uiPriority w:val=\"9\"/><w:qFormat/><w:pPr><w:keepNext/><w:keepLines/><w:outlineLvl w:val=\"\(n - 1)\"/></w:pPr><w:rPr><w:b/></w:rPr></w:style>"
            }
            x += "<w:style w:type=\"paragraph\" w:styleId=\"ListParagraph\"><w:name w:val=\"List Paragraph\"/><w:basedOn w:val=\"Normal\"/><w:uiPriority w:val=\"34\"/><w:qFormat/></w:style>"
            x += "<w:style w:type=\"table\" w:styleId=\"TableGrid\"><w:name w:val=\"Table Grid\"/><w:tblPr><w:tblBorders>" + ["top", "left", "bottom", "right", "insideH", "insideV"].map { "<w:\($0) w:val=\"single\" w:sz=\"4\" w:space=\"0\" w:color=\"auto\"/>" }.joined() + "</w:tblBorders></w:tblPr></w:style>"
            return x + "</w:styles>"
        }

        func numbering() -> String {
            let bullets = ["\u{2022}", "o", "\u{25AA}", "\u{2022}", "o", "\u{25AA}", "\u{2022}", "o", "\u{25AA}"]
            var x = DOCXWriter.xmlHead + "<w:numbering \(DOCXWriter.wNS)><w:abstractNum w:abstractNumId=\"0\"><w:multiLevelType w:val=\"hybridMultilevel\"/>"
            for l in 0..<9 {
                x += "<w:lvl w:ilvl=\"\(l)\"><w:start w:val=\"1\"/><w:numFmt w:val=\"bullet\"/><w:lvlText w:val=\"\(bullets[l])\"/><w:lvlJc w:val=\"left\"/><w:pPr><w:ind w:left=\"\(360 * (l + 1) + 360 * l)\" w:hanging=\"360\"/></w:pPr></w:lvl>"
            }
            x += "</w:abstractNum><w:abstractNum w:abstractNumId=\"1\"><w:multiLevelType w:val=\"hybridMultilevel\"/>"
            let formats = ["decimal", "lowerLetter", "lowerRoman"]
            for l in 0..<9 {
                x += "<w:lvl w:ilvl=\"\(l)\"><w:start w:val=\"1\"/><w:numFmt w:val=\"\(formats[l % 3])\"/><w:lvlText w:val=\"%\(l + 1).\"/><w:lvlJc w:val=\"left\"/><w:pPr><w:ind w:left=\"\(360 * (l + 1) + 360 * l)\" w:hanging=\"360\"/></w:pPr></w:lvl>"
            }
            x += "</w:abstractNum><w:num w:numId=\"1\"><w:abstractNumId w:val=\"0\"/></w:num><w:num w:numId=\"2\"><w:abstractNumId w:val=\"1\"/></w:num></w:numbering>"
            return x
        }
    }
}

extension DOCXWriter.Writer {
    static var xmlHead: String { DOCXWriter.xmlHead }
}
