import Foundation
import PDFKit

/// One-file jobs for Shortcuts and Siri actions (M21; T-A1.81, T-A2.82, T-A14.22): each takes files, writes its
/// result into `folder` and returns the new files. The batch steps do the work, so the actions behave like the
/// same steps in Batch Actions (signed files, portfolios and passwords are handled the same way).
public enum QuickJobs {
    public struct Problem: Error, CustomStringConvertible {
        public let description: String
        public init(_ s: String) { description = s }
    }

    /// The steps on one file; returns the files written (named after the input and what was done).
    public static func run(_ input: URL, steps: [BatchStep], folder: URL, context: BatchContext) throws -> [URL] {
        let data = try Data(contentsOf: input)
        let out: [(name: String, ext: String, data: Data)]
        do { (out, _) = try BatchRunner.process(input, data: data, steps: steps, context: context) }
        catch let e as BatchError { throw Problem(e.description) }
        let base = input.deletingPathExtension().lastPathComponent
        let suffix = steps.count == 1 ? steps[0].suffix : L("processed")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return try out.map { p in
            let stem = out.count > 1 ? base + " " + p.name : base + "-" + suffix
            let u = OutputNaming.freeURL(directory: folder, base: NameTemplate.safe(stem), suffix: nil, ext: p.ext)
            try p.data.write(to: u, options: .atomic)
            return u
        }
    }

    /// PDFs and pictures joined into one PDF, in the order given.
    public static func combine(_ inputs: [URL], folder: URL, name: String?, producer: String, password: (URL) -> String? = { _ in nil }) throws -> URL {
        guard !inputs.isEmpty else { throw Problem(L("There are no files to combine.")) }
        var pages: [PageInput] = []
        var pictures: [PDFCreate.ImageInput] = []
        func flushPictures() throws {
            guard !pictures.isEmpty else { return }
            var l = PDFCreate.ImageLayout(); l.sizing = .picture
            pages.append(PageInput(file: try PDFFile(data: try PDFCreate.images(pictures, layout: l).data), name: L("Pictures")))
            pictures = []
        }
        for u in inputs {
            let d = try Data(contentsOf: u)
            if let f = try? PDFFile(data: d) {
                try flushPictures()
                if f.needsPassword { guard let pw = password(u), f.authenticate(password: pw) else { throw Problem(String(format: L("“%@” has a password."), u.lastPathComponent)) } }
                pages.append(PageInput(file: f, name: u.deletingPathExtension().lastPathComponent))
            } else {
                pictures.append(PDFCreate.ImageInput(name: u.lastPathComponent, data: d))
            }
        }
        try flushPictures()
        let out = try PageTools.merge(pages, producer: producer)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let base = NameTemplate.safe(name ?? "") .isEmpty ? L("Combined") : NameTemplate.safe((name! as NSString).deletingPathExtension)
        let u = OutputNaming.freeURL(directory: folder, base: base, suffix: nil)
        try out.write(to: u, options: .atomic)
        return u
    }

    /// Pages of other files put into a PDF after page `after` (0 = at the start; past the end = at the end).
    public static func insert(_ files: [URL], into target: URL, after: Int, folder: URL, producer: String, password: (URL) -> String? = { _ in nil }) throws -> URL {
        let f = try PDFFile(data: try Data(contentsOf: target))
        if f.needsPassword { guard let pw = password(target), f.authenticate(password: pw) else { throw Problem(String(format: L("“%@” has a password."), target.lastPathComponent)) } }
        let at = max(0, min(after, f.pageCount))
        var inputs: [PageInput] = []
        if at > 0 { inputs.append(PageInput(file: f, name: target.lastPathComponent, pages: Array(0..<at))) }
        for u in files {
            let g = try PDFFile(data: try Data(contentsOf: u))
            if g.needsPassword { guard let pw = password(u), g.authenticate(password: pw) else { throw Problem(String(format: L("“%@” has a password."), u.lastPathComponent)) } }
            inputs.append(PageInput(file: g, name: u.lastPathComponent))
        }
        if at < f.pageCount { inputs.append(PageInput(file: f, name: target.lastPathComponent, pages: Array(at..<f.pageCount))) }
        var o = MergeOptions(); o.bookmarks = .keep
        let out = try PageTools.merge(inputs, options: o, producer: producer)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let u = OutputNaming.freeURL(directory: folder, base: target.deletingPathExtension().lastPathComponent, suffix: L("inserted"))
        try out.write(to: u, options: .atomic)
        return u
    }

    /// The text of some pages ("" = all), pages apart by a blank line.
    public static func text(_ file: URL, pages: String, password: String? = nil) throws -> String {
        guard let doc = PDFDocument(url: file) else { throw Problem(L("The file is damaged or isn’t a PDF.")) }
        if doc.isLocked { guard let password, doc.unlock(withPassword: password) else { throw Problem(L("The PDF has a password.")) } }
        let list = pages.trimmingCharacters(in: .whitespaces).isEmpty ? Array(0..<doc.pageCount)
            : try PageRange.parse(pages, pageCount: doc.pageCount).pages
        return list.compactMap { doc.page(at: $0)?.string }.joined(separator: "\n\n")
    }

    /// The numbers (from 1) of the pages where the text is found.
    public static func find(_ text: String, in file: URL, password: String? = nil) throws -> [Int] {
        guard let doc = PDFDocument(url: file) else { throw Problem(L("The file is damaged or isn’t a PDF.")) }
        if doc.isLocked { guard let password, doc.unlock(withPassword: password) else { throw Problem(L("The PDF has a password.")) } }
        let found = doc.findString(text, withOptions: [.caseInsensitive, .diacriticInsensitive])
        var pages: [Int] = []
        for s in found { for p in s.pages { let n = doc.index(for: p) + 1; if !pages.contains(n) { pages.append(n) } } }
        return pages.sorted()
    }
}
