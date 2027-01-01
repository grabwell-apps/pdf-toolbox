import Foundation
import CoreGraphics

/// Reads the comments of a file into `Annotation` values (ISO 32000-2 §12.5).
public enum AnnotationReader {
    /// Every annotation on every page, pop-ups folded into their parents, replies linked by id.
    public static func read(_ file: PDFFile) -> [Annotation] {
        var out: [Annotation] = []
        for i in 0..<file.pageCount { out += read(file, page: i) }
        return out
    }

    /// The annotations of one page in /Annots order (pop-ups are folded into their parents, not returned).
    public static func read(_ file: PDFFile, page i: Int) -> [Annotation] {
        guard i < file.pageCount, let arr = file.array(file.pages[i].dict["Annots"]) else { return [] }
        var list: [Annotation] = []
        var idByRef: [Int: String] = [:]
        var irtRefs: [(Int, Int)] = []   // (index in list, parent object number)
        for (n, item) in arr.enumerated() {
            guard let d = file.dict(item), let sub = d.name("Subtype"), sub != "Popup" else { continue }
            let ref = item.refValue
            var a = annotation(d, file: file, page: i, ref: ref, fallbackID: ref.map { "ref:\($0.num)" } ?? "p\(i)-\(n)")
            if let r = ref { idByRef[r.num] = a.id }
            if let p = d["IRT"]?.refValue { irtRefs.append((list.count, p.num)) }
            a.needsAppearance = false
            list.append(a)
        }
        for (idx, num) in irtRefs { list[idx].inReplyTo = idByRef[num] ?? "ref:\(num)" }
        return list
    }

    static func numbers(_ o: PDFObject?, _ file: PDFFile) -> [Double] {
        file.array(o)?.compactMap { file.resolve($0).numberValue } ?? []
    }

    static func rect(_ a: [Double]) -> CGRect? {
        guard a.count == 4 else { return nil }
        return CGRect(x: min(a[0], a[2]), y: min(a[1], a[3]), width: abs(a[2] - a[0]), height: abs(a[3] - a[1]))
    }

    static func pointList(_ a: [Double]) -> [CGPoint] {
        stride(from: 0, to: a.count - 1, by: 2).map { CGPoint(x: a[$0], y: a[$0 + 1]) }
    }

    static func text(_ o: PDFObject?, _ file: PDFFile) -> String? {
        let r = file.resolve(o)
        if let d = r.stringData { return PDFText.decode(d) }
        if case .stream = r, let d = try? file.streamData(r) { return String(decoding: d, as: UTF8.self) }
        return nil
    }

