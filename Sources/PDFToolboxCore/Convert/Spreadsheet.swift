import Foundation

/// A worksheet built from a PDF page: text pieces placed in rows and columns by where they sit, ruled tables cell for
/// cell, numbers recognised as numbers.
public struct Sheet {
    public enum Value: Equatable {
        case text(String)
        /// The number and the format it was shown in ("#,##0.00", "0%", …).
        case number(Double, format: String?)
    }
    public struct Cell: Equatable {
        public var value: Value
        public var bold = false
        public var fill: String?   // RRGGBB
    }
    public var name: String
    /// rows[r][c], nil for empty cells.
    public var rows: [[Cell?]]
    public var columnWidths: [Double]   // points
    public init(name: String, rows: [[Cell?]], columnWidths: [Double]) { self.name = name; self.rows = rows; self.columnWidths = columnWidths }
}

public enum SheetBuilder {
    /// One sheet per page, or every page on one sheet one after another.
    public static func sheets(_ pages: [PageContents], flow: FlowDocument, onePerPage: Bool = true) -> [Sheet] {
        var out: [Sheet] = []
        var all: [Sheet] = []
        for (k, page) in pages.enumerated() {
            let tables: [FlowTable] = k < flow.pages.count ? flow.pages[k].blocks.compactMap { if case .table(let t) = $0 { return t } else { return nil } } : []
            let s = sheet(page, tables: tables, name: String(format: L("Page %d"), k + 1))
            if onePerPage { out.append(s) } else { all.append(s) }
        }
        if !onePerPage {
            var rows: [[Sheet.Cell?]] = []
            var widths: [Double] = []
            for s in all {
                if !rows.isEmpty { rows.append([]) }
                rows += s.rows
                for (i, w) in s.columnWidths.enumerated() { if i < widths.count { widths[i] = max(widths[i], w) } else { widths.append(w) } }
            }
            out = [Sheet(name: L("Sheet1"), rows: rows, columnWidths: widths)]
        }
        return out
    }

    struct Piece { var text: String; var rect: CGRect; var bold: Bool; var fill: String? }

    static func sheet(_ page: PageContents, tables: [FlowTable], name: String) -> Sheet {
        // Pieces outside tables: each text line (lines are already cut at wide gaps).
        var pieces: [Piece] = []
        var tableEdges: [Double] = []
        for l in page.lines where !tables.contains(where: { $0.rect.insetBy(dx: -2, dy: -2).contains(CGPoint(x: l.rect.midX, y: l.rect.midY)) }) {
            pieces.append(Piece(text: l.text, rect: l.rect, bold: l.mainFont.bold, fill: nil))
        }
        // Table cells keep their own grid; they are placed as pieces at their cell's position.
        for t in tables {
            var y = t.rect.minY
            var edge = t.rect.minX
            tableEdges.append(edge)
            for w in t.columnWidths { edge += w; tableEdges.append(edge) }
            for (r, row) in t.rows.enumerated() {
                var x = t.rect.minX
                for (c, cell) in row.enumerated() {
                    let rect = CGRect(x: x, y: y, width: t.columnWidths[c], height: t.rowHeights[r])
                    let text = cell.text.trimmingCharacters(in: .whitespacesAndNewlines)
                    let bold = cell.paragraphs.first?.runs.first?.font.bold ?? false
                    let fill = cell.fill.map { PPTXWriter.hex($0) }
                    if !text.isEmpty || fill != nil { pieces.append(Piece(text: text, rect: rect.insetBy(dx: 1, dy: 1), bold: bold, fill: fill)) }
                    x += t.columnWidths[c]
                }
                y += t.rowHeights[r]
            }
        }
        guard !pieces.isEmpty else { return Sheet(name: name, rows: [], columnWidths: []) }
        // Columns: gaps in the x coverage of the text outside tables, plus every table's own column edges (cells
        // touch, so their gaps are too thin to find).
        let minX = pieces.map(\.rect.minX).min()!, maxX = pieces.map(\.rect.maxX).max()!
        let tableCellCount = pieces.count - page.lines.filter { l in !tables.contains(where: { $0.rect.insetBy(dx: -2, dy: -2).contains(CGPoint(x: l.rect.midX, y: l.rect.midY)) }) }.count
        let step = 2.0
        let n = max(1, Int(((maxX - minX) / step).rounded(.up)) + 1)
        var cover = [Bool](repeating: false, count: n)
        for p in pieces.dropLast(tableCellCount) {
            let a = Int(((p.rect.minX - minX) / step).rounded(.down)), b = Int(((p.rect.maxX - minX) / step).rounded(.up))
            for k in max(0, a)...min(n - 1, max(a, b - 1)) { cover[k] = true }
        }
        var bounds: [Double] = [minX]
        var k = 0
        while k < n {
            if !cover[k] { let s = k; while k < n, !cover[k] { k += 1 }; bounds.append(minX + Double(s + k) / 2 * step) } else { k += 1 }
        }
        bounds.append(maxX + 1)
        bounds += tableEdges.filter { $0 > minX + 1 && $0 < maxX }
        bounds = DocumentRebuilder.unique(bounds.sorted(), tolerance: 3)
        // Pieces that span several columns (titles) go in the column where they start.
        func column(_ p: Piece) -> Int { max(0, (bounds.lastIndex { $0 <= p.rect.minX + 1 } ?? 0)) }
        // Rows: pieces whose middles are close vertically.
        let sorted = pieces.sorted { $0.rect.midY < $1.rect.midY }
        var rowGroups: [[Piece]] = []
        for p in sorted {
            if let last = rowGroups.last?.last, abs(p.rect.midY - last.rect.midY) < max(3, min(p.rect.height, last.rect.height) * 0.5) { rowGroups[rowGroups.count - 1].append(p) }
            else { rowGroups.append([p]) }
        }
        let cols = max(1, bounds.count - 1)
        var rows: [[Sheet.Cell?]] = []
        for g in rowGroups {
            var row = [Sheet.Cell?](repeating: nil, count: cols)
            for p in g.sorted(by: { $0.rect.minX < $1.rect.minX }) {
                var c = min(cols - 1, column(p))
                while c < cols - 1, row[c] != nil { c += 1 }
                if let existing = row[c], case .text(let t) = existing.value { row[c]!.value = .text(t + " " + p.text); continue }
                row[c] = Sheet.Cell(value: value(p.text), bold: p.bold, fill: p.fill)
            }
            rows.append(row)
        }
        let widths = (0..<cols).map { max(20, bounds[$0 + 1] - bounds[$0]) }
        return Sheet(name: name, rows: rows, columnWidths: widths)
    }

