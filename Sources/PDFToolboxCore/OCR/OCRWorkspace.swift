import Foundation
import CoreGraphics
import Vision

// The OCR workspace (M18; T-A4.63–T-A4.73, T-A4.75, T-A4.79, T-A4.80, T-A4.87): a project of page pictures, each with
// areas that say what is recognised and in which order, the recognised text per area, and the searchable PDF or
// text made from it.

/// What an area holds (T-A4.69).
public enum OCRAreaKind: String, Codable, CaseIterable, Sendable {
    case text, table, picture, barcode, ignore
    public var title: String {
        switch self {
        case .text: L("Text"); case .table: L("Table"); case .picture: L("Picture")
        case .barcode: L("Barcode"); case .ignore: L("Ignore")
        }
    }
    /// Kinds whose content becomes text.
    public var readsText: Bool { self == .text || self == .table || self == .barcode }
}

/// What a text area is on the page (T-A4.73).
public enum OCRAreaFunction: String, Codable, CaseIterable, Sendable {
    case body, header, footer, footnote, caption
    public var title: String {
        switch self {
        case .body: L("Body text"); case .header: L("Header"); case .footer: L("Footer")
        case .footnote: L("Footnote"); case .caption: L("Caption")
        }
    }
}

/// One area of a page picture. `rect` is normalised (0…1, origin at the bottom left), like recognised words.
public struct OCRArea: Codable, Equatable, Identifiable, Sendable {
    public var id = UUID()
    public var kind: OCRAreaKind
    public var rect: CGRect
    public var function = OCRAreaFunction.body
    /// How far the text is turned clockwise (0, 90, 180, 270), so it is read upright (T-A4.73).
    public var rotation = 0
    /// Light text on a dark background.
    public var inverted = false
    /// Languages of this area only; nil = the project's (T-A4.80).
    public var languages: [String]?
    /// What was recognised, in page-normalised coordinates.
    public var lines: [OCRLine] = []
    /// The area's text as recognised, or as corrected by hand.
    public var text = ""
    /// The text was corrected by hand (recognising again asks first).
    public var edited = false
    public init(kind: OCRAreaKind, rect: CGRect) { self.kind = kind; self.rect = rect }

    enum CodingKeys: String, CodingKey { case id, kind, rect, function, rotation, inverted, languages, lines, text, edited }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? c.decode(UUID.self, forKey: .id)) ?? UUID()
        kind = (try? c.decode(OCRAreaKind.self, forKey: .kind)) ?? .text
        rect = try c.decode(CGRect.self, forKey: .rect)
        function = (try? c.decode(OCRAreaFunction.self, forKey: .function)) ?? .body
        rotation = (try? c.decode(Int.self, forKey: .rotation)) ?? 0
        inverted = (try? c.decode(Bool.self, forKey: .inverted)) ?? false
        languages = try? c.decodeIfPresent([String].self, forKey: .languages)
        lines = (try? c.decode([OCRLine].self, forKey: .lines)) ?? []
        text = (try? c.decode(String.self, forKey: .text)) ?? ""
        edited = (try? c.decode(Bool.self, forKey: .edited)) ?? false
    }

    /// The same area without results (for templates).
    public var layoutOnly: OCRArea { var a = self; a.id = UUID(); a.lines = []; a.text = ""; a.edited = false; return a }
}

/// One page of a project: a page of the project's PDF, its areas in reading order, and what happened to it.
public struct OCRProjectPage: Codable, Equatable, Identifiable, Sendable {
    public var id = UUID()
    /// The page of the project's PDF (0-based).
    public var index: Int
    public var areas: [OCRArea] = []
    public var analysed = false
    public var recognised = false
    /// Messages from adding, analysing, recognising and exporting (T-A4.65).
    public var warnings: [String] = []
    public init(index: Int) { self.index = index }
}

/// Areas saved under a name, to lay out other pages the same way (T-A4.72).
public struct OCRAreaTemplate: Codable, Equatable, Identifiable, Sendable {
    public var id = UUID()
    public var name: String
    public var areas: [OCRArea]
    public init(name: String, areas: [OCRArea]) { self.name = name; self.areas = areas.map(\.layoutOnly) }
}

