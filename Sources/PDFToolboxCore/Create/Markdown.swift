import Foundation

/// Markdown to HTML: headings, paragraphs, emphasis, strikethrough, code, quotes, nested and task lists, rules, links,
/// pictures, GitHub tables with alignment, footnotes with links back, and page breaks.
public enum Markdown {
    public struct Options: Codable, Equatable, Sendable {
        /// Pictures and styles from the internet are fetched only when allowed (off by default).
        public var allowRemoteContent = false
        /// A style sheet used after the built-in one.
        public var css: String?
        public var title = ""
        public init() {}
    }

    public static let defaultCSS = """
    body{font-family:-apple-system,Helvetica,Arial,sans-serif;font-size:11pt;line-height:1.45;color:#1f2328}
    h1,h2{border-bottom:1px solid #d0d7de;padding-bottom:.2em}h1{font-size:2em}h2{font-size:1.5em}h3{font-size:1.25em}
    code,pre{font-family:Menlo,monospace;font-size:.9em;background:#f3f4f6}pre{padding:.6em;white-space:pre-wrap}
    blockquote{margin-left:0;padding-left:1em;border-left:.25em solid #d0d7de;color:#59636e}
    table{border-collapse:collapse}th,td{border:1px solid #d0d7de;padding:.3em .6em}th{background:#f6f8fa}
    img{max-width:100%}hr{border:0;border-top:1px solid #d0d7de}.footnotes{font-size:.9em;color:#59636e}del{color:#59636e}
    """

    public static func document(_ markdown: String, options o: Options = Options()) -> String {
        let body = Sanitizer.clean(html(markdown, options: o), allowRemote: o.allowRemoteContent)
        let css = defaultCSS + "\n" + Sanitizer.cleanCSS(o.css ?? "", allowRemote: o.allowRemoteContent)
        let title = XMLText.esc(o.title.isEmpty ? (firstHeading(markdown) ?? L("Document")) : o.title)
        return "<!DOCTYPE html>\n<html><head><meta charset=\"utf-8\"><title>\(title)</title><style>\(css)</style></head><body>\n\(body)</body></html>\n"
    }

    static func firstHeading(_ md: String) -> String? {
        for line in md.split(separator: "\n") where line.hasPrefix("# ") { return String(line.dropFirst(2)).trimmingCharacters(in: .whitespaces) }
        return nil
    }

    // MARK: Blocks

    final class State {
        var refs: [String: (url: String, title: String?)] = [:]
        var footnotes: [(id: String, text: String)] = []
        var footnoteOrder: [String] = []
        let options: Options
        init(_ o: Options) { options = o }
    }

    public static func html(_ markdown: String, options o: Options = Options()) -> String {
        let state = State(o)
        var lines = markdown.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n").replacingOccurrences(of: "\t", with: "    ").components(separatedBy: "\n")
        // Reference definitions and footnotes are collected first.
        var kept: [String] = []
        var k = 0
        while k < lines.count {
            let line = lines[k]
            if let m = match(line, #"^ {0,3}\[\^([^\]]+)\]:\s?(.*)$"#) {
                var text = m[2]
                while k + 1 < lines.count, lines[k + 1].hasPrefix("    ") { k += 1; text += " " + lines[k].trimmingCharacters(in: .whitespaces) }
                state.footnotes.append((m[1], text))
            } else if let m = match(line, #"^ {0,3}\[([^\]^][^\]]*)\]:\s*<?(\S+?)>?(?:\s+["'(](.*)["')])?\s*$"#) {
                state.refs[m[1].lowercased()] = (m[2], m[3].isEmpty ? nil : m[3])
            } else { kept.append(line) }
            k += 1
        }
        lines = kept
        var out = blocks(lines, state)
        // Footnotes in the order they are first referred to.
        let used = state.footnoteOrder.compactMap { id in state.footnotes.first { $0.id == id } }
        if !used.isEmpty {
            out += "<section class=\"footnotes\"><hr><ol>\n"
            for f in used {
                let a = anchor(f.id)
                out += "<li id=\"fn-\(a)\">\(inline(f.text, state)) <a href=\"#fnref-\(a)\">\u{21A9}</a></li>\n"
            }
            out += "</ol></section>\n"
        }
        return out
    }

    static func anchor(_ s: String) -> String { s.lowercased().map { $0.isLetter || $0.isNumber ? String($0) : "-" }.joined() }

