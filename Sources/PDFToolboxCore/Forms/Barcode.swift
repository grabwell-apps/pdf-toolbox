import Foundation
import CoreImage
import CoreGraphics

/// Barcode fields (T-A5.33, T-A5.76, T-A5.77): a 2D code drawn from the values of other fields.
public enum BarcodeSymbology: String, CaseIterable, Sendable, Codable {
    case qr = "QRCode", pdf417 = "PDF417", dataMatrix = "DataMatrix"
    public var label: String {
        switch self { case .qr: return L("QR Code"); case .pdf417: return L("PDF417"); case .dataMatrix: return L("Data Matrix") }
    }
}

/// How the barcode is drawn and what it holds. Stored on the field in its /PMD dictionary.
public struct BarcodeSettings: Equatable, Sendable, Codable {
    public var symbology: BarcodeSymbology = .qr
    /// Module width (X dimension) in points; nil = as large as fits the field.
    public var moduleSize: Double? = nil
    /// Row height over module width, for PDF417 (1–5 in practice).
    public var yxRatio: Double = 3
    /// PDF417: 0–8; QR: 0 L, 1 M, 2 Q, 3 H. Data Matrix's error correction is fixed (ECC 200).
    public var errorCorrection: Int = 2
    /// Deflate the data before encoding (smaller codes; needs a decoder that inflates).
    public var compress = false
    public init(symbology: BarcodeSymbology = .qr) {
        self.symbology = symbology
        errorCorrection = symbology == .qr ? 1 : 2
    }

    /// The decode-condition presets (T-A5.76): typical module size and correction for each kind of reader.
    public struct Preset: Sendable, Equatable {
        public var name: String
        public var moduleSize: Double
        public var yxRatio: Double
        public var errorCorrection: Int
    }
    public static func presets(for s: BarcodeSymbology) -> [Preset] {
        // Sizes in points: handheld scanners need larger modules than document scanners; fax needs the most.
        switch s {
        case .pdf417: return [Preset(name: L("Handheld barcode scanner"), moduleSize: 1.0, yxRatio: 3, errorCorrection: 3),
                              Preset(name: L("Fax server"), moduleSize: 1.44, yxRatio: 3, errorCorrection: 5),
                              Preset(name: L("Document scanner"), moduleSize: 0.72, yxRatio: 3, errorCorrection: 4),
                              Preset(name: L("Document scanner and handheld scanner"), moduleSize: 1.0, yxRatio: 3, errorCorrection: 4)]
        case .qr: return [Preset(name: L("Handheld barcode scanner"), moduleSize: 1.44, yxRatio: 1, errorCorrection: 1),
                          Preset(name: L("Fax server"), moduleSize: 2.16, yxRatio: 1, errorCorrection: 3),
                          Preset(name: L("Document scanner"), moduleSize: 1.0, yxRatio: 1, errorCorrection: 2),
                          Preset(name: L("Phone camera"), moduleSize: 2.0, yxRatio: 1, errorCorrection: 1)]
        case .dataMatrix: return [Preset(name: L("Handheld barcode scanner"), moduleSize: 1.44, yxRatio: 1, errorCorrection: 0),
                                  Preset(name: L("Fax server"), moduleSize: 2.16, yxRatio: 1, errorCorrection: 0),
                                  Preset(name: L("Document scanner"), moduleSize: 1.0, yxRatio: 1, errorCorrection: 0)]
        }
    }

    /// Reads /PMD (our names; values we don't know are left at their defaults).
    init(pmd: PDFDict, file f: PDFFile) {
        let sym = BarcodeSymbology(rawValue: f.resolve(pmd["Symbology"]).nameValue ?? "") ?? .qr
        self.init(symbology: sym)
        if let x = f.resolve(pmd["XSymWidth"]).numberValue, x > 0 { moduleSize = x }
        if let r = f.resolve(pmd["YXRatio"]).numberValue, r > 0 { yxRatio = r }
        if let e = f.resolve(pmd["ECC"]).intValue { errorCorrection = e }
        compress = f.resolve(pmd["Compress"]).boolValue ?? false
    }

    var pmd: PDFDict {
        var d = PDFDict()
        d["Symbology"] = .name(symbology.rawValue)
        if let m = moduleSize { d["XSymWidth"] = .real(m) }
        if symbology == .pdf417 { d["YXRatio"] = .real(yxRatio) }
        d["ECC"] = .int(errorCorrection)
        if compress { d["Compress"] = .bool(true) }
        return d
    }
}

