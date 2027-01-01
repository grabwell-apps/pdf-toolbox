import Foundation

/// One font used in the document (T-A11.3).
public struct FontInfo: Equatable, Sendable, Identifiable {
    public var id: String { name + "|" + type }
    public var name: String
    public var type: String
    public var encoding: String
    public var embedded: Bool
    public var subset: Bool
    public var pages: [Int]
}

/// Where the bytes of the file go (Audit Space Usage, T-A11.2).
public struct SpaceUsage: Equatable, Sendable {
    public var rows: [(category: String, bytes: Int, count: Int)] = []
    public var total: Int
    public static func == (a: Self, b: Self) -> Bool { a.total == b.total && a.rows.map(\.category) == b.rows.map(\.category) }
}

/// Facts about a document for the properties window and the full analysis report (T-A11.1, T-A11.5).
public struct DocumentAnalysis: Sendable {
    public struct Section: Sendable { public var title: String; public var rows: [(String, String)] }

    public var version: String
    public var fileSize: Int
    public var pageCount: Int
    public var firstPageSize: (Double, Double)?
    public var mixedPageSizes: Bool
    public var metadata: DocumentMetadata
    public var protection: Protection.Status
    public var pdfa: String?, pdfx: String?, pdfua: String?
    public var tagged: Bool
    public var linearized: Bool
    public var updates: Int
    public var repaired: Bool
    public var bookmarks: Int
    public var hasPageLabels: Bool
    public var formFields: Int
    public var xfa: Bool
    public var signatures: Int
    public var attachments: Int
    public var layers: Int
    public var scripts: Int
    public var annotations: [String: Int]
    public var images: Int
    public var fonts: [FontInfo]
    public var language: String
    public var infoXMPMismatches: [String]

    public static func analyse(_ file: PDFFile) -> DocumentAnalysis {
        let cat = file.catalog
        let xmpValues = (try? file.streamData(cat["Metadata"] ?? .null)).map { XMP.read(String(decoding: $0, as: UTF8.self)) }
        var sizes = Set<String>()
        for i in 0..<file.pageCount { let b = file.cropBox(i); sizes.insert("\(Int(b[2] - b[0]))x\(Int(b[3] - b[1]))") }
        let first = file.pageCount > 0 ? file.cropBox(0) : nil
        let acro = file.dict(cat["AcroForm"])
        var fieldCount = 0, sigCount = 0
        func walkFields(_ arr: [PDFObject]?, depth: Int, inheritedFT: String?) {
            guard depth < 32 else { return }
            for f in arr ?? [] {
                guard let d = file.dict(f) else { continue }
                let ft = d.name("FT") ?? inheritedFT
                if let kids = file.array(d["Kids"]), kids.contains(where: { file.dict($0)?["T"] != nil }) {
                    walkFields(kids, depth: depth + 1, inheritedFT: ft)
                } else {
                    fieldCount += 1
                    if ft == "Sig", d["V"] != nil { sigCount += 1 }
                }
            }
        }
        walkFields(file.array(acro?["Fields"]), depth: 0, inheritedFT: nil)
        var annots: [String: Int] = [:]
        for p in file.pages {
            for a in file.array(p.dict["Annots"]) ?? [] {
                if let t = file.dict(a)?.name("Subtype") { annots[t, default: 0] += 1 }
            }
        }
        let names = file.dict(cat["Names"])
        let ocgs = file.array(file.dict(cat["OCProperties"])?["OCGs"])?.count ?? 0
        var linearized = false
        var lx = PDFLexer(file.bytes, at: file.headerOffset)
        _ = lx.word()   // %PDF-x.y line is a comment; the first object follows
        if let (_, o) = try? lx.parseIndirect(), o.dictValue?["Linearized"] != nil { linearized = true }
        return DocumentAnalysis(
            version: file.version, fileSize: file.bytes.count, pageCount: file.pageCount,
            firstPageSize: first.map { ($0[2] - $0[0], $0[3] - $0[1]) }, mixedPageSizes: sizes.count > 1,
            metadata: DocumentMetadata.read(file), protection: Protection.status(of: file),
            pdfa: xmpValues?.pdfaPart.map { "PDF/A-\($0)\((xmpValues?.pdfaConformance ?? "").lowercased())" },
            pdfx: xmpValues?.pdfx ?? file.resolve(file.info?["GTS_PDFXVersion"]).textValue,
            pdfua: xmpValues?.pdfua.map { "PDF/UA-\($0)" },
            tagged: file.resolve(file.dict(cat["MarkInfo"])?["Marked"]).boolValue == true || cat["StructTreeRoot"] != nil,
            linearized: linearized, updates: max(0, file.sectionCount - (linearized ? 2 : 1)), repaired: file.wasRepaired,
            bookmarks: countOutline(file.outline), hasPageLabels: !file.pageLabelRanges.isEmpty,
            formFields: fieldCount, xfa: acro?["XFA"] != nil, signatures: sigCount,
            attachments: file.nameTreeEntries(file.dict(names?["EmbeddedFiles"])).count, layers: ocgs,
            scripts: DocumentScripts.read(file).scripts.count, annotations: annots, images: imageCount(file),
            fonts: fonts(file), language: file.resolve(cat["Lang"]).textValue ?? "",
            infoXMPMismatches: DocumentMetadata.mismatches(file))
    }