/// A named set of languages (T-A4.79).
public struct OCRLanguageGroup: Codable, Equatable, Identifiable, Sendable {
    public var id = UUID()
    public var name: String
    public var languages: [String]
    public init(name: String, languages: [String]) { self.name = name; self.languages = languages }
}

/// Language groups and area templates as one file, to keep or share (T-A4.87, T-A4.88).
public struct OCRSetupFile: Codable, Equatable, Sendable {
    public var kind = OCRSetupFile.fileKind
    public var languageGroups: [OCRLanguageGroup] = []
    public var templates: [OCRAreaTemplate] = []
    public init(languageGroups: [OCRLanguageGroup], templates: [OCRAreaTemplate]) { self.languageGroups = languageGroups; self.templates = templates }
    public static let fileKind = "ocr-setup"
    public static let fileExtension = "gpdfocrsetup"
    public func data() throws -> Data { let e = JSONEncoder(); e.outputFormatting = [.prettyPrinted, .sortedKeys]; return try e.encode(self) }
    public static func read(_ d: Data) throws -> OCRSetupFile {
        let s = try JSONDecoder().decode(OCRSetupFile.self, from: d)
        guard s.kind == fileKind else { throw PageToolError.invalid(L("This isn’t an OCR setup file.")) }
        return s
    }
}

/// The project (T-A4.67): its own copy of the PDF, the pages with their areas and results, and its choices.
public struct OCRProject: Codable, Equatable, Sendable {
    public var name = ""
    public var pages: [OCRProjectPage] = []
    public var languages: [String] = []
    /// Added pages are analysed and recognised at once (T-A4.66).
    public var autoProcess = true
    public var dpi = 300.0
    /// Headers and footers go into exported text.
    public var textIncludesHeadersFooters = true
    public init() {}

    public static let fileExtension = "gpdfocr"

    /// A project folder: project.json and document.pdf.
    public func save(to folder: URL, pdf: Data) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let e = JSONEncoder(); e.outputFormatting = [.prettyPrinted, .sortedKeys]
        try e.encode(self).write(to: folder.appendingPathComponent("project.json"), options: .atomic)
        try pdf.write(to: folder.appendingPathComponent("document.pdf"), options: .atomic)
    }
    public static func open(_ folder: URL) throws -> (OCRProject, Data) {
        guard let j = FileManager.default.contents(atPath: folder.appendingPathComponent("project.json").path),
              let pdf = FileManager.default.contents(atPath: folder.appendingPathComponent("document.pdf").path) else {
            throw PageToolError.invalid(L("This isn’t an OCR project."))
        }
        let p = try JSONDecoder().decode(OCRProject.self, from: j)
        let pages = (try PDFFile(data: pdf)).pageCount
        guard p.pages.allSatisfy({ $0.index >= 0 && $0.index < pages }) else { throw PageToolError.invalid(L("The project’s pages don’t match its document.")) }
        return (p, pdf)
    }
}

public enum OCRWorkspace {
    // MARK: page pictures

    /// The page as the workspace shows and reads it (grey, upright as displayed).
    public static func picture(_ doc: CGPDFDocument, page i: Int, dpi: Double) -> CGImage? {
        var scale = dpi / 72
        if let p = doc.page(at: i + 1) {
            let b = p.getBoxRect(.cropBox)
            let side = max(b.width, b.height) * scale
            if side > 8000 { scale *= 8000 / side }
        }
        guard let g = PageRender.gray(doc, page: i, scale: scale) else { return nil }
        return OCRProcessor.cgGray(g)
    }

    /// Pixels of a normalised rectangle in a picture (top-left origin, as CGImage cropping wants).
    static func pixelRect(_ r: CGRect, _ img: CGImage) -> CGRect {
        let w = Double(img.width), h = Double(img.height)
        return CGRect(x: r.minX * w, y: (1 - r.maxY) * h, width: r.width * w, height: r.height * h).integral
            .intersection(CGRect(x: 0, y: 0, width: w, height: h))
    }

