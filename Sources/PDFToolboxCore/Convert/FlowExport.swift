import Foundation

/// Plain text, RTF, HTML, Markdown, XML, EPUB and CSV written from a rebuilt document.
public enum FlowExport {
    // MARK: Shared

    public enum LineEnding: String, Codable, CaseIterable, Sendable {
        case lf, crlf, cr
        public var string: String { switch self { case .lf: "\n"; case .crlf: "\r\n"; case .cr: "\r" } }
    }

    /// A file written next to the main one (pictures for HTML and Markdown).
    public struct SideFile: Equatable { public var name: String; public var data: Data }

    /// A paragraph that runs over a page break is one paragraph in flowing formats: the last body paragraph of a page
    /// joins the first of the next when it doesn't end a sentence and the next starts in lower case.
    public static func flowing(_ doc: FlowDocument) -> [FlowBlock] {
        var out: [FlowBlock] = []
        for page in doc.pages {
            for (k, b) in page.blocks.enumerated() {
                if k == 0, case .paragraph(let p) = b, case .body = p.kind, let first = p.text.first, first.isLowercase,
                   case .paragraph(var last)? = out.last, case .body = last.kind,
                   let end = last.text.trimmingCharacters(in: .whitespaces).last, !".!?:;\"”’)".contains(end) {
                    if var r = last.runs.last {
                        if r.text.hasSuffix("-") { r.text.removeLast() } else if !r.text.hasSuffix(" ") { r.text += " " }
                        last.runs[last.runs.count - 1] = r
                    }
                    last.runs += p.runs
                    out[out.count - 1] = .paragraph(last)
                    continue
                }
                out.append(b)
            }
        }
        return out
    }

    static func listMarkerText(_ kind: FlowParagraph.Kind, number: Int) -> String {
        guard case .listItem(_, let ordered, let marker) = kind else { return "" }
        if ordered { return marker.isEmpty ? "\(number)." : marker }
        return "•"
    }

    static func imageName(_ im: PageContents.PlacedImage, index: Int, base: String) -> String {
        "\(base)-\(index).\(im.isJPEG ? "jpg" : "png")"
    }

    // MARK: Plain text

    public struct TextOptions: Codable, Equatable, Sendable {
        /// A line with the page number between pages.
        public var pageSeparators = true
        /// Keep the lines as they are on the page instead of joining them into paragraphs.
        public var keepLineBreaks = false
        /// A blank line between paragraphs.
        public var blankLineBetweenParagraphs = true
        public var lineEnding: LineEnding = .lf
        public var includeHeadersAndFooters = false
        public init() {}
    }

    /// Text in reading order. With `pages`, keepLineBreaks writes each page's lines as they are.
    public static func plainText(_ doc: FlowDocument, pages: [PageContents] = [], options o: TextOptions = TextOptions()) -> String {
        var parts: [String] = []
        let gap = o.blankLineBetweenParagraphs ? "\n\n" : "\n"
        for (k, page) in doc.pages.enumerated() {
            var s: [String] = []
            if o.keepLineBreaks, k < pages.count {
                s = [pages[k].lines.map(\.text).joined(separator: "\n")]
            } else {
                if o.includeHeadersAndFooters, !page.header.isEmpty { s.append(page.header.map(\.text).joined(separator: "\n")) }
                var n = 0
                for b in page.blocks {
                    switch b {
                    case .paragraph(let p):
                        if case .listItem(_, let ordered, _) = p.kind { n = ordered ? n + 1 : n; s.append(listMarkerText(p.kind, number: n) + " " + p.text) }
                        else { n = 0; s.append(p.text) }
                    case .table(let t):
                        n = 0
                        s.append(t.rows.map { $0.map { $0.text.replacingOccurrences(of: "\n", with: " ") }.joined(separator: "\t") }.joined(separator: "\n"))
                    case .image: break
                    }
                }
                if o.includeHeadersAndFooters, !page.footer.isEmpty { s.append(page.footer.map(\.text).joined(separator: "\n")) }
            }
            var text = s.joined(separator: gap)
            if o.pageSeparators { text = (k == 0 ? "" : "\n") + String(format: L("--- Page %d ---"), k + 1) + "\n\n" + text }
            parts.append(text)
        }
        var out = parts.joined(separator: o.pageSeparators ? "\n" : gap) + "\n"
        if o.lineEnding != .lf { out = out.replacingOccurrences(of: "\n", with: o.lineEnding.string) }
        return out
    }

