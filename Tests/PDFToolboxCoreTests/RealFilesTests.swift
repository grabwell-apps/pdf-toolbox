import XCTest
import PDFKit
@testable import PDFToolboxCore

/// Opt-in: reads every PDF listed in the file named by GPDF_REAL_FILES (one path a line), rewrites all pages with
/// the composer and compares page count, first-page text and outline size with PDFKit. Skipped otherwise.
final class RealFilesTests: XCTestCase {
    func testRealFiles() throws {
        guard let listPath = ProcessInfo.processInfo.environment["GPDF_REAL_FILES"] else { throw XCTSkip("set GPDF_REAL_FILES") }
        let list = try String(contentsOfFile: listPath, encoding: .utf8).split(separator: "\n").map(String.init)
        var ok = 0, skipped = 0, problems: [String] = []
        for path in list {
            autoreleasepool {
                guard let data = FileManager.default.contents(atPath: path), let kit = PDFDocument(data: data), !kit.isLocked else { skipped += 1; return }
                do {
                    let f = try PDFFile(data: data)
                    if f.needsPassword { skipped += 1; return }
                    guard f.pageCount == kit.pageCount else { problems.append("pages \(f.pageCount) vs \(kit.pageCount): \(path)"); return }
                    let c = PDFComposer(); c.primary = f; c.attachmentSources = [f]; c.keepStructure = true
                    c.pages = (0..<f.pageCount).map { PDFComposer.Page(file: f, index: $0) }
                    c.outline = f.outline
                    c.labels = f.pageLabelRanges
                    let out = try c.write()
                    guard let k2 = PDFDocument(data: out), k2.pageCount == kit.pageCount else { problems.append("rewrite unreadable: \(path)"); return }
                    if (kit.page(at: 0)?.string ?? "") != (k2.page(at: 0)?.string ?? "") { problems.append("text differs: \(path)"); return }
                    let o1 = kit.outlineRoot?.numberOfChildren ?? 0, o2 = k2.outlineRoot?.numberOfChildren ?? 0
                    if o1 != o2 { problems.append("outline \(o1) vs \(o2): \(path)"); return }
                    // Through the page engine: pages reversed, then 2-up; both must open with the right page count.
                    let n = f.pageCount
                    let rev = try PageTools.rewrite(f, name: path, pages: (0..<n).reversed().map { OutPage(f, $0) }, producer: "test")
                    guard let k3 = PDFDocument(data: rev), k3.pageCount == n else { problems.append("reverse unreadable: \(path)"); return }
                    if n <= 40 {
                        let job = PageJob(producer: "test")
                        let sheets = try job.nUp((0..<n).map { OutPage(f, $0) }, sheet: PaperSize.a4.landscape, rows: 1, cols: 2)
                        let up = try job.write(sheets)
                        guard let k4 = PDFDocument(data: up), k4.pageCount == (n + 1) / 2 else { problems.append("2-up unreadable: \(path)"); return }
                        k4.page(at: 0)?.thumbnail(of: CGSize(width: 64, height: 64), for: .cropBox)
                    }
                    // M3: a metadata edit is appended (original bytes kept) and reads back in both readers; the
                    // analysis runs; protection opens in PDFKit with the password.
                    var m = DocumentMetadata.read(f); m.title = "Réal test"
                    var ch = DocumentChanges(); ch.metadata = m
                    if f.security == nil || f.security!.canModify {
                        let upd = try DocumentEditor.apply(ch, to: f, name: path, producer: "test")
                        if !f.wasRepaired, upd.prefix(data.count) != data { problems.append("update changed bytes: \(path)"); return }
                        guard let k5 = PDFDocument(data: upd), k5.pageCount == n else { problems.append("update unreadable: \(path)"); return }
                        if (k5.documentAttributes?[PDFDocumentAttribute.titleAttribute] as? String) != "Réal test" { problems.append("title not seen by PDFKit: \(path)"); return }
                        if DocumentMetadata.read(try PDFFile(data: upd)).title != "Réal test" { problems.append("title not read back: \(path)"); return }
                    }
                    _ = DocumentAnalysis.analyse(f).reportText()
                    if n <= 40, f.security == nil {
                        let enc = try Protection.protect(f, name: path, settings: Protection.Settings(), userPassword: "pw", ownerPassword: "own", producer: "test")
                        guard let k6 = PDFDocument(data: enc), k6.isLocked, k6.unlock(withPassword: "pw"), k6.pageCount == n else { problems.append("protect unreadable: \(path)"); return }
                    }
                    // M4: the comments already there read and draw; a new note and rectangle are appended
                    // (original bytes kept) and both readers see them; XFDF round-trips; flattening opens in PDFKit.
                    let existing = AnnotationReader.read(f).filter(\.isComment)
                    for a in existing.prefix(30) where a.kind != nil { _ = try? AppearanceBuilder.build(a) }
                    if f.security == nil || f.security!.canAnnotate {
                        let note = Annotation(kind: .note, page: 0, rect: CGRect(x: 20, y: 20, width: 20, height: 20))
                        var box = Annotation(kind: .square, page: min(1, n - 1), rect: CGRect(x: 40, y: 40, width: 80, height: 50)); box.color = .red
                        let withC = try AnnotationWriter.apply(.init(upserts: [note, box]), to: f, name: path, producer: "test")
                        if !f.wasRepaired, withC.prefix(data.count) != data { problems.append("comments changed bytes: \(path)"); return }
                        guard let k7 = PDFDocument(data: withC), k7.pageCount == n else { problems.append("comments unreadable: \(path)"); return }
                        let types = (k7.page(at: 0)?.annotations ?? []) + (k7.page(at: min(1, n - 1))?.annotations ?? [])
                        if !types.contains(where: { $0.type == "Text" }) || !types.contains(where: { $0.type == "Square" }) { problems.append("PDFKit misses new comments: \(path)"); return }
                        let back = AnnotationReader.read(try PDFFile(data: withC)).filter(\.isComment)
                        if back.count != existing.count + 2 { problems.append("comments \(back.count) vs \(existing.count + 2): \(path)"); return }
                        let xml = CommentExport.xfdf(back, fileName: "x.pdf")
                        let (imported, dropped) = try CommentExport.importXFDF(Data(xml.utf8), pageCount: n)
                        if imported.count + dropped < 2 { problems.append("XFDF lost comments: \(path)"); return }
                        if n <= 40, f.security == nil {
                            let fl = try AnnotationWriter.flatten(try PDFFile(data: withC), name: path, producer: "test")
                            guard let flat = fl, let k8 = PDFDocument(data: flat), k8.pageCount == n else { problems.append("flatten unreadable: \(path)"); return }
                        }
                    }
                    // M7: every compression preset gives a file both readers open with the same pages and first-page
                    // text; a file that comes out larger is reported only when it grew a lot.
                    if f.security == nil || f.security!.canModify {
                        for preset in [PDFOptimizer.Preset.medium, .lossless] {
                            let r = try PDFOptimizer.optimize(f, data: data, options: .init(preset: preset), producer: "test", name: path)
                            guard let k9 = PDFDocument(data: r.data), k9.pageCount == n else { problems.append("compress \(preset) unreadable: \(path)"); return }
                            if (kit.page(at: 0)?.string ?? "") != (k9.page(at: 0)?.string ?? "") { problems.append("compress \(preset) text differs: \(path)"); return }
                            if try PDFFile(data: r.data).pageCount != n { problems.append("compress \(preset) not read back: \(path)"); return }
                            if r.data.count > data.count * 2 + 50_000 { problems.append("compress \(preset) grew \(data.count)→\(r.data.count): \(path)") }
                            // Lossless (with font subsetting and 1-bit recompression) must look the same.
                            if preset == .lossless, r.report.fontsSubset + r.report.imagesToJBIG2 + r.report.imagesToCCITT > 0,
                               let a = Self.thumb(data), let b = Self.thumb(r.data), Self.differs(a, b) {
                                problems.append("compress lossless looks different (fonts \(r.report.fontsSubset), 1-bit \(r.report.imagesToJBIG2)): \(path)")
                            }
                        }
                    }
                    ok += 1
                } catch { problems.append("\(error): \(path)") }
            }
        }
        print("real files: ok \(ok), skipped \(skipped), problems \(problems.count) of \(list.count)")
        for p in problems.prefix(40) { print("  " + p) }
        XCTAssertTrue(problems.isEmpty)
    }

    /// The first page drawn small in grey (both copies at the same size).
    static func thumb(_ data: Data) -> [UInt8]? {
        guard let doc = CGPDFDocument(CGDataProvider(data: data as CFData)!), let page = doc.page(at: 1) else { return nil }
        let box = page.getBoxRect(.cropBox)
        guard box.width > 1, box.height > 1 else { return nil }
        let s = 300 / max(box.width, box.height)
        let w = max(1, Int(box.width * s)), h = max(1, Int(box.height * s))
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0) else { return nil }
        ctx.setFillColor(gray: 1, alpha: 1); ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        ctx.scaleBy(x: s, y: s); ctx.translateBy(x: -box.minX, y: -box.minY)
        ctx.drawPDFPage(page)
        return Array(UnsafeBufferPointer(start: ctx.data!.bindMemory(to: UInt8.self, capacity: w * h), count: w * h))
    }
    static func differs(_ a: [UInt8], _ b: [UInt8]) -> Bool {
        guard a.count == b.count else { return true }
        var n = 0
        for i in a.indices where abs(Int(a[i]) - Int(b[i])) > 24 { n += 1 }
        return Double(n) / Double(max(1, a.count)) > 0.002
    }
}