/// A grid of dark (true) and light modules; `rowHeight` is the row height in module widths (PDF417 rows are tall).
public struct BarcodeMatrix: Equatable, Sendable {
    public var width: Int
    public var height: Int
    public var bits: [Bool]
    public var rowHeight: Double = 1
    public subscript(x: Int, y: Int) -> Bool { bits[y * width + x] }

    /// A black-on-white picture with a quiet zone, `scale` pixels per module (for tests and previews).
    public func image(scale: Int = 4, quiet: Int = 4) -> CGImage? {
        let rh = max(1, Int((Double(scale) * rowHeight).rounded()))
        let w = (width + 2 * quiet) * scale, h = height * rh + 2 * quiet * scale
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceGray(),
                                  bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return nil }
        ctx.setFillColor(gray: 1, alpha: 1); ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        ctx.setFillColor(gray: 0, alpha: 1)
        for y in 0..<height { for x in 0..<width where self[x, y] {
            ctx.fill(CGRect(x: (x + quiet) * scale, y: h - quiet * scale - (y + 1) * rh, width: scale, height: rh))
        } }
        return ctx.makeImage()
    }
}

public enum BarcodeEncoder {
    public enum Failure: Error, Equatable { case tooMuchData, encoderMissing }

    /// Encodes the text (deflated first when `compress` is on). QR codes carry UTF-8. Data Matrix and PDF417 readers
    /// assume Latin-1, so text that fits Latin-1 is sent that way; other text goes as UTF-8, marked with the UTF-8
    /// ECI in Data Matrix.
    public static func matrix(_ text: String, _ s: BarcodeSettings) -> Result<BarcodeMatrix, Failure> {
        let latin = s.symbology == .qr ? nil : text.data(using: .isoLatin1)
        var data = latin ?? Data(text.utf8)
        if s.compress { data = PDFFilters.deflate(data) }
        switch s.symbology {
        case .dataMatrix:
            guard let m = DataMatrixEncoder.encode([UInt8](data), utf8: latin == nil && !s.compress) else { return .failure(.tooMuchData) }
            return .success(m)
        case .qr:
            guard let f = CIFilter(name: "CIQRCodeGenerator") else { return .failure(.encoderMissing) }
            f.setValue(data, forKey: "inputMessage")
            f.setValue(["L", "M", "Q", "H"][min(max(s.errorCorrection, 0), 3)], forKey: "inputCorrectionLevel")
            guard let img = f.outputImage, var m = sample(img) else { return .failure(.tooMuchData) }
            m.rowHeight = 1
            return .success(m)
        case .pdf417:
            guard let f = CIFilter(name: "CIPDF417BarcodeGenerator") else { return .failure(.encoderMissing) }
            f.setValue(data, forKey: "inputMessage")
            f.setValue(NSNumber(value: min(max(s.errorCorrection, 0), 8)), forKey: "inputCorrectionLevel")
            guard let img = f.outputImage, var m = sample(img) else { return .failure(.tooMuchData) }
            m = collapseRows(m)
            m.rowHeight = s.yxRatio
            return .success(m)
        }
    }