    static func countOutline(_ items: [PDFOutlineItem]) -> Int { items.reduce(0) { $0 + 1 + countOutline($1.children) } }

    static func imageCount(_ file: PDFFile) -> Int {
        var seen = Set<PDFRef>()
        for p in file.pages {
            for (_, v) in file.dict(file.dict(p.dict["Resources"])?["XObject"])?.pairs ?? [] {
                if let r = v.refValue, file.dict(v)?.name("Subtype") == "Image" { seen.insert(r) }
            }
        }
        return seen.count
    }

    /// Every font on every page, including fonts inside form XObjects.
    public static func fonts(_ file: PDFFile) -> [FontInfo] {
        var byKey: [String: FontInfo] = [:]
        var order: [String] = []
        func scan(_ resources: PDFDict?, page: Int, depth: Int, visited: inout Set<PDFRef>) {
            guard let res = resources, depth < 12 else { return }
            for (_, f) in file.dict(res["Font"])?.pairs ?? [] {
                guard let d = file.dict(f) else { continue }
                var info = describe(d)
                let key = (f.refValue.map { "\($0.num)" } ?? info.name) + info.type
                if byKey[key] == nil { order.append(key); info.pages = [] ; byKey[key] = info }
                if byKey[key]!.pages.last != page { byKey[key]!.pages.append(page) }
            }
            for (_, x) in file.dict(res["XObject"])?.pairs ?? [] {
                guard let r = x.refValue, !visited.contains(r), let d = file.dict(x), d.name("Subtype") == "Form" else { continue }
                visited.insert(r)
                scan(file.dict(d["Resources"]), page: page, depth: depth + 1, visited: &visited)
            }
        }
        func describe(_ d: PDFDict) -> FontInfo {
            let base = d.name("BaseFont") ?? d.name("Name") ?? "(unnamed)"
            let subtype = d.name("Subtype") ?? "?"
            var desc = file.dict(d["FontDescriptor"])
            if subtype == "Type0", let k = file.array(d["DescendantFonts"])?.first, let dd = file.dict(k) { desc = file.dict(dd["FontDescriptor"]) }
            let embedded = subtype == "Type3" || ["FontFile", "FontFile2", "FontFile3"].contains { desc?[$0] != nil }
            let parts = base.split(separator: "+", maxSplits: 1)
            let subset = parts.count == 2 && parts[0].count == 6 && parts[0].allSatisfy { $0.isUppercase }
            var enc = file.resolve(d["Encoding"]).nameValue ?? (file.dict(d["Encoding"]) != nil ? "Custom" : "Built-in")
            if subtype == "Type0" { enc = file.resolve(d["Encoding"]).nameValue ?? "Embedded CMap" }
            return FontInfo(name: subset ? String(parts[1]) : base, type: subtype == "Type0" ? "Type 0 (CID)" : subtype,
                            encoding: enc, embedded: embedded, subset: subset, pages: [])
        }
        for (i, p) in file.pages.enumerated() {
            var visited = Set<PDFRef>()
            scan(file.dict(p.dict["Resources"]), page: i, depth: 0, visited: &visited)
            for a in file.array(p.dict["Annots"]) ?? [] {
                guard let ap = file.dict(file.dict(a)?["AP"]) else { continue }
                if let n = ap["N"], let r = n.refValue, !visited.contains(r), let d = file.dict(n), d.name("Subtype") == "Form" {
                    visited.insert(r)
                    scan(file.dict(d["Resources"]), page: i, depth: 1, visited: &visited)
                }
            }
        }
        return order.compactMap { byKey[$0] }.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    /// Byte totals by kind of object.
    public static func spaceUsage(_ file: PDFFile) -> SpaceUsage {
        var contentRefs = Set<Int>()
        for p in file.pages {
            if let r = p.dict["Contents"]?.refValue { contentRefs.insert(r.num) }
            for c in file.array(p.dict["Contents"]) ?? [] { if let r = c.refValue { contentRefs.insert(r.num) } }
        }
        var totals: [String: (Int, Int)] = [:]
        for num in file.entries.keys.sorted() {
            guard case .offset = file.entries[num]! else { continue }
            let ref = PDFRef(num, file.generation(of: num))
            let o = (try? file.rawObject(ref)) ?? .null
            var size = PDFSerializer.data(o).count
            if case .stream(_, let d) = o { size = d.count + 40 }
            let d = o.dictValue
            let type = d?.name("Type"), sub = d?.name("Subtype")
            let cat: String
            if contentRefs.contains(num) { cat = "Page contents" }
            else if sub == "Image" { cat = "Images" }
            else if sub == "Form" { cat = "Forms (XObjects)" }
            else if type == "Font" || type == "FontDescriptor" || d?["Length1"] != nil || ["Type1C", "CIDFontType0C", "OpenType"].contains(sub ?? "") { cat = "Fonts" }
            else if type == "Annot" || d?["Subtype"] != nil && d?["Rect"] != nil { cat = "Comments and fields" }
            else if type == "EmbeddedFile" || type == "Filespec" { cat = "Attachments" }
            else if type == "Metadata" { cat = "Metadata" }
            else if type == "StructElem" || type == "StructTreeRoot" || type == "ParentTree" { cat = "Structure (tags)" }
            else if type == "Page" || type == "Pages" { cat = "Page tree" }
            else if type == "ObjStm" { cat = "Object streams" }
            else if type == "XRef" { cat = "Cross-reference" }
            else if d?["Title"] != nil && (d?["Parent"] != nil || d?["First"] != nil) { cat = "Bookmarks" }
            else { cat = "Other" }
            totals[cat, default: (0, 0)].0 += size
            totals[cat, default: (0, 0)].1 += 1
        }
        let rows = totals.map { (category: $0.key, bytes: $0.value.0, count: $0.value.1) }.sorted { $0.bytes > $1.bytes }
        return SpaceUsage(rows: rows, total: file.bytes.count)
    }

    // MARK: report

    public var restrictions: [String] {
        protection.access == .notProtected ? [] : Self.restrictionNames(protection.permissions)
    }

    /// The actions a set of permissions forbids, in plain words.
    public static func restrictionNames(_ p: PDFPermissions) -> [String] {
        var r: [String] = []
        switch p.printing { case .none: r.append(L("Printing")); case .lowResolution: r.append(L("High-quality printing")); case .highResolution: break }
        switch p.changes {
        case .none: r += [L("Changing the document"), L("Commenting"), L("Filling in forms"), L("Page changes")]
        case .pages: r += [L("Commenting"), L("Filling in forms"), L("Changing content")]
        case .fillForms: r += [L("Commenting"), L("Page changes"), L("Changing content")]
        case .commentAndFill: r += [L("Page changes"), L("Changing content")]
        case .allButExtracting: break
        }
        if !p.copying { r.append(L("Copying text and images")) }
        if !p.accessibility { r.append(L("Content for accessibility")) }
        return r
    }

    /// Plain warnings about the document (basic conformance hints; not a full preflight).
    public var hints: [String] {
        var h: [String] = []
        let notEmbedded = fonts.filter { !$0.embedded }
        if !notEmbedded.isEmpty {
            h.append("\(notEmbedded.count) font\(notEmbedded.count == 1 ? " is" : "s are") not embedded: other computers may show different letters.")
        }
        if let a = pdfa {
            if !notEmbedded.isEmpty { h.append("The file claims \(a), which needs every font embedded.") }
            if protection.access != .notProtected { h.append("The file claims \(a), which doesn't allow encryption.") }
            if scripts > 0 { h.append("The file claims \(a), which doesn't allow JavaScript.") }
            if !infoXMPMismatches.isEmpty { h.append("Document information and XMP metadata differ (\(infoXMPMismatches.joined(separator: ", "))), which \(a) doesn't allow.") }
        } else if !infoXMPMismatches.isEmpty {
            h.append("Document information and XMP metadata differ: \(infoXMPMismatches.joined(separator: ", ")).")
        }
        if let ua = pdfua {
            if !tagged { h.append("The file claims \(ua) but isn't tagged.") }
            if metadata.title.isEmpty { h.append("The file claims \(ua) but has no title.") }
            if language.isEmpty { h.append("The file claims \(ua) but has no document language.") }
        }
        if repaired { h.append("The file was damaged and has been repaired while opening. Saving writes a clean copy.") }
        if signatures > 0 { h.append("The file is signed: saving document properties appends to the file so the signatures stay valid; changing pages invalidates them.") }
        return h
    }

    public func sections(fileName: String? = nil) -> [Section] {
        let df = DateFormatter(); df.dateStyle = .medium; df.timeStyle = .short
        func d(_ x: Date?) -> String { x.map { df.string(from: $0) } ?? "—" }
        func yes(_ b: Bool) -> String { b ? "Yes" : "No" }
        var basic: [(String, String)] = []
        if let n = fileName { basic.append(("File", n)) }
        basic += [("File size", ByteCountFormatter.string(fromByteCount: Int64(fileSize), countStyle: .file)),
                  ("PDF version", version), ("Pages", "\(pageCount)")]
        if let s = firstPageSize {
            basic.append(("Page size", String(format: "%.1f × %.1f cm", s.0 / 72 * 2.54, s.1 / 72 * 2.54) + (mixedPageSizes ? " (sizes vary)" : "")))
        }
        basic += [("Fast web view", yes(linearized)), ("Tagged", yes(tagged)), ("Saved with updates", updates > 0 ? "\(updates)" : "No")]
        let m = metadata
        let info: [(String, String)] = [("Title", m.title), ("Author", m.author), ("Subject", m.subject), ("Keywords", m.keywordsText),
                                       ("Creator", m.creator), ("Producer", m.producer), ("Created", d(m.created)), ("Modified", d(m.modified)),
                                       ("Language", language.isEmpty ? "—" : language)] + m.custom.map { ($0.name, $0.value) }
        var sec: [(String, String)] = [("Encrypted", yes(protection.access != .notProtected))]
        if protection.access != .notProtected {
            sec.append(("Method", protection.method ?? "—"))
            sec.append(("Password to open", yes(protection.hasOpenPassword)))
            sec.append(("Permissions password", yes(protection.hasPermissionsPassword)))
            let st: String
            switch protection.access {
            case .locked: st = "Locked"
            case .user: st = "Unlocked with the password to open"
            case .owner: st = "Unlocked with the permissions password"
            case .notProtected: st = ""
            }
            sec.append(("Status", st))
            sec.append(("Permissions", restrictions.isEmpty ? "All permissions allowed" : "\(restrictions.count) restriction\(restrictions.count == 1 ? "" : "s"): " + restrictions.joined(separator: ", ")))
        }
        let compliance: [(String, String)] = [("PDF/A", pdfa ?? "No claim"), ("PDF/X", pdfx ?? "No claim"), ("PDF/UA", pdfua ?? "No claim")]
        var contents: [(String, String)] = [("Bookmarks", "\(bookmarks)"), ("Page labels", yes(hasPageLabels)),
                                            ("Form fields", formFields == 0 ? (xfa ? "XFA form" : "0") : "\(formFields)" + (xfa ? " (with XFA)" : "")),
                                            ("Signatures", "\(signatures)"), ("Attachments", "\(attachments)"), ("Layers", "\(layers)"),
                                            ("Document scripts", "\(scripts)"), ("Images", "\(images)"),
                                            ("Fonts", "\(fonts.count) (\(fonts.filter { !$0.embedded }.count) not embedded)")]
        let totalAnnots = annotations.filter { $0.key != "Widget" && $0.key != "Link" }.values.reduce(0, +)
        contents.append(("Comments", "\(totalAnnots)"))
        contents.append(("Links", "\(annotations["Link"] ?? 0)"))
        var out = [Section(title: "Basic", rows: basic), Section(title: "Document information", rows: info),
                   Section(title: "Security", rows: sec), Section(title: "Compliance claims", rows: compliance),
                   Section(title: "Contents", rows: contents)]
        if !fonts.isEmpty {
            out.append(Section(title: "Fonts", rows: fonts.map { ($0.name, "\($0.type), \($0.embedded ? ($0.subset ? "embedded subset" : "embedded") : "not embedded"), \($0.encoding)") }))
        }
        let h = hints
        out.append(Section(title: "Notes", rows: h.isEmpty ? [("", "Nothing to note.")] : h.map { ("", $0) }))
        return out
    }

    /// The report as plain text (for copying or saving).
    public func reportText(fileName: String? = nil) -> String {
        sections(fileName: fileName).map { s in
            s.title.uppercased() + "\n" + s.rows.map { $0.0.isEmpty ? "  • \($0.1)" : "  \($0.0): \($0.1)" }.joined(separator: "\n")
        }.joined(separator: "\n\n") + "\n"
    }
}

/// Word and character counts (T-A1.77).
public struct TextStatistics: Equatable, Sendable {
    public var words = 0, characters = 0, charactersWithoutSpaces = 0, lines = 0, pagesWithText = 0
    public static func count(_ pages: [String]) -> TextStatistics {
        var s = TextStatistics()
        for p in pages {
            let t = p.trimmingCharacters(in: .whitespacesAndNewlines)
            if !t.isEmpty { s.pagesWithText += 1 }
            p.enumerateSubstrings(in: p.startIndex..., options: [.byWords, .substringNotRequired]) { _, _, _, _ in s.words += 1 }
            s.characters += p.count
            s.charactersWithoutSpaces += p.filter { !$0.isWhitespace }.count
            s.lines += t.isEmpty ? 0 : t.components(separatedBy: .newlines).count
        }
        return s
    }
}

/// Metadata of many files in one table (T-A11.7) and renaming files to their titles (T-A11.28).
public enum MetadataTable {
    public enum Field: String, CaseIterable, Codable, Sendable {
        case fileName = "File name", title = "Title", author = "Author", subject = "Subject", keywords = "Keywords",
             creator = "Creator", producer = "Producer", created = "Created", modified = "Modified", pages = "Pages", version = "PDF version"
    }

