import Foundation

/// The description of a document (T-A11.8–T-A11.14): the document information dictionary and the XMP metadata
/// stream, read together and written together so they never disagree.
public struct DocumentMetadata: Equatable, Sendable {
    public enum Trapped: String, CaseIterable, Sendable { case notSet, yes, no, unknown }

    public var title = ""
    public var author = ""
    public var subject = ""
    public var keywords: [String] = []
    public var creator = ""
    public var producer = ""
    public var created: Date?
    public var modified: Date?
    public var trapped: Trapped = .notSet
    /// Other entries of the information dictionary, in order (T-A11.12).
    public var custom: [CustomProperty] = []
    /// The raw XMP packet, when the file has one.
    public var xmp: String?
    /// The document claims PDF/UA-1 in its metadata (T-A11.32). Only a claim: checking comes with M9.
    public var claimsPDFUA = false

    public struct CustomProperty: Equatable, Sendable, Identifiable {
        public var id = UUID()
        public var name: String
        public var value: String
        public init(name: String, value: String) { self.name = name; self.value = value }
        public static func == (a: Self, b: Self) -> Bool { a.name == b.name && a.value == b.value }
    }

    public init() {}

    static let standardKeys: Set<String> = ["Title", "Author", "Subject", "Keywords", "Creator", "Producer", "CreationDate", "ModDate", "Trapped"]

    /// Keywords are stored as one text; commas or semicolons separate them.
    public static func splitKeywords(_ s: String) -> [String] {
        s.split(whereSeparator: { $0 == "," || $0 == ";" || $0 == "\n" }).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }
    public var keywordsText: String { keywords.joined(separator: ", ") }
    /// Keywords that appear more than once (case-insensitive), for the duplicate warning (T-A11.9).
    public var duplicateKeywords: [String] {
        var seen = Set<String>(), dup: [String] = []
        for k in keywords { let l = k.lowercased(); if seen.contains(l), !dup.contains(k) { dup.append(k) }; seen.insert(l) }
        return dup
    }

    // MARK: reading

    public static func read(_ file: PDFFile) -> DocumentMetadata {
        var m = DocumentMetadata()
        let info = file.info ?? PDFDict()
        func text(_ k: String) -> String { file.resolve(info[k]).textValue ?? "" }
        m.title = text("Title"); m.author = text("Author"); m.subject = text("Subject")
        m.keywords = splitKeywords(text("Keywords"))
        m.creator = text("Creator"); m.producer = text("Producer")
        m.created = PDFDate.parse(text("CreationDate")); m.modified = PDFDate.parse(text("ModDate"))
        switch file.resolve(info["Trapped"]) {
        case .name("True"), .bool(true): m.trapped = .yes
        case .name("False"), .bool(false): m.trapped = .no
        case .name("Unknown"): m.trapped = .unknown
        default: break
        }
        for (k, v) in info.pairs where !standardKeys.contains(k) {
            let r = file.resolve(v)
            if let t = r.textValue { m.custom.append(CustomProperty(name: k, value: t)) }
            else if let n = r.nameValue { m.custom.append(CustomProperty(name: k, value: n)) }
        }
        if let ref = file.catalog["Metadata"], let data = try? file.streamData(ref), !data.isEmpty {
            m.xmp = String(decoding: data, as: UTF8.self)
            // Fill what the information dictionary leaves out from XMP.
            let x = XMP.read(m.xmp!)
            m.claimsPDFUA = x.pdfua != nil
            if m.title.isEmpty { m.title = x.title ?? "" }
            if m.author.isEmpty { m.author = x.creators.joined(separator: "; ") }
            if m.subject.isEmpty { m.subject = x.description ?? "" }
            if m.keywords.isEmpty { m.keywords = x.keywords.isEmpty ? x.subjects : splitKeywords(x.keywords) }
            if m.creator.isEmpty { m.creator = x.creatorTool ?? "" }
            if m.producer.isEmpty { m.producer = x.producer ?? "" }
            if m.created == nil { m.created = x.created }
            if m.modified == nil { m.modified = x.modified }
        }
        return m
    }

    // MARK: writing

