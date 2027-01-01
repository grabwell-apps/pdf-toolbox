import Foundation
import CoreGraphics
import CoreText

/// Builds the appearance streams of form widgets (ISO 32000-2 §12.7.4.3), so filled values show the same in every
/// reader without relying on /NeedAppearances. Latin text is written as plain text operators in a standard font;
/// text the standard fonts can't encode (Arabic, Urdu, CJK…) is drawn with Core Text and copied in as a form.
public enum FieldAppearance {
    /// One appearance: a ready content stream, or a drawing made by Core Graphics that the writer copies in.
    public enum Stream {
        case content(PDFDict, Data)
        case drawn(AppearanceBuilder.Result)
    }

    /// The appearances of one widget: normal (per state for buttons) and, for push buttons, down.
    public struct Set {
        public var normal: [String: Stream] = [:]
        public var down: [String: Stream] = [:]
        /// A single (stateless) normal appearance.
        public var single: Stream? { normal[""] }
    }

    /// Fonts the writer puts in /AcroForm /DR and in each appearance's resources.
    public static let helvetica = PDFDict([("Type", .name("Font")), ("Subtype", .name("Type1")), ("BaseFont", .name("Helvetica")),
                                           ("Encoding", .name("WinAnsiEncoding"))])
    public static let zapf = PDFDict([("Type", .name("Font")), ("Subtype", .name("Type1")), ("BaseFont", .name("ZapfDingbats"))])

    /// Builds every appearance a widget needs for `field`'s current value.
    /// - fonts: resource name → font object (a reference) for "Helv", "ZaDb" and the field's own font if it is a
    ///   standard font with a Latin encoding.
    /// - display: the text to show (and an optional colour) when a format script changes it; nil = the standard
    ///   formats are applied here, other values are shown as they are.
    public static func build(_ field0: FormField, widget w: FormWidget, fonts: [String: PDFObject], baseFonts: [String: String] = [:],
                             display: (String, [Double]?)? = nil) -> Set {
        var set = Set()
        var field = field0
        var shown: String? = display?.0
        if let c = display?.1 { field.textStyle.color = c }
        if display == nil, field.kind == .text || field.kind == .comboBox, let js = field.script(.format),
           let fs = FieldScript.parse(js), fs != .custom(js) {
            let raw = field.kind == .comboBox ? FieldAppearance.display(field) : field.value.text
            let (t, red) = fs.format(raw)
            shown = t
            if red { field.textStyle.color = [1, 0, 0] }
        }
        let size = boxSize(w)
        switch field.kind {
        case .checkBox, .radio:
            let on = w.onState ?? "Yes"
            set.normal[on] = .content(formDict(size, w, fonts: ["ZaDb": fonts["ZaDb"]]), check(field, w, size, on: true))
            set.normal["Off"] = .content(formDict(size, w, fonts: [:]), check(field, w, size, on: false))
            set.down[on] = .content(formDict(size, w, fonts: ["ZaDb": fonts["ZaDb"]]), check(field, w, size, on: true, down: true))
            set.down["Off"] = .content(formDict(size, w, fonts: [:]), check(field, w, size, on: false, down: true))
        case .pushButton:
            let caption = w.look.caption ?? ""
            set.normal[""] = text(field, w, size, lines: [caption], align: .center, fonts: fonts, baseFonts: baseFonts, button: true)
            let down = w.look.downCaption ?? caption
            set.down[""] = text(field, w, size, lines: [down], align: .center, fonts: fonts, baseFonts: baseFonts, button: true, pressed: true)
        case .signature:
            set.normal[""] = .content(formDict(size, w, fonts: [:]), frame(w, size))
        case .listBox:
            set.normal[""] = list(field, w, size, fonts: fonts, baseFonts: baseFonts)
        case .comboBox:
            set.normal[""] = text(field, w, size, lines: [shown ?? FieldAppearance.display(field)], align: field.alignment, fonts: fonts, baseFonts: baseFonts)
        case .text where field.barcode != nil:
            set.normal[""] = .content(formDict(size, w, fonts: ["Helv": fonts["Helv"]]), barcode(field, w, size, field.barcode!, fonts: fonts))
        case .text:
            var s = shown ?? field.value.text
            if field.flags.contains(.password) { s = String(repeating: "*", count: field.value.text.count) }
            set.normal[""] = text(field, w, size, lines: [s], align: field.alignment, fonts: fonts, baseFonts: baseFonts)
        }
        return set
    }