    static func match(_ s: String, _ pattern: String) -> [String]? {
        guard let re = try? NSRegularExpression(pattern: pattern), let m = re.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) else { return nil }
        return (0..<m.numberOfRanges).map { i in Range(m.range(at: i), in: s).map { String(s[$0]) } ?? "" }
    }

    static func indent(_ s: String) -> Int { s.prefix { $0 == " " }.count }

    static func listMarker(_ line: String) -> (indent: Int, ordered: Bool, start: Int, content: Int, text: String)? {
        guard let m = match(line, #"^( *)([-*+]|(\d{1,9})[.)])( +|$)(.*)$"#) else { return nil }
        let ind = m[1].count
        let markerWidth = m[2].count + max(1, min(4, m[4].count))
        return (ind, !m[3].isEmpty, Int(m[3]) ?? 1, ind + markerWidth, m[5])
    }

    static func isRule(_ line: String) -> Bool {
        let t = line.replacingOccurrences(of: " ", with: "")
        guard t.count >= 3, indent(line) < 4, let c = t.first, "*-_".contains(c) else { return false }
        return t.allSatisfy { $0 == c }
    }

    static func tableDelimiter(_ line: String) -> [String]? {
        let t = line.trimmingCharacters(in: .whitespaces)
        guard t.contains("-"), t.range(of: #"^\|?\s*:?-+:?\s*(\|\s*:?-+:?\s*)*\|?$"#, options: .regularExpression) != nil else { return nil }
        return cells(t).map { c in
            let s = c.trimmingCharacters(in: .whitespaces)
            return s.hasPrefix(":") && s.hasSuffix(":") ? "center" : s.hasSuffix(":") ? "right" : s.hasPrefix(":") ? "left" : ""
        }
    }

    static func cells(_ line: String) -> [String] {
        var t = line.trimmingCharacters(in: .whitespaces)
        if t.hasPrefix("|") { t.removeFirst() }
        if t.hasSuffix("|"), !t.hasSuffix("\\|") { t.removeLast() }
        var out: [String] = [], cur = "", escaped = false, inCode = false
        for ch in t {
            if escaped { cur.append(ch == "|" ? "|" : "\\"); if ch != "|" { cur.append(ch) }; escaped = false; continue }
            if ch == "\\" { escaped = true; continue }
            if ch == "`" { inCode.toggle() }
            if ch == "|", !inCode { out.append(cur.trimmingCharacters(in: .whitespaces)); cur = "" } else { cur.append(ch) }
        }
        out.append(cur.trimmingCharacters(in: .whitespaces))
        return out
    }

    static func blocks(_ lines: [String], _ st: State, tight: Bool = false) -> String {
        var out = ""
        var para: [String] = []
        var i = 0
        func flush() {
            guard !para.isEmpty else { return }
            let text = inline(para.joined(separator: "\n"), st)
            out += tight ? text + "\n" : "<p>\(text)</p>\n"
            para = []
        }
        while i < lines.count {
            let line = lines[i]
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty { flush(); i += 1; continue }
            // Fenced code.
            if let m = match(line, #"^ {0,3}(`{3,}|~{3,})\s*([^`\s]*)"#) {
                flush()
                let fence = m[1]
                var code: [String] = []
                i += 1
                while i < lines.count, !lines[i].trimmingCharacters(in: .whitespaces).hasPrefix(fence) { code.append(lines[i]); i += 1 }
                i += 1
                let lang = m[2].isEmpty ? "" : " class=\"language-\(XMLText.esc(m[2]))\""
                out += "<pre><code\(lang)>\(XMLText.esc(code.joined(separator: "\n")))</code></pre>\n"
                continue
            }
            // Indented code (not inside a paragraph).
            if para.isEmpty, indent(line) >= 4, !tight || listMarker(line) == nil {
                var code: [String] = []
                while i < lines.count, indent(lines[i]) >= 4 || lines[i].trimmingCharacters(in: .whitespaces).isEmpty { code.append(String(lines[i].dropFirst(min(4, indent(lines[i]))))); i += 1 }
                while code.last?.isEmpty == true { code.removeLast() }
                out += "<pre><code>\(XMLText.esc(code.joined(separator: "\n")))</code></pre>\n"
                continue
            }
            // Headings.
            if let m = match(line, #"^ {0,3}(#{1,6})(?:\s+(.*?))?(?:\s+#+)?\s*$"#) {
                flush()
                let n = m[1].count, text = m[2]
                out += "<h\(n) id=\"\(anchor(text))\">\(inline(text, st))</h\(n)>\n"
                i += 1; continue
            }
            if !para.isEmpty, let m = match(line, #"^ {0,3}(=+|-+)\s*$"#) {
                let n = m[1].hasPrefix("=") ? 1 : 2
                let text = para.joined(separator: " ")
                para = []
                out += "<h\(n) id=\"\(anchor(text))\">\(inline(text, st))</h\(n)>\n"
                i += 1; continue
            }
            // Page break (also "\pagebreak" and the HTML comment some converters use).
            if ["\\pagebreak", "\\newpage", "<!-- pagebreak -->", "<div style=\"page-break-after: always\"></div>"].contains(trimmed) {
                flush(); out += "<div style=\"page-break-after: always\"></div>\n"; i += 1; continue
            }
            if isRule(line) { flush(); out += "<hr>\n"; i += 1; continue }
            // Quotes.
            if trimmed.hasPrefix(">") {
                flush()
                var inner: [String] = []
                while i < lines.count, lines[i].trimmingCharacters(in: .whitespaces).hasPrefix(">") {
                    var t = lines[i].trimmingCharacters(in: .whitespaces).dropFirst()
                    if t.hasPrefix(" ") { t = t.dropFirst() }
                    inner.append(String(t)); i += 1
                }
                out += "<blockquote>\n\(blocks(inner, st))</blockquote>\n"
                continue
            }
            // Tables.
            if line.contains("|"), i + 1 < lines.count, let aligns = tableDelimiter(lines[i + 1]) {
                flush()
                let head = cells(line)
                func cellHTML(_ tag: String, _ text: String, _ c: Int) -> String {
                    let a = c < aligns.count && !aligns[c].isEmpty ? " style=\"text-align:\(aligns[c])\"" : ""
                    return "<\(tag)\(a)>\(inline(text, st))</\(tag)>"
                }
                out += "<table>\n<thead><tr>" + head.enumerated().map { cellHTML("th", $0.element, $0.offset) }.joined() + "</tr></thead>\n<tbody>\n"
                i += 2
                while i < lines.count, lines[i].contains("|"), !lines[i].trimmingCharacters(in: .whitespaces).isEmpty {
                    let r = cells(lines[i])
                    out += "<tr>" + (0..<head.count).map { c in cellHTML("td", c < r.count ? r[c] : "", c) }.joined() + "</tr>\n"
                    i += 1
                }
                out += "</tbody></table>\n"
                continue
            }
            // Lists.
            if let first = listMarker(line), para.isEmpty || first.text.isEmpty == false && (first.ordered == false || first.start == 1) {
                flush()
                var items: [[String]] = []
                var loose = false
                var lastBlank = false
                while i < lines.count {
                    let l = lines[i]
                    if l.trimmingCharacters(in: .whitespaces).isEmpty { lastBlank = true; items[items.count - 1].append(""); i += 1; continue }
                    if let m = listMarker(l), m.indent < first.content, m.ordered == first.ordered {
                        if lastBlank, !items.isEmpty { loose = true }
                        items.append([m.text]); lastBlank = false; i += 1; continue
                    }
                    if indent(l) >= first.content || (!lastBlank && !items.isEmpty && listMarker(l) == nil && !isRule(l) && !l.trimmingCharacters(in: .whitespaces).hasPrefix("#")) {
                        if lastBlank, indent(l) < first.content { break }
                        if lastBlank { loose = true }
                        items[items.count - 1].append(indent(l) >= first.content ? String(l.dropFirst(first.content)) : l.trimmingCharacters(in: .whitespaces))
                        lastBlank = false; i += 1; continue
                    }
                    break
                }
                let tag = first.ordered ? "ol" : "ul"
                let start = first.ordered && first.start != 1 ? " start=\"\(first.start)\"" : ""
                out += "<\(tag)\(start)>\n"
                for var item in items {
                    while item.last?.isEmpty == true { item.removeLast() }
                    var prefix = ""
                    if let task = match(item.first ?? "", #"^\[([ xX])\]\s+(.*)$"#) {
                        prefix = task[1] == " " ? "\u{2610} " : "\u{2611} "
                        item[0] = task[2]
                    }
                    let inner = blocks(item, st, tight: !loose)
                    out += "<li>\(prefix)\(inner.trimmingCharacters(in: .newlines))</li>\n"
                }
                out += "</\(tag)>\n"
                continue
            }
            // Raw HTML blocks pass through (cleaned later).
            if para.isEmpty, trimmed.range(of: #"^</?[A-Za-z][A-Za-z0-9-]*(\s|>|/>|$)"#, options: .regularExpression) != nil {
                var block: [String] = []
                while i < lines.count, !lines[i].trimmingCharacters(in: .whitespaces).isEmpty { block.append(lines[i]); i += 1 }
                out += block.joined(separator: "\n") + "\n"
                continue
            }
            para.append(line.trimmingCharacters(in: .init(charactersIn: " ")) + (line.hasSuffix("  ") ? "  " : ""))
            i += 1
        }
        flush()
        return out
    }

    // MARK: Inline

    static func inline(_ raw: String, _ st: State) -> String {
        var slots: [String] = []
        func slot(_ html: String) -> String { slots.append(html); return "\u{E000}\(slots.count - 1)\u{E001}" }
        var s = raw
        func replace(_ pattern: String, _ make: ([String]) -> String) {
            guard let re = try? NSRegularExpression(pattern: pattern) else { return }
            var result = "", last = s.startIndex
            for m in re.matches(in: s, range: NSRange(s.startIndex..., in: s)) {
                guard let r = Range(m.range, in: s) else { continue }
                let groups = (0..<m.numberOfRanges).map { i in Range(m.range(at: i), in: s).map { String(s[$0]) } ?? "" }
                result += s[last..<r.lowerBound] + make(groups)
                last = r.upperBound
            }
            s = result + s[last...]
        }
        // Code spans, escapes, autolinks and inline HTML are kept away from the rest.
        replace(#"(`+)(.+?)\1"#) { slot("<code>\(XMLText.esc($0[2].trimmingCharacters(in: .whitespaces)))</code>") }
        replace(#"\\([\\`*_{}\[\]()#+\-.!|~<>])"#) { slot(XMLText.esc($0[1])) }
        replace(#"<((?:https?|mailto):[^>\s]+)>"#) { slot("<a href=\"\(XMLText.esc($0[1]))\">\(XMLText.esc($0[1]))</a>") }
        replace(#"</?[A-Za-z][A-Za-z0-9-]*(?:\s[^<>]*)?/?>"#) { slot($0[0]) }
        // Pictures and links.
        func url(_ u: String) -> String { XMLText.esc(u.trimmingCharacters(in: CharacterSet(charactersIn: "<> "))) }
        func picture(_ alt: String, _ src: String, _ title: String?) -> String {
            let remote = src.lowercased().hasPrefix("http://") || src.lowercased().hasPrefix("https://") || src.hasPrefix("//")
            if remote && !st.options.allowRemoteContent { return slot("[\(XMLText.esc(alt.isEmpty ? L("picture") : alt))]") }
            let t = title.map { " title=\"\(XMLText.esc($0))\"" } ?? ""
            return slot("<img src=\"\(url(src))\" alt=\"\(XMLText.esc(alt))\"\(t)>")
        }
        replace(#"!\[([^\]]*)\]\(\s*(<[^>]*>|[^\s)]+)(?:\s+["'(]([^"')]*)["')])?\s*\)"#) { picture($0[1], $0[2], $0[3].isEmpty ? nil : $0[3]) }
        replace(#"!\[([^\]]*)\]\[([^\]]*)\]"#) { m in
            guard let r = st.refs[(m[2].isEmpty ? m[1] : m[2]).lowercased()] else { return m[0] }
            return picture(m[1], r.url, r.title)
        }
        replace(#"\[\^([^\]]+)\]"#) { m in
            guard st.footnotes.contains(where: { $0.id == m[1] }) else { return m[0] }
            if !st.footnoteOrder.contains(m[1]) { st.footnoteOrder.append(m[1]) }
            let n = st.footnoteOrder.firstIndex(of: m[1])! + 1, a = anchor(m[1])
            return slot("<sup id=\"fnref-\(a)\"><a href=\"#fn-\(a)\">\(n)</a></sup>")
        }
        func link(_ text: String, _ href: String, _ title: String?) -> String {
            let t = title.map { " title=\"\(XMLText.esc($0))\"" } ?? ""
            return slot("<a href=\"\(url(href))\"\(t)>") + text + slot("</a>")
        }
        replace(#"\[([^\]]+)\]\(\s*(<[^>]*>|[^\s)]*)(?:\s+["'(]([^"')]*)["')])?\s*\)"#) { link($0[1], $0[2], $0[3].isEmpty ? nil : $0[3]) }
        replace(#"\[([^\]]+)\]\s?\[([^\]]*)\]"#) { m in
            guard let r = st.refs[(m[2].isEmpty ? m[1] : m[2]).lowercased()] else { return m[0] }
            return link(m[1], r.url, r.title)
        }
        replace(#"\[([^\]]+)\](?!\()"#) { m in
            guard let r = st.refs[m[1].lowercased()] else { return m[0] }
            return link(m[1], r.url, r.title)
        }
        replace(#"(?<![\w"=/])((?:https?://|www\.)[^\s<]*[^\s<.,;:!?)\]'"])"#) { m in
            let href = m[1].hasPrefix("www.") ? "http://" + m[1] : m[1]
            return slot("<a href=\"\(XMLText.esc(href))\">\(XMLText.esc(m[1]))</a>")
        }
        // The rest is text.
        s = XMLText.esc(s)
        replace(#"(\*\*|__)(?=\S)(.+?)(?<=\S)\1"#) { "<strong>\($0[2])</strong>" }
        replace(#"(?<![\w*])\*(?=\S)(.+?)(?<=\S)\*(?![\w*])"#) { "<em>\($0[1])</em>" }
        replace(#"(?<![\w_])_(?=\S)(.+?)(?<=\S)_(?![\w_])"#) { "<em>\($0[1])</em>" }
        replace(#"~~(?=\S)(.+?)(?<=\S)~~"#) { "<del>\($0[1])</del>" }
        replace(#"(?: {2,}|\\)\n"#) { _ in "<br>\n" }
        // Put the kept pieces back (they may nest).
        for _ in 0..<4 where s.contains("\u{E000}") {
            replace("\u{E000}(\\d+)\u{E001}") { slots[Int($0[1]) ?? 0] }
        }
        return s
    }
}

/// Makes HTML from files and messages safe to lay out: no scripts, frames, plug-ins or event handlers, and nothing
/// fetched from the internet unless allowed.
public enum Sanitizer {
    public static func clean(_ html: String, allowRemote: Bool) -> String {
        var s = html
        let opts: String.CompareOptions = [.regularExpression, .caseInsensitive]
        for tag in ["script", "iframe", "object", "embed", "applet", "frameset", "noscript"] {
            s = s.replacingOccurrences(of: "<\(tag)\\b[^>]*>[\\s\\S]*?</\(tag)\\s*>", with: "", options: opts)
            s = s.replacingOccurrences(of: "<\(tag)\\b[^>]*/?>", with: "", options: opts)
        }
        s = s.replacingOccurrences(of: #"<meta\b[^>]*http-equiv\s*=\s*["']?refresh[^>]*>"#, with: "", options: opts)
        s = s.replacingOccurrences(of: #"\s+on[a-z]+\s*=\s*("[^"]*"|'[^']*'|[^\s>]+)"#, with: "", options: opts)
        s = s.replacingOccurrences(of: #"(href|src|action)\s*=\s*(["'])\s*(javascript|vbscript):[^"']*\2"#, with: "$1=$2#$2", options: opts)
        if !allowRemote {
            s = s.replacingOccurrences(of: #"<link\b[^>]*href\s*=\s*["']?(https?:)?//[^>]*>"#, with: "", options: opts)
            s = s.replacingOccurrences(of: #"<(img|source|video|audio|input)\b([^>]*?)\s(src|srcset|poster)\s*=\s*(["'])\s*(https?:)?//[^"']*\4"#, with: "<$1$2 data-blocked=$4remote$4", options: opts)
            s = s.replacingOccurrences(of: #"<(img|source)\b([^>]*?)\s(src|srcset)\s*=\s*(https?:)?//[^\s>]+"#, with: "<$1$2 data-blocked=\"remote\"", options: opts)
            s = s.replacingOccurrences(of: #"\s(background)\s*=\s*(["'])\s*(https?:)?//[^"']*\2"#, with: "", options: opts)
            s = cleanCSS(s, allowRemote: false)
        }
        return s
    }

    public static func cleanCSS(_ css: String, allowRemote: Bool) -> String {
        guard !allowRemote else { return css }
        let opts: String.CompareOptions = [.regularExpression, .caseInsensitive]
        var s = css.replacingOccurrences(of: #"@import\s+(url\()?\s*["']?(https?:)?//[^;]*;"#, with: "", options: opts)
        s = s.replacingOccurrences(of: #"url\(\s*["']?(https?:)?//[^)]*\)"#, with: "none", options: opts)
        return s
    }
}
