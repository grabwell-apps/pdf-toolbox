import Foundation

/// Writes a PowerPoint presentation (.pptx): one slide per PDF page, with the page's paragraphs as text boxes where
/// they sit, its pictures and coloured boxes, and its ruled tables as slide tables.
public enum PPTXWriter {
    static let head = "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?>\n"
    static let ns = "xmlns:a=\"http://schemas.openxmlformats.org/drawingml/2006/main\" xmlns:r=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships\" xmlns:p=\"http://schemas.openxmlformats.org/presentationml/2006/main\""
    static func emu(_ pt: Double) -> Int { Int((pt * 12700).rounded()) }

    public static func write(_ doc: FlowDocument, pages: [PageContents], date: Date = Date()) -> Data {
        let first = doc.pages.first ?? FlowPage(width: 720, height: 540)
        let cx = emu(first.width), cy = emu(first.height)
        var entries: [ZipArchive.Entry] = []
        var media: [(Data, String)] = []
        var mediaIndex: [Data: Int] = [:]
        var slideXML: [String] = [], slideRels: [String] = []
        for (k, page) in doc.pages.enumerated() {
            var shapes = ""
            var id = 2
            var rels = "<Relationship Id=\"rIdLayout\" Type=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships/slideLayout\" Target=\"../slideLayouts/slideLayout1.xml\"/>"
            // Pages of other sizes are scaled to the first page's slide size.
            let sx = first.width / max(1, page.width), sy = first.height / max(1, page.height)
            func box(_ r: CGRect) -> String {
                "<a:xfrm><a:off x=\"\(emu(r.minX * sx))\" y=\"\(emu(r.minY * sy))\"/><a:ext cx=\"\(max(1, emu(r.width * sx)))\" cy=\"\(max(1, emu(r.height * sy)))\"/></a:xfrm>"
            }
            if k < pages.count {
                for fill in pages[k].fills where fill.rect.width < page.width * 0.98 || fill.rect.height < page.height * 0.98 || !DocumentRebuilder.isWhite(fill.color) {
                    shapes += "<p:sp><p:nvSpPr><p:cNvPr id=\"\(id)\" name=\"Box \(id)\"/><p:cNvSpPr/><p:nvPr/></p:nvSpPr><p:spPr>\(box(fill.rect))<a:prstGeom prst=\"rect\"><a:avLst/></a:prstGeom><a:solidFill><a:srgbClr val=\"\(hex(fill.color))\"/></a:solidFill><a:ln><a:noFill/></a:ln></p:spPr></p:sp>"
                    id += 1
                }
            }
            for b in page.blocks {
                switch b {
                case .image(let im):
                    guard let data = im.data else { continue }
                    let n: Int
                    if let i = mediaIndex[data] { n = i } else { media.append((data, im.isJPEG ? "jpeg" : "png")); n = media.count; mediaIndex[data] = n }
                    rels += "<Relationship Id=\"rIdImg\(n)\" Type=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships/image\" Target=\"../media/image\(n).\(im.isJPEG ? "jpeg" : "png")\"/>"
                    shapes += "<p:pic><p:nvPicPr><p:cNvPr id=\"\(id)\" name=\"Picture \(id)\"/><p:cNvPicPr><a:picLocks noChangeAspect=\"1\"/></p:cNvPicPr><p:nvPr/></p:nvPicPr><p:blipFill><a:blip r:embed=\"rIdImg\(n)\"/><a:stretch><a:fillRect/></a:stretch></p:blipFill><p:spPr>\(box(im.rect))<a:prstGeom prst=\"rect\"><a:avLst/></a:prstGeom></p:spPr></p:pic>"
                    id += 1
                case .paragraph(let p):
                    // A little room so the text doesn't wrap where the PDF didn't.
                    var r = p.rect
                    r.size.width += max(4, (p.runs.first?.font.size ?? 12) * 0.6)
                    shapes += "<p:sp><p:nvSpPr><p:cNvPr id=\"\(id)\" name=\"Text \(id)\"/><p:cNvSpPr txBox=\"1\"/><p:nvPr/></p:nvSpPr><p:spPr>\(box(r))<a:prstGeom prst=\"rect\"><a:avLst/></a:prstGeom><a:noFill/></p:spPr>"
                        + "<p:txBody><a:bodyPr wrap=\"square\" lIns=\"0\" tIns=\"0\" rIns=\"0\" bIns=\"0\" rtlCol=\"0\"><a:noAutofit/></a:bodyPr><a:lstStyle/>\(paragraphXML(p, scale: min(sx, sy)))</p:txBody></p:sp>"
                    id += 1
                case .table(let t):
                    shapes += tableXML(t, id: id, box: box(t.rect), sx: sx, sy: sy)
                    id += 1
                }
            }
            // Slides show the page as it is, so running headers and footers stay where they were.
            for p in page.header + page.footer {
                var r = p.rect
                r.size.width += max(4, (p.runs.first?.font.size ?? 12) * 0.6)
                shapes += "<p:sp><p:nvSpPr><p:cNvPr id=\"\(id)\" name=\"Text \(id)\"/><p:cNvSpPr txBox=\"1\"/><p:nvPr/></p:nvSpPr><p:spPr>\(box(r))<a:prstGeom prst=\"rect\"><a:avLst/></a:prstGeom><a:noFill/></p:spPr>"
                    + "<p:txBody><a:bodyPr wrap=\"none\" lIns=\"0\" tIns=\"0\" rIns=\"0\" bIns=\"0\"><a:noAutofit/></a:bodyPr><a:lstStyle/>\(paragraphXML(p, scale: min(sx, sy)))</p:txBody></p:sp>"
                id += 1
            }
            slideXML.append(head + "<p:sld \(ns)><p:cSld><p:spTree><p:nvGrpSpPr><p:cNvPr id=\"1\" name=\"\"/><p:cNvGrpSpPr/><p:nvPr/></p:nvGrpSpPr><p:grpSpPr><a:xfrm><a:off x=\"0\" y=\"0\"/><a:ext cx=\"0\" cy=\"0\"/><a:chOff x=\"0\" y=\"0\"/><a:chExt cx=\"0\" cy=\"0\"/></a:xfrm></p:grpSpPr>\(shapes)</p:spTree></p:cSld><p:clrMapOvr><a:masterClrMapping/></p:clrMapOvr></p:sld>")
            slideRels.append(head + "<Relationships xmlns=\"http://schemas.openxmlformats.org/package/2006/relationships\">\(rels)</Relationships>")
        }
        let n = slideXML.count
        var types = head + "<Types xmlns=\"http://schemas.openxmlformats.org/package/2006/content-types\"><Default Extension=\"rels\" ContentType=\"application/vnd.openxmlformats-package.relationships+xml\"/><Default Extension=\"xml\" ContentType=\"application/xml\"/><Default Extension=\"png\" ContentType=\"image/png\"/><Default Extension=\"jpeg\" ContentType=\"image/jpeg\"/>"
        types += "<Override PartName=\"/ppt/presentation.xml\" ContentType=\"application/vnd.openxmlformats-officedocument.presentationml.presentation.main+xml\"/>"
        types += "<Override PartName=\"/ppt/slideMasters/slideMaster1.xml\" ContentType=\"application/vnd.openxmlformats-officedocument.presentationml.slideMaster+xml\"/>"
        types += "<Override PartName=\"/ppt/slideLayouts/slideLayout1.xml\" ContentType=\"application/vnd.openxmlformats-officedocument.presentationml.slideLayout+xml\"/>"
        types += "<Override PartName=\"/ppt/theme/theme1.xml\" ContentType=\"application/vnd.openxmlformats-officedocument.theme+xml\"/>"
        for i in 1...max(1, n) where i <= n { types += "<Override PartName=\"/ppt/slides/slide\(i).xml\" ContentType=\"application/vnd.openxmlformats-officedocument.presentationml.slide+xml\"/>" }
        types += "<Override PartName=\"/docProps/core.xml\" ContentType=\"application/vnd.openxmlformats-package.core-properties+xml\"/><Override PartName=\"/docProps/app.xml\" ContentType=\"application/vnd.openxmlformats-officedocument.extended-properties+xml\"/></Types>"
        entries.append(.init("[Content_Types].xml", types))
        entries.append(.init("_rels/.rels", head + "<Relationships xmlns=\"http://schemas.openxmlformats.org/package/2006/relationships\"><Relationship Id=\"rId1\" Type=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument\" Target=\"ppt/presentation.xml\"/><Relationship Id=\"rId2\" Type=\"http://schemas.openxmlformats.org/package/2006/relationships/metadata/core-properties\" Target=\"docProps/core.xml\"/><Relationship Id=\"rId3\" Type=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships/extended-properties\" Target=\"docProps/app.xml\"/></Relationships>"))
        var pres = head + "<p:presentation \(ns) saveSubsetFonts=\"1\"><p:sldMasterIdLst><p:sldMasterId id=\"2147483648\" r:id=\"rIdMaster\"/></p:sldMasterIdLst><p:sldIdLst>"
        for i in 0..<n { pres += "<p:sldId id=\"\(256 + i)\" r:id=\"rIdSlide\(i + 1)\"/>" }
        pres += "</p:sldIdLst><p:sldSz cx=\"\(cx)\" cy=\"\(cy)\"/><p:notesSz cx=\"\(cy)\" cy=\"\(cx)\"/></p:presentation>"
        entries.append(.init("ppt/presentation.xml", pres))
        var presRels = head + "<Relationships xmlns=\"http://schemas.openxmlformats.org/package/2006/relationships\"><Relationship Id=\"rIdMaster\" Type=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships/slideMaster\" Target=\"slideMasters/slideMaster1.xml\"/><Relationship Id=\"rIdTheme\" Type=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships/theme\" Target=\"theme/theme1.xml\"/>"
        for i in 0..<n { presRels += "<Relationship Id=\"rIdSlide\(i + 1)\" Type=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships/slide\" Target=\"slides/slide\(i + 1).xml\"/>" }
        entries.append(.init("ppt/_rels/presentation.xml.rels", presRels + "</Relationships>"))
        let emptyTree = "<p:cSld><p:spTree><p:nvGrpSpPr><p:cNvPr id=\"1\" name=\"\"/><p:cNvGrpSpPr/><p:nvPr/></p:nvGrpSpPr><p:grpSpPr/></p:spTree></p:cSld>"
        entries.append(.init("ppt/slideMasters/slideMaster1.xml", head + "<p:sldMaster \(ns)>\(emptyTree)<p:clrMap bg1=\"lt1\" tx1=\"dk1\" bg2=\"lt2\" tx2=\"dk2\" accent1=\"accent1\" accent2=\"accent2\" accent3=\"accent3\" accent4=\"accent4\" accent5=\"accent5\" accent6=\"accent6\" hlink=\"hlink\" folHlink=\"folHlink\"/><p:sldLayoutIdLst><p:sldLayoutId id=\"2147483649\" r:id=\"rIdLayout\"/></p:sldLayoutIdLst></p:sldMaster>"))
        entries.append(.init("ppt/slideMasters/_rels/slideMaster1.xml.rels", head + "<Relationships xmlns=\"http://schemas.openxmlformats.org/package/2006/relationships\"><Relationship Id=\"rIdLayout\" Type=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships/slideLayout\" Target=\"../slideLayouts/slideLayout1.xml\"/><Relationship Id=\"rIdTheme\" Type=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships/theme\" Target=\"../theme/theme1.xml\"/></Relationships>"))
        entries.append(.init("ppt/slideLayouts/slideLayout1.xml", head + "<p:sldLayout \(ns) type=\"blank\" preserve=\"1\">\(emptyTree.replacingOccurrences(of: "<p:cSld>", with: "<p:cSld name=\"Blank\">"))<p:clrMapOvr><a:masterClrMapping/></p:clrMapOvr></p:sldLayout>"))
        entries.append(.init("ppt/slideLayouts/_rels/slideLayout1.xml.rels", head + "<Relationships xmlns=\"http://schemas.openxmlformats.org/package/2006/relationships\"><Relationship Id=\"rIdMaster\" Type=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships/slideMaster\" Target=\"../slideMasters/slideMaster1.xml\"/></Relationships>"))
        entries.append(.init("ppt/theme/theme1.xml", OOXMLTheme.xml(font: doc.bodyFamily)))
        for i in 0..<n {
            entries.append(.init("ppt/slides/slide\(i + 1).xml", slideXML[i]))
            entries.append(.init("ppt/slides/_rels/slide\(i + 1).xml.rels", slideRels[i]))
        }
        for (i, m) in media.enumerated() { entries.append(.init("ppt/media/image\(i + 1).\(m.1)", m.0, store: m.1 == "jpeg")) }
        let iso = ISO8601DateFormatter().string(from: date)
        entries.append(.init("docProps/core.xml", head + "<cp:coreProperties xmlns:cp=\"http://schemas.openxmlformats.org/package/2006/metadata/core-properties\" xmlns:dc=\"http://purl.org/dc/elements/1.1/\" xmlns:dcterms=\"http://purl.org/dc/terms/\" xmlns:xsi=\"http://www.w3.org/2001/XMLSchema-instance\"><dc:title>\(XMLText.esc(doc.title))</dc:title><dcterms:created xsi:type=\"dcterms:W3CDTF\">\(iso)</dcterms:created><dcterms:modified xsi:type=\"dcterms:W3CDTF\">\(iso)</dcterms:modified></cp:coreProperties>"))
        entries.append(.init("docProps/app.xml", head + "<Properties xmlns=\"http://schemas.openxmlformats.org/officeDocument/2006/extended-properties\"><Application>\(XMLText.esc(AppInfo.name))</Application><Slides>\(n)</Slides></Properties>"))
        return ZipArchive.archive(entries, date: date)
    }

