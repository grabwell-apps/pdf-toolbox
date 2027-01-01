import Foundation

/// Form data files (T-A5.48–T-A5.52): export a form's values and read them back into fields with the same names.
public enum FormData {
    public enum Format: String, CaseIterable, Sendable {
        case fdf, xfdf, xml, csv, text, html, xdp, xlsx
        public var fileExtension: String { self == .text ? "txt" : rawValue }
        public var title: String {
            switch self {
            case .fdf: return "FDF"
            case .xfdf: return "XFDF"
            case .xml: return "XML"
            case .csv: return L("CSV (comma-separated)")
            case .text: return L("Text (tab-separated)")
            case .html: return "HTML"
            case .xdp: return "XDP"
            case .xlsx: return L("Excel workbook (.xlsx)")
            }
        }
        /// Formats that can be read back in.
        public static let importable: [Format] = [.fdf, .xfdf, .xml, .csv, .text, .xdp]
        public static func from(extension e: String) -> Format? {
            switch e.lowercased() { case "txt", "tab", "tsv": return .text; default: return Format(rawValue: e.lowercased()) }
        }
    }

    public struct ExportOptions: Sendable {
        public var includePasswords = false
        /// Include fields marked "don't export" (/Ff bit 3).
        public var includeNoExport = false
        public var includeEmpty = true
        public var includeButtons = false
        public init() {}
    }

    /// The (name, value) pairs a form exports, in form order.
    public static func pairs(_ form: PDFForm, options: ExportOptions = ExportOptions()) -> [(String, FieldValue)] {
        form.fields.compactMap { fl in
            if fl.kind == .pushButton && !options.includeButtons || fl.kind == .signature { return nil }
            if fl.flags.contains(.password) && !options.includePasswords { return nil }
            if fl.flags.contains(.noExport) && !options.includeNoExport { return nil }
            if fl.value.isEmpty && !options.includeEmpty && fl.kind != .checkBox && fl.kind != .radio { return nil }
            var v = fl.value
            if (fl.kind == .checkBox || fl.kind == .radio), v == .none { v = .state("Off") }
            return (fl.name, v)
        }
    }

    // MARK: Export

    public static func export(_ form: PDFForm, format: Format, fileName: String, ids: [Data] = [], options: ExportOptions = ExportOptions()) -> Data {
        let p = pairs(form, options: options)
        switch format {
        case .fdf: return fdf(p, fileName: fileName, ids: ids)
        case .xfdf: return Data(xfdf(p, fileName: fileName, ids: ids).utf8)
        case .xml: return Data(xml(p).utf8)
        case .xdp: return Data(xdp(p, fileName: fileName).utf8)
        case .csv: return Data(table(p, separator: ",").utf8)
        case .text: return Data(table(p, separator: "\t").utf8)
        case .html: return Data(html(p, title: fileName).utf8)
        case .xlsx: return XLSXWriter.workbook(rows: [p.map(\.0), p.map { $0.1.text }])
        }
    }

    /// One CSV row per file under one header row (batch extract, T-A5.50).
    public static func table(_ forms: [(file: String, form: PDFForm)], separator: String = ",", options: ExportOptions = ExportOptions()) -> String {
        var names: [String] = []
        var rows: [[String: String]] = []
        for (_, form) in forms {
            var row: [String: String] = [:]
            for (n, v) in pairs(form, options: options) { if !names.contains(n) { names.append(n) }; row[n] = v.text }
            rows.append(row)
        }
        var out = ([L("File")] + names).map { cell($0, separator) }.joined(separator: separator) + "\r\n"
        for (i, row) in rows.enumerated() {
            out += ([forms[i].file] + names.map { row[$0] ?? "" }).map { cell($0, separator) }.joined(separator: separator) + "\r\n"
        }
        return out
    }

    static func cell(_ s0: String, _ sep: String) -> String {
        // A value that a spreadsheet would run as a formula gets a leading apostrophe (T-A5.49); plain numbers stay.
        var s = s0
        if let c = s.first, "=+-@\t\r".contains(c), Double(s) == nil { s = "'" + s }
        if s.contains(sep) || s.contains("\"") || s.contains("\n") || s.contains("\r") { return "\"" + s.replacingOccurrences(of: "\"", with: "\"\"") + "\"" }
        return s
    }