    /// Reads a CoreImage generator's output (one pixel per module) into a matrix, without its white margin.
    static func sample(_ img: CIImage) -> BarcodeMatrix? {
        let ext = img.extent.integral
        let w = Int(ext.width), h = Int(ext.height)
        guard w > 0, h > 0, w * h < 4_000_000 else { return nil }
        var px = [UInt8](repeating: 255, count: w * h)
        let ctx = CIContext(options: [.useSoftwareRenderer: true])
        px.withUnsafeMutableBytes { buf in
            ctx.render(img, toBitmap: buf.baseAddress!, rowBytes: w, bounds: ext, format: .L8, colorSpace: nil)
        }
        var minX = w, maxX = -1, minY = h, maxY = -1
        for y in 0..<h { for x in 0..<w where px[y * w + x] < 128 { minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y) } }
        guard maxX >= minX else { return nil }
        let mw = maxX - minX + 1, mh = maxY - minY + 1
        var bits = [Bool](repeating: false, count: mw * mh)
        for y in 0..<mh { for x in 0..<mw { bits[y * mw + x] = px[(y + minY) * w + x + minX] < 128 } }
        return BarcodeMatrix(width: mw, height: mh, bits: bits)
    }

    /// PDF417 generators draw each row several pixels tall; keep one copy of each run of identical rows.
    static func collapseRows(_ m: BarcodeMatrix) -> BarcodeMatrix {
        var rows: [[Bool]] = []
        for y in 0..<m.height {
            let r = Array(m.bits[(y * m.width)..<((y + 1) * m.width)])
            if rows.last != r { rows.append(r) }
        }
        return BarcodeMatrix(width: m.width, height: rows.count, bits: rows.flatMap { $0 })
    }

    /// The value a barcode field holds: the chosen fields as tab-delimited text (optionally names on the first
    /// line) or as XML.
    public static func value(fields: [String], xml: Bool, names: Bool, value: (String) -> String) -> String {
        if xml {
            func esc(_ s: String) -> String {
                s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
                    .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
            }
            return "<fields>" + fields.map { "<field name=\"\(esc($0))\">\(esc(value($0)))</field>" }.joined() + "</fields>"
        }
        let clean = { (s: String) in s.replacingOccurrences(of: "\t", with: " ").replacingOccurrences(of: "\n", with: " ") }
        let row = fields.map { clean(value($0)) }.joined(separator: "\t")
        return names ? fields.joined(separator: "\t") + "\n" + row : row
    }

    /// The calculate script stored for a barcode field: plain JavaScript that gives the same value in other
    /// readers, with a marker comment so we recognise it and compute natively.
    public static func script(fields: [String], xml: Bool, names: Bool) -> String {
        let list = JSFormHost.quote(fields.joined(separator: "\u{1}")).replacingOccurrences(of: "\\u0001", with: "\",\"")
        if xml {
            return "/* barcode xml */ var f = [\(list)]; var s = \"<fields>\"; for (var i = 0; i < f.length; i++) { var g = this.getField(f[i]); "
                + "var v = g ? g.valueAsString : \"\"; s += \"<field name=\\\"\" + f[i].replace(/&/g, \"&amp;\").replace(/</g, \"&lt;\").replace(/>/g, \"&gt;\").replace(/\"/g, \"&quot;\") + \"\\\">\" "
                + "+ v.replace(/&/g, \"&amp;\").replace(/</g, \"&lt;\").replace(/>/g, \"&gt;\").replace(/\"/g, \"&quot;\") + \"</field>\"; } event.value = s + \"</fields>\";"
        }
        return "/* barcode tab\(names ? " names" : "") */ var f = [\(list)]; var v = []; for (var i = 0; i < f.length; i++) { var g = this.getField(f[i]); "
            + "v.push(g ? g.valueAsString.replace(/[\\t\\n]/g, \" \") : \"\"); } event.value = \(names ? "f.join(\"\\t\") + \"\\n\" + " : "")v.join(\"\\t\");"
    }

    /// Recognises a script made by `script(...)`.
    static func parseScript(_ js: String) -> (fields: [String], xml: Bool, names: Bool)? {
        let s = js.trimmingCharacters(in: .whitespaces)
        guard s.hasPrefix("/* barcode "), let end = s.range(of: "*/"),
              let open = s.range(of: "var f = ["), let close = s.range(of: "];", range: open.upperBound..<s.endIndex) else { return nil }
        let head = s[s.index(s.startIndex, offsetBy: 11)..<end.lowerBound]
        let list = "[" + s[open.upperBound..<close.lowerBound] + "]"
        guard let arr = try? JSONSerialization.jsonObject(with: Data(list.utf8)) as? [String] else { return nil }
        return (arr, head.hasPrefix("xml"), head.contains("names"))
    }
}