    /// The information dictionary for these values.
    public func infoDictionary() -> PDFDict {
        var d = PDFDict()
        func set(_ k: String, _ v: String) { if !v.isEmpty { d[k] = .text(v) } }
        set("Title", title); set("Author", author); set("Subject", subject); set("Keywords", keywordsText)
        set("Creator", creator); set("Producer", producer)
        if let c = created { d["CreationDate"] = .text(PDFDate.format(c)) }
        if let m = modified { d["ModDate"] = .text(PDFDate.format(m)) }
        switch trapped {
        case .yes: d["Trapped"] = .name("True")
        case .no: d["Trapped"] = .name("False")
        case .unknown: d["Trapped"] = .name("Unknown")
        case .notSet: break
        }
        for c in custom where !c.name.isEmpty && !Self.standardKeys.contains(c.name) { d[c.name] = .text(c.value) }
        return d
    }

    /// The XMP packet: the existing one updated (everything it holds that we don't manage is kept), or a new one.
    public func xmpPacket() -> String { XMP.write(self, into: xmp) }

    /// Values that differ between the information dictionary and XMP in a file, for the analysis report.
    public static func mismatches(_ file: PDFFile) -> [String] {
        guard let ref = file.catalog["Metadata"], let data = try? file.streamData(ref), let info = file.info else { return [] }
        let x = XMP.read(String(decoding: data, as: UTF8.self))
        func t(_ k: String) -> String? { file.resolve(info[k]).textValue }
        var out: [String] = []
        if let a = t("Title"), let b = x.title, a != b { out.append("Title") }
        if let a = t("Author"), !x.creators.isEmpty, a != x.creators.joined(separator: "; "), !x.creators.contains(a) { out.append("Author") }
        if let a = t("Producer"), let b = x.producer, a != b { out.append("Producer") }
        if let a = t("Creator"), let b = x.creatorTool, a != b { out.append("Creator") }
        return out
    }
}

/// PDF date strings (ISO 32000-2 §7.9.4): D:YYYYMMDDHHmmSSOHH'mm'.
public enum PDFDate {
    public static func parse(_ s: String) -> Date? {
        var t = s.trimmingCharacters(in: .whitespaces)
        if t.hasPrefix("D:") { t.removeFirst(2) }
        let digits = t.prefix { $0.isNumber }
        guard digits.count >= 4 else { return nil }
        let d = Array(digits)
        func n(_ i: Int, _ len: Int, _ def: Int) -> Int { i + len <= d.count ? Int(String(d[i..<i + len])) ?? def : def }
        var c = DateComponents()
        c.year = n(0, 4, 1); c.month = n(4, 2, 1); c.day = n(6, 2, 1)
        c.hour = n(8, 2, 0); c.minute = n(10, 2, 0); c.second = n(12, 2, 0)
        var rest = t.dropFirst(digits.count)
        var offset = 0
        if let sign = rest.first, sign == "+" || sign == "-" {
            rest = rest.dropFirst()
            let parts = rest.split(whereSeparator: { $0 == "'" }).map { Int($0) ?? 0 }
            offset = ((parts.first ?? 0) * 3600 + (parts.count > 1 ? parts[1] : 0) * 60) * (sign == "-" ? -1 : 1)
        }
        c.timeZone = TimeZone(secondsFromGMT: offset)
        var cal = Calendar(identifier: .gregorian); cal.timeZone = c.timeZone!
        return cal.date(from: c)
    }

    public static func format(_ d: Date, timeZone: TimeZone = .current) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = timeZone
        f.dateFormat = "yyyyMMddHHmmss"
        let off = timeZone.secondsFromGMT(for: d)
        let tz = off == 0 ? "Z" : String(format: "%@%02d'%02d'", off < 0 ? "-" : "+", abs(off) / 3600, abs(off) % 3600 / 60)
        return "D:" + f.string(from: d) + tz
    }

    static func iso(_ d: Date) -> String {
        let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime]; f.timeZone = .current
        return f.string(from: d)
    }
    static func parseISO(_ s: String) -> Date? {
        let f = ISO8601DateFormatter()
        for o: ISO8601DateFormatter.Options in [[.withInternetDateTime, .withFractionalSeconds], [.withInternetDateTime], [.withFullDate]] {
            f.formatOptions = o
            if let d = f.date(from: s.trimmingCharacters(in: .whitespacesAndNewlines)) { return d }
        }
        return nil
    }
}