    public static func value(_ f: Field, _ m: DocumentMetadata, file: PDFFile?, name: String) -> String {
        let df = ISO8601DateFormatter(); df.formatOptions = [.withFullDate, .withTime, .withColonSeparatorInTime]
        switch f {
        case .fileName: return name
        case .title: return m.title
        case .author: return m.author
        case .subject: return m.subject
        case .keywords: return m.keywordsText
        case .creator: return m.creator
        case .producer: return m.producer
        case .created: return m.created.map { df.string(from: $0) } ?? ""
        case .modified: return m.modified.map { df.string(from: $0) } ?? ""
        case .pages: return file.map { "\($0.pageCount)" } ?? ""
        case .version: return file?.version ?? ""
        }
    }

    /// Tab-separated text with a header row; tabs and line breaks inside values become spaces.
    public static func tsv(_ rows: [[String]], fields: [Field]) -> String {
        func clean(_ s: String) -> String { s.replacingOccurrences(of: "\t", with: " ").replacingOccurrences(of: "\r", with: " ").replacingOccurrences(of: "\n", with: " ") }
        return ([fields.map(\.rawValue)] + rows).map { $0.map(clean).joined(separator: "\t") }.joined(separator: "\n") + "\n"
    }

    /// A file name from a title (or first text line): characters macOS file names can't hold are replaced, length
    /// limited; nil when nothing usable is left.
    public static func fileName(fromTitle title: String) -> String? {
        var t = title.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        t = t.components(separatedBy: .newlines).first ?? ""
        t = t.trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: ".")))
        t = String(t.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) })
        if t.count > 120 { t = String(t.prefix(120)).trimmingCharacters(in: .whitespaces) }
        return t.isEmpty ? nil : t + ".pdf"
    }
}
