import Foundation
import PDFKit

/// Why a file did or didn't open, with the message the user sees (T-A1.6, T-A1.7, T-A15.66).
public enum OpenCheck {
    public enum Result: Equatable {
        case ok
        /// Encrypted with an open password: ask for it. Never opened without it.
        case needsPassword
        case notPDF(kind: String)
        case empty
        case damaged
        case unreadable(String)
        /// Protected with a method other than passwords (e.g. certificates): named so the user knows why.
        case unsupportedProtection(String)
    }

    /// Looks at the first bytes, then asks PDFKit.
    public static func check(_ url: URL) -> Result {
        let data: Data
        do { data = try Data(contentsOf: url, options: .mappedIfSafe) } catch { return .unreadable(error.localizedDescription) }
        return check(data: data)
    }

    public static func check(data: Data) -> Result {
        if data.isEmpty { return .empty }
        let head = data.prefix(1024)
        guard head.range(of: Data("%PDF-".utf8)) != nil else { return .notPDF(kind: sniff(head)) }
        let doc = PDFDocument(data: data)
        if doc == nil || doc!.isLocked {
            do { _ = try PDFFile(data: data) } catch PDFError.unsupportedEncryption(let m) { return .unsupportedProtection(m) } catch {}
        }
        guard let doc else { return Repair.canRepair(data) ? .ok : .damaged }
        if doc.isEncrypted && doc.isLocked { return .needsPassword }
        if doc.pageCount == 0 { return .damaged }
        return .ok
    }

    static func sniff(_ head: Data) -> String {
        let b = [UInt8](head.prefix(8))
        if b.starts(with: [0x50, 0x4B, 0x03, 0x04]) { return L("a ZIP or Office document") }
        if b.starts(with: [0x89, 0x50, 0x4E, 0x47]) { return L("a PNG picture") }
        if b.starts(with: [0xFF, 0xD8, 0xFF]) { return L("a JPEG picture") }
        if b.starts(with: [0x25, 0x21, 0x50, 0x53]) { return L("a PostScript file") }
        if b.starts(with: [0xD0, 0xCF, 0x11, 0xE0]) { return L("an older Office document") }
        if String(data: head, encoding: .utf8) != nil { return L("a text file") }
        return L("not a PDF")
    }

    /// Who makes a security handler, from its name in the file.
    public static func protectionMaker(_ filter: String) -> String? {
        let f = filter.lowercased()
        if f.hasPrefix("fopn") || f.contains("fileopen") { return "FileOpen" }
        if f.contains("vitrium") { return "Vitrium" }
        if f.contains("microsoftirm") || f.contains("msrms") { return "Microsoft Rights Management" }
        if f == "adobe.aps" { return L("Adobe policy server") }
        if f.contains("locklizard") || f.hasPrefix("llz") { return "Locklizard" }
        return nil
    }
    public static func message(_ r: Result, name: String) -> (title: String, detail: String)? {
        switch r {
        case .ok, .needsPassword: return nil
        case .notPDF(let kind):
            return (String(format: L("“%@” isn’t a PDF"), name),
                    String(format: L("It looks like %@. You can open it with its usual app, or convert it to PDF with the Tools window."), kind))
        case .empty: return (String(format: L("“%@” is empty"), name), L("The file has no content."))
        case .damaged: return (String(format: L("“%@” is damaged"), name),
                               L("Its PDF structure can’t be read, and repairing it found no pages."))
        case .unsupportedProtection(let m):
            if m == "Adobe.PubSec" {
                return (String(format: L("“%@” can’t be opened"), name),
                        String(format: L("It is protected with %@."), L("certificate security (it opens only with the recipient’s digital ID)")))
            }
            // Other security handlers belong to other companies' software (T-A12.40): say whose, and what to do.
            let who = protectionMaker(m)
            let what = who.map { String(format: L("%@ protection (%@)"), $0, m) } ?? String(format: L("a protection method this app doesn’t support (%@)"), m)
            return (String(format: L("“%@” can’t be opened"), name),
                    String(format: L("It is protected with %@. Open it with the software its sender uses, or ask them for a copy without this protection."), what))
        case .unreadable(let why): return (String(format: L("“%@” can’t be opened"), name), why)
        }
    }
}
