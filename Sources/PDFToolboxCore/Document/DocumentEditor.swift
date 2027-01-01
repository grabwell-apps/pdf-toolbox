import Foundation

/// Changes to a document's description, initial view and scripts.
public struct DocumentChanges {
    public var metadata: DocumentMetadata?
    /// Remove the information dictionary and the XMP metadata (T-A11.14).
    public var deleteAllMetadata = false
    public var viewer: ViewerSettings?
    public var scripts: DocumentScripts?
    /// Replace the XMP packet as typed (T-A11.13); empty = delete it. Must be well-formed XML.
    public var rawXMP: String?
    /// Set the modification date to now unless the date itself was edited.
    public var touchModified = true
    public init() {}
    public var isEmpty: Bool { metadata == nil && !deleteAllMetadata && viewer == nil && scripts == nil && rawXMP == nil }
}

/// Writes document-level changes as an incremental update, so the pages and any signatures stay byte for byte
/// as they were (T-A15.35). A damaged file is rewritten first. Needs permission to change the document, or the
/// permissions password.
public enum DocumentEditor {
    public static func apply(_ ch: DocumentChanges, to file: PDFFile, name: String, producer: String) throws -> Data {
        if file.needsPassword { throw PageToolError.needsPassword(name) }
        if let sec = file.security, !sec.isOwner, !sec.canModify { throw PageToolError.notAllowed(name, "changing its document properties") }
        var f = file
        if !(try PDFIncrementalUpdate(file: file)).canAppend {
            var o = PageJob.Options(); o.primary = file
            let fixed = try PDFFile(data: PageJob(producer: producer).write((0..<file.pageCount).map { OutPage(file, $0) }, options: o))
            guard fixed.unlock(like: file) else { throw PageToolError.invalid("The repaired file could not be reopened.") }
            f = fixed
        }
        let u = try PDFIncrementalUpdate(file: f)
        guard let catRef = f.catalogRef else { throw PDFError.noTrailer }
        let originalCatalog = f.catalog
        var cat = originalCatalog

        if ch.deleteAllMetadata {
            if let r = f.trailer["Info"]?.refValue { u.replace(r, with: .dict(PDFDict())) }
            cat["Metadata"] = nil
        } else if var m = ch.metadata {
            let before = DocumentMetadata.read(f)
            if ch.touchModified, m.modified == before.modified { m.modified = Date() }
            let info = m.infoDictionary()
            if let r = f.trailer["Info"]?.refValue { u.replace(r, with: .dict(info)) }
            else { u.trailerChanges["Info"] = .ref(u.add(.dict(info))) }
            if m.xmp == nil { m.xmp = before.xmp }
            let packet = Data(m.xmpPacket().utf8)
            let stream = PDFObject.stream(PDFDict([("Type", .name("Metadata")), ("Subtype", .name("XML"))]), packet)
            if let r = originalCatalog["Metadata"]?.refValue { u.replace(r, with: stream) }
            else { cat["Metadata"] = .ref(u.add(stream)) }
        }
        if let raw = ch.rawXMP {
            if raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { cat["Metadata"] = nil }
            else {
                guard (try? XMLDocument(xmlString: raw, options: [])) != nil else { throw PageToolError.invalid(L("The XMP text isn’t well-formed XML.")) }
                let stream = PDFObject.stream(PDFDict([("Type", .name("Metadata")), ("Subtype", .name("XML"))]), Data(raw.utf8))
                if let r = originalCatalog["Metadata"]?.refValue, ch.metadata == nil { u.replace(r, with: stream) }
                else { cat["Metadata"] = .ref(u.add(stream)) }
            }
        }
        if let v = ch.viewer { cat = v.apply(to: cat, file: f) }
        if let s = ch.scripts { cat = s.apply(to: cat, file: f, add: { u.add($0) }) }
        if cat != originalCatalog { u.replace(catRef, with: .dict(cat)) }
        if u.isEmpty { return Data(f.bytes) }
        return u.data()
    }
}
