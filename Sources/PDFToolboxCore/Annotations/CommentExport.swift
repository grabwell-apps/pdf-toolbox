import Foundation
import CoreGraphics

/// Comments out of and into files: summaries (text, HTML, Markdown), CSV, XFDF and FDF (T-A8.92–T-A8.94).
public enum CommentExport {
    public enum SummaryFormat: String, CaseIterable, Sendable { case text, html, markdown }

    static func dateText(_ d: Date?, locale: Locale = .current) -> String {
        guard let d else { return "" }
        let f = DateFormatter(); f.locale = locale; f.dateStyle = .medium; f.timeStyle = .short
        return f.string(from: d)
    }

    /// A summary of comments: markup with its text and note, notes, stamps, shapes and replies; pen drawings and
    /// signatures are left out (as in the products mapped). `pageLabels` gives the shown page names.
    public static func summary(_ list: [Annotation], fileName: String, format: SummaryFormat, markedText: [String: String] = [:],
                               pageLabels: [Int: String] = [:], locale: Locale = .current) -> String {
        let comments = list.filter { $0.isComment && !$0.isStatusReply && $0.kind != .ink && !$0.isReply }
        let replies = Dictionary(grouping: list.filter(\.isReply), by: { $0.inReplyTo ?? "" })
        let status = Dictionary(grouping: list.filter(\.isStatusReply), by: { $0.inReplyTo ?? "" })
        var out = ""
        func esc(_ s: String) -> String {
            format == .html ? s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;") : s
        }
        switch format {
        case .text: out += "Comments in \(fileName)\n\n"
        case .markdown: out += "# Comments in \(fileName)\n\n"
        case .html: out += "<!DOCTYPE html><html><head><meta charset=\"utf-8\"><title>Comments in \(esc(fileName))</title><style>body{font:14px -apple-system,sans-serif;max-width:46em;margin:2em auto;padding:0 1em}h2{border-bottom:1px solid #ccc}blockquote{margin:.3em 0 .3em 1em;padding-left:.8em;border-left:4px solid #ddd;color:#444}.meta{color:#777;font-size:12px}</style></head><body><h1>Comments in \(esc(fileName))</h1>\n"
        }
        for page in Set(comments.map(\.page)).sorted() {
            let label = pageLabels[page] ?? String(page + 1)
            switch format {
            case .text: out += "Page \(label)\n"
            case .markdown: out += "## Page \(label)\n\n"
            case .html: out += "<h2>Page \(esc(label))</h2>\n"
            }
            for a in comments.filter({ $0.page == page }) {
                let meta = [a.kindName, a.author, dateText(a.modified ?? a.created, locale: locale)].filter { !$0.isEmpty }.joined(separator: " · ")
                let st = status[a.id]?.last?.state.map { " [\($0)]" } ?? ""
                let marked = markedText[a.id] ?? ""
                let stampText = a.kind == .stamp ? Stamps.title(for: a.icon ?? "") : ""
                let body = a.contents
                switch format {
                case .text:
                    out += "  • \(meta)\(st)\n"
                    if !marked.isEmpty { out += "    “\(marked)”\n" }
                    if !stampText.isEmpty { out += "    \(stampText)\n" }
                    if !body.isEmpty { out += body.split(separator: "\n", omittingEmptySubsequences: false).map { "    " + $0 }.joined(separator: "\n") + "\n" }
                    for r in replies[a.id] ?? [] { out += "      ↳ \(r.author): \(r.contents)\n" }
                case .markdown:
                    out += "- **\(meta)**\(st)\n"
                    if !marked.isEmpty { out += "  > \(marked)\n" }
                    if !stampText.isEmpty { out += "  \(stampText)\n" }
                    if !body.isEmpty { out += body.split(separator: "\n", omittingEmptySubsequences: false).map { "  " + $0 }.joined(separator: "\n") + "\n" }
                    for r in replies[a.id] ?? [] { out += "  - *\(r.author)*: \(r.contents)\n" }
                case .html:
                    out += "<div><p class=\"meta\">\(esc(meta))\(esc(st))</p>"
                    if !marked.isEmpty { out += "<blockquote>\(esc(marked))</blockquote>" }
                    if !stampText.isEmpty { out += "<p><strong>\(esc(stampText))</strong></p>" }
                    if !body.isEmpty { out += "<p>\(esc(body).replacingOccurrences(of: "\n", with: "<br>"))</p>" }
                    for r in replies[a.id] ?? [] { out += "<p class=\"meta\">↳ \(esc(r.author)): \(esc(r.contents))</p>" }
                    out += "</div>\n"
                }
            }
            out += format == .html ? "" : "\n"
        }
        if format == .html { out += "</body></html>\n" }
        return out
    }