    static func table(_ p: [(String, FieldValue)], separator: String) -> String {
        p.map { cell($0.0, separator) }.joined(separator: separator) + "\r\n" + p.map { cell($0.1.text, separator) }.joined(separator: separator) + "\r\n"
    }

    static func esc(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
    }

    static func fdf(_ p: [(String, FieldValue)], fileName: String, ids: [Data]) -> Data {
        // Nested /Kids for dotted names, as Acrobat writes them.
        final class Node { var kids: [(String, Node)] = []; var value: FieldValue? }
        let root = Node()
        for (n, v) in p {
            var cur = root
            for part in n.split(separator: ".").map(String.init) {
                if let k = cur.kids.first(where: { $0.0 == part }) { cur = k.1 } else { let nn = Node(); cur.kids.append((part, nn)); cur = nn }
            }
            cur.value = v
        }
        func obj(_ name: String, _ node: Node) -> PDFObject {
            var d = PDFDict([("T", .text(name))])
            if let v = node.value {
                switch v {
                case .none: break
                case .text(let s): d["V"] = .text(s)
                case .state(let s): d["V"] = .name(s.isEmpty ? "Off" : s)
                case .list(let l): d["V"] = .array(l.map { .text($0) })
                }
            }
            if !node.kids.isEmpty { d["Kids"] = .array(node.kids.map { obj($0.0, $0.1) }) }
            return .dict(d)
        }
        var fdf = PDFDict([("Fields", .array(root.kids.map { obj($0.0, $0.1) }))])
        if !fileName.isEmpty { fdf["F"] = .text(fileName) }
        if ids.count == 2 { fdf["ID"] = .array(ids.map { .string($0, hex: true) }) }
        var out = Data("%FDF-1.2\n%\u{E2}\u{E3}\u{CF}\u{D3}\n1 0 obj\n".utf8)
        PDFSerializer.write(.dict(PDFDict([("FDF", .dict(fdf))])), into: &out)
        out.append(contentsOf: Array("\nendobj\ntrailer\n<</Root 1 0 R>>\n%%EOF\n".utf8))
        return out
    }

    static func xfdf(_ p: [(String, FieldValue)], fileName: String, ids: [Data]) -> String {
        var s = "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<xfdf xmlns=\"http://ns.adobe.com/xfdf/\" xml:space=\"preserve\">\n<fields>\n"
        for (n, v) in p {
            s += "<field name=\"\(esc(n))\">"
            if case .list(let l) = v { for x in l { s += "<value>\(esc(x))</value>" } } else { s += "<value>\(esc(v.text))</value>" }
            s += "</field>\n"
        }
        s += "</fields>\n"
        if !fileName.isEmpty { s += "<f href=\"\(esc(fileName))\"/>\n" }
        if ids.count == 2 { s += "<ids original=\"\(ids[0].map { String(format: "%02X", $0) }.joined())\" modified=\"\(ids[1].map { String(format: "%02X", $0) }.joined())\"/>\n" }
        return s + "</xfdf>\n"
    }

    static func xmlName(_ s: String) -> String {
        var out = ""
        for (i, ch) in s.enumerated() {
            if ch.isLetter || ch == "_" || (i > 0 && (ch.isNumber || ch == "-" || ch == ".")) { out.append(ch) } else { out.append("_") }
        }
        return out.isEmpty ? "field" : out
    }

    /// Acrobat-style XML: one element per field, nested for dotted names.
    static func xml(_ p: [(String, FieldValue)]) -> String {
        var s = "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<fields xmlns:xfdf=\"http://ns.adobe.com/xfdf-transition/\">\n"
        for (n, v) in p {
            let parts = n.split(separator: ".").map(String.init)
            let open = parts.map { "<\(xmlName($0)) xfdf:original=\"\(esc($0))\">" }.joined()
            let close = parts.reversed().map { "</\(xmlName($0))>" }.joined()
            s += open + esc(v.text) + close + "\n"
        }
        return s + "</fields>\n"
    }