    public static func annotation(_ d: PDFDict, file: PDFFile, page: Int, ref: PDFRef?, fallbackID: String) -> Annotation {
        let r = rect(numbers(d["Rect"], file)) ?? .zero
        let id = text(d["NM"], file).flatMap { $0.isEmpty ? nil : $0 } ?? fallbackID
        var a = Annotation(subtype: d.name("Subtype") ?? "Unknown", page: page, rect: r, id: id)
        a.ref = ref
        a.raw = d
        a.intent = d.name("IT")
        a.contents = text(d["Contents"], file) ?? ""
        a.author = text(d["T"], file) ?? ""
        a.subject = text(d["Subj"], file) ?? ""
        a.created = text(d["CreationDate"], file).flatMap(PDFDate.parse)
        a.modified = text(d["M"], file).flatMap(PDFDate.parse)
        a.flags = file.resolve(d["F"]).intValue ?? 0
        let c = numbers(d["C"], file)
        a.color = AnnotColor(pdf: c)
        a.interior = AnnotColor(pdf: numbers(d["IC"], file))
        a.opacity = file.resolve(d["CA"]).numberValue ?? 1
        a.blendMode = d.name("BM").flatMap { $0 == "Normal" ? nil : $0 }
        a.rotation = file.resolve(d["Rotate"]).numberValue ?? 0

        // Border: /BS wins over the old /Border array.
        a.borderWidth = 1
        if let bs = file.dict(d["BS"]) {
            a.borderWidth = file.resolve(bs["W"]).numberValue ?? 1
            if bs.name("S") == "D" { a.dash = numbers(bs["D"], file); if a.dash.isEmpty { a.dash = [3] } }
        } else if let b = file.array(d["Border"]), b.count >= 3 {
            a.borderWidth = file.resolve(b[2]).numberValue ?? 1
            if b.count >= 4 { a.dash = numbers(b[3], file) }
        }
        if let be = file.dict(d["BE"]), be.name("S") == "C" { a.cloudy = file.resolve(be["I"]).numberValue ?? 1 }

        let le = file.array(d["LE"])?.compactMap { file.resolve($0).nameValue } ?? []
        if le.count == 2 {
            a.startEnding = LineEnding(rawValue: le[0]) ?? .none
            a.endEnding = LineEnding(rawValue: le[1]) ?? .none
        }
        switch a.kind {
        case .line?: a.points = pointList(numbers(d["L"], file))
        case .polygon?, .polyLine?: a.points = pointList(numbers(d["Vertices"], file))
        default: break
        }
        if let ink = file.array(d["InkList"]) { a.ink = ink.map { pointList(numbers($0, file)) } }
        let q = pointList(numbers(d["QuadPoints"], file))
        a.quads = stride(from: 0, to: q.count - 3, by: 4).map { Array(q[$0..<$0 + 4]) }
        a.leaderLength = file.resolve(d["LL"]).numberValue ?? 0
        a.leaderExtension = file.resolve(d["LLE"]).numberValue ?? 0
        a.leaderOffset = file.resolve(d["LLO"]).numberValue ?? 0
        a.showCaption = file.resolve(d["Cap"]).boolValue ?? false
        a.captionTop = d.name("CP") == "Top"
        a.callout = pointList(numbers(d["CL"], file))

        // Text appearance: /DA ("/Helv 12 Tf 1 0 0 rg"), then the richer /DS style string.
        if let da = text(d["DA"], file) { readDA(da, into: &a) }
        let daColor = a.textColor
        if let ds = text(d["DS"], file) { readDS(ds, into: &a) }
        // /DS holds the colour as #RRGGBB only; keep /DA's exact numbers when they are the same colour.
        if a.textColor.hex == daColor.hex { a.textColor = daColor }
        a.alignment = file.resolve(d["Q"]).intValue ?? 0
        a.richText = text(d["RC"], file)

        a.icon = d.name("Name")
        a.stampDetail = text(d["GPDFDetail"], file)
        if let p = file.dict(d["Popup"]) {
            a.popupOpen = file.resolve(p["Open"]).boolValue ?? false
            a.popupRect = rect(numbers(p["Rect"], file))
        } else {
            a.popupOpen = file.resolve(d["Open"]).boolValue ?? false
        }
        a.state = text(d["State"], file)
        a.stateModel = text(d["StateModel"], file)
        a.replyType = d.name("RT")

        if let m = file.dict(d["Measure"]) { a.measure = measure(m, file) }
        if a.kind == .fileAttachment, let fs = file.dict(d["FS"]) {
            a.fileName = text(fs["UF"], file) ?? text(fs["F"], file)
        }

        // The unrotated box: /RD (rectangle differences) when given, else the appearance box size for rotated ones.
        if let rd = Optional(numbers(d["RD"], file)), rd.count == 4 {
            a.frame = CGRect(x: r.minX + rd[0], y: r.minY + rd[1], width: max(0, r.width - rd[0] - rd[2]), height: max(0, r.height - rd[1] - rd[3]))
        }
        if a.rotation != 0, let ap = file.dict(d["AP"]), let n = file.dict(ap["N"]), let bb = rect(numbers(n["BBox"], file)) {
            a.frame = CGRect(x: r.midX - bb.width / 2, y: r.midY - bb.height / 2, width: bb.width, height: bb.height)
        }
        return a
    }

