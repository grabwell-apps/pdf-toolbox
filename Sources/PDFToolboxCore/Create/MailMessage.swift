import Foundation

/// An e-mail message (.eml, Apple Mail's .emlx): its header fields, its HTML or plain body, and its attachments.
public struct MailMessage {
    public struct Part {
        public var headers: [(name: String, value: String)] = []
        public var body = Data()
        public func header(_ n: String) -> String? { headers.first { $0.name.caseInsensitiveCompare(n) == .orderedSame }?.value }
    }
    public struct Attachment: Equatable {
        public var name: String
        public var mimeType: String
        public var data: Data
        /// The Content-ID a picture in the HTML body refers to (cid:…), without angle brackets.
        public var contentID: String?
        public var inline: Bool
    }

    public var headers: [(name: String, value: String)] = []
    public var html: String?
    public var text: String?
    public var attachments: [Attachment] = []

    public func header(_ n: String) -> String? { headers.first { $0.name.caseInsensitiveCompare(n) == .orderedSame }?.value }
    public var subject: String { header("Subject") ?? "" }

    public enum ParseError: Error { case notAMessage }

    public static func parse(_ raw: Data) throws -> MailMessage {
        var data = raw
        // Apple Mail's .emlx starts with the message's length on a line of its own.
        if let nl = data.firstIndex(of: 10), nl - data.startIndex < 12, let n = Int(String(decoding: data[data.startIndex..<nl], as: UTF8.self).trimmingCharacters(in: .whitespaces)) {
            data = data[(nl + 1)...].prefix(n)
        }
        let top = part(Data(data))
        guard top.headers.contains(where: { ["from", "to", "subject", "date", "message-id"].contains($0.name.lowercased()) }) else { throw ParseError.notAMessage }
        var m = MailMessage()
        m.headers = top.headers.map { ($0.name, decodeWords($0.value)) }
        m.walk(top)
        return m
    }