/// Data Matrix ECC 200 (square symbols 10×10 to 144×144), written from the public ISO/IEC 16022 description:
/// ASCII encodation (digit pairs packed, bytes above 127 with the upper-shift codeword), Reed–Solomon error
/// correction over GF(256), and the standard module placement.
enum DataMatrixEncoder {
    /// size, data codewords, error-correction codewords, interleaved blocks, data regions per side.
    static let sizes: [(size: Int, data: Int, ecc: Int, blocks: Int, regions: Int)] = [
        (10, 3, 5, 1, 1), (12, 5, 7, 1, 1), (14, 8, 10, 1, 1), (16, 12, 12, 1, 1), (18, 18, 14, 1, 1), (20, 22, 18, 1, 1),
        (22, 30, 20, 1, 1), (24, 36, 24, 1, 1), (26, 44, 28, 1, 1), (32, 62, 36, 1, 2), (36, 86, 42, 1, 2), (40, 114, 48, 1, 2),
        (44, 144, 56, 1, 2), (48, 174, 68, 1, 2), (52, 204, 84, 2, 2), (64, 280, 112, 2, 4), (72, 368, 144, 4, 4),
        (80, 456, 192, 4, 4), (88, 576, 224, 4, 4), (96, 696, 272, 4, 4), (104, 816, 336, 6, 4), (120, 1050, 408, 6, 6),
        (132, 1304, 496, 8, 6), (144, 1558, 620, 10, 6)]

    static func codewords(_ bytes: [UInt8]) -> [Int] {
        var out: [Int] = [], i = 0
        while i < bytes.count {
            let c = bytes[i]
            if i + 1 < bytes.count, (48...57).contains(c), (48...57).contains(bytes[i + 1]) {
                out.append(130 + Int(c - 48) * 10 + Int(bytes[i + 1] - 48)); i += 2
            } else if c < 128 { out.append(Int(c) + 1); i += 1 }
            else { out.append(235); out.append(Int(c) - 127); i += 1 }
        }
        return out
    }

    static func encode(_ bytes: [UInt8], utf8: Bool = false) -> BarcodeMatrix? {
        // ECI 26 (UTF-8) is the ECI codeword 241 followed by 26 + 1.
        var cw = (utf8 ? [241, 27] : []) + codewords(bytes)
        guard let spec = sizes.first(where: { $0.data >= cw.count }) else { return nil }
        // Padding: 129 first, then the position-dependent pseudo-random pad.
        if cw.count < spec.data { cw.append(129) }
        while cw.count < spec.data {
            let pos = cw.count + 1
            var p = ((149 * pos) % 253) + 1 + 129
            if p > 254 { p -= 254 }
            cw.append(p)
        }
        // Error correction, block by block (codeword i belongs to block i mod blocks).
        let eccPerBlock = spec.ecc / spec.blocks
        var all = cw + [Int](repeating: 0, count: spec.ecc)
        for b in 0..<spec.blocks {
            let blockData = stride(from: b, to: spec.data, by: spec.blocks).map { cw[$0] }
            let ecc = ReedSolomon.ecc(blockData, count: eccPerBlock)
            for (k, e) in ecc.enumerated() { all[spec.data + b + k * spec.blocks] = e }
        }
        // Module placement in the mapping matrix, then the data regions with their finder patterns.
        let regionSize = (spec.size - 2 * spec.regions) / spec.regions
        let n = regionSize * spec.regions
        let mapping = place(all, rows: n, cols: n)
        var bits = [Bool](repeating: false, count: spec.size * spec.size)
        func set(_ x: Int, _ y: Int, _ v: Bool) { bits[y * spec.size + x] = v }
        let block = regionSize + 2
        for ry in 0..<spec.regions { for rx in 0..<spec.regions {
            let ox = rx * block, oy = ry * block
            for k in 0..<block {
                set(ox, oy + k, true)                       // left: solid
                set(ox + k, oy + block - 1, true)           // bottom: solid
                set(ox + k, oy, k % 2 == 0)                 // top: alternating
                set(ox + block - 1, oy + k, k % 2 == 1)     // right: alternating
            }
            for y in 0..<regionSize { for x in 0..<regionSize {
                set(ox + 1 + x, oy + 1 + y, mapping[(ry * regionSize + y) * n + rx * regionSize + x])
            } }
        } }
        return BarcodeMatrix(width: spec.size, height: spec.size, bits: bits)
    }

