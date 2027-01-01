import CoreGraphics
import Foundation
import Vision

/// Looking at what pages show: rendering, blank-page detection, duplicates, the area content covers, codes on
/// separator sheets. Protected files are rendered only once opened with a correct password.
public enum PageRender {
    /// A greyscale picture of a page (its crop box, turned as it is shown), `scale` pixels per point.
    public static func gray(_ doc: CGPDFDocument, page i: Int, scale: Double) -> (pixels: [UInt8], width: Int, height: Int)? {
        guard let page = doc.page(at: i + 1) else { return nil }
        let box = page.getBoxRect(.cropBox)
        let turned = page.rotationAngle % 180 != 0
        let w = max(1, Int((turned ? box.height : box.width) * scale)), h = max(1, Int((turned ? box.width : box.height) * scale))
        var px = [UInt8](repeating: 255, count: w * h)
        let ok = px.withUnsafeMutableBytes { buf -> Bool in
            guard let ctx = CGContext(data: buf.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                                      space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
            ctx.setFillColor(gray: 1, alpha: 1)
            ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
            // The page's own transform never enlarges, so it is taken at 1:1 and scaled here.
            let sw = turned ? box.height : box.width, sh = turned ? box.width : box.height
            ctx.scaleBy(x: CGFloat(w) / sw, y: CGFloat(h) / sh)
            ctx.concatenate(page.getDrawingTransform(.cropBox, rect: CGRect(x: 0, y: 0, width: sw, height: sh), rotate: 0, preserveAspectRatio: true))
            ctx.drawPDFPage(page)
            return true
        }
        return ok ? (px, w, h) : nil
    }

    public static func document(_ data: Data, password: String? = nil) -> CGPDFDocument? {
        guard let provider = CGDataProvider(data: data as CFData), let doc = CGPDFDocument(provider) else { return nil }
        if doc.isEncrypted, !doc.isUnlocked {
            if !doc.unlockWithPassword("") { guard let pw = password, doc.unlockWithPassword(pw) else { return nil } }
        }
        return doc
    }

    /// Share of pixels that aren't (nearly) white, 0–1.
    public static func inkCoverage(_ g: (pixels: [UInt8], width: Int, height: Int), threshold: UInt8 = 230) -> Double {
        guard !g.pixels.isEmpty else { return 0 }
        var n = 0
        for p in g.pixels where p < threshold { n += 1 }
        return Double(n) / Double(g.pixels.count)
    }

    /// Pages that look blank: ink covers at most `tolerance` (0–1, e.g. 0.002 lets scanner specks through)
    /// (T-A2.58).
    public static func blankPages(_ doc: CGPDFDocument, tolerance: Double = 0.002) -> [Int] {
        (0..<doc.numberOfPages).filter { i in
            guard let g = gray(doc, page: i, scale: 0.5) else { return false }
            return inkCoverage(g) <= tolerance
        }
    }

    /// A small fingerprint of what a page shows (16×16 grey levels), for finding duplicate pages (T-A2.62).
    public static func fingerprint(_ doc: CGPDFDocument, page i: Int) -> [UInt8] {
        guard let g = gray(doc, page: i, scale: 0.25) else { return [] }
        var out = [UInt8](repeating: 255, count: 256)
        for by in 0..<16 {
            for bx in 0..<16 {
                let x0 = bx * g.width / 16, x1 = max(x0 + 1, (bx + 1) * g.width / 16)
                let y0 = by * g.height / 16, y1 = max(y0 + 1, (by + 1) * g.height / 16)
                var sum = 0, n = 0
                for y in y0..<min(y1, g.height) { for x in x0..<min(x1, g.width) { sum += Int(g.pixels[y * g.width + x]); n += 1 } }
                out[by * 16 + bx] = UInt8(n > 0 ? sum / n : 255)
            }
        }
        return out
    }

    /// Groups of pages that look the same (mean difference of fingerprints at most `tolerance` grey levels).
    /// Each group lists the first page and then its copies.
    public static func duplicateGroups(_ prints: [[UInt8]], tolerance: Double = 2) -> [[Int]] {
        var groups: [[Int]] = []
        var taken = Set<Int>()
        for i in prints.indices where !taken.contains(i) && !prints[i].isEmpty {
            var g = [i]
            for j in (i + 1)..<prints.count where !taken.contains(j) && prints[j].count == prints[i].count {
                let d = zip(prints[i], prints[j]).reduce(0) { $0 + abs(Int($1.0) - Int($1.1)) }
                if Double(d) / Double(prints[i].count) <= tolerance { g.append(j); taken.insert(j) }
            }
            if g.count > 1 { groups.append(g) }
        }
        return groups
    }

    /// The area content covers on a page, in displayed coordinates (points from the bottom-left of the page as
    /// shown), nil for a blank page (T-A2.39 crop to content).
    public static func contentBounds(_ doc: CGPDFDocument, page i: Int, threshold: UInt8 = 240) -> PDFRect? {
        let scale = 1.0
        guard let g = gray(doc, page: i, scale: scale) else { return nil }
        var minX = g.width, minY = g.height, maxX = -1, maxY = -1
        for y in 0..<g.height {
            for x in 0..<g.width where g.pixels[y * g.width + x] < threshold {
                if x < minX { minX = x }; if x > maxX { maxX = x }
                if y < minY { minY = y }; if y > maxY { maxY = y }
            }
        }
        guard maxX >= 0 else { return nil }
        // Bitmap rows run from the top in memory for a CGContext with no flip: row 0 is the top of the page.
        let top = Double(minY) / scale, bottom = Double(maxY + 1) / scale
        let h = Double(g.height) / scale
        return PDFRect(Double(minX) / scale, h - bottom, Double(maxX + 1 - minX) / scale, bottom - top)
    }

    /// Text in QR codes and barcodes on a page (separator sheets, T-A2.30).
    public static func barcodes(_ doc: CGPDFDocument, page i: Int) -> [String] {
        guard let g = gray(doc, page: i, scale: 2) else { return [] }
        let provider = CGDataProvider(data: Data(g.pixels) as CFData)!
        guard let img = CGImage(width: g.width, height: g.height, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: g.width,
                                space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGBitmapInfo(rawValue: 0), provider: provider,
                                decode: nil, shouldInterpolate: false, intent: .defaultIntent) else { return [] }
        let req = VNDetectBarcodesRequest()
        try? VNImageRequestHandler(cgImage: img).perform([req])
        return (req.results ?? []).compactMap(\.payloadStringValue)
    }

    /// Text on a page as PDFKit reads it (for splitting where a value on the page changes).
    public static func pageTexts(_ data: Data, password: String? = nil) -> [String] {
        PDFTextReader.pages(data, password: password)
    }
}

import PDFKit

public enum PDFTextReader {
    public static func pages(_ data: Data, password: String? = nil) -> [String] {
        guard let doc = PDFDocument(data: data) else { return [] }
        if doc.isLocked, !(password.map { doc.unlock(withPassword: $0) } ?? false) { return [] }
        return (0..<doc.pageCount).map { doc.page(at: $0)?.string ?? "" }
    }
}