    /// Splits header fields from the body; folded lines are joined.
    static func part(_ d: Data) -> Part {
        let bytes = [UInt8](d)
        var split = bytes.count, bodyStart = bytes.count
        var i = 0
        while i < bytes.count - 1 {
            if bytes[i] == 10, bytes[i + 1] == 10 { split = i; bodyStart = i + 2; break }
            if i < bytes.count - 3, bytes[i] == 13, bytes[i + 1] == 10, bytes[i + 2] == 13, bytes[i + 3] == 10 { split = i; bodyStart = i + 4; break }
            i += 1
        }
        if bytes.first == 10 || (bytes.count > 1 && bytes[0] == 13 && bytes[1] == 10) { split = 0; bodyStart = bytes.first == 10 ? 1 : 2 }
        let head = String(decoding: bytes[0..<split], as: UTF8.self)
        var p = Part()
        for line in head.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n") {
            if let f = line.first, f == " " || f == "\t", !p.headers.isEmpty {
                p.headers[p.headers.count - 1].value += " " + line.trimmingCharacters(in: .whitespaces)
            } else if let colon = line.firstIndex(of: ":") {
                p.headers.append((String(line[..<colon]).trimmingCharacters(in: .whitespaces), String(line[line.index(after: colon)...]).trimmingCharacters(in: .whitespaces)))
            }
        }
        p.body = bodyStart < bytes.count ? Data(bytes[bodyStart...]) : Data()
        return p
    }

    /// "text/html; charset=utf-8; name=\"a.png\"" → ("text/html", ["charset": "utf-8", "name": "a.png"]); RFC 2231
    /// encoded names (name*=utf-8''…) are decoded.
    static func parameters(_ value: String) -> (String, [String: String]) {
        var parts: [String] = [], cur = "", quoted = false
        for ch in value {
            if ch == "\"" { quoted.toggle(); cur.append(ch) } else if ch == ";", !quoted { parts.append(cur); cur = "" } else { cur.append(ch) }
        }
        parts.append(cur)
        let main = parts.first?.trimmingCharacters(in: .whitespaces).lowercased() ?? ""
        var params: [String: String] = [:]
        for p in parts.dropFirst() {
            guard let eq = p.firstIndex(of: "=") else { continue }
            var k = p[..<eq].trimmingCharacters(in: .whitespaces).lowercased()
            var v = p[p.index(after: eq)...].trimmingCharacters(in: .whitespaces)
            if v.hasPrefix("\""), v.hasSuffix("\""), v.count >= 2 { v = String(v.dropFirst().dropLast()) }
            if k.hasSuffix("*0*") || k.hasSuffix("*0") || k.hasSuffix("*") {
                let base = String(k.prefix { $0 != "*" })
                if let q = v.range(of: "''") { v = String(v[q.upperBound...]).removingPercentEncoding ?? v }
                params[base, default: ""] += v
                continue
            }
            if let star = k.range(of: #"\*\d+\*?$"#, options: .regularExpression) { k = String(k[..<star.lowerBound]); params[k, default: ""] += v.removingPercentEncoding ?? v; continue }
            params[k] = decodeWords(v)
        }
        return (main, params)
    }

    static func encoding(_ charset: String?) -> String.Encoding {
        guard let c = charset, !c.isEmpty else { return .utf8 }
        let cf = CFStringConvertIANACharSetNameToEncoding(c as CFString)
        if cf == kCFStringEncodingInvalidId { return .utf8 }
        return String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(cf))
    }

    static func text(_ d: Data, charset: String?) -> String {
        let enc = encoding(charset)
        return String(data: d, encoding: enc) ?? String(data: d, encoding: .windowsCP1252) ?? String(decoding: d, as: UTF8.self)
    }

    static func decodeTransfer(_ d: Data, _ cte: String?) -> Data {
        switch cte?.lowercased().trimmingCharacters(in: .whitespaces) {
        case "base64": return Data(base64Encoded: String(decoding: d, as: UTF8.self).filter { !$0.isWhitespace }, options: .ignoreUnknownCharacters) ?? d
        case "quoted-printable": return quotedPrintable(d, header: false)
        default: return d
        }
    }

    static func quotedPrintable(_ d: Data, header: Bool) -> Data {
        var out = Data(), b = [UInt8](d), i = 0
        func hex(_ c: UInt8) -> UInt8? {
            switch c { case 48...57: c - 48; case 65...70: c - 55; case 97...102: c - 87; default: nil }
        }
        while i < b.count {
            let c = b[i]
            if c == 61 {   // "="
                if i + 2 < b.count, let h = hex(b[i + 1]), let l = hex(b[i + 2]) { out.append(h << 4 | l); i += 3; continue }
                if i + 1 < b.count, b[i + 1] == 10 { i += 2; continue }
                if i + 2 < b.count, b[i + 1] == 13, b[i + 2] == 10 { i += 3; continue }
            }
            out.append(header && c == 95 ? 32 : c)
            i += 1
        }
        return out
    }

    /// RFC 2047 encoded words ("=?utf-8?B?…?=", "=?iso-8859-1?Q?…?=") in header fields.
    public static func decodeWords(_ s: String) -> String {
        guard s.contains("=?") else { return s }
        guard let re = try? NSRegularExpression(pattern: #"=\?([^?]+)\?([bBqQ])\?([^?]*)\?=(\s+(?==\?))?"#) else { return s }
        var out = "", last = s.startIndex
        for m in re.matches(in: s, range: NSRange(s.startIndex..., in: s)) {
            guard let r = Range(m.range, in: s), let cs = Range(m.range(at: 1), in: s), let en = Range(m.range(at: 2), in: s), let tx = Range(m.range(at: 3), in: s) else { continue }
            out += s[last..<r.lowerBound]
            let raw = Data(s[tx].utf8)
            let bytes = s[en].lowercased() == "b" ? (Data(base64Encoded: String(s[tx]), options: .ignoreUnknownCharacters) ?? raw) : quotedPrintable(raw, header: true)
            out += text(bytes, charset: String(s[cs].split(separator: "*").first ?? ""))
            last = r.upperBound
        }
        return out + s[last...]
    }

    mutating func walk(_ p: Part, depth: Int = 0) {
        guard depth < 20 else { return }
        let (type, params) = Self.parameters(p.header("Content-Type") ?? "text/plain")
        let (disposition, dparams) = Self.parameters(p.header("Content-Disposition") ?? "")
        if type.hasPrefix("multipart/"), let boundary = params["boundary"] {
            for sub in Self.split(p.body, boundary: boundary) { walk(Self.part(sub), depth: depth + 1) }
            return
        }
        let body = Self.decodeTransfer(p.body, p.header("Content-Transfer-Encoding"))
        let name = dparams["filename"] ?? params["name"]
        let isAttachment = disposition == "attachment" || (name != nil && !type.hasPrefix("text/")) || type == "message/rfc822"
        if !isAttachment, type == "text/html", html == nil { html = Self.text(body, charset: params["charset"]); return }
        if !isAttachment, type == "text/plain", text == nil, name == nil { text = Self.text(body, charset: params["charset"]); return }
        if !isAttachment, type.hasPrefix("text/"), name == nil { return }
        var cid = p.header("Content-ID")?.trimmingCharacters(in: .whitespaces)
        if let c = cid, c.hasPrefix("<"), c.hasSuffix(">") { cid = String(c.dropFirst().dropLast()) }
        let fallback = type == "message/rfc822" ? "message.eml" : "attachment-\(attachments.count + 1)"
        attachments.append(Attachment(name: name ?? fallback, mimeType: type, data: body, contentID: cid, inline: disposition == "inline" || (cid != nil && disposition != "attachment")))
    }

    static func split(_ body: Data, boundary: String) -> [Data] {
        let text = [UInt8](body), marker = [UInt8](("--" + boundary).utf8)
        var parts: [Data] = [], starts: [Int] = [], i = 0
        while i + marker.count <= text.count {
            if (i == 0 || text[i - 1] == 10), text[i] == 45, Array(text[i..<i + marker.count]) == marker { starts.append(i); i += marker.count } else { i += 1 }
        }
        for (k, s) in starts.enumerated() {
            var a = s + marker.count
            if a + 1 < text.count, text[a] == 45, text[a + 1] == 45 { break }    // closing boundary
            while a < text.count, text[a] != 10 { a += 1 }
            a += 1
            var e = k + 1 < starts.count ? starts[k + 1] : text.count
            if e > a, text[e - 1] == 10 { e -= 1 }
            if e > a, text[e - 1] == 13 { e -= 1 }
            if a <= e { parts.append(Data(text[a..<e])) }
        }
        return parts
    }

    /// The message as one HTML page: a table of its header fields, then the body (pictures it refers to by cid:
    /// shown in place), then the list of attachments.
    public func htmlDocument(allowRemote: Bool = false) -> String {
        func esc(_ s: String) -> String { XMLText.esc(s) }
        var rows = ""
        let fields: [(String, String)] = [(L("From"), "From"), (L("To"), "To"), (L("Cc"), "Cc"), (L("Bcc"), "Bcc"), (L("Date"), "Date"), (L("Subject"), "Subject"),
                                          (L("Importance"), "Importance"), (L("Priority"), "X-Priority")]
        for (label, key) in fields {
            guard let v = header(key), !v.isEmpty else { continue }
            rows += "<tr><th>\(esc(label)):</th><td>\(esc(v))</td></tr>"
        }
        let listed = attachments.filter { !$0.inline }
        if !listed.isEmpty {
            rows += "<tr><th>\(esc(L("Attachments"))):</th><td>" + listed.map { "\(esc($0.name)) (\(ByteCountFormatter.string(fromByteCount: Int64($0.data.count), countStyle: .file)))" }.joined(separator: ", ") + "</td></tr>"
        }
        var body: String
        if var h = html {
            for a in attachments { if let cid = a.contentID { h = h.replacingOccurrences(of: "cid:" + cid, with: "data:\(a.mimeType);base64,\(a.data.base64EncodedString())") } }
            if let b = h.range(of: "<body", options: .caseInsensitive), let close = h[b.upperBound...].firstIndex(of: ">") {
                let start = h.index(after: close)
                let end = h.range(of: "</body>", options: .caseInsensitive)?.lowerBound ?? h.endIndex
                let styles = h.ranges(of: #"<style[\s\S]*?</style>"#, options: [.regularExpression, .caseInsensitive]).map { String(h[$0]) }.joined()
                h = styles + String(h[start..<max(start, end)])
            }
            body = Sanitizer.clean(h, allowRemote: allowRemote)
        } else {
            body = "<pre class=\"plain\">\(esc(text ?? ""))</pre>"
        }
        let css = "body{font-family:-apple-system,Helvetica,sans-serif;font-size:11pt}table.mail{border-collapse:collapse;margin-bottom:1em;width:100%;border-bottom:1px solid #999}table.mail th{text-align:left;vertical-align:top;padding:2px 8px 2px 0;white-space:nowrap;color:#444}table.mail td{padding:2px 0}pre.plain{white-space:pre-wrap;font-family:Menlo,monospace;font-size:10pt}"
        return "<!DOCTYPE html><html><head><meta charset=\"utf-8\"><title>\(esc(subject))</title><style>\(css)</style></head><body><table class=\"mail\">\(rows)</table>\n\(body)</body></html>"
    }
}

extension String {
    func ranges(of pattern: String, options: String.CompareOptions) -> [Range<String.Index>] {
        var out: [Range<String.Index>] = [], start = startIndex
        while start < endIndex, let r = range(of: pattern, options: options, range: start..<endIndex) { out.append(r); start = r.upperBound }
        return out
    }
}

/// An EPUB book as one HTML page: its chapters in reading order, pictures in place, a page break before each
/// chapter.
public enum EPUBReader {
    public struct Book { public var title: String; public var author: String; public var html: String; public var chapters: [String] }

    public static func read(_ data: Data) throws -> Book {
        guard let container = try ZipArchive.read("META-INF/container.xml", from: data),
              let cx = try? XMLDocument(data: container, options: []),
              let opfPath = (try? cx.nodes(forXPath: "//*[local-name()='rootfile']/@full-path"))?.first?.stringValue,
              let opfData = try ZipArchive.read(opfPath, from: data), let opf = try? XMLDocument(data: opfData, options: []) else {
            throw PageToolError.invalid(L("This e-book can't be read: its table of contents is missing or damaged."))
        }
        let base = (opfPath as NSString).deletingLastPathComponent
        func resolve(_ href: String, from dir: String) -> String {
            var parts = dir.isEmpty ? [] : dir.split(separator: "/").map(String.init)
            for p in (href.removingPercentEncoding ?? href).split(separator: "#").first.map({ $0.split(separator: "/") }) ?? [] {
                if p == ".." { if !parts.isEmpty { parts.removeLast() } } else if p != "." { parts.append(String(p)) }
            }
            return parts.joined(separator: "/")
        }
        var manifest: [String: (href: String, type: String)] = [:]
        for item in (try? opf.nodes(forXPath: "//*[local-name()='manifest']/*[local-name()='item']")) ?? [] {
            guard let e = item as? XMLElement, let id = e.attribute(forName: "id")?.stringValue, let href = e.attribute(forName: "href")?.stringValue else { continue }
            manifest[id] = (resolve(href, from: base), e.attribute(forName: "media-type")?.stringValue ?? "")
        }
        let title = (try? opf.nodes(forXPath: "//*[local-name()='title']"))?.first?.stringValue ?? ""
        let author = (try? opf.nodes(forXPath: "//*[local-name()='creator']"))?.first?.stringValue ?? ""
        var chapters: [String] = []
        var html = ""
        var styles = ""
        for ref in (try? opf.nodes(forXPath: "//*[local-name()='spine']/*[local-name()='itemref']/@idref")) ?? [] {
            guard let id = ref.stringValue, let item = manifest[id], let raw = try ZipArchive.read(item.href, from: data) else { continue }
            var page = String(decoding: raw, as: UTF8.self)
            let dir = (item.href as NSString).deletingLastPathComponent
            // Style sheets of the book, inline.
            for r in page.ranges(of: #"<link[^>]+rel\s*=\s*["']stylesheet["'][^>]*>"#, options: [.regularExpression, .caseInsensitive]) {
                let tag = String(page[r])
                if let h = tag.range(of: #"href\s*=\s*["']([^"']+)["']"#, options: .regularExpression) {
                    let href = String(tag[h]).replacingOccurrences(of: #"href\s*=\s*["']"#, with: "", options: .regularExpression).dropLast()
                    let path = resolve(String(href), from: dir)
                    if !styles.contains("/*\(path)*/"), let css = try? ZipArchive.read(path, from: data) { styles += "/*\(path)*/" + String(decoding: css, as: UTF8.self) }
                }
            }
            for r in page.ranges(of: #"<style[\s\S]*?</style>"#, options: [.regularExpression, .caseInsensitive]) { styles += String(page[r]).replacingOccurrences(of: #"</?style[^>]*>"#, with: "", options: .regularExpression) }
            if let b = page.range(of: "<body", options: .caseInsensitive), let close = page[b.upperBound...].firstIndex(of: ">") {
                let start = page.index(after: close)
                page = String(page[start..<(page.range(of: "</body>", options: .caseInsensitive)?.lowerBound ?? page.endIndex)])
            }
            // Pictures become data URIs so the page needs no files around it.
            var out = "", last = page.startIndex
            for r in page.ranges(of: #"(src|xlink:href)\s*=\s*["'][^"']+["']"#, options: [.regularExpression, .caseInsensitive]) {
                let attr = String(page[r])
                let q = attr.firstIndex { $0 == "\"" || $0 == "'" }!
                let value = String(attr[attr.index(after: q)..<attr.index(before: attr.endIndex)])
                out += page[last..<r.lowerBound]
                if !value.contains(":"), let img = try? ZipArchive.read(resolve(value, from: dir), from: data) {
                    let ext = (value as NSString).pathExtension.lowercased()
                    let mime = ext == "png" ? "image/png" : ext == "gif" ? "image/gif" : ext == "svg" ? "image/svg+xml" : "image/jpeg"
                    out += attr[..<q] + "\"data:\(mime);base64,\(img.base64EncodedString())\""
                } else { out += attr }
                last = r.upperBound
            }
            out += page[last...]
            let heading = out.range(of: #"<h[1-3][^>]*>[\s\S]*?</h[1-3]>"#, options: [.regularExpression, .caseInsensitive]).map { String(out[$0]).replacingOccurrences(of: #"<[^>]+>"#, with: "", options: .regularExpression).trimmingCharacters(in: .whitespacesAndNewlines) }
            chapters.append(heading ?? String(format: L("Chapter %d"), chapters.count + 1))
            html += "<div class=\"chapter\"\(chapters.count > 1 ? " style=\"page-break-before: always\"" : "")>\n\(out)\n</div>\n"
        }
        guard !chapters.isEmpty else { throw PageToolError.invalid(L("This e-book has no chapters that can be read.")) }
        let doc = "<!DOCTYPE html><html><head><meta charset=\"utf-8\"><title>\(XMLText.esc(title))</title><style>body{font-family:Georgia,serif;font-size:11pt;line-height:1.4}img{max-width:100%}\(Sanitizer.cleanCSS(styles, allowRemote: false))</style></head><body>\n\(Sanitizer.clean(html, allowRemote: false))</body></html>"
        return Book(title: title, author: author, html: doc, chapters: chapters)
    }
}