    // MARK: CSV

    public enum CSVField: String, CaseIterable, Sendable {
        case thread, page, kind, author, comment, inReplyTo, status, colour, subject, created, modified
        public var title: String {
            switch self {
            case .thread: return "Thread"
            case .page: return "Page"
            case .kind: return "Type"
            case .author: return "Author"
            case .comment: return "Comment"
            case .inReplyTo: return "In Reply To"
            case .status: return "Status"
            case .colour: return "Color"
            case .subject: return "Subject"
            case .created: return "Created (UTC)"
            case .modified: return "Last Modified (UTC)"
            }
        }
    }

    /// One CSV cell. Text a spreadsheet would run as a formula gets a leading apostrophe; plain numbers stay as they are.
    public static func csvField(_ s0: String) -> String {
        var s = s0
        if let c = s.first, "=+-@".contains(c), Double(s) == nil { s = "'" + s }
        if s.contains(where: { $0 == "," || $0 == "\"" || $0 == "\n" || $0 == "\t" || $0 == "\r" }) {
            return "\"" + s.replacingOccurrences(of: "\"", with: "\"\"") + "\""
        }
        return s
    }

    static func utc(_ d: Date?) -> String {
        guard let d else { return "" }
        let f = ISO8601DateFormatter(); f.timeZone = TimeZone(identifier: "UTC")
        return f.string(from: d)
    }

    /// Comments as CSV or tab-separated values: one row each, threads numbered; `fields` picks the columns;
    /// `filePrefix` puts the file's path in a first column (several files in one table).
    public static func csv(_ list: [Annotation], fields: [CSVField] = [.thread, .page, .author, .comment, .inReplyTo, .modified],
                           separator: Character = ",", filePrefix: String? = nil) -> String {
        let comments = list.filter { $0.isComment && !$0.isStatusReply }
        var thread: [String: Int] = [:]
        var next = 1
        for a in comments where !a.isReply { thread[a.id] = next; next += 1 }
        func threadOf(_ a: Annotation) -> Int {
            var cur = a, hops = 0
            while let p = cur.inReplyTo, hops < 50, let parent = list.first(where: { $0.id == p }) { cur = parent; hops += 1 }
            return thread[cur.id] ?? 0
        }
        let status = Dictionary(grouping: list.filter(\.isStatusReply), by: { $0.inReplyTo ?? "" })
        let sep = String(separator)
        func field(_ s: String) -> String { separator == "," ? csvField(s) : s.replacingOccurrences(of: "\t", with: " ").replacingOccurrences(of: "\n", with: " ") }
        var rows: [String] = []
        rows.append(((filePrefix != nil ? ["File"] : []) + fields.map(\.title)).map(field).joined(separator: sep))
        for a in comments {
            var r: [String] = filePrefix.map { [$0] } ?? []
            for f in fields {
                switch f {
                case .thread: r.append(String(threadOf(a)))
                case .page: r.append(String(a.page + 1))
                case .kind: r.append(a.kindName)
                case .author: r.append(a.author)
                case .comment: r.append(a.contents)
                case .inReplyTo: r.append(a.inReplyTo.flatMap { p in list.first { $0.id == p }?.author } ?? "")
                case .status: r.append(status[a.id]?.last?.state ?? "")
                case .colour: r.append(a.color?.hex ?? "")
                case .subject: r.append(a.subject)
                case .created: r.append(utc(a.created))
                case .modified: r.append(utc(a.modified))
                }
            }
            rows.append(r.map(field).joined(separator: sep))
        }
        return rows.joined(separator: "\n") + "\n"
    }

    // MARK: XFDF

    static let xfdfNames: [AnnotKind: String] = [.note: "text", .freeText: "freetext", .line: "line", .square: "square", .circle: "circle",
                                                 .polygon: "polygon", .polyLine: "polyline", .highlight: "highlight", .underline: "underline",
                                                 .squiggly: "squiggly", .strikeOut: "strikeout", .caret: "caret", .ink: "ink", .stamp: "stamp",
                                                 .fileAttachment: "fileattachment", .sound: "sound", .redact: "redact"]