    static func xdp(_ p: [(String, FieldValue)], fileName: String) -> String {
        "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<xdp:xdp xmlns:xdp=\"http://ns.adobe.com/xdp/\">\n<xfa:datasets xmlns:xfa=\"http://www.xfa.org/schema/xfa-data/1.0/\">\n<xfa:data>\n"
            + xml(p).components(separatedBy: "\n").dropFirst().joined(separator: "\n")
            + "</xfa:data>\n</xfa:datasets>\n<pdf href=\"\(esc(fileName))\" xmlns=\"http://ns.adobe.com/xdp/pdf/\"/>\n</xdp:xdp>\n"
    }

    /// The values as a web form sends them (name=value&…, URL-encoded; several choices repeat the name).
    public static func urlEncoded(_ form: PDFForm, options: ExportOptions = ExportOptions()) -> String {
        var allowed = CharacterSet.alphanumerics; allowed.insert(charactersIn: "-._~")
        func enc(_ s: String) -> String { (s.addingPercentEncoding(withAllowedCharacters: allowed) ?? s).replacingOccurrences(of: "%20", with: "+") }
        var parts: [String] = []
        for (n, v) in pairs(form, options: options) {
            if case .list(let l) = v { for x in l { parts.append(enc(n) + "=" + enc(x)) } } else { parts.append(enc(n) + "=" + enc(v.text)) }
        }
        return parts.joined(separator: "&")
    }

    static func html(_ p: [(String, FieldValue)], title: String) -> String {
        var s = "<!DOCTYPE html>\n<html><head><meta charset=\"utf-8\"><title>\(esc(title))</title>\n<style>body{font:14px -apple-system,sans-serif}table{border-collapse:collapse}td,th{border:1px solid #bbb;padding:4px 8px;text-align:left}</style></head><body>\n"
        s += "<h1>\(esc(title))</h1>\n<table><tr><th>\(esc(L("Field")))</th><th>\(esc(L("Value")))</th></tr>\n"
        for (n, v) in p { s += "<tr><td>\(esc(n))</td><td>\(esc(v.text))</td></tr>\n" }
        return s + "</table></body></html>\n"
    }

    // MARK: Import

    public enum ImportError: Error, CustomStringConvertible {
        case unreadable(String)
        public var description: String { if case .unreadable(let s) = self { return L(s) }; return "" }
    }

    /// Reads (name, value) pairs from a data file. For CSV and text files with several data rows, `row` picks one.
    public static func read(_ data: Data, format: Format, row: Int = 0) throws -> [(String, FieldValue)] {
        switch format {
        case .fdf: return try readFDF(data)
        case .xfdf: return try readXFDF(data)
        case .xml, .xdp: return try readXML(data)
        case .csv, .text:
            let rows = parseTable(String(decoding: data, as: UTF8.self), separator: format == .csv ? "," : "\t")
            guard rows.count >= 2 else { throw ImportError.unreadable("The file has no data row under its header row.") }
            let header = rows[0]
            let r = rows[min(max(1, row + 1), rows.count - 1)]
            func plain(_ v: String) -> String { v.count > 1 && v.hasPrefix("'") && "=+-@\t\r".contains(v[v.index(after: v.startIndex)]) ? String(v.dropFirst()) : v }
            return header.enumerated().map { ($0.element, .text($0.offset < r.count ? plain(r[$0.offset]) : "")) }
        case .html, .xlsx: throw ImportError.unreadable("This kind of file can’t be imported.")
        }
    }

    /// All data rows of a CSV or text file as name → value maps (mail merge, T-A5.52).
    public static func rows(_ data: Data, separator: String) -> (header: [String], rows: [[String]]) {
        let all = parseTable(String(decoding: data, as: UTF8.self), separator: separator)
        guard let h = all.first else { return ([], []) }
        return (h, Array(all.dropFirst()).filter { !$0.allSatisfy(\.isEmpty) })
    }