/// Reading and updating the XMP packet (the parts that mirror the information dictionary, plus the conformance
/// claims the analysis report shows).
public enum XMP {
    static let ns = [
        "rdf": "http://www.w3.org/1999/02/22-rdf-syntax-ns#",
        "dc": "http://purl.org/dc/elements/1.1/",
        "xmp": "http://ns.adobe.com/xap/1.0/",
        "pdf": "http://ns.adobe.com/pdf/1.3/",
        "pdfaid": "http://www.aiim.org/pdfa/ns/id/",
        "pdfxid": "http://www.npes.org/pdfx/ns/id/",
        "pdfuaid": "http://www.aiim.org/pdfua/ns/id/",
        "pdfx": "http://ns.adobe.com/pdfx/1.3/",
    ]

    public struct Values: Sendable {
        public var title: String?, description: String?, creators: [String] = [], subjects: [String] = [], keywords = ""
        public var creatorTool: String?, producer: String?, created: Date?, modified: Date?
        public var pdfaPart: String?, pdfaConformance: String?, pdfx: String?, pdfua: String?
        /// Every property name found (prefix:name), for the XMP structure view (T-A11.13).
        public var properties: [(name: String, value: String)] = []
    }

    public static func read(_ xmp: String) -> Values {
        var v = Values()
        guard let doc = try? XMLDocument(xmlString: xmp, options: [.nodePreserveWhitespace]) else { return v }
        func walk(_ e: XMLElement) {
            if e.uri == ns["rdf"], e.localName == "Description" {
                for a in e.attributes ?? [] {
                    let uri = a.uri ?? e.resolveNamespace(forName: a.name ?? "")?.stringValue
                    guard uri != ns["rdf"], a.prefix?.isEmpty == false else { continue }
                    take(uri, a.localName, a.prefix, a.stringValue ?? "", [a.stringValue ?? ""])
                }
                for c in e.children?.compactMap({ $0 as? XMLElement }) ?? [] {
                    let items = (c.elements(forLocalName: "li", uri: ns["rdf"]!) + (c.children?.compactMap { $0 as? XMLElement }.flatMap {
                        $0.elements(forLocalName: "li", uri: ns["rdf"]!) } ?? [])).compactMap(\.stringValue)
                    let text = items.isEmpty ? (c.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines) : items.joined(separator: "; ")
                    take(c.uri, c.localName, c.prefix, text, items.isEmpty ? [text] : items)
                }
            }
            for c in e.children?.compactMap({ $0 as? XMLElement }) ?? [] { walk(c) }
        }
        func take(_ uri: String?, _ local: String?, _ prefix: String?, _ text: String, _ items: [String]) {
            guard let local else { return }
            v.properties.append(("\(prefix ?? "?"):\(local)", text))
            switch (uri, local) {
            case (ns["dc"], "title"): v.title = items.first
            case (ns["dc"], "description"): v.description = items.first
            case (ns["dc"], "creator"): v.creators = items
            case (ns["dc"], "subject"): v.subjects = items
            case (ns["pdf"], "Keywords"): v.keywords = text
            case (ns["pdf"], "Producer"): v.producer = text
            case (ns["xmp"], "CreatorTool"): v.creatorTool = text
            case (ns["xmp"], "CreateDate"): v.created = PDFDate.parseISO(text)
            case (ns["xmp"], "ModifyDate"): v.modified = PDFDate.parseISO(text)
            case (ns["pdfaid"], "part"): v.pdfaPart = text
            case (ns["pdfaid"], "conformance"): v.pdfaConformance = text
            case (ns["pdfxid"], "GTS_PDFXVersion"): v.pdfx = text
            case (ns["pdfx"], "GTS_PDFXVersion"): if v.pdfx == nil { v.pdfx = text }
            case (ns["pdfuaid"], "part"): v.pdfua = text
            default: break
            }
        }
        if let root = doc.rootElement() { walk(root) }
        return v
    }

    static let managed: [(String, String)] = [("dc", "title"), ("dc", "creator"), ("dc", "description"), ("dc", "subject"),
                                              ("pdf", "Keywords"), ("pdf", "Producer"), ("pdf", "Trapped"), ("xmp", "CreatorTool"),
                                              ("xmp", "CreateDate"), ("xmp", "ModifyDate"), ("xmp", "MetadataDate"), ("pdfuaid", "part")]

    static func esc(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
    }