    static func flagNames(_ f: Int) -> String {
        let names = [(1, "invisible"), (2, "hidden"), (3, "print"), (4, "nozoom"), (5, "norotate"), (6, "noview"), (7, "readonly"),
                     (8, "locked"), (9, "togglenoview"), (10, "lockedcontents")]
        return names.filter { f & (1 << ($0.0 - 1)) != 0 }.map(\.1).joined(separator: ",")
    }
    static func flags(_ s: String) -> Int {
        let names = ["invisible": 1, "hidden": 2, "print": 3, "nozoom": 4, "norotate": 5, "noview": 6, "readonly": 7, "locked": 8,
                     "togglenoview": 9, "lockedcontents": 10]
        return s.split(separator: ",").reduce(0) { acc, n in acc | (names[n.trimmingCharacters(in: .whitespaces).lowercased()].map { 1 << ($0 - 1) } ?? 0) }
    }
    static func num(_ v: Double) -> String { PDFSerializer.number(v) }
    static func pts(_ p: [CGPoint], sep: String = ",") -> String { p.map { "\(num($0.x)),\(num($0.y))" }.joined(separator: sep) }

    /// Comments as XFDF (ISO 19444-1), the exchange format every major editor reads.
    public static func xfdf(_ list: [Annotation], fileName: String, ids: [Data] = []) -> String {
        let root = XMLElement(name: "xfdf")
        root.addNamespace(XMLNode.namespace(withName: "", stringValue: "http://ns.adobe.com/xfdf/") as! XMLNode)
        root.addAttribute(XMLNode.attribute(withName: "xml:space", stringValue: "preserve") as! XMLNode)
        let annots = XMLElement(name: "annots")
        for a in list where a.isComment {
            guard let k = a.kind, let n = xfdfNames[k] else { continue }
            let e = XMLElement(name: n)
            func at(_ name: String, _ v: String?) { if let v, !v.isEmpty { e.addAttribute(XMLNode.attribute(withName: name, stringValue: v) as! XMLNode) } }
            at("page", String(a.page))
            at("rect", "\(num(a.rect.minX)),\(num(a.rect.minY)),\(num(a.rect.maxX)),\(num(a.rect.maxY))")
            at("name", a.id); at("title", a.author); at("subject", a.subject)
            at("date", PDFDate.format(a.modified ?? Date())); at("creationdate", a.created.map { PDFDate.format($0) })
            at("flags", flagNames(a.flags)); at("color", a.color?.hex); at("interior-color", a.interior?.hex)
            if a.opacity < 1 { at("opacity", num(a.opacity)) }
            if !k.isTextMarkup, ![.note, .fileAttachment, .sound, .caret].contains(k) { at("width", num(a.borderWidth)) }
            if !a.dash.isEmpty { at("style", "dash"); at("dashes", a.dash.map(num).joined(separator: ",")) }
            if a.cloudy > 0 { at("style", "cloudy"); at("intensity", num(a.cloudy)) }
            at("icon", a.icon); at("intent", a.intent); at("blend-mode", a.blendMode)
            if a.rotation != 0 { at("rotation", num(a.rotation)) }
            if let p = a.inReplyTo { at("inreplyto", p); at("replyType", a.replyType == "Group" ? "group" : "reply") }
            at("state", a.state); at("statemodel", a.stateModel)
            if k.isTextMarkup || k == .redact { at("coords", pts(a.quads.flatMap { $0 })) }
            if (k.isBoxed || k == .freeText), a.frame != a.rect, a.rect.contains(a.frame) {
                at("fringe", [a.frame.minX - a.rect.minX, a.frame.minY - a.rect.minY, a.rect.maxX - a.frame.maxX, a.rect.maxY - a.frame.maxY].map(num).joined(separator: ","))
            }
            switch k {
            case .line:
                if a.points.count == 2 { at("start", pts([a.points[0]])); at("end", pts([a.points[1]])) }
                at("head", a.startEnding.rawValue); at("tail", a.endEnding.rawValue)
                if a.leaderLength != 0 { at("leaderLength", num(a.leaderLength)) }
                if a.leaderExtension != 0 { at("leaderExtend", num(a.leaderExtension)) }
                if a.leaderOffset != 0 { at("leaderOffset", num(a.leaderOffset)) }
                if a.showCaption { at("caption", "yes"); at("caption-style", a.captionTop ? "Top" : "Inline") }
            case .polyLine:
                at("head", a.startEnding.rawValue); at("tail", a.endEnding.rawValue)
            case .freeText:
                at("justification", ["left", "centered", "right"][max(0, min(2, a.alignment))])
                if !a.callout.isEmpty { at("callout", pts(a.callout)); at("head", a.startEnding.rawValue) }
            default: break
            }
            if !a.contents.isEmpty { e.addChild(XMLElement(name: "contents", stringValue: a.contents)) }
            if k == .polygon || k == .polyLine { e.addChild(XMLElement(name: "vertices", stringValue: pts(a.points, sep: ";"))) }
            if k == .ink {
                let il = XMLElement(name: "inklist")
                for s in a.ink { il.addChild(XMLElement(name: "gesture", stringValue: pts(s, sep: ";"))) }
                e.addChild(il)
            }
            if k == .freeText {
                var da = "/Helv \(num(a.fontSize)) Tf \(num(a.textColor.r)) \(num(a.textColor.g)) \(num(a.textColor.b)) rg"
                if let b = a.borderColor { da += " \(num(b.r)) \(num(b.g)) \(num(b.b)) RG" }
                e.addChild(XMLElement(name: "defaultappearance", stringValue: da))
                var ds = "font: \(a.fontName) \(num(a.fontSize))pt; color:\(a.textColor.hex)"
                if a.bold { ds += "; font-weight:bold" }
                if a.italic { ds += "; font-style:italic" }
                e.addChild(XMLElement(name: "defaultstyle", stringValue: ds))
            }
            if let m = a.measure {
                let me = XMLElement(name: "measure")
                me.addAttribute(XMLNode.attribute(withName: "rateValue", stringValue: m.ratio) as! XMLNode)
                me.addAttribute(XMLNode.attribute(withName: "unit", stringValue: m.unit) as! XMLNode)
                me.addAttribute(XMLNode.attribute(withName: "factor", stringValue: num(m.factor)) as! XMLNode)
                me.addAttribute(XMLNode.attribute(withName: "precision", stringValue: String(m.precision)) as! XMLNode)
                e.addChild(me)
            }
            if let pr = a.popupRect, AnnotationWriter.popupKinds.contains(k) {
                let p = XMLElement(name: "popup")
                p.addAttribute(XMLNode.attribute(withName: "page", stringValue: String(a.page)) as! XMLNode)
                p.addAttribute(XMLNode.attribute(withName: "rect", stringValue: "\(num(pr.minX)),\(num(pr.minY)),\(num(pr.maxX)),\(num(pr.maxY))") as! XMLNode)
                p.addAttribute(XMLNode.attribute(withName: "open", stringValue: a.popupOpen ? "yes" : "no") as! XMLNode)
                e.addChild(p)
            }
            annots.addChild(e)
        }
        root.addChild(annots)
        let f = XMLElement(name: "f")
        f.addAttribute(XMLNode.attribute(withName: "href", stringValue: fileName) as! XMLNode)
        root.addChild(f)
        if ids.count == 2 {
            let idEl = XMLElement(name: "ids")
            idEl.addAttribute(XMLNode.attribute(withName: "original", stringValue: ids[0].map { String(format: "%02X", $0) }.joined()) as! XMLNode)
            idEl.addAttribute(XMLNode.attribute(withName: "modified", stringValue: ids[1].map { String(format: "%02X", $0) }.joined()) as! XMLNode)
            root.addChild(idEl)
        }
        let doc = XMLDocument(rootElement: root)
        doc.version = "1.0"; doc.characterEncoding = "UTF-8"
        return doc.xmlString(options: [.nodePrettyPrint])
    }