    public static func parseTable(_ s: String, separator: String) -> [[String]] {
        var rows: [[String]] = [], row: [String] = [], cur = "", inQuotes = false
        let sep = Character(separator)
        var chars = Array(s)
        if chars.first == "\u{FEFF}" { chars.removeFirst() }
        var i = 0
        while i < chars.count {
            let c = chars[i]
            if inQuotes {
                if c == "\"" { if i + 1 < chars.count, chars[i + 1] == "\"" { cur.append("\""); i += 1 } else { inQuotes = false } } else { cur.append(c) }
            } else if c == "\"" && cur.isEmpty { inQuotes = true }
            else if c == sep { row.append(cur); cur = "" }
            else if c == "\n" || c == "\r\n" || c == "\r" { row.append(cur); cur = ""; rows.append(row); row = [] }
            else { cur.append(c) }
            i += 1
        }
        if !cur.isEmpty || !row.isEmpty { row.append(cur); rows.append(row) }
        return rows
    }

    /// The PDF a data file says it belongs to (FDF /F, XFDF <f href>), or nil (T-A5.94).
    public static func namedPDF(_ data: Data, format: Format) -> String? {
        switch format {
        case .fdf:
            var bytes = [UInt8](data)
            guard let h = PDFLexer.find(bytes, Array("%FDF-".utf8), from: 0, to: min(bytes.count, 1024)) else { return nil }
            bytes[h + 1] = UInt8(ascii: "P")
            guard let f = try? PDFFile(bytes: bytes), let fdf = f.dict(f.catalog["FDF"]) else { return nil }
            let spec = f.resolve(fdf["F"])
            if let s = spec.textValue, !s.isEmpty { return s }
            if let d = f.dict(spec) { return (f.resolve(d["UF"]).textValue ?? f.resolve(d["F"]).textValue).flatMap { $0.isEmpty ? nil : $0 } }
            return nil
        case .xfdf:
            let s = String(decoding: data, as: UTF8.self)
            guard let r = s.range(of: #"<f\s[^>]*href\s*=\s*"([^"]*)""#, options: .regularExpression) else { return nil }
            let m = String(s[r])
            guard let q1 = m.range(of: "href"), let open = m[q1.upperBound...].firstIndex(of: "\"") else { return nil }
            let rest = m[m.index(after: open)...]
            let v = String(rest.prefix { $0 != "\"" })
                .replacingOccurrences(of: "&amp;", with: "&").replacingOccurrences(of: "&quot;", with: "\"").replacingOccurrences(of: "&apos;", with: "'")
                .replacingOccurrences(of: "&lt;", with: "<").replacingOccurrences(of: "&gt;", with: ">")
            return v.isEmpty ? nil : v
        default: return nil
        }
    }

    /// Resolves a data file's PDF name against the data file's folder (absolute paths and file URLs kept).
    public static func resolvePDF(_ name: String, relativeTo dataFile: URL) -> URL {
        if name.hasPrefix("file:"), let u = URL(string: name) { return u }
        let n = name.replacingOccurrences(of: "\\", with: "/")
        if n.hasPrefix("/") { return URL(fileURLWithPath: n) }
        return dataFile.deletingLastPathComponent().appendingPathComponent(n).standardizedFileURL
    }

    static func readFDF(_ data: Data) throws -> [(String, FieldValue)] {
        var bytes = [UInt8](data)
        guard let h = PDFLexer.find(bytes, Array("%FDF-".utf8), from: 0, to: min(bytes.count, 1024)) else { throw ImportError.unreadable("The file isn’t an FDF file.") }
        bytes[h + 1] = UInt8(ascii: "P")
        guard let f = try? PDFFile(bytes: bytes), let fdf = f.dict(f.catalog["FDF"]) else { throw ImportError.unreadable("The FDF file can’t be read.") }
        var out: [(String, FieldValue)] = []
        func walk(_ o: PDFObject, _ prefix: String, depth: Int) {
            guard depth < 32, let d = f.dict(o) else { return }
            let t = f.resolve(d["T"]).textValue ?? ""
            let name = prefix.isEmpty ? t : (t.isEmpty ? prefix : prefix + "." + t)
            if let v = d["V"] {
                switch f.resolve(v) {
                case .name(let n): out.append((name, .state(n)))
                case .array(let a): out.append((name, .list(a.compactMap { f.resolve($0).textValue })))
                case let x: out.append((name, .text(x.textValue ?? "")))
                }
            }
            for k in f.array(d["Kids"]) ?? [] { walk(k, name, depth: depth + 1) }
        }
        for item in f.array(fdf["Fields"]) ?? [] { walk(item, "", depth: 0) }
        return out
    }

    static func readXFDF(_ data: Data) throws -> [(String, FieldValue)] {
        let parser = XMLFieldParser(xfdf: true)
        guard parser.parse(data) else { throw ImportError.unreadable("The XFDF file can’t be read.") }
        return parser.out
    }

    static func readXML(_ data: Data) throws -> [(String, FieldValue)] {
        let parser = XMLFieldParser(xfdf: false)
        guard parser.parse(data) else { throw ImportError.unreadable("The XML file can’t be read.") }
        return parser.out
    }

    /// Matches imported pairs to a form's fields: exact names first, then the last name part (case-insensitive).
    /// Returns the values to set and the names that matched nothing.
    public static func match(_ pairs: [(String, FieldValue)], to form: PDFForm) -> (values: [String: FieldValue], unmatched: [String]) {
        var values: [String: FieldValue] = [:], unmatched: [String] = []
        let byName = Dictionary(form.fields.map { ($0.name, $0) }, uniquingKeysWith: { a, _ in a })
        for (n, v) in pairs {
            guard let fl = byName[n] ?? form.fields.first(where: { $0.name.caseInsensitiveCompare(n) == .orderedSame }) else { unmatched.append(n); continue }
            guard fl.kind != .pushButton, fl.kind != .signature else { continue }
            var value = v
            if fl.kind == .checkBox || fl.kind == .radio {
                let s = v.text
                // Accept the state name, the export value, or common yes/no words.
                if s.isEmpty || ["off", "no", "false", "0"].contains(s.lowercased()) { value = .state("Off") }
                else if fl.onStates.contains(s) { value = .state(s) }
                else if let i = fl.options.firstIndex(where: { $0.export == s }), i < fl.widgets.count, let on = fl.widgets[i].onState { value = .state(on) }
                else if fl.kind == .checkBox, let on = fl.onStates.first { value = .state(on) }
                else { value = .state(s) }
            } else if case .state(let s) = v { value = .text(s) }
            values[fl.name] = value
        }
        return (values, unmatched)
    }
}

/// Reads field values from XFDF (<field name><value>) or Acrobat-style XML (nested elements).
final class XMLFieldParser: NSObject, XMLParserDelegate {
    let xfdf: Bool
    var out: [(String, FieldValue)] = []
    var stack: [String] = []
    var text = ""
    var values: [String] = []
    var hadChild: [Bool] = []
    var inData = false
    init(xfdf: Bool) { self.xfdf = xfdf }