    /// Our description block for the managed properties.
    static func description(_ m: DocumentMetadata) -> String {
        var p: [String] = []
        if !m.title.isEmpty { p.append("<dc:title><rdf:Alt><rdf:li xml:lang=\"x-default\">\(esc(m.title))</rdf:li></rdf:Alt></dc:title>") }
        if !m.author.isEmpty {
            let names = m.author.components(separatedBy: ";").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            p.append("<dc:creator><rdf:Seq>" + names.map { "<rdf:li>\(esc($0))</rdf:li>" }.joined() + "</rdf:Seq></dc:creator>")
        }
        if !m.subject.isEmpty { p.append("<dc:description><rdf:Alt><rdf:li xml:lang=\"x-default\">\(esc(m.subject))</rdf:li></rdf:Alt></dc:description>") }
        if !m.keywords.isEmpty {
            p.append("<dc:subject><rdf:Bag>" + m.keywords.map { "<rdf:li>\(esc($0))</rdf:li>" }.joined() + "</rdf:Bag></dc:subject>")
            p.append("<pdf:Keywords>\(esc(m.keywordsText))</pdf:Keywords>")
        }
        if !m.producer.isEmpty { p.append("<pdf:Producer>\(esc(m.producer))</pdf:Producer>") }
        switch m.trapped {
        case .yes: p.append("<pdf:Trapped>True</pdf:Trapped>")
        case .no: p.append("<pdf:Trapped>False</pdf:Trapped>")
        case .unknown: p.append("<pdf:Trapped>Unknown</pdf:Trapped>")
        case .notSet: break
        }
        if !m.creator.isEmpty { p.append("<xmp:CreatorTool>\(esc(m.creator))</xmp:CreatorTool>") }
        if let c = m.created { p.append("<xmp:CreateDate>\(PDFDate.iso(c))</xmp:CreateDate>") }
        if let d = m.modified { p.append("<xmp:ModifyDate>\(PDFDate.iso(d))</xmp:ModifyDate>") }
        p.append("<xmp:MetadataDate>\(PDFDate.iso(Date()))</xmp:MetadataDate>")
        if m.claimsPDFUA { p.append("<pdfuaid:part>1</pdfuaid:part>") }
        return "<rdf:Description rdf:about=\"\" xmlns:rdf=\"\(ns["rdf"]!)\" xmlns:dc=\"\(ns["dc"]!)\" xmlns:xmp=\"\(ns["xmp"]!)\" xmlns:pdf=\"\(ns["pdf"]!)\" xmlns:pdfuaid=\"\(ns["pdfuaid"]!)\">"
            + p.joined() + "</rdf:Description>"
    }

    static func write(_ m: DocumentMetadata, into existing: String?) -> String {
        let fresh = "<?xpacket begin=\"\u{FEFF}\" id=\"W5M0MpCehiHzreSzNTczkc9d\"?>\n<x:xmpmeta xmlns:x=\"adobe:ns:meta/\">"
            + "<rdf:RDF xmlns:rdf=\"\(ns["rdf"]!)\">\(description(m))</rdf:RDF></x:xmpmeta>\n"
            + String(repeating: " ", count: 2000) + "\n<?xpacket end=\"w\"?>"
        guard let existing, let doc = try? XMLDocument(xmlString: existing, options: [.nodePreserveWhitespace]),
              let root = doc.rootElement() else { return fresh }
        // Remove what we manage from every description, then add ours.
        var rdfElement: XMLElement?
        func walk(_ e: XMLElement) {
            if e.uri == ns["rdf"], e.localName == "RDF" { rdfElement = e }
            if e.uri == ns["rdf"], e.localName == "Description" {
                for (pfx, local) in managed {
                    e.removeAttribute(forName: "\(pfx):\(local)")
                    for a in e.attributes ?? [] where a.localName == local
                        && (a.uri ?? e.resolveNamespace(forName: a.name ?? "")?.stringValue) == ns[pfx] { e.removeAttribute(forName: a.name ?? "") }
                    for c in e.elements(forLocalName: local, uri: ns[pfx]!) { c.detach() }
                }
            }
            for c in e.children?.compactMap({ $0 as? XMLElement }) ?? [] { walk(c) }
        }
        walk(root)
        guard let rdf = rdfElement, let ours = try? XMLElement(xmlString: description(m)) else { return fresh }
        rdf.addChild(ours)
        var body = root.xmlString(options: [.nodePreserveWhitespace])
        if !body.contains("xpacket") {
            body = "<?xpacket begin=\"\u{FEFF}\" id=\"W5M0MpCehiHzreSzNTczkc9d\"?>\n" + body + "\n" + String(repeating: " ", count: 2000) + "\n<?xpacket end=\"w\"?>"
        }
        return body
    }
}