    // MARK: RTF

    public static func rtf(_ doc: FlowDocument, images: Bool = true, pageBreaks: Bool = true) -> Data {
        var fonts: [String] = [doc.bodyFamily]
        var colors: [String] = ["000000"]
        func fontIndex(_ f: String) -> Int { if let i = fonts.firstIndex(of: f) { return i }; fonts.append(f); return fonts.count - 1 }
        func colorIndex(_ c: String) -> Int { if let i = colors.firstIndex(of: c) { return i + 1 }; colors.append(c); return colors.count }
        func esc(_ s: String) -> String {
            var o = ""
            for u in s.unicodeScalars {
                switch u {
                case "\\": o += "\\\\"
                case "{": o += "\\{"
                case "}": o += "\\}"
                case "\t": o += "\\tab "
                case "\n": o += "\\line "
                default:
                    if u.value < 128 { o.unicodeScalars.append(u) }
                    else { for unit in String(u).utf16 { o += "\\u\(Int16(bitPattern: unit))?" } }
                }
            }
            return o
        }
        func runs(_ p: FlowParagraph) -> String {
            p.runs.map { r in
                var s = "\\f\(fontIndex(r.font.family))\\fs\(max(2, Int((r.font.size * 2).rounded())))"
                s += r.font.bold ? "\\b" : "\\b0"; s += r.font.italic ? "\\i" : "\\i0"
                s += "\\cf\(r.hexColor == "000000" ? 0 : colorIndex(r.hexColor)) "
                return "{" + s + esc(r.text) + "}"
            }.joined()
        }
        func para(_ p: FlowParagraph, number: Int) -> String {
            var s = "\\pard\\plain"
            switch p.alignment { case .center: s += "\\qc"; case .right: s += "\\qr"; case .justified: s += "\\qj"; case .left: s += "\\ql" }
            s += "\\sb\(Int((min(p.spaceBefore, 48) * 20).rounded()))"
            if case .heading(let n) = p.kind { s += "\\outlinelevel\(n - 1)" }
            if case .listItem(let level, _, _) = p.kind {
                let left = 360 * (level + 1)
                s += "\\li\(left)\\fi-360 " + "{" + esc(listMarkerText(p.kind, number: number)) + "\\tab}"
            } else if p.indent > 2 || abs(p.firstLineIndent) > 2 {
                s += "\\li\(Int((p.indent * 20).rounded()))\\fi\(Int((p.firstLineIndent * 20).rounded())) "
            } else { s += " " }
            return s + runs(p) + "\\par\n"
        }
        func picture(_ im: PageContents.PlacedImage) -> String {
            guard let d = im.data else { return "" }
            let w = Int((im.rect.width * 20).rounded()), h = Int((im.rect.height * 20).rounded())
            return "\\pard\\plain {\\pict\(im.isJPEG ? "\\jpegblip" : "\\pngblip")\\picw\(im.pixelWidth)\\pich\(im.pixelHeight)\\picwgoal\(w)\\pichgoal\(h)\n" + d.map { String(format: "%02x", $0) }.joined() + "}\\par\n"
        }
        func table(_ t: FlowTable) -> String {
            var s = ""
            for row in t.rows {
                s += "\\trowd\\trgaph108"
                var x = 0.0
                for (c, cell) in row.enumerated() {
                    let span = max(1, cell.columnSpan)
                    x += t.columnWidths[c..<min(t.columnWidths.count, c + span)].reduce(0, +)
                    if t.bordered { s += "\\clbrdrt\\brdrs\\brdrw10\\clbrdrl\\brdrs\\brdrw10\\clbrdrb\\brdrs\\brdrw10\\clbrdrr\\brdrs\\brdrw10" }
                    if let f = cell.fill { s += "\\clcbpat\(colorIndex(PPTXWriter.hex(f)))" }
                    s += "\\cellx\(Int((x * 20).rounded()))"
                }
                s += "\n"
                for cell in row {
                    s += "\\pard\\intbl " + cell.paragraphs.map(runs).joined(separator: "\\line ") + "\\cell\n"
                }
                s += "\\row\n"
            }
            return s + "\\pard\\par\n"
        }
        var body = ""
        let first = doc.pages.first
        if let first {
            body += "\\paperw\(Int(first.width * 20))\\paperh\(Int(first.height * 20))\\margl\(Int(first.margins.left * 20))\\margr\(Int(first.margins.right * 20))\\margt\(Int(first.margins.top * 20))\\margb\(Int(first.margins.bottom * 20))\n"
            if !first.header.isEmpty { body += "{\\header " + first.header.map { para($0, number: 0) }.joined() + "}\n" }
            if !first.footer.isEmpty { body += "{\\footer " + first.footer.map { para($0, number: 0) }.joined() + "}\n" }
        }
        let blocksByPage: [[FlowBlock]] = pageBreaks ? doc.pages.map(\.blocks) : [flowing(doc)]
        for (k, blocks) in blocksByPage.enumerated() {
            if k > 0 { body += "\\page\n" }
            var n = 0
            for b in blocks {
                switch b {
                case .paragraph(let p):
                    if case .listItem(_, let ordered, _) = p.kind { if ordered { n += 1 } } else { n = 0 }
                    body += para(p, number: n)
                case .table(let t): n = 0; body += table(t)
                case .image(let im): if images { body += picture(im) }
                }
            }
        }
        var head = "{\\rtf1\\ansi\\ansicpg1252\\deff0\\uc1\n{\\fonttbl"
        for (i, f) in fonts.enumerated() { head += "{\\f\(i)\\fnil \(esc(f));}" }
        head += "}\n{\\colortbl;"
        for c in colors {
            let v = UInt32(c, radix: 16) ?? 0
            head += "\\red\((v >> 16) & 255)\\green\((v >> 8) & 255)\\blue\(v & 255);"
        }
        head += "}\n"
        if !doc.title.isEmpty { head += "{\\info{\\title \(esc(doc.title))}}\n" }
        return Data((head + body + "}\n").utf8)
    }

