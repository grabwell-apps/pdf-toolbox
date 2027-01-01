import AppKit
import PDFKit
import PDFToolboxCore

/// AI tools that change the document (M14): key sentences as highlights, suggested bookmarks, redaction marks from
/// a description, and parts by meaning. Each shows what it found first and changes the document only through the
/// app's usual undoable commands; marks and highlights stay reviewable until the user applies or removes them.
extension AIAssistantModel {
    /// The subject given to key-sentence highlights, so they can be found and removed together (W2).
    static let keyPointSubject = "AI Key Point"

    // MARK: key sentences → highlights (W2: Key Points become highlight annotations, with remove)

    func highlightKeySentences() {
        guard longDocumentOK() else { return }
        run(L("Highlight Key Sentences")) { engine, doc, _ in
            guard let doc else { throw AIError.noText }
            let found = try await AITasks.keySentences(doc, engine: engine, progress: { [weak self] i, n in
                Task { @MainActor in self?.status = n > 1 ? String(format: L("Reading part %d of %d…"), min(i + 1, n), n) : L("Thinking…") }
            })
            let made = await MainActor.run { [weak self] in self?.addKeyHighlights(found) ?? 0 }
            guard made > 0 else { return (L("No sentences could be matched on the pages, so nothing was highlighted."), []) }
            let list = found.prefix(12).map { "• " + $0.text + " (p. \($0.page))" }.joined(separator: "\n")
            await MainActor.run { [weak self] in
                guard let self, let i = self.messages.indices.last else { return }
                self.addAction(L("Remove These Highlights"), to: i) { [weak self] in self?.removeKeyHighlights() }
            }
            return (String(format: L("Highlighted %d key sentences:"), made) + "\n" + list, Array(Set(found.map(\.page))).sorted())
        }
    }

    /// Highlight annotations over each sentence, found again in the page text by PDFKit.
    @discardableResult func addKeyHighlights(_ sentences: [AITasks.KeySentence]) -> Int {
        guard let wc, let pdf = wc.viewer.pdfView.document else { return 0 }
        let c = wc.comments
        var made: [Annotation] = []
        for s in sentences {
            guard let page = pdf.page(at: s.page - 1) else { continue }
            let hits = pdf.findString(s.text, withOptions: [.caseInsensitive]).filter { $0.pages.contains(page) }
            guard let sel = hits.first ?? Self.find(prefixOf: s.text, in: pdf, on: page) else { continue }
            let quads = sel.selectionsByLine().map { Annotation.quad($0.bounds(for: page)) }.filter { Annotation.quadBounds($0).width > 0.5 }
            guard !quads.isEmpty else { continue }
            var a = c.make(.highlight, page: s.page - 1, rect: .zero, tool: .highlight)
            a.quads = quads
            a.subject = Self.keyPointSubject
            a.contents = s.text
            a.updateRect()
            made.append(a)
        }
        guard !made.isEmpty, c.commit(String(format: L("Highlight %d Key Sentences"), made.count), upserts: made) else { return 0 }
        return made.count
    }

    /// Line breaks in the page can stop a long sentence matching whole: match its start and end instead.
    static func find(prefixOf text: String, in pdf: PDFDocument, on page: PDFPage) -> PDFSelection? {
        let words = text.split(separator: " ")
        guard words.count >= 6 else { return nil }
        let head = words.prefix(4).joined(separator: " "), tail = words.suffix(3).joined(separator: " ")
        guard let a = pdf.findString(head, withOptions: [.caseInsensitive]).first(where: { $0.pages.contains(page) }),
              let b = pdf.findString(tail, withOptions: [.caseInsensitive]).first(where: { $0.pages.contains(page) }) else { return nil }
        let s = a.copy() as! PDFSelection
        s.add(b)
        // From the start of the head to the end of the tail.
        let start = a.range(at: 0, on: page), end = b.range(at: 0, on: page)
        guard start.location != NSNotFound, end.location != NSNotFound, end.location >= start.location else { return nil }
        return page.selection(for: NSRange(location: start.location, length: end.location + end.length - start.location))
    }

    func removeKeyHighlights() {
        guard let wc else { return }
        let marks = wc.comments.all.filter { $0.kind == .highlight && $0.subject == Self.keyPointSubject }
        guard !marks.isEmpty else { notice(L("There are no key-sentence highlights to remove.")); return }
        if wc.comments.commit(String(format: L("Remove %d Key-Sentence Highlights"), marks.count), deletions: marks) {
            notice(String(format: L("Removed %d highlights."), marks.count))
        }
    }

    // MARK: suggested bookmarks (T-A8.136 / T-A8.210)

    func suggestBookmarks() {
        run(L("Suggest Bookmarks")) { [language] engine, doc, _ in
            guard let doc else { throw AIError.noText }
            let h = try await AITools.bookmarks(for: doc, engine: engine, language: language)
            guard !h.isEmpty else { return (L("No headings were found to make bookmarks from."), []) }
            await MainActor.run { [weak self] in
                guard let self, let i = self.messages.indices.last else { return }
                self.addAction(L("Add These Bookmarks"), to: i) { [weak self] in self?.addBookmarks(h, replace: false) }
                if !(self.wc?.pdfDoc.flatMap { try? $0.pdfFile() }?.outline.isEmpty ?? true) {
                    self.addAction(L("Replace Existing Bookmarks"), to: i) { [weak self] in self?.addBookmarks(h, replace: true) }
                }
            }
            return (h.map { "• " + $0.title + " — " + String(format: L("p. %d"), $0.page) }.joined(separator: "\n"), h.map(\.page))
        }
    }