    func parse(_ d: Data) -> Bool { let p = XMLParser(data: d); p.delegate = self; return p.parse() }

    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String] = [:]) {
        let local = name.split(separator: ":").last.map(String.init) ?? name
        if xfdf {
            if local == "field" { stack.append(attributes["name"] ?? ""); values = [] }
            if local == "value" { text = "" }
            return
        }
        if local == "data" || local == "fields" || local == "datasets" || local == "xdp" { inData = true; return }
        guard inData else { return }
        if !hadChild.isEmpty { hadChild[hadChild.count - 1] = true }
        stack.append(attributes["xfdf:original"] ?? local)
        hadChild.append(false)
        text = ""
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) { text += string }

    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
        let local = name.split(separator: ":").last.map(String.init) ?? name
        if xfdf {
            if local == "value" { values.append(text) }
            if local == "field" {
                let full = stack.joined(separator: ".")
                if !values.isEmpty { out.append((full, values.count == 1 ? .text(values[0]) : .list(values))) }
                stack.removeLast()
            }
            return
        }
        if local == "data" || local == "fields" { inData = false; return }
        guard inData, !stack.isEmpty else { return }
        if hadChild.last == false { out.append((stack.joined(separator: "."), .text(text))) }
        stack.removeLast(); hadChild.removeLast(); text = ""
    }
}