    // MARK: HTML

    public struct HTMLOptions: Codable, Equatable, Sendable {
        public enum Pictures: String, Codable, CaseIterable, Sendable { case none, embedded, files }
        /// Text only drops colours, fonts and sizes: headings, paragraphs, lists and tables stay.
        public var textOnly = false
        public var pictures: Pictures = .embedded
        /// A rule between pages instead of one flowing text.
        public var pageBreaks = false
        public init() {}
    }

    public static func html(_ doc: FlowDocument, options o: HTMLOptions = HTMLOptions(), imageBase: String = "image") -> (html: String, files: [SideFile]) {
        var files: [SideFile] = []
        func esc(_ s: String) -> String { XMLText.esc(s) }
        func inline(_ p: FlowParagraph, heading: Bool) -> String {
            p.runs.map { r in
                var t = esc(r.text)
                if r.font.bold && !heading { t = "<strong>\(t)</strong>" }
                if r.font.italic { t = "<em>\(t)</em>" }
                if !o.textOnly {
                    var style: [String] = []
                    if r.hexColor != "000000" { style.append("color:#\(r.hexColor)") }
                    if !heading, abs(r.font.size - doc.bodySize) > 0.6 { style.append(String(format: "font-size:%.1fpt", r.font.size)) }
                    if r.font.family != doc.bodyFamily { style.append("font-family:'\(r.font.family.replacingOccurrences(of: "'", with: ""))'") }
                    if !style.isEmpty { t = "<span style=\"\(style.joined(separator: ";"))\">\(t)</span>" }
                }
                return t
            }.joined()
        }
        func paragraphStyle(_ p: FlowParagraph) -> String {
            guard !o.textOnly else { return "" }
            var s: [String] = []
            switch p.alignment { case .center: s.append("text-align:center"); case .right: s.append("text-align:right"); case .justified: s.append("text-align:justify"); case .left: break }
            if case .body = p.kind, p.indent > 6 { s.append(String(format: "margin-left:%.0fpt", p.indent)) }
            return s.isEmpty ? "" : " style=\"\(s.joined(separator: ";"))\""
        }
        var imageCount = 0
        func picture(_ im: PageContents.PlacedImage) -> String {
            guard o.pictures != .none, let d = im.data else { return "" }
            imageCount += 1
            let size = String(format: " width=\"%.0f\" height=\"%.0f\"", im.rect.width * 4 / 3, im.rect.height * 4 / 3)
            switch o.pictures {
            case .embedded: return "<p><img src=\"data:\(im.isJPEG ? "image/jpeg" : "image/png");base64,\(d.base64EncodedString())\" alt=\"\"\(size)></p>\n"
            case .files:
                let name = imageName(im, index: imageCount, base: imageBase)
                files.append(SideFile(name: name, data: d))
                return "<p><img src=\"\(esc(name))\" alt=\"\"\(size)></p>\n"
            case .none: return ""
            }
        }
        func table(_ t: FlowTable) -> String {
            var s = "<table\(t.bordered ? " class=\"ruled\"" : "")>\n"
            for (r, row) in t.rows.enumerated() {
                s += "<tr>"
                for cell in row {
                    let tag = r == 0 && cell.paragraphs.contains(where: { $0.runs.contains { $0.font.bold } }) ? "th" : "td"
                    var attrs = cell.columnSpan > 1 ? " colspan=\"\(cell.columnSpan)\"" : ""
                    if !o.textOnly, let f = cell.fill { attrs += " style=\"background:#\(PPTXWriter.hex(f))\"" }
                    s += "<\(tag)\(attrs)>" + cell.paragraphs.map { inline($0, heading: tag == "th") }.joined(separator: "<br>") + "</\(tag)>"
                }
                s += "</tr>\n"
            }
            return s + "</table>\n"
        }
        func blocks(_ list: [FlowBlock]) -> String {
            var s = ""
            var openList: String?
            func close() { if let l = openList { s += "</\(l)>\n"; openList = nil } }
            for b in list {
                switch b {
                case .paragraph(let p):
                    switch p.kind {
                    case .heading(let n): close(); s += "<h\(n)\(paragraphStyle(p))>\(inline(p, heading: true))</h\(n)>\n"
                    case .listItem(_, let ordered, _):
                        let tag = ordered ? "ol" : "ul"
                        if openList != tag { close(); s += "<\(tag)>\n"; openList = tag }
                        s += "<li>\(inline(p, heading: false))</li>\n"
                    case .body: close(); s += "<p\(paragraphStyle(p))>\(inline(p, heading: false))</p>\n"
                    }
                case .table(let t): close(); s += table(t)
                case .image(let im): close(); s += picture(im)
                }
            }
            close()
            return s
        }
        var body = ""
        if o.pageBreaks {
            for (k, page) in doc.pages.enumerated() {
                body += "<section class=\"page\" id=\"page\(k + 1)\">\n" + blocks(page.blocks) + "</section>\n"
                if k < doc.pages.count - 1 { body += "<hr class=\"pagebreak\">\n" }
            }
        } else { body = blocks(flowing(doc)) }
        let title = esc(doc.title.isEmpty ? L("Document") : doc.title)
        var css = "table{border-collapse:collapse;margin:0.6em 0}td,th{padding:2px 6px;vertical-align:top;text-align:left}table.ruled td,table.ruled th{border:1px solid #888}img{max-width:100%;height:auto}hr.pagebreak{page-break-after:always;border:0;border-top:1px dashed #bbb}"
        if !o.textOnly { css = "body{font-family:'\(doc.bodyFamily.replacingOccurrences(of: "'", with: ""))',serif;font-size:\(String(format: "%.1f", doc.bodySize))pt;max-width:\(Int((doc.pages.first?.width ?? 612) * 4 / 3))px;margin:2em auto;padding:0 1em}" + css }
        let html = "<!DOCTYPE html>\n<html>\n<head>\n<meta charset=\"utf-8\">\n<meta name=\"viewport\" content=\"width=device-width, initial-scale=1\">\n<title>\(title)</title>\n<style>\(css)</style>\n</head>\n<body>\n\(body)</body>\n</html>\n"
        return (html, files)
    }

    // MARK: Markdown

    public static func markdown(_ doc: FlowDocument, pictures: HTMLOptions.Pictures = .files, imageBase: String = "image") -> (markdown: String, files: [SideFile]) {
        var files: [SideFile] = []
        func esc(_ s: String) -> String {
            var o = ""
            for ch in s {
                if "\\`*_[]#|<>".contains(ch) { o.append("\\") }
                o.append(ch)
            }
            return o
        }
        func inline(_ p: FlowParagraph, heading: Bool) -> String {
            var out = ""
            for r in p.runs {
                let lead = r.text.prefix { $0 == " " }, trail = String(r.text.reversed().prefix { $0 == " " })
                let core = r.text.trimmingCharacters(in: .whitespaces)
                guard !core.isEmpty else { out += r.text; continue }
                var t = esc(core)
                if r.font.bold && !heading { t = "**\(t)**" }
                if r.font.italic { t = "*\(t)*" }
                out += lead + t + trail
            }
            // Neighbouring same-style runs leave "** **" seams; tidy them.
            return out.replacingOccurrences(of: "** **", with: " ").replacingOccurrences(of: "****", with: "")
        }
        var lines: [String] = []
        var n = 0, imageCount = 0
        var inList = false
        for b in flowing(doc) {
            if case .paragraph(let p) = b, case .listItem = p.kind {} else if inList { lines.append(""); inList = false }
            switch b {
            case .paragraph(let p):
                switch p.kind {
                case .heading(let level): n = 0; lines += [String(repeating: "#", count: level) + " " + inline(p, heading: true), ""]
                case .listItem(let level, let ordered, _):
                    if ordered { n += 1 } else { n = 0 }
                    lines.append(String(repeating: "    ", count: level) + (ordered ? "\(n)." : "-") + " " + inline(p, heading: false))
                    inList = true
                case .body: n = 0; lines += [inline(p, heading: false), ""]
                }
            case .table(let t):
                n = 0
                let cols = t.columnWidths.count
                func row(_ cells: [FlowTable.Cell]) -> String {
                    var texts: [String] = []
                    for c in cells { texts.append(c.paragraphs.map { inline($0, heading: false) }.joined(separator: "<br>")); for _ in 1..<max(1, c.columnSpan) { texts.append("") } }
                    while texts.count < cols { texts.append("") }
                    return "| " + texts.joined(separator: " | ") + " |"
                }
                if let first = t.rows.first {
                    lines.append(row(first))
                    lines.append("|" + String(repeating: " --- |", count: cols))
                    for r in t.rows.dropFirst() { lines.append(row(r)) }
                    lines.append("")
                }
            case .image(let im):
                guard pictures != .none, let d = im.data else { continue }
                imageCount += 1
                if pictures == .embedded { lines += ["![](data:\(im.isJPEG ? "image/jpeg" : "image/png");base64,\(d.base64EncodedString()))", ""] }
                else {
                    let name = imageName(im, index: imageCount, base: imageBase)
                    files.append(SideFile(name: name, data: d))
                    lines += ["![](\(name.replacingOccurrences(of: " ", with: "%20")))", ""]
                }
            }
        }
        while lines.last == "" { lines.removeLast() }
        return (lines.joined(separator: "\n") + "\n", files)
    }

    // MARK: XML

    /// The document's structure as XML: pages, headings, paragraphs with styled runs, lists, tables and pictures with
    /// their positions in points from the top left.
    public static func xml(_ doc: FlowDocument) -> String {
        func esc(_ s: String) -> String { XMLText.esc(s) }
        func box(_ r: CGRect) -> String { String(format: " x=\"%.1f\" y=\"%.1f\" width=\"%.1f\" height=\"%.1f\"", r.minX, r.minY, r.width, r.height) }
        func runs(_ p: FlowParagraph) -> String {
            p.runs.map { r in
                var a = " font=\"\(esc(r.font.family))\" size=\"\(String(format: "%.1f", r.font.size))\""
                if r.font.bold { a += " bold=\"true\"" }
                if r.font.italic { a += " italic=\"true\"" }
                if r.hexColor != "000000" { a += " color=\"#\(r.hexColor)\"" }
                return "<run\(a)>\(esc(r.text))</run>"
            }.joined()
        }
        func para(_ p: FlowParagraph, tag: String = "p") -> String {
            switch p.kind {
            case .heading(let n): return "<heading level=\"\(n)\"\(box(p.rect))>\(runs(p))</heading>"
            case .listItem(let level, let ordered, let marker): return "<item level=\"\(level)\" ordered=\"\(ordered)\" marker=\"\(esc(marker))\"\(box(p.rect))>\(runs(p))</item>"
            case .body: return "<\(tag) align=\"\(p.alignment.rawValue)\"\(box(p.rect))>\(runs(p))</\(tag)>"
            }
        }
        var s = "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<document title=\"\(esc(doc.title))\" body-font=\"\(esc(doc.bodyFamily))\" body-size=\"\(String(format: "%.1f", doc.bodySize))\">\n"
        for (k, page) in doc.pages.enumerated() {
            s += "  <page number=\"\(k + 1)\" width=\"\(String(format: "%.1f", page.width))\" height=\"\(String(format: "%.1f", page.height))\">\n"
            for h in page.header { s += "    <header>" + para(h, tag: "p") + "</header>\n" }
            for b in page.blocks {
                switch b {
                case .paragraph(let p): s += "    " + para(p) + "\n"
                case .table(let t):
                    s += "    <table rows=\"\(t.rows.count)\" columns=\"\(t.columnWidths.count)\"\(box(t.rect))>\n"
                    for row in t.rows {
                        s += "      <row>" + row.map { c in "<cell\(c.columnSpan > 1 ? " span=\"\(c.columnSpan)\"" : "")>" + c.paragraphs.map { para($0) }.joined() + "</cell>" }.joined() + "</row>\n"
                    }
                    s += "    </table>\n"
                case .image(let im): s += "    <picture\(box(im.rect)) pixel-width=\"\(im.pixelWidth)\" pixel-height=\"\(im.pixelHeight)\"/>\n"
                }
            }
            for f in page.footer { s += "    <footer>" + para(f, tag: "p") + "</footer>\n" }
            s += "  </page>\n"
        }
        return s + "</document>\n"
    }

    // MARK: CSV

    /// Every table in the document, or every table as its own file. Values with the separator, quotes or line breaks
    /// are quoted.
    public static func csvTables(_ doc: FlowDocument, separator: Character = ",") -> [String] {
        var out: [String] = []
        for page in doc.pages {
            for b in page.blocks {
                guard case .table(let t) = b else { continue }
                out.append(csv(t.rows.map { row in
                    var cells: [String] = []
                    for c in row { cells.append(c.text); for _ in 1..<max(1, c.columnSpan) { cells.append("") } }
                    return cells
                }, separator: separator))
            }
        }
        return out
    }

    public static func csv(_ rows: [[String]], separator: Character = ",") -> String {
        rows.map { row in
            row.map { v in
                v.contains(separator) || v.contains("\"") || v.contains("\n") || v.contains("\r") ? "\"" + v.replacingOccurrences(of: "\"", with: "\"\"") + "\"" : v
            }.joined(separator: String(separator))
        }.joined(separator: "\r\n") + "\r\n"
    }

    // MARK: EPUB

    public struct EPUBOptions: Codable, Equatable, Sendable {
        /// Headings start new chapters (and the table of contents lists them).
        public var detectChapters = true
        public var pictures = true
        public var author = ""
        public var language = "en"
        public init() {}
    }

    public static func epub(_ doc: FlowDocument, options o: EPUBOptions = EPUBOptions(), identifier: String = UUID().uuidString, date: Date = Date()) -> Data {
        var htmlOptions = HTMLOptions(); htmlOptions.textOnly = true; htmlOptions.pictures = o.pictures ? .files : .none
        // Chapters: cut the flowing blocks at the top heading level found.
        let blocks = flowing(doc)
        let top = blocks.compactMap { b -> Int? in if case .paragraph(let p) = b, case .heading(let n) = p.kind { return n }; return nil }.min()
        var chapters: [[FlowBlock]] = [[]]
        for b in blocks {
            if o.detectChapters, let top, case .paragraph(let p) = b, case .heading(let n) = p.kind, n == top, !(chapters.last?.isEmpty ?? true) { chapters.append([]) }
            chapters[chapters.count - 1].append(b)
        }
        var entries: [ZipArchive.Entry] = [ZipArchive.Entry("mimetype", "application/epub+zip", store: true)]
        entries.append(ZipArchive.Entry("META-INF/container.xml", "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<container version=\"1.0\" xmlns=\"urn:oasis:names:tc:opendocument:xmlns:container\"><rootfiles><rootfile full-path=\"OEBPS/content.opf\" media-type=\"application/oebps-package+xml\"/></rootfiles></container>\n"))
        var manifest: [String] = [], spine: [String] = [], nav: [String] = []
        var imageNumber = 0
        for (k, chapter) in chapters.enumerated() {
            var single = FlowDocument(); single.bodyFamily = doc.bodyFamily; single.bodySize = doc.bodySize
            var page = FlowPage(width: doc.pages.first?.width ?? 612, height: doc.pages.first?.height ?? 792)
            page.blocks = chapter
            single.pages = [page]
            let r = html(single, options: htmlOptions, imageBase: "c\(k + 1)-image")
            // XHTML: the body of the HTML inside an EPUB 3 document.
            var body = r.html.components(separatedBy: "<body>\n").last?.components(separatedBy: "</body>").first ?? ""
            body = body.replacingOccurrences(of: "<br>", with: "<br/>")
            body = body.replacingOccurrences(of: #"(<img [^>]*?)>"#, with: "$1/>", options: .regularExpression).replacingOccurrences(of: "<hr class=\"pagebreak\">", with: "<hr class=\"pagebreak\"/>")
            var title = String(format: L("Chapter %d"), k + 1)
            if let first = chapter.first(where: { if case .paragraph(let p) = $0, case .heading = p.kind { return true }; return false }), case .paragraph(let p) = first { title = p.text }
            if k == 0, chapters.count == 1, !doc.title.isEmpty { title = doc.title }
            let name = "chapter\(k + 1).xhtml"
            let xhtml = "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<!DOCTYPE html>\n<html xmlns=\"http://www.w3.org/1999/xhtml\" xmlns:epub=\"http://www.idpf.org/2007/ops\" xml:lang=\"\(o.language)\"><head><title>\(XMLText.esc(title))</title><link rel=\"stylesheet\" type=\"text/css\" href=\"style.css\"/></head><body>\n\(body)</body></html>\n"
            entries.append(ZipArchive.Entry("OEBPS/" + name, xhtml))
            manifest.append("<item id=\"c\(k + 1)\" href=\"\(name)\" media-type=\"application/xhtml+xml\"/>")
            spine.append("<itemref idref=\"c\(k + 1)\"/>")
            nav.append("<li><a href=\"\(name)\">\(XMLText.esc(title))</a></li>")
            for f in r.files {
                imageNumber += 1
                entries.append(ZipArchive.Entry("OEBPS/" + f.name, f.data, store: true))
                manifest.append("<item id=\"img\(imageNumber)\" href=\"\(f.name)\" media-type=\"\(f.name.hasSuffix(".jpg") ? "image/jpeg" : "image/png")\"/>")
            }
        }
        let css = "body{font-family:serif;line-height:1.4}h1,h2,h3{line-height:1.2}table{border-collapse:collapse}td,th{padding:2px 4px;vertical-align:top}table.ruled td,table.ruled th{border:1px solid #888}img{max-width:100%}"
        entries.append(ZipArchive.Entry("OEBPS/style.css", css))
        let title = XMLText.esc(doc.title.isEmpty ? L("Document") : doc.title)
        entries.append(ZipArchive.Entry("OEBPS/nav.xhtml", "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<!DOCTYPE html>\n<html xmlns=\"http://www.w3.org/1999/xhtml\" xmlns:epub=\"http://www.idpf.org/2007/ops\"><head><title>\(title)</title></head><body><nav epub:type=\"toc\" id=\"toc\"><h1>\(XMLText.esc(L("Contents")))</h1><ol>\(nav.joined())</ol></nav></body></html>\n"))
        var ncx = "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<ncx xmlns=\"http://www.daisy.org/z3986/2005/ncx/\" version=\"2005-1\"><head><meta name=\"dtb:uid\" content=\"urn:uuid:\(identifier)\"/></head><docTitle><text>\(title)</text></docTitle><navMap>"
        for (k, _) in chapters.enumerated() {
            let label = nav[k].replacingOccurrences(of: #"<[^>]+>"#, with: "", options: .regularExpression)
            ncx += "<navPoint id=\"n\(k + 1)\" playOrder=\"\(k + 1)\"><navLabel><text>\(label)</text></navLabel><content src=\"chapter\(k + 1).xhtml\"/></navPoint>"
        }
        entries.append(ZipArchive.Entry("OEBPS/toc.ncx", ncx + "</navMap></ncx>\n"))
        let iso = ISO8601DateFormatter(); iso.formatOptions = [.withInternetDateTime]
        var meta = "<dc:identifier id=\"uid\">urn:uuid:\(identifier)</dc:identifier><dc:title>\(title)</dc:title><dc:language>\(XMLText.esc(o.language))</dc:language><meta property=\"dcterms:modified\">\(iso.string(from: date))</meta>"
        if !o.author.isEmpty { meta += "<dc:creator>\(XMLText.esc(o.author))</dc:creator>" }
        let opf = "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<package xmlns=\"http://www.idpf.org/2007/opf\" version=\"3.0\" unique-identifier=\"uid\"><metadata xmlns:dc=\"http://purl.org/dc/elements/1.1/\">\(meta)</metadata><manifest><item id=\"nav\" href=\"nav.xhtml\" media-type=\"application/xhtml+xml\" properties=\"nav\"/><item id=\"ncx\" href=\"toc.ncx\" media-type=\"application/x-dtbncx+xml\"/><item id=\"css\" href=\"style.css\" media-type=\"text/css\"/>\(manifest.joined())</manifest><spine toc=\"ncx\">\(spine.joined())</spine></package>\n"
        entries.append(ZipArchive.Entry("OEBPS/content.opf", opf))
        return ZipArchive.archive(entries, date: date)
    }
}