    // MARK: layout analysis (T-A4.69)

    /// Areas found on a page picture, in reading order: text blocks from the lines Vision finds, barcodes, and
    /// pictures (ink away from any text). `rightToLeft` orders columns from the right.
    public static func analyse(_ img: CGImage, rightToLeft: Bool = false) -> (areas: [OCRArea], warnings: [String]) {
        var warnings: [String] = []
        let text = VNRecognizeTextRequest()
        text.recognitionLevel = .fast
        text.usesLanguageCorrection = false
        let codes = VNDetectBarcodesRequest()
        try? VNImageRequestHandler(cgImage: img, options: [:]).perform([text, codes])
        let lines = (text.results ?? []).map(\.boundingBox).filter { $0.width > 0.002 && $0.height > 0.002 }
        var areas = blocks(lines).map { OCRArea(kind: .text, rect: $0) }
        for b in codes.results ?? [] {
            let r = b.boundingBox.insetBy(dx: -0.01, dy: -0.01).intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
            areas.removeAll { $0.rect.intersection(r).area > $0.rect.area * 0.6 }
            areas.append(OCRArea(kind: .barcode, rect: r))
        }
        for r in pictures(img, avoiding: areas.map(\.rect)) { areas.append(OCRArea(kind: .picture, rect: r)) }
        if !areas.contains(where: { $0.kind == .text }) { warnings.append(L("No text was found on this page. Draw text areas where there is text, or check the page picture.")) }
        let mean = meanGrey(img)
        if mean < 90 { warnings.append(L("The page is very dark; recognition may be poor. Try an inverted area for light text on a dark background.")) }
        return (readingOrder(areas, rightToLeft: rightToLeft), warnings)
    }

    /// Lines joined into blocks: a line joins a block it overlaps across and sits just under, at a similar size.
    public static func blocks(_ lines: [CGRect]) -> [CGRect] {
        var blocks: [(rect: CGRect, lineHeight: Double, last: CGRect)] = []
        for l in lines.sorted(by: { $0.maxY > $1.maxY }) {
            var joined = false
            for k in blocks.indices {
                let b = blocks[k]
                let overlap = min(b.rect.maxX, l.maxX) - max(b.rect.minX, l.minX)
                let gap = b.last.minY - l.maxY
                let ratio = max(l.height, b.lineHeight) / max(0.0001, min(l.height, b.lineHeight))
                if overlap > 0.3 * min(b.rect.width, l.width), gap > -l.height * 0.5, gap < max(l.height, b.lineHeight) * 1.3, ratio < 1.8 {
                    blocks[k].rect = b.rect.union(l)
                    blocks[k].last = l
                    blocks[k].lineHeight = (b.lineHeight + l.height) / 2
                    joined = true
                    break
                }
            }
            if !joined { blocks.append((l, l.height, l)) }
        }
        // Blocks that ended up overlapping are merged.
        var rects = blocks.map { $0.rect.insetBy(dx: -$0.lineHeight * 0.25, dy: -$0.lineHeight * 0.25) }
        var merged = true
        while merged {
            merged = false
            outer: for i in rects.indices { for j in rects.indices where j > i && rects[i].intersects(rects[j]) {
                rects[i] = rects[i].union(rects[j]); rects.remove(at: j); merged = true; break outer
            } }
        }
        return rects.map { $0.intersection(CGRect(x: 0, y: 0, width: 1, height: 1)) }
    }