    /// What a choice field shows: the display text of the selected export value.
    public static func display(_ field: FormField) -> String {
        let v = field.value.text
        return field.options.first { $0.export == v }?.display ?? v
    }

    // MARK: - Geometry

    /// The appearance box size: the widget size, swapped for 90/270 rotation.
    static func boxSize(_ w: FormWidget) -> CGSize {
        let r = (w.look.rotation % 360 + 360) % 360
        return r == 90 || r == 270 ? CGSize(width: w.rect.height, height: w.rect.width) : w.rect.size
    }

    static func matrix(_ w: FormWidget, _ s: CGSize) -> [Double]? {
        switch (w.look.rotation % 360 + 360) % 360 {
        case 90: return [0, 1, -1, 0, Double(s.height), 0]
        case 180: return [-1, 0, 0, -1, Double(s.width), Double(s.height)]
        case 270: return [0, -1, 1, 0, 0, Double(s.width)]
        default: return nil
        }
    }

    static func formDict(_ s: CGSize, _ w: FormWidget, fonts: [String: PDFObject?]) -> PDFDict {
        var d = PDFDict()
        d["Type"] = .name("XObject"); d["Subtype"] = .name("Form"); d["FormType"] = .int(1)
        d["BBox"] = .rect([0, 0, Double(s.width), Double(s.height)])
        if let m = matrix(w, s) { d["Matrix"] = .array(m.map { .real($0) }) }
        var fd = PDFDict()
        for (k, v) in fonts { if let v { fd[k] = v } }
        d["Resources"] = .dict(fd.isEmpty ? PDFDict() : PDFDict([("Font", .dict(fd))]))
        return d
    }

    static func n(_ v: Double) -> String { PDFSerializer.number(v) }
    static func n(_ v: CGFloat) -> String { PDFSerializer.number(Double(v)) }

    static func colourOp(_ c: [Double], stroke: Bool) -> String {
        let vals = c.map(n).joined(separator: " ")
        switch c.count {
        case 1: return vals + (stroke ? " G" : " g")
        case 4: return vals + (stroke ? " K" : " k")
        default: return vals + (stroke ? " RG" : " rg")
        }
    }