/// A minimal .xlsx writer (one sheet of text cells) with our own stored (uncompressed) zip container.
public enum XLSXWriter {
    public static func workbook(rows: [[String]], sheetName: String = "Sheet1") -> Data {
        func esc(_ s: String) -> String { FormData.esc(s) }
        func col(_ i: Int) -> String {
            var n = i + 1, s = ""
            while n > 0 { let r = (n - 1) % 26; s = String(UnicodeScalar(65 + r)!) + s; n = (n - 1) / 26 }
            return s
        }
        var sheet = "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?>\n<worksheet xmlns=\"http://schemas.openxmlformats.org/spreadsheetml/2006/main\"><sheetData>"
        for (r, row) in rows.enumerated() {
            sheet += "<row r=\"\(r + 1)\">"
            for (c, v) in row.enumerated() { sheet += "<c r=\"\(col(c))\(r + 1)\" t=\"inlineStr\"><is><t xml:space=\"preserve\">\(esc(v))</t></is></c>" }
            sheet += "</row>"
        }
        sheet += "</sheetData></worksheet>"
        let files: [(String, String)] = [
            ("[Content_Types].xml", "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?>\n<Types xmlns=\"http://schemas.openxmlformats.org/package/2006/content-types\"><Default Extension=\"rels\" ContentType=\"application/vnd.openxmlformats-package.relationships+xml\"/><Default Extension=\"xml\" ContentType=\"application/xml\"/><Override PartName=\"/xl/workbook.xml\" ContentType=\"application/vnd.openxmlformats-officedocument.spreadsheetml.sheet.main+xml\"/><Override PartName=\"/xl/worksheets/sheet1.xml\" ContentType=\"application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml\"/></Types>"),
            ("_rels/.rels", "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?>\n<Relationships xmlns=\"http://schemas.openxmlformats.org/package/2006/relationships\"><Relationship Id=\"rId1\" Type=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument\" Target=\"xl/workbook.xml\"/></Relationships>"),
            ("xl/workbook.xml", "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?>\n<workbook xmlns=\"http://schemas.openxmlformats.org/spreadsheetml/2006/main\" xmlns:r=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships\"><sheets><sheet name=\"\(esc(sheetName))\" sheetId=\"1\" r:id=\"rId1\"/></sheets></workbook>"),
            ("xl/_rels/workbook.xml.rels", "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?>\n<Relationships xmlns=\"http://schemas.openxmlformats.org/package/2006/relationships\"><Relationship Id=\"rId1\" Type=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships/worksheet\" Target=\"worksheets/sheet1.xml\"/></Relationships>"),
            ("xl/worksheets/sheet1.xml", sheet),
        ]
        return StoredZip.archive(files.map { ($0.0, Data($0.1.utf8)) })
    }
}

/// Zip archive with stored (uncompressed) entries (PKWARE APPNOTE §4.3).
public enum StoredZip {
    static let crcTable: [UInt32] = (0..<256).map { i -> UInt32 in
        var c = UInt32(i)
        for _ in 0..<8 { c = c & 1 != 0 ? 0xEDB88320 ^ (c >> 1) : c >> 1 }
        return c
    }
    public static func crc32(_ d: Data) -> UInt32 {
        var c: UInt32 = 0xFFFFFFFF
        for b in d { c = crcTable[Int((c ^ UInt32(b)) & 0xFF)] ^ (c >> 8) }
        return c ^ 0xFFFFFFFF
    }
    public static func archive(_ entries: [(String, Data)]) -> Data {
        ZipArchive.archive(entries.map { ZipArchive.Entry($0.0, $0.1, store: true) })
    }
}