    public enum ImportError: Error, CustomStringConvertible {
        case unreadable(String)
        public var description: String { if case .unreadable(let s) = self { return s }; return "" }
    }

    static func doubles(_ s: String?) -> [Double] {
        (s ?? "").split(whereSeparator: { $0 == "," || $0 == ";" || $0 == " " }).compactMap { Double($0) }
    }

    /// Reads XFDF comments. Pages beyond `pageCount` are dropped (T-A8.94); the result says how many.
    public static func importXFDF(_ data: Data, pageCount: Int) throws -> (annotations: [Annotation], dropped: Int) {
        guard let doc = try? XMLDocument(data: data, options: []), let root = doc.rootElement() else {
            throw ImportError.unreadable("The file isn’t readable XFDF.")
        }
        let byName = Dictionary(uniqueKeysWithValues: xfdfNames.map { ($0.value, $0.key) })
        let annotsEl = root.elements(forName: "annots").first ?? root
        var out: [Annotation] = []
        var dropped = 0
        for e in annotsEl.children?.compactMap({ $0 as? XMLElement }) ?? [] {
            guard let name = e.localName?.lowercased(), let k = byName[name] else { continue }
            func at(_ n: String) -> String? { e.attribute(forName: n)?.stringValue }
            let page = Int(at("page") ?? "0") ?? 0
            guard page >= 0, page < pageCount else { dropped += 1; continue }
            let r = doubles(at("rect"))
            let rect = r.count == 4 ? CGRect(x: min(r[0], r[2]), y: min(r[1], r[3]), width: abs(r[2] - r[0]), height: abs(r[3] - r[1])) : .zero
            var a = Annotation(kind: k, page: page, rect: rect, id: at("name").flatMap { $0.isEmpty ? nil : $0 } ?? Annotation.newID())
            a.author = at("title") ?? ""; a.subject = at("subject") ?? ""
            a.modified = at("date").flatMap(PDFDate.parse); a.created = at("creationdate").flatMap(PDFDate.parse)
            a.flags = at("flags").map(flags) ?? 4
            a.color = at("color").flatMap { AnnotColor(hex: $0) }
            a.interior = at("interior-color").flatMap { AnnotColor(hex: $0) }
            a.opacity = Double(at("opacity") ?? "") ?? 1
            a.borderWidth = Double(at("width") ?? "") ?? 1
            a.dash = at("style") == "dash" ? doubles(at("dashes")) : []
            if at("style") == "cloudy" { a.cloudy = Double(at("intensity") ?? "") ?? 1 }
            a.icon = at("icon"); a.intent = at("intent"); a.blendMode = at("blend-mode")
            a.rotation = Double(at("rotation") ?? "") ?? 0
            a.inReplyTo = at("inreplyto"); a.replyType = at("replyType") == "group" ? "Group" : (a.inReplyTo != nil ? "R" : nil)
            a.state = at("state"); a.stateModel = at("statemodel")
            let c = doubles(at("coords"))
            a.quads = stride(from: 0, to: c.count - 7, by: 8).map { i in (0..<4).map { CGPoint(x: c[i + $0 * 2], y: c[i + $0 * 2 + 1]) } }
            if let fr = Optional(doubles(at("fringe"))), fr.count == 4 {
                a.frame = CGRect(x: rect.minX + fr[0], y: rect.minY + fr[1], width: rect.width - fr[0] - fr[2], height: rect.height - fr[1] - fr[3])
            }
            a.startEnding = LineEnding(rawValue: at("head") ?? "") ?? .none
            a.endEnding = LineEnding(rawValue: at("tail") ?? "") ?? .none
            let s = doubles(at("start")), en = doubles(at("end"))
            if s.count == 2, en.count == 2 { a.points = [CGPoint(x: s[0], y: s[1]), CGPoint(x: en[0], y: en[1])] }
            a.leaderLength = Double(at("leaderLength") ?? "") ?? 0
            a.leaderExtension = Double(at("leaderExtend") ?? "") ?? 0
            a.leaderOffset = Double(at("leaderOffset") ?? "") ?? 0
            a.showCaption = at("caption") == "yes"; a.captionTop = at("caption-style") == "Top"
            a.alignment = at("justification") == "centered" ? 1 : at("justification") == "right" ? 2 : 0
            let cl = doubles(at("callout"))
            a.callout = stride(from: 0, to: cl.count - 1, by: 2).map { CGPoint(x: cl[$0], y: cl[$0 + 1]) }
            for child in e.children?.compactMap({ $0 as? XMLElement }) ?? [] {
                switch child.localName?.lowercased() {
                case "contents": a.contents = child.stringValue ?? ""
                case "contents-richtext": if a.contents.isEmpty { a.contents = child.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "" }
                case "vertices":
                    let v = doubles(child.stringValue)
                    a.points = stride(from: 0, to: v.count - 1, by: 2).map { CGPoint(x: v[$0], y: v[$0 + 1]) }
                case "inklist":
                    a.ink = child.elements(forName: "gesture").map { g in
                        let v = doubles(g.stringValue)
                        return stride(from: 0, to: v.count - 1, by: 2).map { CGPoint(x: v[$0], y: v[$0 + 1]) }
                    }
                case "defaultappearance": AnnotationReader.readDA(child.stringValue ?? "", into: &a)
                case "defaultstyle": AnnotationReader.readDS(child.stringValue ?? "", into: &a)
                case "popup":
                    let pr = doubles(child.attribute(forName: "rect")?.stringValue)
                    if pr.count == 4 { a.popupRect = CGRect(x: pr[0], y: pr[1], width: pr[2] - pr[0], height: pr[3] - pr[1]) }
                    a.popupOpen = child.attribute(forName: "open")?.stringValue == "yes"
                case "measure":
                    var m = MeasureScale()
                    m.ratio = child.attribute(forName: "rateValue")?.stringValue ?? m.ratio
                    m.unit = child.attribute(forName: "unit")?.stringValue ?? m.unit
                    m.factor = Double(child.attribute(forName: "factor")?.stringValue ?? "") ?? m.factor
                    m.precision = Int(child.attribute(forName: "precision")?.stringValue ?? "") ?? m.precision
                    a.measure = m
                default: break
                }
            }
            if k == .line, a.points.isEmpty { a.points = [CGPoint(x: rect.minX, y: rect.minY), CGPoint(x: rect.maxX, y: rect.maxY)] }
            a.needsAppearance = true
            out.append(a)
        }
        return (out, dropped)
    }