    /// Picture areas: clusters of ink on a coarse grid, away from text, big enough to be a picture.
    static func pictures(_ img: CGImage, avoiding: [CGRect]) -> [CGRect] {
        let cols = 80, rows = max(1, Int(Double(cols) * Double(img.height) / Double(max(1, img.width))))
        guard let ctx = CGContext(data: nil, width: cols, height: rows, bitsPerComponent: 8, bytesPerRow: cols,
                                  space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return [] }
        ctx.interpolationQuality = .medium
        ctx.draw(img, in: CGRect(x: 0, y: 0, width: cols, height: rows))
        guard let data = ctx.data else { return [] }
        let px = data.assumingMemoryBound(to: UInt8.self)
        var ink = [Bool](repeating: false, count: cols * rows)
        let grown = avoiding.map { $0.insetBy(dx: -0.01, dy: -0.01) }
        for y in 0..<rows { for x in 0..<cols {
            // Memory rows run from the top.
            let cx = (Double(x) + 0.5) / Double(cols), cy = 1 - (Double(y) + 0.5) / Double(rows)
            if grown.contains(where: { $0.contains(CGPoint(x: cx, y: cy)) }) { continue }
            ink[y * cols + x] = px[y * cols + x] < 200
        } }
        var seen = [Bool](repeating: false, count: ink.count)
        var out: [CGRect] = []
        for start in ink.indices where ink[start] && !seen[start] {
            var stack = [start], minX = cols, maxX = 0, minY = rows, maxY = 0, n = 0
            seen[start] = true
            while let c = stack.popLast() {
                let x = c % cols, y = c / cols
                n += 1; minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y)
                for (dx, dy) in [(1, 0), (-1, 0), (0, 1), (0, -1)] {
                    let nx = x + dx, ny = y + dy
                    guard nx >= 0, ny >= 0, nx < cols, ny < rows else { continue }
                    let k = ny * cols + nx
                    if ink[k] && !seen[k] { seen[k] = true; stack.append(k) }
                }
            }
            let w = Double(maxX - minX + 1) / Double(cols), h = Double(maxY - minY + 1) / Double(rows)
            guard w > 0.05, h > 0.03, Double(n) > Double(cols * rows) * 0.008 else { continue }
            out.append(CGRect(x: Double(minX) / Double(cols), y: 1 - Double(maxY + 1) / Double(rows), width: w, height: h))
        }
        return out
    }

    static func meanGrey(_ img: CGImage) -> Double {
        guard let ctx = CGContext(data: nil, width: 32, height: 32, bitsPerComponent: 8, bytesPerRow: 32, space: CGColorSpaceCreateDeviceGray(),
                                  bitmapInfo: CGImageAlphaInfo.none.rawValue), let _ = Optional(ctx.draw(img, in: CGRect(x: 0, y: 0, width: 32, height: 32))),
              let d = ctx.data else { return 255 }
        let p = d.assumingMemoryBound(to: UInt8.self)
        return Double((0..<1024).reduce(0) { $0 + Int(p[$1]) }) / 1024
    }

    /// Areas in reading order: the page is cut at the widest empty gaps, columns before rows, so a column is read
    /// to its end before the next (T-A4.71).
    public static func readingOrder(_ areas: [OCRArea], rightToLeft: Bool = false) -> [OCRArea] {
        guard areas.count > 1 else { return areas }
        func gapCut(_ items: [OCRArea], vertical: Bool) -> [[OCRArea]]? {
            // Intervals along x (vertical cut) or y, merged; a gap between them cuts.
            let iv: [(Double, Double)] = items.map { vertical ? (Double($0.rect.minX), Double($0.rect.maxX)) : (Double($0.rect.minY), Double($0.rect.maxY)) }.sorted { $0.0 < $1.0 }
            var runs: [(Double, Double)] = []
            for i in iv { if let l = runs.last, i.0 <= l.1 + 0.005 { runs[runs.count - 1].1 = max(l.1, i.1) } else { runs.append(i) } }
            guard runs.count > 1 else { return nil }
            var groups = runs.map { r in items.filter { vertical ? ($0.rect.midX >= r.0 && $0.rect.midX <= r.1) : ($0.rect.midY >= r.0 && $0.rect.midY <= r.1) } }
            groups = groups.filter { !$0.isEmpty }
            if !vertical { groups.reverse() }                 // top first
            else if rightToLeft { groups.reverse() }
            return groups.count > 1 ? groups : nil
        }
        func order(_ items: [OCRArea]) -> [OCRArea] {
            guard items.count > 1 else { return items }
            // Full-width items (headings, headers) divide the page into sections, each read column by column.
            if let rows = gapCut(items, vertical: false), rows.contains(where: { $0.count == 1 && $0[0].rect.width > 0.6 }) {
                var out: [OCRArea] = [], section: [OCRArea] = []
                for r in rows {
                    if r.count == 1, r[0].rect.width > 0.6 {
                        out += section.count == items.count ? section : order(section); section = []
                        out.append(r[0])
                    } else { section += r }
                }
                return out + (section.count == items.count ? section : order(section))
            }
            if let cols = gapCut(items, vertical: true) { return cols.flatMap(order) }
            if let rows = gapCut(items, vertical: false) { return rows.flatMap(order) }
            return items.sorted { ($0.rect.maxY, rightToLeft ? $0.rect.maxX : -$0.rect.minX) > ($1.rect.maxY, rightToLeft ? $1.rect.maxX : -$1.rect.minX) }
        }
        return order(areas)
    }

    // MARK: recognising areas

    /// Recognises the areas of a page picture that hold text. `engine` gives the engine for a set of languages
    /// (nil when none can read them). Returns the areas with their lines and text, and warnings.
    public static func recognise(_ img: CGImage, areas: [OCRArea], languages: [String], suspectBelow: Float = 0.5,
                                 engine: ([String]) -> (OCREngine, [String])?, keepEdited: Bool = true) -> (areas: [OCRArea], warnings: [String]) {
        var out = areas, warnings: [String] = []
        var doubtful = 0
        for (k, a) in areas.enumerated() where a.kind.readsText {
            if keepEdited && a.edited { continue }
            let px = pixelRect(a.rect, img)
            guard px.width >= 4, px.height >= 4, let crop = img.cropping(to: px) else { continue }
            var lines: [OCRLine] = []
            if a.kind == .barcode {
                let req = VNDetectBarcodesRequest()
                try? VNImageRequestHandler(cgImage: crop, options: [:]).perform([req])
                let payloads = (req.results ?? []).compactMap(\.payloadStringValue)
                if !payloads.isEmpty {
                    let r = a.rect
                    lines = [OCRLine(words: [OCRWord(text: payloads.joined(separator: " "), quad: [CGPoint(x: r.minX, y: r.minY), CGPoint(x: r.maxX, y: r.minY),
                                                                                             CGPoint(x: r.maxX, y: r.maxY), CGPoint(x: r.minX, y: r.maxY)], confidence: 1)])]
                }
            } else {
                let langs = a.languages ?? languages
                // The engine comes with the codes it knows the languages by.
                guard let (e, codes) = engine(langs) else { warnings.append(String(format: L("Area %d: no recognition is available for its languages."), k + 1)); continue }
                let upright = prepare(crop, rotation: a.rotation, inverted: a.inverted)
                guard let found = try? e.recognize(upright, languages: codes) else { warnings.append(String(format: L("Area %d couldn’t be read."), k + 1)); continue }
                lines = found.map { l in OCRLine(words: l.words.map { w in var w = w; w.quad = w.quad.map { back($0, rotation: a.rotation, area: a.rect) }; return w }) }
            }
            out[k].lines = lines
            out[k].text = a.kind == .table ? tableText(lines) : lines.map(\.text).joined(separator: "\n")
            out[k].edited = false
            doubtful += lines.flatMap(\.words).filter { $0.confidence < suspectBelow }.count
            if lines.isEmpty { warnings.append(String(format: L("Area %d: nothing was recognised."), k + 1)) }
        }
        if doubtful > 0 { warnings.append(String(format: L("%d words are doubtful; check them in the text."), doubtful)) }
        return (out, warnings)
    }

    /// A crop turned upright (the text turned `rotation` degrees clockwise is turned back) and inverted if asked.
    static func prepare(_ img: CGImage, rotation: Int, inverted: Bool) -> CGImage {
        let r = ((rotation % 360) + 360) % 360
        let w = img.width, h = img.height
        let (ow, oh) = r % 180 == 0 ? (w, h) : (h, w)
        guard let ctx = CGContext(data: nil, width: ow, height: oh, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceGray(),
                                  bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return img }
        ctx.setFillColor(gray: inverted ? 0 : 1, alpha: 1); ctx.fill(CGRect(x: 0, y: 0, width: ow, height: oh))
        ctx.translateBy(x: CGFloat(ow) / 2, y: CGFloat(oh) / 2)
        // Text turned clockwise by r is turned anticlockwise by r to be upright (CG turns anticlockwise for positive).
        ctx.rotate(by: CGFloat(r) * .pi / 180)
        ctx.draw(img, in: CGRect(x: -CGFloat(w) / 2, y: -CGFloat(h) / 2, width: CGFloat(w), height: CGFloat(h)))
        guard var out = ctx.makeImage() else { return img }
        if inverted, let inv = invert(out) { out = inv }
        return out
    }

    static func invert(_ img: CGImage) -> CGImage? {
        guard let ctx = CGContext(data: nil, width: img.width, height: img.height, bitsPerComponent: 8, bytesPerRow: img.width,
                                  space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return nil }
        ctx.draw(img, in: CGRect(x: 0, y: 0, width: img.width, height: img.height))
        guard let d = ctx.data else { return nil }
        let p = d.assumingMemoryBound(to: UInt8.self)
        for i in 0..<(img.width * img.height) { p[i] = 255 - p[i] }
        return ctx.makeImage()
    }

    /// A point normalised in the upright crop, back to page-normalised.
    static func back(_ p: CGPoint, rotation: Int, area a: CGRect) -> CGPoint {
        let r = ((rotation % 360) + 360) % 360
        // Undo the turn about the centre (in a unit square, turning swaps the axes).
        var q: CGPoint
        switch r {
        case 90: q = CGPoint(x: p.y, y: 1 - p.x)
        case 180: q = CGPoint(x: 1 - p.x, y: 1 - p.y)
        case 270: q = CGPoint(x: 1 - p.y, y: p.x)
        default: q = p
        }
        q = CGPoint(x: a.minX + q.x * a.width, y: a.minY + q.y * a.height)
        return q
    }

    /// A table's text: words grouped into rows by height and into cells where the gap is wide, cells separated by
    /// tabs.
    public static func tableText(_ lines: [OCRLine]) -> String {
        let words = lines.flatMap(\.words).sorted { ($0.quad.map(\.y).max() ?? 0) > ($1.quad.map(\.y).max() ?? 0) }
        var rows: [[OCRWord]] = []
        for w in words {
            let mid = (w.quad.map(\.y).min()! + w.quad.map(\.y).max()!) / 2
            if let k = rows.lastIndex(where: { r in r.contains { x in let lo = x.quad.map(\.y).min()!, hi = x.quad.map(\.y).max()!; return mid >= lo && mid <= hi } }) {
                rows[k].append(w)
            } else { rows.append([w]) }
        }
        return rows.map { r in
            let s = r.sorted { $0.quad.map(\.x).min()! < $1.quad.map(\.x).min()! }
            var out = "", lastMax: CGFloat?
            let h = s.map { $0.quad.map(\.y).max()! - $0.quad.map(\.y).min()! }.reduce(0, +) / CGFloat(max(1, s.count))
            for w in s {
                let minX = w.quad.map(\.x).min()!
                if let l = lastMax { out += minX - l > h * 1.5 ? "\t" : " " }
                out += w.text
                lastMax = w.quad.map(\.x).max()!
            }
            return out
        }.joined(separator: "\n")
    }

    // MARK: editing results

    /// The area's lines after its text was corrected by hand: each line of the new text goes over the place of a
    /// recognised line, its words shared out along it; extra text joins the last line.
    public static func applyEditedText(_ a: OCRArea, _ text: String) -> OCRArea {
        var b = a
        b.text = text; b.edited = true
        var newLines = text.components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        let places: [[CGPoint]] = a.lines.compactMap { l in
            guard let f = l.words.first?.quad, let last = l.words.last?.quad, f.count == 4, last.count == 4 else { return nil }
            return [f[0], last[1], last[2], f[3]]
        }
        guard !places.isEmpty else {
            // Nothing was recognised: the text goes over the whole area, a line at a time.
            let n = max(1, newLines.count), r = a.rect
            b.lines = newLines.enumerated().map { i, t in
                let top = r.maxY - r.height * Double(i) / Double(n), bottom = r.maxY - r.height * Double(i + 1) / Double(n)
                let q = [CGPoint(x: r.minX, y: bottom), CGPoint(x: r.maxX, y: bottom), CGPoint(x: r.maxX, y: top), CGPoint(x: r.minX, y: top)]
                return OCRLine(words: OCRLayout.splitEvenly(t.split(separator: " ").map(String.init), lineQuad: q, confidence: 1))
            }
            return b
        }
        if newLines.count > places.count {
            let extra = newLines[places.count...].joined(separator: " ")
            newLines = Array(newLines[..<places.count])
            newLines[newLines.count - 1] += " " + extra
        }
        b.lines = zip(newLines, places).map { t, q in OCRLine(words: OCRLayout.splitEvenly(t.split(separator: " ").map(String.init), lineQuad: q, confidence: 1)) }
        return b
    }

    // MARK: results

    /// A page's lines for the text layer, in reading order.
    public static func lines(_ page: OCRProjectPage) -> [OCRLine] { page.areas.filter { $0.kind.readsText }.flatMap(\.lines) }

    /// The text of the pages in reading order; areas apart by a blank line, pages by a form feed.
    public static func text(_ project: OCRProject) -> String {
        project.pages.map { p in
            p.areas.filter { $0.kind.readsText && (project.textIncludesHeadersFooters || ($0.function != .header && $0.function != .footer)) }
                .map(\.text).filter { !$0.isEmpty }.joined(separator: "\n\n")
        }.joined(separator: "\n\u{0C}\n") + "\n"
    }

    /// The project's PDF with the recognised text as an invisible layer on each recognised page (the page pictures
    /// and content stay as they are; text a page already had is replaced).
    public static func searchablePDF(_ project: OCRProject, pdf: Data, password: String? = nil, producer: String) throws -> Data {
        let f = try PDFFile(data: pdf)
        if f.needsPassword, let password { f.authenticate(password: password) }
        var given: [Int: [OCRLine]] = [:]
        for p in project.pages where p.recognised { given[p.index] = lines(p) }
        guard !given.isEmpty else { return pdf }
        var o = OCRProcessor.Options()
        o.mode = .redoAll; o.pages = given.keys.sorted(); o.replacementLines = given
        o.straightenPages = false; o.checkSpelling = false
        return try OCRProcessor.makeSearchable(f, data: pdf, password: password, options: o, engine: NoTextEngine(), producer: producer).data
    }

    /// The project's PDF with more pages on the end: PDF pages (a range each), pictures one per page (T-A4.68).
    public static func adding(to pdf: Data?, pdfs: [(name: String, data: Data, pages: [Int]?)], pictures: [(name: String, data: Data)],
                              producer: String) throws -> (data: Data, added: Int) {
        var inputs: [PageInput] = []
        if let pdf { inputs.append(PageInput(file: try PDFFile(data: pdf), name: "project")) }
        let before = inputs.first?.file.pageCount ?? 0
        for p in pdfs { inputs.append(PageInput(file: try PDFFile(data: p.data), name: p.name, pages: p.pages)) }
        if !pictures.isEmpty {
            var layout = PDFCreate.ImageLayout(); layout.sizing = .picture
            let made = try PDFCreate.images(pictures.map { PDFCreate.ImageInput(name: $0.name, data: $0.data) }, layout: layout)
            inputs.append(PageInput(file: try PDFFile(data: made.data), name: L("Pictures")))
        }
        guard !inputs.isEmpty else { throw PageToolError.noPages }
        var o = MergeOptions(); o.bookmarks = .none
        let out = inputs.count == 1 && pdf == nil && pdfs.count == 1 && pdfs[0].pages == nil ? pdfs[0].data : try PageTools.merge(inputs, options: o, producer: producer)
        return (out, (try PDFFile(data: out)).pageCount - before)
    }
}
