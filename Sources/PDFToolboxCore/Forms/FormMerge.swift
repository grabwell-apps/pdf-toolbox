import Foundation

/// Populate Forms (mail merge, T-A5.52): one filled copy of a form for each row of a table, and collecting the
/// data of many filled forms into one table (T-A5.50).
public enum FormMerge {
    public struct Options: Equatable, Sendable {
        /// Burn the values into the pages so the copies can't be changed as forms.
        public var flatten = false
        /// Keep the fields but make them read-only.
        public var readOnly = false
        /// "Ada   Lovelace" → "Ada Lovelace".
        public var collapseSpaces = true
        /// Hide fields left empty, so blank boxes don't print.
        public var hideEmpty = false
        /// How dates are written in the table (e.g. "dd/mm/yyyy"); date fields then get them in their own format.
        public var dataDateFormat: String? = nil
        /// File names: {row}, {file} (the form's name) and {Column heading}; unsafe characters are replaced.
        public var namePattern = "{file} {row}"
        public init() {}
    }

    /// Matches fields to columns: same name, then the same letters and digits ignoring case and spacing, then the
    /// last part of a dotted name. Returns field name → column index.
    public static func guess(fields: [FormField], headers: [String]) -> [String: Int] {
        func norm(_ s: String) -> String { s.lowercased().filter { $0.isLetter || $0.isNumber } }
        var out: [String: Int] = [:]
        var taken = Set<Int>()
        let usable = fields.filter { $0.kind != .pushButton && $0.kind != .signature }
        for pass in 0..<3 {
            for fl in usable where out[fl.name] == nil {
                let key: String = pass == 0 ? fl.name : pass == 1 ? norm(fl.name) : norm(fl.name.split(separator: ".").last.map(String.init) ?? fl.name)
                guard !key.isEmpty else { continue }
                if let i = headers.indices.first(where: { !taken.contains($0) && (pass == 0 ? headers[$0] == key : norm(headers[$0]) == key) }) {
                    out[fl.name] = i; taken.insert(i)
                }
            }
        }
        return out
    }

    /// Rows to use, 1-based in the text ("1,3,5-12"; blank = all), as 0-based indexes; nil when the text isn't valid.
    public static func rows(_ spec: String, count: Int) -> [Int]? {
        let t = spec.trimmingCharacters(in: .whitespaces)
        if t.isEmpty { return Array(0..<count) }
        var out: [Int] = []
        for part in t.split(separator: ",") {
            let p = part.trimmingCharacters(in: .whitespaces)
            let ends = p.split(separator: "-", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
            guard (1...2).contains(ends.count), let a = Int(ends[0]), a >= 1 else { return nil }
            let b = ends.count == 2 ? (Int(ends[1]) ?? -1) : a
            guard b >= a, b <= count else { return nil }
            for r in a...b where !out.contains(r - 1) { out.append(r - 1) }
        }
        return out.isEmpty ? nil : out
    }

    /// The template already holds values (they'll be replaced in every copy).
    public static func hasData(_ form: PDFForm) -> Bool {
        form.fields.contains { $0.kind != .pushButton && $0.kind != .signature && $0.isFilled }
    }

    /// One copy of the form filled from one row.
    public static func fill(_ template: PDFFile, header: [String], row: [String], mapping: [String: Int], options: Options = Options(),
                            name: String = "", producer: String) throws -> Data {
        let form = FormReader.read(template)
        var pairs: [(String, FieldValue)] = []
        for (field, col) in mapping {
            var v = col < row.count ? row[col] : ""
            if options.collapseSpaces { v = v.split(whereSeparator: \.isWhitespace).joined(separator: " ") }
            if let df = options.dataDateFormat, !v.isEmpty, let fl = form.field(named: field), let js = fl.script(.format),
               case .date(let own) = FieldScript.parse(js), let d = FieldScript.parseDate(v, format: df) {
                v = FieldScript.formatDate(d, own)
            }
            pairs.append((field, .text(v)))
        }
        var values = FormData.match(pairs, to: form).values
        // Fields not mapped keep the template's value; mapped empties clear it.
        for (n, v) in values where v == .text("") { values[n] = form.field(named: n)?.kind.isButton == true ? .state("Off") : FieldValue.none }
        let session = FormSession(form: form)
        _ = session.set(values)
        _ = session.recalculate()
        var ch = FormWriter.Changes()
        for fl in form.fields where session.value(fl.name) != fl.value { ch.values[fl.name] = session.value(fl.name) }
        if options.readOnly || options.hideEmpty {
            for var fl in form.fields where fl.kind != .pushButton && fl.kind != .signature {
                var changed = false
                if options.readOnly, !fl.isReadOnly { fl.flags.insert(.readOnly); changed = true }
                if options.hideEmpty, !session.withValue(fl).isFilled {
                    for k in fl.widgets.indices { fl.widgets[k].flags |= 2 }
                    changed = true
                }
                if changed { if let v = ch.values[fl.name] { fl.value = v }; ch.upserts.append(fl) }
            }
        }
        var data = ch.isEmpty ? Data(template.bytes) : try FormWriter.apply(ch, to: template, name: name, producer: producer)
        if options.flatten, let flat = try FormWriter.flatten(PDFFile(data: data), name: name, producer: producer) { data = flat }
        return data
    }

    /// A file name for one copy (without extension).
    public static func fileName(_ pattern: String, row: Int, file: String, header: [String], values: [String]) -> String {
        var out = pattern.replacingOccurrences(of: "{row}", with: "\(row)").replacingOccurrences(of: "{file}", with: file)
        for (i, h) in header.enumerated() where !h.isEmpty {
            out = out.replacingOccurrences(of: "{\(h)}", with: i < values.count ? values[i] : "")
        }
        let bad = CharacterSet(charactersIn: "/\\:*?\"<>|").union(.controlCharacters).union(.newlines)
        out = out.components(separatedBy: bad).joined(separator: "-").trimmingCharacters(in: .whitespaces)
        while out.hasPrefix(".") { out.removeFirst() }
        return out.isEmpty ? "\(file) \(row)" : String(out.prefix(200))
    }

    /// Adds one form's data as a row of an existing CSV, adding columns for fields it doesn't have yet (T-A5.50).
    public static func append(_ form: PDFForm, file: String, to csv: String, separator: String = ",") -> String {
        let table = FormData.parseTable(csv, separator: separator).filter { !$0.allSatisfy(\.isEmpty) }
        let fresh = FormData.table([(file, form)], separator: separator)
        guard var header = table.first else { return fresh }
        let newRows = FormData.parseTable(fresh, separator: separator).filter { !$0.allSatisfy(\.isEmpty) }
        guard newRows.count == 2 else { return csv }
        let (nh, nv) = (newRows[0], newRows[1])
        for h in nh where !header.contains(h) { header.append(h) }
        func cell(_ s: String) -> String {
            s.contains(separator) || s.contains("\"") || s.contains("\n") ? "\"" + s.replacingOccurrences(of: "\"", with: "\"\"") + "\"" : s
        }
        var lines = [header.map(cell).joined(separator: separator)]
        for r in table.dropFirst() { lines.append(header.indices.map { $0 < r.count ? cell(r[$0]) : "" }.joined(separator: separator)) }
        lines.append(header.map { h in nh.firstIndex(of: h).map { $0 < nv.count ? cell(nv[$0]) : "" } ?? "" }.joined(separator: separator))
        return lines.joined(separator: "\r\n") + "\r\n"
    }
}