    // MARK: FDF

    /// Comments as FDF (ISO 32000-2 §12.7.8): the annotation dictionaries with their page numbers.
    public static func fdf(_ list: [Annotation], fileName: String, ids: [Data] = []) -> Data {
        var objects: [PDFObject] = [.null]  // object 1 = catalogue, filled below
        var refByID: [String: PDFRef] = [:]
        let comments = list.filter { $0.isComment && $0.kind != nil }
        for (i, a) in comments.enumerated() { refByID[a.id] = PDFRef(i + 2) }
        for a in comments {
            var d = (try? AnnotationWriter.dictionary(a, pageRef: nil, popup: nil, irt: a.inReplyTo.flatMap { refByID[$0] }, now: a.modified ?? Date(), update: nil)) ?? PDFDict()
            d["Page"] = .int(a.page)
            objects.append(.dict(d))
        }
        var fdf = PDFDict([("Annots", .array(comments.indices.map { .ref(PDFRef($0 + 2)) })), ("F", .string(PDFText.encode(fileName), hex: false))])
        if ids.count == 2 { fdf["ID"] = .array(ids.map { .string($0, hex: true) }) }
        objects[0] = .dict(PDFDict([("FDF", .dict(fdf))]))
        var out = Data("%FDF-1.2\n%\u{E2}\u{E3}\u{CF}\u{D3}\n".utf8)
        for (i, o) in objects.enumerated() {
            out.append(contentsOf: Array("\(i + 1) 0 obj\n".utf8))
            PDFSerializer.write(o, into: &out)
            out.append(contentsOf: Array("\nendobj\n".utf8))
        }
        out.append(contentsOf: Array("trailer\n<</Root 1 0 R>>\n%%EOF\n".utf8))
        return out
    }