    func addBookmarks(_ headings: [AITools.Heading], replace: Bool) {
        guard let wc else { return }
        let m = BookmarkEditorModel(wc)
        m.reload()
        let new = headings.map { PDFOutlineItem(title: $0.title, target: .page($0.page - 1, view: OutlineTools.Zoom.inherit.view(top: nil))) }
        m.write(replace ? L("Replace Bookmarks") : L("Add Bookmarks"), replace ? new : m.items + new)
        notice(String(format: L("Added %d bookmarks. Edit them in Tools › Edit Content › Edit Bookmarks."), new.count))
    }

    // MARK: redact by description (T-A7.34 / T-A7.63)

    /// Asks what to remove ("all names and phone numbers"), finds that text with the model, and marks every place it
    /// appears for redaction. Nothing is removed until the marks are applied (Tools › Redact › Apply Redactions).
    func redactByDescription(_ description: String? = nil) {
        guard let d = description ?? gateway.ask(L("Redact by Description"), L("Describe what to remove, for example “names and phone numbers” or “the client’s address”. Every place it appears is marked for redaction for you to check."), initial: "", okTitle: L("Find")),
              !d.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        run(String(format: L("Redact: %@"), d)) { engine, doc, _ in
            guard let doc else { throw AIError.noText }
            let terms = try await AITools.redactionTerms(d, in: doc, engine: engine)
            guard !terms.isEmpty else { return (L("Nothing matching that description was found."), []) }
            let (marks, pages) = await MainActor.run { [weak self] in self?.markForRedaction(terms) ?? (0, []) }
            guard marks > 0 else { return (L("Nothing matching that description was found."), []) }
            return (String(format: L("Marked %d places for redaction:"), marks) + "\n" + terms.map { "• " + $0 }.joined(separator: "\n")
                    + "\n" + L("Check the marks, then choose Tools › Redact › Apply Redactions."), pages)
        }
    }

    func markForRedaction(_ terms: [String]) -> (Int, [Int]) {
        guard let wc, let pdf = wc.viewer.pdfView.document else { return (0, []) }
        var q = RedactSearch.Query()
        q.terms = terms
        guard let hits = try? RedactSearch.find(pdf, query: q), !hits.isEmpty else { return (0, []) }
        let s = AppModel.shared.settings.settings.redaction
        let made = hits.map { h -> Annotation in
            var a = Annotation.redactionMark(page: h.page, quads: h.rects.map { Annotation.quad($0.insetBy(dx: -0.5, dy: -0.5)) }, look: s.look,
                                             author: wc.comments.author, outline: AnnotColor(hex: s.outline) ?? .red, contents: h.text)
            a.subject = L("Redact")
            return a
        }
        guard wc.comments.commit(String(format: L("Mark %d Places for Redaction"), made.count), upserts: made) else { return (0, []) }
        return (made.count, Array(Set(hits.map { $0.page + 1 })).sorted())
    }

    // MARK: split by meaning (T-A3.8)

    func splitByMeaning(_ description: String? = nil) {
        guard let d = description ?? gateway.ask(L("Split by Meaning"), L("Describe where each new part starts, for example “each invoice” or “each chapter”."), initial: "", okTitle: L("Find")),
              !d.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        run(String(format: L("Split: %@"), d)) { engine, doc, _ in
            guard let doc else { throw AIError.noText }
            let starts = try await AITools.splitPoints(d, in: doc, engine: engine)
            let count = doc.pages.count
            guard starts.count > 1 else { return (L("The document seems to be one part. Nothing to split."), []) }
            let parts = zip(starts, starts.dropFirst().map { $0 - 1 } + [count]).map { $0...$1 }
            await MainActor.run { [weak self] in
                guard let self, let i = self.messages.indices.last else { return }
                self.addAction(L("Open Parts as New Documents"), to: i) { [weak self] in self?.openParts(parts) }
            }
            let list = parts.enumerated().map { String(format: L("Part %d: pages %@"), $0.offset + 1, AIDocument.Chunk.label($0.element).replacingOccurrences(of: "Pages ", with: "").replacingOccurrences(of: "Page ", with: "")) }
            return (String(format: L("%d parts:"), parts.count) + "\n" + list.joined(separator: "\n"), starts)
        }
    }

    @discardableResult func openParts(_ parts: [ClosedRange<Int>]) -> Int {
        guard let d = wc?.pdfDoc else { return 0 }
        var n = 0
        for r in parts {
            guard let data = try? d.extractData(Array((r.lowerBound - 1)...(r.upperBound - 1))), let f = try? PDFFile(data: data) else { continue }
            if ScanImport.openAsNewDocument(f) != nil { n += 1 }
        }
        notice(String(format: L("Opened %d parts as new documents."), n))
        return n
    }
}

extension AIError {
    /// The model declined to answer (trying again gives the same result).
    var isRefusal: Bool { if case .refused = self { return true }; return false }
}