    /// "1,200.50" → 1200.5 shown as #,##0.00; "(300)" → -300; "12%" → 0.12 as 0%; "€ 9.99" → 9.99. Leading zeros
    /// ("00123") and anything else stay text.
    public static func value(_ raw: String) -> Sheet.Value {
        var s = raw.trimmingCharacters(in: .whitespaces)
        guard !s.isEmpty, s.count < 30 else { return .text(raw) }
        var negative = false, percent = false, currency: String?
        if s.hasPrefix("("), s.hasSuffix(")") { negative = true; s = String(s.dropFirst().dropLast()) }
        if s.hasPrefix("-") || s.hasPrefix("\u{2212}") { negative = true; s = String(s.dropFirst()) }
        if s.hasSuffix("%") { percent = true; s = String(s.dropLast()).trimmingCharacters(in: .whitespaces) }
        for sym in ["$", "€", "£", "¥", "₹", "Rs", "CHF"] where s.hasPrefix(sym) || s.hasSuffix(sym) {
            currency = sym; s = s.replacingOccurrences(of: sym, with: "").trimmingCharacters(in: .whitespaces)
        }
        guard let first = s.first, first.isNumber || first == "." else { return .text(raw) }
        if s.count > 1, s.hasPrefix("0"), !s.hasPrefix("0."), !s.hasPrefix("0,") { return .text(raw) }
        let groupedComma = s.range(of: #"^\d{1,3}(,\d{3})+(\.\d+)?$"#, options: .regularExpression) != nil
        let plain = s.range(of: #"^\d+(\.\d+)?$"#, options: .regularExpression) != nil
        guard groupedComma || plain, let v = Double(s.replacingOccurrences(of: ",", with: "")) else { return .text(raw) }
        let decimals = s.split(separator: ".").count == 2 ? s.split(separator: ".")[1].count : 0
        var format: String?
        let base = (groupedComma ? "#,##0" : "0") + (decimals > 0 ? "." + String(repeating: "0", count: min(decimals, 6)) : "")
        if percent { format = base.replacingOccurrences(of: "#,##", with: "") + "%" }
        else if let c = currency { format = "\"\(c)\"" + base }
        else if groupedComma || decimals > 0 { format = base }
        let number = (negative ? -v : v) / (percent ? 100 : 1)
        return .number(number, format: format)
    }
}

/// Writes .xlsx workbooks: several sheets, bold text, fills, number formats and column widths.
public enum XLSXBook {
    public static func write(_ sheets: [Sheet], date: Date = Date()) -> Data {
        let head = "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?>\n"
        let main = "http://schemas.openxmlformats.org/spreadsheetml/2006/main"
        // Styles: one cell format per (bold, fill, number format).
        var formats: [String] = []          // custom number formats, id 164…
        var fills: [String] = []            // RRGGBB
        var xfs: [(bold: Bool, fill: Int, numFmt: Int)] = [(false, 0, 0)]
        func style(_ c: Sheet.Cell) -> Int {
            var nf = 0
            if case .number(_, let f?) = c.value {
                if let i = formats.firstIndex(of: f) { nf = 164 + i } else { formats.append(f); nf = 164 + formats.count - 1 }
            }
            var fi = 0
            if let f = c.fill { if let i = fills.firstIndex(of: f) { fi = i + 2 } else { fills.append(f); fi = fills.count + 1 } }
            let key = (c.bold, fi, nf)
            if let i = xfs.firstIndex(where: { $0 == key }) { return i }
            xfs.append(key); return xfs.count - 1
        }
        func col(_ i: Int) -> String {
            var n = i + 1, s = ""
            while n > 0 { let r = (n - 1) % 26; s = String(UnicodeScalar(65 + r)!) + s; n = (n - 1) / 26 }
            return s
        }
        var sheetXML: [String] = []
        var usedNames = Set<String>()
        var names: [String] = []
        for s in sheets {
            var name = String(s.name.filter { !"[]:*?/\\".contains($0) }.prefix(31))
            if name.isEmpty { name = "Sheet" }
            var unique = name, k = 2
            while usedNames.contains(unique.lowercased()) { unique = String(name.prefix(27)) + " (\(k))"; k += 1 }
            usedNames.insert(unique.lowercased()); names.append(unique)
            var x = head + "<worksheet xmlns=\"\(main)\"><sheetViews><sheetView workbookViewId=\"0\"/></sheetViews><sheetFormatPr defaultRowHeight=\"15\"/>"
            if !s.columnWidths.isEmpty {
                x += "<cols>"
                for (i, w) in s.columnWidths.enumerated() { x += "<col min=\"\(i + 1)\" max=\"\(i + 1)\" width=\"\(String(format: "%.2f", min(255, max(4, w / 5.25))))\" customWidth=\"1\"/>" }
                x += "</cols>"
            }
            x += "<sheetData>"
            for (r, row) in s.rows.enumerated() {
                x += "<row r=\"\(r + 1)\">"
                for (c, cell) in row.enumerated() {
                    guard let cell else { continue }
                    let ref = "\(col(c))\(r + 1)", st = style(cell)
                    let sAttr = st == 0 ? "" : " s=\"\(st)\""
                    switch cell.value {
                    case .number(let v, _): x += "<c r=\"\(ref)\"\(sAttr)><v>\(v == v.rounded() && abs(v) < 1e15 ? String(Int64(v)) : String(v))</v></c>"
                    case .text(let t): x += "<c r=\"\(ref)\"\(sAttr) t=\"inlineStr\"><is><t xml:space=\"preserve\">\(XMLText.esc(t))</t></is></c>"
                    }
                }
                x += "</row>"
            }
            x += "</sheetData><pageMargins left=\"0.7\" right=\"0.7\" top=\"0.75\" bottom=\"0.75\" header=\"0.3\" footer=\"0.3\"/></worksheet>"
            sheetXML.append(x)
        }
        if sheetXML.isEmpty { sheetXML.append(head + "<worksheet xmlns=\"\(main)\"><sheetData/></worksheet>"); names.append("Sheet1") }
        var stylesXML = head + "<styleSheet xmlns=\"\(main)\">"
        if !formats.isEmpty {
            stylesXML += "<numFmts count=\"\(formats.count)\">" + formats.enumerated().map { "<numFmt numFmtId=\"\(164 + $0.offset)\" formatCode=\"\(XMLText.esc($0.element))\"/>" }.joined() + "</numFmts>"
        }
        stylesXML += "<fonts count=\"2\"><font><sz val=\"11\"/><name val=\"Calibri\"/></font><font><b/><sz val=\"11\"/><name val=\"Calibri\"/></font></fonts>"
        stylesXML += "<fills count=\"\(2 + fills.count)\"><fill><patternFill patternType=\"none\"/></fill><fill><patternFill patternType=\"gray125\"/></fill>"
        for f in fills { stylesXML += "<fill><patternFill patternType=\"solid\"><fgColor rgb=\"FF\(f)\"/><bgColor indexed=\"64\"/></patternFill></fill>" }
        stylesXML += "</fills><borders count=\"1\"><border><left/><right/><top/><bottom/><diagonal/></border></borders><cellStyleXfs count=\"1\"><xf numFmtId=\"0\" fontId=\"0\" fillId=\"0\" borderId=\"0\"/></cellStyleXfs>"
        stylesXML += "<cellXfs count=\"\(xfs.count)\">"
        for x in xfs {
            stylesXML += "<xf numFmtId=\"\(x.numFmt)\" fontId=\"\(x.bold ? 1 : 0)\" fillId=\"\(x.fill)\" borderId=\"0\" xfId=\"0\"\(x.numFmt > 0 ? " applyNumberFormat=\"1\"" : "")\(x.bold ? " applyFont=\"1\"" : "")\(x.fill > 0 ? " applyFill=\"1\"" : "")/>"
        }
        stylesXML += "</cellXfs><cellStyles count=\"1\"><cellStyle name=\"Normal\" xfId=\"0\" builtinId=\"0\"/></cellStyles></styleSheet>"

        var entries: [ZipArchive.Entry] = []
        var types = head + "<Types xmlns=\"http://schemas.openxmlformats.org/package/2006/content-types\"><Default Extension=\"rels\" ContentType=\"application/vnd.openxmlformats-package.relationships+xml\"/><Default Extension=\"xml\" ContentType=\"application/xml\"/><Override PartName=\"/xl/workbook.xml\" ContentType=\"application/vnd.openxmlformats-officedocument.spreadsheetml.sheet.main+xml\"/><Override PartName=\"/xl/styles.xml\" ContentType=\"application/vnd.openxmlformats-officedocument.spreadsheetml.styles+xml\"/>"
        for i in sheetXML.indices { types += "<Override PartName=\"/xl/worksheets/sheet\(i + 1).xml\" ContentType=\"application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml\"/>" }
        types += "<Override PartName=\"/docProps/core.xml\" ContentType=\"application/vnd.openxmlformats-package.core-properties+xml\"/></Types>"
        entries.append(.init("[Content_Types].xml", types))
        entries.append(.init("_rels/.rels", head + "<Relationships xmlns=\"http://schemas.openxmlformats.org/package/2006/relationships\"><Relationship Id=\"rId1\" Type=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument\" Target=\"xl/workbook.xml\"/><Relationship Id=\"rId2\" Type=\"http://schemas.openxmlformats.org/package/2006/relationships/metadata/core-properties\" Target=\"docProps/core.xml\"/></Relationships>"))
        var wb = head + "<workbook xmlns=\"\(main)\" xmlns:r=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships\"><sheets>"
        for (i, n) in names.enumerated() { wb += "<sheet name=\"\(XMLText.esc(n))\" sheetId=\"\(i + 1)\" r:id=\"rId\(i + 1)\"/>" }
        entries.append(.init("xl/workbook.xml", wb + "</sheets></workbook>"))
        var rels = head + "<Relationships xmlns=\"http://schemas.openxmlformats.org/package/2006/relationships\">"
        for i in sheetXML.indices { rels += "<Relationship Id=\"rId\(i + 1)\" Type=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships/worksheet\" Target=\"worksheets/sheet\(i + 1).xml\"/>" }
        rels += "<Relationship Id=\"rIdStyles\" Type=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships/styles\" Target=\"styles.xml\"/></Relationships>"
        entries.append(.init("xl/_rels/workbook.xml.rels", rels))
        entries.append(.init("xl/styles.xml", stylesXML))
        for (i, x) in sheetXML.enumerated() { entries.append(.init("xl/worksheets/sheet\(i + 1).xml", x)) }
        let iso = ISO8601DateFormatter().string(from: date)
        entries.append(.init("docProps/core.xml", head + "<cp:coreProperties xmlns:cp=\"http://schemas.openxmlformats.org/package/2006/metadata/core-properties\" xmlns:dc=\"http://purl.org/dc/elements/1.1/\" xmlns:dcterms=\"http://purl.org/dc/terms/\" xmlns:xsi=\"http://www.w3.org/2001/XMLSchema-instance\"><dcterms:created xsi:type=\"dcterms:W3CDTF\">\(iso)</dcterms:created><dcterms:modified xsi:type=\"dcterms:W3CDTF\">\(iso)</dcterms:modified></cp:coreProperties>"))
        return ZipArchive.archive(entries, date: date)
    }
}