    /// Reads FDF comments (pages beyond `pageCount` dropped).
    public static func importFDF(_ data: Data, pageCount: Int) throws -> (annotations: [Annotation], dropped: Int) {
        var bytes = [UInt8](data)
        guard let h = PDFLexer.find(bytes, Array("%FDF-".utf8), from: 0, to: min(bytes.count, 1024)) else {
            throw ImportError.unreadable("The file isn’t an FDF file.")
        }
        bytes[h + 1] = UInt8(ascii: "P")   // read it with the PDF reader: same syntax
        guard let f = try? PDFFile(bytes: bytes), let fdf = f.dict(f.catalog["FDF"]) else {
            throw ImportError.unreadable("The FDF file can’t be read.")
        }
        var out: [Annotation] = []
        var dropped = 0
        var idByNum: [Int: String] = [:]
        var irt: [(Int, Int)] = []
        for item in f.array(fdf["Annots"]) ?? [] {
            guard let d = f.dict(item), d.name("Subtype") != "Popup" else { continue }
            let page = f.resolve(d["Page"]).intValue ?? 0
            guard page >= 0, page < pageCount else { dropped += 1; continue }
            var a = AnnotationReader.annotation(d, file: f, page: page, ref: nil, fallbackID: Annotation.newID())
            if a.id.hasPrefix("ref:") { a.id = Annotation.newID() }
            var raw = PDFDict()
            for (k, v) in d.pairs where !["Page", "P", "Popup", "IRT", "AP", "AS", "Parent"].contains(k) && v.refValue == nil { raw[k] = v }
            a.raw = raw
            a.needsAppearance = true
            if let r = item.refValue { idByNum[r.num] = a.id }
            if let p = d["IRT"]?.refValue { irt.append((out.count, p.num)) }
            out.append(a)
        }
        for (i, n) in irt { out[i].inReplyTo = idByNum[n] }
        return (out, dropped)
    }
}