    static func hex(_ c: (r: Double, g: Double, b: Double)) -> String {
        String(format: "%02X%02X%02X", Int((c.r * 255).rounded()), Int((c.g * 255).rounded()), Int((c.b * 255).rounded()))
    }

    static func runXML(_ r: PageContents.Run, scale: Double) -> String {
        let size = max(100, Int((r.font.size * scale * 100).rounded()))
        let fam = XMLText.esc(r.font.family)
        return "<a:r><a:rPr lang=\"en-GB\" sz=\"\(size)\"\(r.font.bold ? " b=\"1\"" : "")\(r.font.italic ? " i=\"1\"" : "") dirty=\"0\"><a:solidFill><a:srgbClr val=\"\(r.hexColor)\"/></a:solidFill><a:latin typeface=\"\(fam)\"/><a:cs typeface=\"\(fam)\"/></a:rPr><a:t>\(XMLText.esc(r.text))</a:t></a:r>"
    }

    static func paragraphXML(_ p: FlowParagraph, scale: Double) -> String {
        let algn: String
        switch p.alignment { case .center: algn = " algn=\"ctr\""; case .right: algn = " algn=\"r\""; case .justified: algn = " algn=\"just\""; case .left: algn = "" }
        var ppr = "<a:pPr\(algn)>"
        if case .listItem(_, let ordered, _) = p.kind {
            ppr = "<a:pPr marL=\"228600\" indent=\"-228600\"\(algn)>" + (ordered ? "<a:buAutoNum type=\"arabicPeriod\"/>" : "<a:buChar char=\"\u{2022}\"/>")
        }
        ppr += "</a:pPr>"
        return "<a:p>\(ppr)\(p.runs.map { runXML($0, scale: scale) }.joined())</a:p>"
    }

    static func tableXML(_ t: FlowTable, id: Int, box: String, sx: Double, sy: Double) -> String {
        var x = "<p:graphicFrame><p:nvGraphicFramePr><p:cNvPr id=\"\(id)\" name=\"Table \(id)\"/><p:cNvGraphicFramePr><a:graphicFrameLocks noGrp=\"1\"/></p:cNvGraphicFramePr><p:nvPr/></p:nvGraphicFramePr>"
        x += box.replacingOccurrences(of: "<a:xfrm>", with: "<p:xfrm>").replacingOccurrences(of: "</a:xfrm>", with: "</p:xfrm>")
        x += "<a:graphic><a:graphicData uri=\"http://schemas.openxmlformats.org/drawingml/2006/table\"><a:tbl><a:tblPr firstRow=\"0\" bandRow=\"0\"/><a:tblGrid>"
        for w in t.columnWidths { x += "<a:gridCol w=\"\(emu(w * sx))\"/>" }
        x += "</a:tblGrid>"
        let line = "<a:solidFill><a:srgbClr val=\"000000\"/></a:solidFill>"
        for (r, row) in t.rows.enumerated() {
            x += "<a:tr h=\"\(emu(t.rowHeights[r] * sy))\">"
            for cell in row {
                let paras = cell.paragraphs.isEmpty ? "<a:p><a:endParaRPr lang=\"en-GB\"/></a:p>" : cell.paragraphs.map { paragraphXML($0, scale: min(sx, sy)) }.joined()
                x += "<a:tc><a:txBody><a:bodyPr/><a:lstStyle/>\(paras)</a:txBody><a:tcPr marL=\"45720\" marR=\"45720\" marT=\"22860\" marB=\"22860\">"
                if t.bordered { for side in ["lnL", "lnR", "lnT", "lnB"] { x += "<a:\(side) w=\"9525\">\(line)</a:\(side)>" } }
                if let f = cell.fill { x += "<a:solidFill><a:srgbClr val=\"\(hex(f))\"/></a:solidFill>" } else { x += "<a:noFill/>" }
                x += "</a:tcPr></a:tc>"
            }
            x += "</a:tr>"
        }
        return x + "</a:tbl></a:graphicData></a:graphic></p:graphicFrame>"
    }
}