    /// "/Helv 12 Tf 1 0 0 rg 0 0 1 RG": font size, text colour and (FreeText) border colour.
    static func readDA(_ s: String, into a: inout Annotation) {
        let t = s.split(whereSeparator: { $0 == " " || $0 == "\n" || $0 == "\r" }).map(String.init)
        var stack: [Double] = []
        for (i, w) in t.enumerated() {
            if let v = Double(w) { stack.append(v); continue }
            switch w {
            case "Tf": if let sz = stack.last, sz > 0 { a.fontSize = sz }
                if i >= 2, t[i - 2].hasPrefix("/") { a.fontName = fontFromResourceName(String(t[i - 2].dropFirst())) }
            case "rg": if stack.count >= 3 { a.textColor = AnnotColor(stack[stack.count - 3], stack[stack.count - 2], stack[stack.count - 1]) }
            case "g": if let v = stack.last { a.textColor = AnnotColor(v, v, v) }
            case "RG": if stack.count >= 3 { a.borderColor = AnnotColor(stack[stack.count - 3], stack[stack.count - 2], stack[stack.count - 1]) }
            case "G": if let v = stack.last { a.borderColor = AnnotColor(v, v, v) }
            default: break
            }
            stack.removeAll()
        }
    }

    static func fontFromResourceName(_ n: String) -> String {
        switch n {
        case "Helv", "Helvetica", "Arial", "ArialMT": return "Helvetica"
        case "Cour", "Courier": return "Courier"
        case "TiRo", "Times", "TimesNewRoman": return "Times-Roman"
        default: return n
        }
    }

    /// "font: Helvetica 12pt; text-align:left; color:#FF0000; font-weight:bold; font-style:italic".
    static func readDS(_ s: String, into a: inout Annotation) {
        for part in s.split(separator: ";") {
            let kv = part.split(separator: ":", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            guard kv.count == 2 else { continue }
            let v = kv[1]
            switch kv[0].lowercased() {
            case "font":
                let words = v.split(separator: " ").map(String.init)
                if let size = words.last(where: { $0.hasSuffix("pt") }).flatMap({ Double($0.dropLast(2)) }) { a.fontSize = size }
                let name = words.filter { !$0.hasSuffix("pt") && !["bold", "italic", "normal"].contains($0.lowercased()) }.joined(separator: " ")
                if !name.isEmpty { a.fontName = name.trimmingCharacters(in: CharacterSet(charactersIn: "'\"")) }
                if words.contains(where: { $0.lowercased() == "bold" }) { a.bold = true }
                if words.contains(where: { $0.lowercased() == "italic" }) { a.italic = true }
            case "font-family": a.fontName = v.trimmingCharacters(in: CharacterSet(charactersIn: "'\""))
            case "font-size": if let n = Double(v.replacingOccurrences(of: "pt", with: "")) { a.fontSize = n }
            case "color": if let c = AnnotColor(hex: v) { a.textColor = c }
            case "font-weight": a.bold = v.lowercased() == "bold" || (Int(v) ?? 400) >= 600
            case "font-style": a.italic = v.lowercased() == "italic"
            case "text-decoration": a.underlineText = v.lowercased().contains("underline")
            case "text-align": a.alignment = v == "center" ? 1 : v == "right" ? 2 : 0
            default: break
            }
        }
    }

    static func measure(_ m: PDFDict, _ file: PDFFile) -> MeasureScale {
        var s = MeasureScale()
        s.ratio = text(m["R"], file) ?? s.ratio
        if let x = file.array(m["X"])?.first.flatMap({ file.dict($0) }) {
            s.unit = text(x["U"], file) ?? s.unit
            s.factor = file.resolve(x["C"]).numberValue ?? s.factor
            if let dv = file.resolve(x["D"]).intValue, dv > 0 { s.precision = max(0, Int(log10(Double(dv)).rounded())) }
        }
        return s
    }
}
