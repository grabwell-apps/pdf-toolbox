import AppKit
import PDFKit
import PDFToolboxCore

extension AppInfo {
    static var producer: String { "\(name) \(version)" }
}

/// Opening a second file for a page tool: asks its password when it has one; pages that go into another file also
/// need the owner password when that file can't carry the protection along.
enum InputOpener {
    static func open(_ url: URL, needOwner: Bool = false) -> PDFFile? {
        let name = url.lastPathComponent
        guard let data = try? Data(contentsOf: url) else {
            AppModel.shared.gateway.alert(String(format: L("“%@” can’t be read"), name), L("The file may have been moved, or you may not have permission to read it."))
            return nil
        }
        let f: PDFFile
        do { f = try PDFFile(data: data) } catch {
            if let img = imageFile(url) { return img }
            AppModel.shared.gateway.alert(String(format: L("“%@” isn’t a PDF that can be read"), name),
                                          L("No pages could be read. If it opens in another app, print it to PDF and try again."))
            return nil
        }
        if f.needsPassword || (needOwner && f.security.map { !$0.isOwner } ?? false) {
            var detail = needOwner && !f.needsPassword
                ? String(format: L("“%@” is protected. To copy its pages into another file, type its owner password."), name)
                : String(format: L("“%@” is protected with a password. Type it to use the file."), name)
            for _ in 0..<3 {
                guard let pw = AppModel.shared.gateway.ask(L("Password Required"), detail, placeholder: L("Password"), secure: true,
                                                           initial: "", okTitle: L("Open")) else { return nil }
                if f.authenticate(password: pw), !needOwner || f.security?.isOwner == true { return f }
                detail = L("That password isn’t right. Try again.")
            }
            return nil
        }
        return f
    }

    /// A picture file as a one-page-per-frame PDF (for dropping pictures into the page grid).
    static func imageFile(_ url: URL, page size: CGSize = CGSize(width: PaperSize.a4.width, height: PaperSize.a4.height),
                          fit: PageGenerator.ImageFit = .pageFromImage, margin: Double = 0) -> PDFFile? {
        let frames = PageGenerator.loadImages(url)
        guard !frames.isEmpty else { return nil }
        return try? PDFFile(data: PageGenerator.imagePages(frames.map(\.image), dpi: frames.map(\.dpi), page: size, fit: fit, margin: margin))
    }
}

/// Page changes on an open document (M2). Each one rewrites the file with our own writer, with undo.
extension PDFFileDocument {
    var pageCount: Int { pdf?.pageCount ?? 0 }

    /// Rebuilds the document from a list of pages made from the current file.
    @discardableResult
    func rebuild(_ name: String, goTo page: Int? = nil, labels: PageJob.LabelsMode = .keep, _ make: (PDFFile, [OutPage]) throws -> [OutPage]) -> Bool {
        rebuildWithJob(name, goTo: page, labels: labels) { f, cur, _ in try make(f, cur) }
    }

    /// The same, for changes that place pages on sheets or layer pages (they need the job that writes the file).
    @discardableResult
    func rebuildWithJob(_ name: String, goTo page: Int? = nil, labels: PageJob.LabelsMode = .keep,
                        needs: ((PDFSecurity) -> Bool)? = nil, why: String? = nil,
                        _ make: (PDFFile, [OutPage], PageJob) throws -> [OutPage]) -> Bool {
        changePages(name, goTo: page, needs: needs, why: why) { f in
            let job = PageJob(producer: AppInfo.producer)
            let current = (0..<f.pageCount).map { OutPage(f, $0) }
            let pages = try make(f, current, job)
            guard !pages.isEmpty else { throw PageToolError.invalid(L("A PDF needs at least one page. To remove every page, close the document instead.")) }
            return try PageTools.rewrite(f, name: displayName, pages: pages, producer: AppInfo.producer, labels: labels, job: job)
        }
    }

    func rotate(_ pages: [Int], by degrees: Int) {
        let set = Set(pages)
        rebuild(degrees == 90 ? L("Rotate Right") : degrees == -90 ? L("Rotate Left") : L("Rotate 180°")) { _, cur in
            cur.enumerated().map { set.contains($0.offset) ? $0.element.rotated(by: degrees) : $0.element }
        }
    }

    func delete(_ pages: [Int]) {
        let set = Set(pages)
        rebuild(pages.count == 1 ? L("Delete Page") : L("Delete Pages"), goTo: pages.min()) { _, cur in
            cur.enumerated().filter { !set.contains($0.offset) }.map(\.element)
        }
    }

    /// Puts the pages in a new order (0-based indexes; may leave pages out or repeat them).
    func reorder(_ order: [Int], name: String) {
        rebuild(name) { _, cur in order.filter { $0 >= 0 && $0 < cur.count }.map { cur[$0] } }
    }

    /// Moves pages so they stand before page `to` (an index in the current order; pageCount = the end).
    func move(_ pages: [Int], to: Int) {
        let set = Set(pages)
        let n = pageCount
        let moving = pages.sorted()
        let before = (0..<min(to, n)).filter { !set.contains($0) }
        let after = (min(to, n)..<n).filter { !set.contains($0) }
        let order = before + moving + after
        guard order != Array(0..<n) else { return }
        reorder(order, name: moving.count == 1 ? L("Move Page") : L("Move Pages"))
    }