/// The smallest complete Office theme (colours, fonts and the three format lists every theme must have).
enum OOXMLTheme {
    static func xml(font: String) -> String {
        let f = XMLText.esc(font)
        let colours = [("dk1", "000000"), ("lt1", "FFFFFF"), ("dk2", "1F497D"), ("lt2", "EEECE1"), ("accent1", "4F81BD"), ("accent2", "C0504D"),
                       ("accent3", "9BBB59"), ("accent4", "8064A2"), ("accent5", "4BACC6"), ("accent6", "F79646"), ("hlink", "0000FF"), ("folHlink", "800080")]
        let scheme = colours.map { "<a:\($0.0)><a:srgbClr val=\"\($0.1)\"/></a:\($0.0)>" }.joined()
        let fill = "<a:solidFill><a:schemeClr val=\"phClr\"/></a:solidFill>"
        let line = "<a:ln w=\"9525\"><a:solidFill><a:schemeClr val=\"phClr\"/></a:solidFill></a:ln>"
        return PPTXWriter.head + "<a:theme xmlns:a=\"http://schemas.openxmlformats.org/drawingml/2006/main\" name=\"Office\"><a:themeElements><a:clrScheme name=\"Office\">\(scheme)</a:clrScheme>"
            + "<a:fontScheme name=\"Office\"><a:majorFont><a:latin typeface=\"\(f)\"/><a:ea typeface=\"\"/><a:cs typeface=\"\"/></a:majorFont><a:minorFont><a:latin typeface=\"\(f)\"/><a:ea typeface=\"\"/><a:cs typeface=\"\"/></a:minorFont></a:fontScheme>"
            + "<a:fmtScheme name=\"Office\"><a:fillStyleLst>\(fill)\(fill)\(fill)</a:fillStyleLst><a:lnStyleLst>\(line)\(line)\(line)</a:lnStyleLst><a:effectStyleLst><a:effectStyle><a:effectLst/></a:effectStyle><a:effectStyle><a:effectLst/></a:effectStyle><a:effectStyle><a:effectLst/></a:effectStyle></a:effectStyleLst><a:bgFillStyleLst>\(fill)\(fill)\(fill)</a:bgFillStyleLst></a:fmtScheme></a:themeElements><a:objectDefaults/><a:extraClrSchemeLst/></a:theme>"
    }
}
