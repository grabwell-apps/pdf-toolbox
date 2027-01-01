import Foundation

/// The notices shown in a bar above an open document (T-A15.28): what the user should know before changing it.
public struct DocumentNotice: Equatable, Sendable {
    public enum Kind: String, Sendable { case repaired, signed, pdfa, form, xfa, restricted, scripts, flatForm, protectedView, scanned, redactions }
    public var kind: Kind
    public var text: String
    public init(kind: Kind, text: String) { self.kind = kind; self.text = text }

    /// Whether the document looks scanned (T-A4.23): none of its first pages has text a reader can find, and at
    /// least one of them shows a picture. `texts` are the pages' text as the viewer finds it.
    public static func looksScanned(_ file: PDFFile, texts: [String], checkPages: Int = 10) -> Bool {
        let n = min(checkPages, file.pageCount, texts.count)
        guard n > 0 else { return false }
        if texts.prefix(n).contains(where: { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) { return false }
        for i in 0..<n {
            if let xo = file.dict(file.dict(file.pages[i].dict["Resources"])?["XObject"]),
               xo.pairs.contains(where: { file.dict($0.1)?.name("Subtype") == "Image" }) { return true }
            if let c = try? file.pageContent(i), c.range(of: Data("BI".utf8)) != nil, c.range(of: Data("ID".utf8)) != nil { return true }
        }
        return false
    }

    /// Cheap checks only (no font or space scan), so this can run on every open and every change.
    public static func notices(_ file: PDFFile) -> [DocumentNotice] {
        var out: [DocumentNotice] = []
        if file.wasRepaired {
            out.append(.init(kind: .repaired, text: L("This file was damaged and has been repaired. Save it to keep the repaired copy.")))
        }
        let cat = file.catalog
        let acro = file.dict(cat["AcroForm"])
        var fields = 0, sigs = 0
        func walk(_ arr: [PDFObject]?, depth: Int, ft: String?) {
            guard depth < 32 else { return }
            for f in arr ?? [] {
                guard let d = file.dict(f) else { continue }
                let t = d.name("FT") ?? ft
                if let kids = file.array(d["Kids"]), kids.contains(where: { file.dict($0)?["T"] != nil }) { walk(kids, depth: depth + 1, ft: t) }
                else { fields += 1; if t == "Sig", d["V"] != nil { sigs += 1 } }
            }
        }
        walk(file.array(acro?["Fields"]), depth: 0, ft: nil)
        if sigs > 0 {
            out.append(.init(kind: .signed, text: String(format: L("This document is signed (%d signatures). Changing its pages makes the signatures invalid; document properties are saved so they stay valid."), sigs)))
        }
        if let x = (try? file.streamData(cat["Metadata"] ?? .null)).map({ XMP.read(String(decoding: $0, as: UTF8.self)) }), let part = x.pdfaPart {
            out.append(.init(kind: .pdfa, text: String(format: L("This document claims PDF/A-%@ conformance (archive format). Changes may make it no longer conform."),
                                                      part + (x.pdfaConformance ?? "").lowercased())))
        }
        if acro?["XFA"] != nil, fields - sigs > 0 {
            out.append(.init(kind: .form, text: String(format: L("This document has %d form fields."), fields - sigs)))
        } else if acro?["XFA"] != nil {
            out.append(.init(kind: .xfa, text: L("This is a dynamic XFA form, which needs Adobe’s form engine; you may see a placeholder page instead of the form. Ask the sender for an ordinary PDF form.")))
        } else if fields - sigs > 0 {
            out.append(.init(kind: .form, text: String(format: L("This document has %d form fields."), fields - sigs)))
        }
        if let sec = file.security, sec.isAuthenticated, !sec.isOwner, !sec.permissions.isAll {
            let a = DocumentAnalysis.restrictionNames(sec.permissions)
            if !a.isEmpty {
                out.append(.init(kind: .restricted, text: String(format: L("The document’s permissions don’t allow: %@."), a.joined(separator: ", "))))
            }
        }
        let names = file.dict(cat["Names"])
        if names?["JavaScript"] != nil || cat["AA"] != nil || DocumentScripts.code(file, cat["OpenAction"]) != nil {
            out.append(.init(kind: .scripts, text: L("This document contains scripts. They never run in this app.")))
        }
        return out
    }
}
