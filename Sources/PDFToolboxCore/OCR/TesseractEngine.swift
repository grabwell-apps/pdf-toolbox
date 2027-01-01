import Foundation
import CoreGraphics

#if canImport(CTesseract)
import CTesseract

public enum TesseractBuild { public static let available = true }

/// Tesseract, built into the app as a static library (scripts/build-tesseract.sh), for the languages Vision lacks.
public struct TesseractOCREngine: OCREngine {
    public var name: String { "Tesseract" }
    public var store: TessdataStore
    /// Pixels per inch of the pictures it gets (helps Tesseract judge text size).
    public var ppi = 300
    public init(store: TessdataStore, ppi: Int = 300) { self.store = store; self.ppi = ppi }

    public enum Failure: Error, Equatable { case cannotStart(String), noPixels }

    public func recognize(_ image: CGImage, languages: [String]) throws -> [OCRLine] {
        let langs = languages.isEmpty ? ["eng"] : languages
        guard let api = TessBaseAPICreate() else { throw Failure.cannotStart("") }
        defer { TessBaseAPIEnd(api); TessBaseAPIDelete(api) }
        let code = langs.joined(separator: "+")
        guard TessBaseAPIInit2(api, store.directory.path, code, OEM_LSTM_ONLY) == 0 else { throw Failure.cannotStart(code) }
        _ = TessBaseAPISetVariable(api, "debug_file", "/dev/null")
        let w = image.width, h = image.height
        var px = [UInt8](repeating: 255, count: w * h)
        let drawn = px.withUnsafeMutableBytes { buf -> Bool in
            guard let ctx = CGContext(data: buf.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                                      space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard drawn else { throw Failure.noPixels }
        px.withUnsafeBytes { buf in
            TessBaseAPISetImage(api, buf.bindMemory(to: UInt8.self).baseAddress, Int32(w), Int32(h), 1, Int32(w))
        }
        TessBaseAPISetSourceResolution(api, Int32(ppi))
        guard TessBaseAPIRecognize(api, nil) == 0, let ri = TessBaseAPIGetIterator(api) else { return [] }
        defer { TessResultIteratorDelete(ri) }
        let pi = TessResultIteratorGetPageIterator(ri)
        var lines: [OCRLine] = []
        var current: [OCRWord] = []
        repeat {
            if TessPageIteratorIsAtBeginningOf(pi, RIL_TEXTLINE) != 0, !current.isEmpty { lines.append(OCRLine(words: current)); current = [] }
            guard let t = TessResultIteratorGetUTF8Text(ri, RIL_WORD) else { continue }
            let text = String(cString: t)
            TessDeleteText(t)
            var l: Int32 = 0, top: Int32 = 0, r: Int32 = 0, b: Int32 = 0
            guard !text.trimmingCharacters(in: .whitespaces).isEmpty, TessPageIteratorBoundingBox(pi, RIL_WORD, &l, &top, &r, &b) != 0 else { continue }
            let conf = TessResultIteratorConfidence(ri, RIL_WORD) / 100
            let x0 = CGFloat(l) / CGFloat(w), x1 = CGFloat(r) / CGFloat(w)
            let y0 = 1 - CGFloat(b) / CGFloat(h), y1 = 1 - CGFloat(top) / CGFloat(h)
            current.append(OCRWord(text: text, quad: [CGPoint(x: x0, y: y0), CGPoint(x: x1, y: y0), CGPoint(x: x1, y: y1), CGPoint(x: x0, y: y1)], confidence: conf))
        } while TessResultIteratorNext(ri, RIL_WORD) != 0
        if !current.isEmpty { lines.append(OCRLine(words: current)) }
        // Words in page order, left to right; how readers rebuild right-to-left order is checked by the Urdu/Persian test set.
        return lines.map { line in
            var l = line
            l.words.sort { $0.quad[0].x < $1.quad[0].x }
            return l
        }
    }

    public static var version: String { String(cString: TessVersion()) }
}
#else
public enum TesseractBuild { public static let available = false }
#endif