    /// The standard diagonal ("Utah") placement of codeword bits into the mapping matrix.
    static func place(_ cw: [Int], rows nrow: Int, cols ncol: Int) -> [Bool] {
        var array = [Int8](repeating: -1, count: nrow * ncol)
        func module(_ r0: Int, _ c0: Int, _ chr: Int, _ bit: Int) {
            var row = r0, col = c0
            if row < 0 { row += nrow; col += 4 - ((nrow + 4) % 8) }
            if col < 0 { col += ncol; row += 4 - ((ncol + 4) % 8) }
            let v = chr - 1 < cw.count ? (cw[chr - 1] >> (8 - bit)) & 1 : 0
            array[row * ncol + col] = Int8(v)
        }
        func utah(_ row: Int, _ col: Int, _ chr: Int) {
            module(row - 2, col - 2, chr, 1); module(row - 2, col - 1, chr, 2); module(row - 1, col - 2, chr, 3)
            module(row - 1, col - 1, chr, 4); module(row - 1, col, chr, 5); module(row, col - 2, chr, 6)
            module(row, col - 1, chr, 7); module(row, col, chr, 8)
        }
        func corner(_ cells: [(Int, Int)], _ chr: Int) { for (i, c) in cells.enumerated() { module(c.0, c.1, chr, i + 1) } }
        var chr = 1, row = 4, col = 0
        repeat {
            if row == nrow && col == 0 {
                corner([(nrow - 1, 0), (nrow - 1, 1), (nrow - 1, 2), (0, ncol - 2), (0, ncol - 1), (1, ncol - 1), (2, ncol - 1), (3, ncol - 1)], chr); chr += 1
            }
            if row == nrow - 2 && col == 0 && ncol % 4 != 0 {
                corner([(nrow - 3, 0), (nrow - 2, 0), (nrow - 1, 0), (0, ncol - 4), (0, ncol - 3), (0, ncol - 2), (0, ncol - 1), (1, ncol - 1)], chr); chr += 1
            }
            if row == nrow - 2 && col == 0 && ncol % 8 == 4 {
                corner([(nrow - 3, 0), (nrow - 2, 0), (nrow - 1, 0), (0, ncol - 2), (0, ncol - 1), (1, ncol - 1), (2, ncol - 1), (3, ncol - 1)], chr); chr += 1
            }
            if row == nrow + 4 && col == 2 && ncol % 8 == 0 {
                corner([(nrow - 1, 0), (nrow - 1, ncol - 1), (0, ncol - 3), (0, ncol - 2), (0, ncol - 1), (1, ncol - 3), (1, ncol - 2), (1, ncol - 1)], chr); chr += 1
            }
            repeat {
                if row < nrow && col >= 0 && array[row * ncol + col] < 0 { utah(row, col, chr); chr += 1 }
                row -= 2; col += 2
            } while row >= 0 && col < ncol
            row += 1; col += 3
            repeat {
                if row >= 0 && col < ncol && array[row * ncol + col] < 0 { utah(row, col, chr); chr += 1 }
                row += 2; col -= 2
            } while row < nrow && col >= 0
            row += 3; col += 1
        } while row < nrow || col < ncol
        if array[nrow * ncol - 1] < 0 {
            array[nrow * ncol - 1] = 1; array[(nrow - 2) * ncol + ncol - 2] = 1
            array[(nrow - 1) * ncol + ncol - 2] = 0; array[(nrow - 2) * ncol + ncol - 1] = 0
        }
        return array.map { $0 == 1 }
    }
}

/// Reed–Solomon over GF(256) with the Data Matrix field polynomial x⁸+x⁵+x³+x²+1 (0x12D).
enum ReedSolomon {
    static let (exp, log): ([Int], [Int]) = {
        var e = [Int](repeating: 0, count: 512), l = [Int](repeating: 0, count: 256)
        var x = 1
        for i in 0..<255 { e[i] = x; l[x] = i; x <<= 1; if x & 0x100 != 0 { x ^= 0x12D } }
        for i in 255..<512 { e[i] = e[i - 255] }
        return (e, l)
    }()
    static func mul(_ a: Int, _ b: Int) -> Int { a == 0 || b == 0 ? 0 : exp[log[a] + log[b]] }

    /// The generator polynomial ∏(x − αⁱ), i = 1…n, highest power first.
    static func generator(_ n: Int) -> [Int] {
        var g = [1]
        for i in 1...n {
            var next = [Int](repeating: 0, count: g.count + 1)
            for (j, c) in g.enumerated() { next[j] ^= c; next[j + 1] ^= mul(c, exp[i]) }
            g = next
        }
        return g
    }

    static func ecc(_ data: [Int], count n: Int) -> [Int] {
        let g = generator(n)
        var r = [Int](repeating: 0, count: n)
        for d in data {
            let k = d ^ r[0]
            r.removeFirst(); r.append(0)
            for j in 0..<n { r[j] ^= mul(k, g[j + 1]) }
        }
        return r
    }
}