    /// Background and border (§12.5.4 border styles).
    /// A barcode field: its frame, then the code of its value centred in the box, or a grey box with the reason when
    /// the value doesn't fit ("Too Much Data") or can't be encoded.
    static func barcode(_ field: FormField, _ w: FormWidget, _ s: CGSize, _ b: BarcodeSettings, fonts: [String: PDFObject]) -> Data {
        var out = frame(w, s)
        let inset = max(2, w.look.borderWidth * 2)
        let W = Double(s.width) - 2 * inset, H = Double(s.height) - 2 * inset
        let text = field.value.text
        if text.isEmpty || W <= 0 || H <= 0 { return out }
        func message(_ m: String) -> Data {
            var o = "q 0.85 g \(n(inset)) \(n(inset)) \(n(W)) \(n(H)) re f Q\n"
            let size = min(9, H * 0.6)
            let safe = m.unicodeScalars.filter { $0.value < 128 }.map(String.init).joined()
                .replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "(", with: "\\(").replacingOccurrences(of: ")", with: "\\)")
            let tw = Double(safe.count) * size * 0.5
            o += "BT /Helv \(n(size)) Tf 0.3 g \(n(max(inset, inset + (W - tw) / 2))) \(n(inset + (H - size) / 2 + size * 0.2)) Td (\(safe)) Tj ET\n"
            return Data(o.utf8)
        }
        switch BarcodeEncoder.matrix(text, b) {
        case .failure(.encoderMissing): out += message(L("Missing Encoder")); return out
        case .failure: out += message(L("Too Much Data")); return out
        case .success(let m):
            let fit = min(W / Double(m.width), H / (Double(m.height) * m.rowHeight))
            let x = b.moduleSize ?? fit
            if x > fit + 1e-9 || fit < 0.25 { out += message(L("Too Much Data")); return out }
            let rh = x * m.rowHeight
            let ox = inset + (W - x * Double(m.width)) / 2, oy = inset + (H - rh * Double(m.height)) / 2
            var o = "q 0 g\n"
            for y in 0..<m.height {
                var xi = 0
                while xi < m.width {
                    guard m[xi, y] else { xi += 1; continue }
                    var e = xi
                    while e < m.width && m[e, y] { e += 1 }
                    o += "\(n(ox + Double(xi) * x)) \(n(oy + Double(m.height - 1 - y) * rh)) \(n(Double(e - xi) * x)) \(n(rh)) re\n"
                    xi = e
                }
            }
            o += "f Q\n"
            out += Data(o.utf8)
            return out
        }
    }

    static func frame(_ w: FormWidget, _ s: CGSize, round: Bool = false, pressed: Bool = false) -> Data {
        var o = ""
        let l = w.look
        let W = Double(s.width), H = Double(s.height)
        if let bg = l.backgroundColor, !bg.isEmpty {
            o += colourOp(pressed ? bg.map { max(0, $0 - 0.25) } : bg, stroke: false) + "\n"
            o += round ? circle(W / 2, H / 2, min(W, H) / 2) + " f\n" : "0 0 \(n(W)) \(n(H)) re f\n"
        }
        let bw = l.borderWidth
        if let bc = l.borderColor, !bc.isEmpty, bw > 0 {
            if l.borderStyle == .beveled || l.borderStyle == .inset, !round {
                let light = l.borderStyle == .beveled ? "1 g" : "0.5 g"
                let dark = l.borderStyle == .beveled ? colourOp((l.backgroundColor ?? [1]).map { $0 * 0.5 }, stroke: false) : "0.75 g"
                let (a, b) = pressed ? (dark, light) : (light, dark)
                o += "\(a)\n\(n(bw)) \(n(bw)) m \(n(bw)) \(n(H - bw)) l \(n(W - bw)) \(n(H - bw)) l \(n(W - 2 * bw)) \(n(H - 2 * bw)) l \(n(2 * bw)) \(n(H - 2 * bw)) l \(n(2 * bw)) \(n(2 * bw)) l f\n"
                o += "\(b)\n\(n(W - bw)) \(n(H - bw)) m \(n(W - bw)) \(n(bw)) l \(n(bw)) \(n(bw)) l \(n(2 * bw)) \(n(2 * bw)) l \(n(W - 2 * bw)) \(n(2 * bw)) l \(n(W - 2 * bw)) \(n(H - 2 * bw)) l f\n"
            }
            o += colourOp(bc, stroke: true) + " \(n(bw)) w\n"
            if l.borderStyle == .dashed { o += "[" + l.dash.map(n).joined(separator: " ") + "] 0 d\n" }
            if l.borderStyle == .underline {
                o += "0 \(n(bw / 2)) m \(n(W)) \(n(bw / 2)) l S\n"
            } else if round {
                o += circle(W / 2, H / 2, min(W, H) / 2 - bw / 2) + " s\n"
            } else {
                o += "\(n(bw / 2)) \(n(bw / 2)) \(n(W - bw)) \(n(H - bw)) re S\n"
            }
        }
        return Data(o.utf8)
    }

    static func circle(_ cx: Double, _ cy: Double, _ r: Double) -> String {
        let k = 0.5523 * r
        return "\(n(cx + r)) \(n(cy)) m \(n(cx + r)) \(n(cy + k)) \(n(cx + k)) \(n(cy + r)) \(n(cx)) \(n(cy + r)) c "
            + "\(n(cx - k)) \(n(cy + r)) \(n(cx - r)) \(n(cy + k)) \(n(cx - r)) \(n(cy)) c "
            + "\(n(cx - r)) \(n(cy - k)) \(n(cx - k)) \(n(cy - r)) \(n(cx)) \(n(cy - r)) c "
            + "\(n(cx + k)) \(n(cy - r)) \(n(cx + r)) \(n(cy - k)) \(n(cx + r)) \(n(cy)) c h"
    }

    // MARK: - Check boxes and radio buttons

    static func check(_ field: FormField, _ w: FormWidget, _ s: CGSize, on: Bool, down: Bool = false) -> Data {
        let round = field.kind == .radio && w.look.checkStyle == .circle
        var d = frame(w, s, round: round, pressed: down)
        guard on else { return d }
        let W = Double(s.width), H = Double(s.height)
        let bw = w.look.borderColor == nil ? 0 : w.look.borderWidth
        let colour = colourOp(field.textStyle.color, stroke: false)
        if round {
            // A filled dot, as Acrobat draws radio buttons in the circle style.
            d += Data("\(colour)\n\(circle(W / 2, H / 2, max(1, (min(W, H) / 2 - bw) * 0.5))) f\n".utf8)
            return d
        }
        let glyph = w.look.checkStyle.glyph
        let width = zapfWidth(glyph) / 1000
        var size = field.textStyle.size
        if size <= 0 { size = max(1, min((W - 2 * bw) / max(width, 0.1), (H - 2 * bw)) * 0.8) }
        let x = (W - width * size) / 2
        let y = (H - size * 0.7) / 2
        d += Data("q BT /ZaDb \(n(size)) Tf \(colour) \(n(x)) \(n(y)) Td (\(glyph)) Tj ET Q\n".utf8)
        return d
    }

    /// Advance widths (1/1000 em) of the ZapfDingbats characters the styles use.
    static func zapfWidth(_ g: String) -> Double {
        switch g {
        case "4": return 760
        case "l": return 791
        case "8": return 691
        case "u": return 788
        case "n": return 761
        case "H": return 816
        default: return 788
        }
    }

    // MARK: - Text

    /// WinAnsiEncoding for the characters outside Latin-1 (codes 0x80–0x9F).
    static let winAnsiHigh: [UInt32: UInt8] = [
        0x20AC: 0x80, 0x201A: 0x82, 0x0192: 0x83, 0x201E: 0x84, 0x2026: 0x85, 0x2020: 0x86, 0x2021: 0x87, 0x02C6: 0x88,
        0x2030: 0x89, 0x0160: 0x8A, 0x2039: 0x8B, 0x0152: 0x8C, 0x017D: 0x8E, 0x2018: 0x91, 0x2019: 0x92, 0x201C: 0x93,
        0x201D: 0x94, 0x2022: 0x95, 0x2013: 0x96, 0x2014: 0x97, 0x02DC: 0x98, 0x2122: 0x99, 0x0161: 0x9A, 0x203A: 0x9B,
        0x0153: 0x9C, 0x017E: 0x9E, 0x0178: 0x9F,
    ]

    /// The WinAnsi bytes of `s`, or nil when a character can't be encoded.
    public static func winAnsi(_ s: String) -> [UInt8]? {
        var out: [UInt8] = []
        for u in s.unicodeScalars {
            let v = u.value
            if (0x20...0x7E).contains(v) || (0xA0...0xFF).contains(v) { out.append(UInt8(v)) }
            else if let b = winAnsiHigh[v] { out.append(b) }
            else if v == 9 { out.append(0x20) }
            else { return nil }
        }
        return out
    }

    static func literal(_ b: [UInt8]) -> String {
        var s = "("
        for c in b {
            switch c {
            case 0x28, 0x29, 0x5C: s += "\\" + String(UnicodeScalar(c))
            case 0x20...0x7E: s += String(UnicodeScalar(c))
            default: s += String(format: "\\%03o", c)
            }
        }
        return s + ")"
    }

    /// Core Text font for a standard base font name.
    static func ctFont(_ base: String, size: Double) -> CTFont {
        let name: String
        let b = base.lowercased()
        if b.hasPrefix("times") { name = b.contains("bold") ? (b.contains("italic") ? "Times-BoldItalic" : "Times-Bold") : (b.contains("italic") ? "Times-Italic" : "Times-Roman") }
        else if b.hasPrefix("courier") { name = b.contains("bold") ? "Courier-Bold" : "Courier" }
        else { name = b.contains("bold") ? "Helvetica-Bold" : "Helvetica" }
        return CTFontCreateWithName(name as CFString, CGFloat(size), nil)
    }

    /// Width of text in a standard font at `size`.
    public static func width(_ s: String, base: String = "Helvetica", size: Double) -> Double {
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: s, attributes: [kCTFontAttributeName as NSAttributedString.Key: ctFont(base, size: size)]))
        return CTLineGetTypographicBounds(line, nil, nil, nil)
    }

    /// Breaks text into lines that fit `width` (words, then characters for long words).
    public static func wrap(_ text: String, base: String, size: Double, width: Double) -> [String] {
        var out: [String] = []
        for para in text.components(separatedBy: CharacterSet.newlines) {
            var line = ""
            for word in para.split(separator: " ", omittingEmptySubsequences: false).map(String.init) {
                let candidate = line.isEmpty ? word : line + " " + word
                if Self.width(candidate, base: base, size: size) <= width || line.isEmpty && Self.width(word, base: base, size: size) <= width {
                    line = candidate
                } else {
                    if !line.isEmpty { out.append(line) }
                    line = ""
                    var piece = ""
                    for ch in word {
                        if Self.width(piece + String(ch), base: base, size: size) > width, !piece.isEmpty { out.append(piece); piece = "" }
                        piece.append(ch)
                    }
                    line = piece
                }
            }
            out.append(line)
        }
        return out
    }

    static func text(_ field: FormField, _ w: FormWidget, _ s: CGSize, lines raw: [String], align: FieldAlignment,
                     fonts: [String: PDFObject], baseFonts: [String: String], button: Bool = false, pressed: Bool = false) -> Stream {
        let joined = raw.joined(separator: "\n")
        let style = field.textStyle
        let fontName = fonts[style.font] != nil ? style.font : "Helv"
        let base = baseFonts[fontName] ?? "Helvetica"
        guard winAnsi(joined) != nil else { return drawn(field, w, s, text: joined, align: align, pressed: pressed) }
        let W = Double(s.width), H = Double(s.height)
        let bw = w.look.borderColor == nil ? 0 : w.look.borderWidth
        let pad = (w.look.borderStyle == .beveled || w.look.borderStyle == .inset ? 2 * bw : bw) + 2
        let innerW = max(1, W - 2 * pad), innerH = max(1, H - 2 * pad)
        let multiline = field.kind == .text && field.flags.contains(.multiline)
        let comb = field.kind == .text && field.flags.contains(.comb) && (field.maxLength ?? 0) > 0
            && !field.flags.contains(.multiline) && !field.flags.contains(.password) && !field.flags.contains(.fileSelect)
        let font = ctFont(base, size: 1)
        let ascent = Double(CTFontGetAscent(font)), descent = Double(CTFontGetDescent(font))

        var size = style.size
        var lines = raw
        if multiline {
            if size <= 0 {
                size = 12
                while size > 4 {
                    lines = wrap(joined, base: base, size: size, width: innerW)
                    if Double(lines.count) * size * 1.15 <= innerH { break }
                    size -= 0.5
                }
            }
            lines = wrap(joined, base: base, size: size, width: innerW)
        } else if size <= 0 {
            size = min(12, innerH / (ascent + descent) * 0.9)
            let tw = width(joined, base: base, size: size)
            if !comb, tw > innerW, tw > 0 { size = max(4, size * innerW / tw) }
            if comb, let m = field.maxLength { size = min(size, innerW / Double(m) / 0.6) }
        }

        var o = String(decoding: frame(w, s, pressed: pressed), as: UTF8.self)
        if comb, let m = field.maxLength, let bc = w.look.borderColor, w.look.borderWidth > 0 {
            o += colourOp(bc, stroke: true) + " \(n(w.look.borderWidth)) w\n"
            let cell = W / Double(m)
            for i in 1..<m { o += "\(n(cell * Double(i))) 0 m \(n(cell * Double(i))) \(n(H)) l S\n" }
        }
        o += button ? "" : "/Tx BMC\n"
        o += "q \(n(pad - 1)) \(n(pad - 1)) \(n(W - 2 * pad + 2)) \(n(H - 2 * pad + 2)) re W n\nBT\n/\(fontName) \(n(size)) Tf \(colourOp(style.color, stroke: false))\n"
        if comb, let m = field.maxLength {
            let cell = W / Double(m)
            let y = (H - (ascent + descent) * size) / 2 + descent * size
            var x0 = 0.0
            let chars = Array(joined).prefix(m)
            for (i, ch) in chars.enumerated() {
                let cw = width(String(ch), base: base, size: size)
                let x = cell * Double(i) + (cell - cw) / 2
                o += "\(n(x - x0)) \(i == 0 ? n(y) : "0") Td \(literal(winAnsi(String(ch)) ?? [])) Tj\n"
                x0 = x
            }
        } else {
            let leading = size * 1.15
            var y: Double
            if multiline { y = H - pad - ascent * size } else { y = (H - (ascent + descent) * size) / 2 + descent * size }
            var lastX = 0.0, lastY = 0.0
            for (i, line) in lines.enumerated() {
                let lw = width(line, base: base, size: size)
                let x: Double
                switch align {
                case .left: x = pad
                case .center: x = (W - lw) / 2
                case .right: x = W - pad - lw
                }
                if i == 0 { o += "\(n(x)) \(n(y)) Td " } else { o += "\(n(x - lastX)) \(n(-leading)) Td " }
                lastX = x; lastY = y
                o += literal(winAnsi(line) ?? []) + " Tj\n"
                y -= leading
            }
            _ = lastY
        }
        o += "ET Q\n" + (button ? "" : "EMC\n")
        return .content(formDict(s, w, fonts: [fontName: fonts[fontName]]), Data(o.utf8))
    }

    static func list(_ field: FormField, _ w: FormWidget, _ s: CGSize, fonts: [String: PDFObject], baseFonts: [String: String]) -> Stream {
        let selected: Swift.Set<String>
        switch field.value {
        case .list(let l): selected = Swift.Set(l)
        case .none: selected = []
        default: selected = [field.value.text]
        }
        let items = field.options.map(\.display)
        guard winAnsi(items.joined(separator: "\n")) != nil else {
            return drawn(field, w, s, text: items.joined(separator: "\n"), align: field.alignment, list: selected)
        }
        let style = field.textStyle
        let fontName = fonts[style.font] != nil ? style.font : "Helv"
        let base = baseFonts[fontName] ?? "Helvetica"
        let W = Double(s.width), H = Double(s.height)
        let bw = w.look.borderColor == nil ? 0 : w.look.borderWidth
        let pad = bw + 2
        let size = style.size > 0 ? style.size : 12
        let font = ctFont(base, size: 1)
        let ascent = Double(CTFontGetAscent(font)), descent = Double(CTFontGetDescent(font))
        let row = size * (ascent + descent) * 1.1
        var o = String(decoding: frame(w, s), as: UTF8.self) + "/Tx BMC\nq \(n(bw)) \(n(bw)) \(n(W - 2 * bw)) \(n(H - 2 * bw)) re W n\n"
        var y = H - bw - row
        for (i, opt) in field.options.enumerated() where i >= field.topIndex {
            if selected.contains(opt.export) || selected.contains(opt.display) {
                o += "0.6 0.75 0.86 rg \(n(bw)) \(n(y)) \(n(W - 2 * bw)) \(n(row)) re f\n"
            }
            o += "BT /\(fontName) \(n(size)) Tf \(colourOp(style.color, stroke: false)) \(n(pad)) \(n(y + descent * size * 1.1)) Td \(literal(winAnsi(opt.display) ?? [])) Tj ET\n"
            y -= row
            if y < -row { break }
        }
        _ = base
        o += "Q\nEMC\n"
        return .content(formDict(s, w, fonts: [fontName: fonts[fontName]]), Data(o.utf8))
    }

    /// Text the standard fonts can't encode: drawn with Core Text (right-to-left scripts lay out correctly), then
    /// copied into the file as a form with its own embedded font.
    static func drawn(_ field: FormField, _ w: FormWidget, _ s: CGSize, text: String, align: FieldAlignment, pressed: Bool = false,
                      list selected: Swift.Set<String>? = nil) -> Stream {
        let bbox = CGRect(origin: .zero, size: s)
        let data = NSMutableData()
        var media = bbox
        guard let consumer = CGDataConsumer(data: data as CFMutableData), let ctx = CGContext(consumer: consumer, mediaBox: &media, nil) else {
            return .content(formDict(s, w, fonts: [:]), frame(w, s))
        }
        ctx.beginPDFPage(nil)
        let l = w.look
        let bw = l.borderColor == nil ? 0 : l.borderWidth
        func cg(_ c: [Double]) -> CGColor {
            switch c.count {
            case 1: return CGColor(gray: c[0], alpha: 1)
            case 4: return CGColor(genericCMYKCyan: c[0], magenta: c[1], yellow: c[2], black: c[3], alpha: 1)
            default: return CGColor(red: c[0], green: c.count > 1 ? c[1] : 0, blue: c.count > 2 ? c[2] : 0, alpha: 1)
            }
        }
        if let bg = l.backgroundColor, !bg.isEmpty { ctx.setFillColor(cg(bg)); ctx.fill(bbox) }
        if let bc = l.borderColor, bw > 0 { ctx.setStrokeColor(cg(bc)); ctx.setLineWidth(bw); ctx.stroke(bbox.insetBy(dx: bw / 2, dy: bw / 2)) }
        let pad = bw + 2
        let inner = bbox.insetBy(dx: pad, dy: pad)
        var size = field.textStyle.size
        if size <= 0 { size = field.flags.contains(.multiline) || selected != nil ? 12 : min(12, inner.height * 0.75) }
        let font = CTFontCreateUIFontForLanguage(.system, CGFloat(size), nil) ?? CTFontCreateWithName("Helvetica" as CFString, CGFloat(size), nil)
        var alignment: CTTextAlignment = align == .center ? .center : align == .right ? .right : .natural
        var direction: CTWritingDirection = .natural
        let para = withUnsafePointer(to: &alignment) { ap in
            withUnsafePointer(to: &direction) { dp in
                CTParagraphStyleCreate([CTParagraphStyleSetting(spec: .alignment, valueSize: MemoryLayout<CTTextAlignment>.size, value: ap),
                                        CTParagraphStyleSetting(spec: .baseWritingDirection, valueSize: MemoryLayout<CTWritingDirection>.size, value: dp)], 2)
            }
        }
        let attrs: [NSAttributedString.Key: Any] = [kCTFontAttributeName as NSAttributedString.Key: font,
                                                    kCTForegroundColorAttributeName as NSAttributedString.Key: cg(field.textStyle.color),
                                                    kCTParagraphStyleAttributeName as NSAttributedString.Key: para]
        let str = NSAttributedString(string: text, attributes: attrs)
        let setter = CTFramesetterCreateWithAttributedString(str)
        let fit = CTFramesetterSuggestFrameSizeWithConstraints(setter, CFRange(), nil, CGSize(width: inner.width, height: .greatestFiniteMagnitude), nil)
        var box = inner
        if !field.flags.contains(.multiline) && selected == nil { box.origin.y = inner.midY - fit.height / 2; box.size.height = fit.height + 1 }
        else { box.origin.y = inner.maxY - min(inner.height, fit.height + 1); box.size.height = min(inner.height, fit.height + 1) }
        ctx.saveGState(); ctx.clip(to: inner.insetBy(dx: -1, dy: -1))
        let frameObj = CTFramesetterCreateFrame(setter, CFRange(), CGPath(rect: box, transform: nil), nil)
        CTFrameDraw(frameObj, ctx)
        ctx.restoreGState()
        ctx.endPDFPage(); ctx.closePDF()
        var m = CGAffineTransform.identity
        if let a = matrix(w, s) { m = CGAffineTransform(a: a[0], b: a[1], c: a[2], d: a[3], tx: a[4], ty: a[5]) }
        return .drawn(AppearanceBuilder.Result(pdf: data as Data, bbox: bbox, matrix: m))
    }
}