    func swap(_ a: Int, _ b: Int) {
        var order = Array(0..<pageCount)
        guard a != b, order.indices.contains(a), order.indices.contains(b) else { return }
        order.swapAt(a, b)
        reorder(order, name: L("Swap Pages"))
    }

    /// Copies of pages after the last of them: whole sets (1 2 3 1 2 3) or each page repeated (1 1 2 2 3 3) (T-A2.47).
    func duplicate(_ pages: [Int], copies: Int = 1, collate: Bool = true) {
        let sorted = pages.sorted()
        guard let last = sorted.last, copies > 0 else { return }
        rebuild(L("Duplicate Pages"), goTo: last + 1) { _, cur in
            var out = Array(cur[...last])
            if collate { for _ in 0..<copies { out += sorted.map { cur[$0] } } }
            else {
                // Each page followed by its copies, in place of the run.
                out = Array(cur[..<sorted[0]])
                for i in sorted[0]...last {
                    out.append(cur[i])
                    if sorted.contains(i) { out += Array(repeating: cur[i], count: copies) }
                }
            }
            return out + Array(cur[(last + 1)...])
        }
    }

    func insertBlank(count: Int, size: PaperSize?, at index: Int, style: PaperStyle = .plain) {
        rebuild(count == 1 ? L("Insert Blank Page") : L("Insert Blank Pages"), goTo: index) { _, cur in
            let like = cur.isEmpty ? nil : cur[max(0, min(index, cur.count) - 1)]
            var out = cur
            out.insert(contentsOf: Array(repeating: PageTools.blankPage(like: like, size: size, style: style), count: max(1, count)), at: min(index, out.count))
            return out
        }
    }

    /// Pages of another file inserted at `index` (T-A2.40). The other file must already be open (with its owner
    /// password when it is protected: its pages land in this file, which can't carry its protection).
    func insert(_ other: PDFFile, otherName: String, pages: [Int]? = nil, at index: Int, name: String = L("Insert Pages")) {
        rebuild(name, goTo: index) { _, cur in
            try PageJob.check(other, name: otherName)
            if let sec = other.security, !sec.isOwner { throw PageToolError.notAllowed(otherName, L("copying its pages into another file")) }
            let add = (pages ?? Array(0..<other.pageCount)).filter { $0 >= 0 && $0 < other.pageCount }.map { OutPage(other, $0) }
            var out = cur
            out.insert(contentsOf: add, at: min(index, out.count))
            return out
        }
    }

    /// Pages copied from this document (same protection) inserted back.
    func insertSameProtection(_ other: PDFFile, at index: Int, name: String) {
        rebuild(name, goTo: index) { _, cur in
            var out = cur
            out.insert(contentsOf: (0..<other.pageCount).map { OutPage(other, $0) }, at: min(index, out.count))
            return out
        }
    }

    /// Replaces pages with pages of another file, one for one (T-A2.46).
    func replace(_ pages: [Int], with other: PDFFile, otherName: String, from: [Int]) {
        rebuild(L("Replace Pages"), goTo: pages.min()) { _, cur in
            if let sec = other.security, !sec.isOwner { throw PageToolError.notAllowed(otherName, L("copying its pages into another file")) }
            var out = cur
            for (k, p) in pages.sorted().enumerated() where k < from.count && p < out.count && from[k] < other.pageCount {
                out[p] = OutPage(other, from[k])
            }
            return out
        }
    }

    func flip(_ pages: [Int], horizontally: Bool) {
        let set = Set(pages)
        rebuild(horizontally ? L("Flip Horizontally") : L("Flip Vertically")) { _, cur in
            cur.enumerated().map { set.contains($0.offset) ? $0.element.flipped(horizontally: horizontally) : $0.element }
        }
    }

    /// Changes pages one by one with `body`.
    func transform(_ pages: [Int], name: String, _ body: @escaping (Int, OutPage) -> OutPage) {
        let set = Set(pages)
        rebuild(name) { _, cur in cur.enumerated().map { set.contains($0.offset) ? body($0.offset, $0.element) : $0.element } }
    }

    func setLabels(_ ranges: [PDFPageLabelRange]) {
        rebuild(L("Page Labels"), labels: .custom(ranges)) { _, cur in cur }
    }

    /// Replaces each listed page by the pages `body` makes from it (halves, tiles…).
    func expand(_ pages: [Int], name: String, _ body: @escaping (OutPage) throws -> [OutPage]) {
        let set = Set(pages)
        rebuild(name) { _, cur in try cur.enumerated().flatMap { set.contains($0.offset) ? try body($0.element) : [$0.element] } }
    }

    /// The listed pages as a new PDF (keeps this file's protection).
    func extractData(_ pages: [Int]) throws -> Data {
        let f = try pdfFile()
        return try PageTools.extract(PageInput(file: f, name: displayName, pages: pages), producer: AppInfo.producer)
    }

    /// Labels of the pages as they are now.
    var pageLabels: [String] {
        guard let f = try? pdfFile() else { return [] }
        return PDFPageLabelRange.labels(f.pageLabelRanges, pageCount: f.pageCount) ?? (0..<f.pageCount).map { String($0 + 1) }
    }
}
