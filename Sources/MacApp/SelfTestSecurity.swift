import AppKit
import PDFKit
import SwiftUI
import PDFToolboxCore

/// M3 self-tests: document properties, protection, permissions, notices, repair, the many-files tools and the
/// new settings. Everything goes through the recording gateway; files are written only in the test folder.
extension SelfTest {
    static func securityTests(_ dir: URL, _ gw: RecordingGateway) throws {
        try propertiesTests(dir, gw)
        try protectionTests(dir, gw)
        try noticeAndRepairTests(dir, gw)
        try manyFilesTests(dir, gw)
    }

    static func propertiesTests(_ dir: URL, _ gw: RecordingGateway) throws {
        let url = dir.appendingPathComponent("props.pdf")
        try richSample(url)
        let original = try Data(contentsOf: url)
        let (doc, wc) = try makeController(url)
        doc.undoManager?.groupsByEvent = false
        wc.showProperties(nil)
        guard let pw = wc.propertiesWindow else { check(false, "properties window opens"); return }
        let m = pw.model
        check(m.analysis?.pageCount == 5, "properties show the page count")
        check(m.analysis?.fonts.first?.name == "Helvetica", "fonts tab lists the font")
        m.metadata.title = "Field guide"
        m.metadata.keywords = ["birds", "spring"]
        m.metadata.custom = [.init(name: "Edition", value: "2")]
        m.viewer.layout = .twoPageRight
        m.viewer.pane = .bookmarks
        m.viewer.openPage = 2
        m.scripts.actions[.willPrint] = "console.println('x');"
        check(m.hasChanges, "edits are noticed")
        check(m.apply(), "apply the properties")
        let saved = try doc.data(ofType: "com.adobe.pdf")
        check(saved.prefix(original.count) == original as Data, "properties are appended: the original bytes are unchanged")
        let f = try PDFFile(data: saved)
        check(DocumentMetadata.read(f).title == "Field guide" && DocumentMetadata.read(f).custom.first?.value == "2", "title and custom property saved")
        check(XMP.read(DocumentMetadata.read(f).xmp ?? "").title == "Field guide", "XMP follows the title")
        check(ViewerSettings.read(f).layout == .twoPageRight && ViewerSettings.read(f).openPage == 2, "initial view saved")
        check(DocumentScripts.read(f).actions[.willPrint] != nil, "document action saved")
        check(PDFDocument(data: saved)?.documentAttributes?[PDFDocumentAttribute.titleAttribute] as? String == "Field guide", "macOS reads the new title")
        check(!m.hasChanges && m.metadata.title == "Field guide", "the window reloads after applying")
        doc.undoManager?.undo()
        check(DocumentMetadata.read(try doc.pdfFile()).title != "Field guide", "undo takes the properties back")
        doc.undoManager?.redo()
        // Raw XMP, delete all.
        m.reload()
        m.xmpText = "<x:xmpmeta xmlns:x=\"adobe:ns:meta/\"><broken"
        m.xmpEdited = true
        gw.log.removeAll()
        check(!m.apply() && gw.log.contains { $0.hasPrefix("alert") }, "malformed XMP is refused with a message")
        m.reload()
        m.deleteAll = true
        let deleted = m.apply(); check(try deleted && DocumentMetadata.read(doc.pdfFile()).title.isEmpty, "delete all metadata")
        // Report and statistics.
        check(m.analysis?.reportText().contains("COMPLIANCE CLAIMS") == true, "analysis report has its sections")
        m.computeSpace()
        check((m.space?.rows.count ?? 0) > 2, "space usage audit")
        // The SwiftUI views build.
        let host = NSHostingController(rootView: PropertiesView(model: m))
        for t in PropertiesModel.Tab.allCases { m.tab = t; host.view.frame = NSRect(x: 0, y: 0, width: 640, height: 560); host.view.layoutSubtreeIfNeeded() }
        check(true, "every properties tab lays out")
        pw.close()
        doc.close()
    }

    static func protectionTests(_ dir: URL, _ gw: RecordingGateway) throws {
        let url = dir.appendingPathComponent("protect.pdf")
        try samplePDF(pages: 3).write(to: url)
        let (doc, wc) = try makeController(url)
        doc.undoManager?.groupsByEvent = false
        // Protect: open password + restrictions + permissions password.
        var s = Protection.Settings(level: .aes256)
        s.permissions = PDFPermissions(printing: .none, changes: .none, copying: false)
        check(doc.changeDocument("Protect", newPassword: "boss") { f in
            try Protection.protect(f, name: "p", settings: s, userPassword: "open", ownerPassword: "boss", producer: AppInfo.producer)
        }, "protect the document")
        let saved = try doc.data(ofType: "com.adobe.pdf")
        let k = PDFDocument(data: saved)
        check(k?.isLocked == true && k?.unlock(withPassword: "open") == true && k?.allowsPrinting == false, "saved file needs the password and forbids printing")
        check(doc.pdf?.isLocked == false, "the open document stays usable")
        check(wc.validateDocumentItem(menuItem(#selector(DocumentWindowController.removeProtection(_:)))) == true, "Remove Protection is enabled")
        // Reopen as the user: printing is refused without the permissions password.
        let url2 = dir.appendingPathComponent("protected-copy.pdf")
        try saved.write(to: url2)
        let (d2, wc2) = try makeController(url2)
        gw.answers = ["open"]
        check(wc2.askPasswordIfNeeded(), "reopen with the password to open")
        check(wc2.viewer.infoBarKinds.contains(.restricted), "a bar says what the permissions forbid")
        gw.answers = [nil]
        check(!d2.allow("printing", { $0.canPrint }), "printing is refused without the permissions password")
        gw.answers = ["wrong", "boss"]
        check(d2.allow("printing", { $0.canPrint }), "the permissions password allows printing")
        check(d2.pdf?.allowsPrinting == true, "macOS lifts its restriction too")
        // Remove protection needs the permissions password (already given) and a confirmation.
        gw.buttonAnswers = [0]
        wc2.removeProtection(nil)
        check(PDFFile.isProtected(try d2.data(ofType: "com.adobe.pdf")) == false, "remove protection")
        d2.undoManager?.groupsByEvent = false
        d2.close()
        // Session passwords: a third copy opens without asking.
        let url3 = dir.appendingPathComponent("protected-copy-2.pdf")
        try saved.write(to: url3)
        let (d3, wc3) = try makeController(url3)
        gw.log.removeAll(); gw.answers = []
        check(wc3.askPasswordIfNeeded() && !gw.log.contains { $0.hasPrefix("ask") }, "a password typed earlier in this session is tried first")
        d3.close()
        // Unlocked as the user only: changing protection asks for the permissions password.
        let (d4, wc4) = try makeController(url3)
        AppModel.shared.settings.update { $0.trySessionPasswords = false }
        gw.answers = ["open"]
        _ = wc4.askPasswordIfNeeded()
        gw.answers = [nil]
        gw.log.removeAll()
        wc4.changeProtection(nil)
        check(gw.log.contains("ask Owner Password Required"), "changing protection asks for the permissions password")
        AppModel.shared.settings.update { $0.trySessionPasswords = true }
        d4.close()
        // The dialog builds for both a plain and a protected document.
        let host = NSHostingController(rootView: ProtectDialog(doc: doc, close: {}))
        host.view.frame = NSRect(x: 0, y: 0, width: 480, height: 600); host.view.layoutSubtreeIfNeeded()
        check(true, "the protect dialog lays out")
        doc.close()
    }

    static func menuItem(_ sel: Selector) -> NSMenuItem { NSMenuItem(title: "", action: sel, keyEquivalent: "") }

    static func noticeAndRepairTests(_ dir: URL, _ gw: RecordingGateway) throws {
        // A damaged file opens from a repaired copy, with a notice, and saving writes the clean copy.
        let sample = samplePDF(pages: 2)
        var bytes = [UInt8](sample)
        // Point startxref nowhere and blank out the cross-reference table keyword.
        if let r = sample.range(of: Data("startxref".utf8), options: .backwards) {
            for k in (r.upperBound + 1)..<min(r.upperBound + 5, bytes.count) where bytes[k] >= 48 && bytes[k] <= 57 { bytes[k] = 57 }
            if let x = sample.range(of: Data("xref".utf8), options: .backwards, in: 0..<r.lowerBound) { for k in x { bytes[k] = 0x20 } }
        }
        let url = dir.appendingPathComponent("damaged.pdf")
        try Data(bytes).write(to: url)
        let (doc, wc) = try makeController(url)
        check(doc.pageCount == 2, "a damaged file opens")
        if doc.wasRepaired {
            check(wc.viewer.infoBarKinds.contains(.repaired), "a bar says it was repaired")
            check((try? PDFFile(data: try doc.data(ofType: "com.adobe.pdf")))?.wasRepaired == false, "saving writes the repaired copy")
        } else {
            check(true, "macOS read the damaged file itself")
        }
        doc.close()
        // Scripts notice, and turning notices off.
        let s = dir.appendingPathComponent("scripted.pdf")
        try richSample(s)
        let (d2, w2) = try makeController(s)
        d2.undoManager?.groupsByEvent = false
        var sc = DocumentScripts(); sc.scripts = [.init(name: "a", code: "1;")]
        var ch = DocumentChanges(); ch.scripts = sc
        d2.changeDocument("Scripts") { try DocumentEditor.apply(ch, to: $0, name: "s", producer: AppInfo.producer) }
        check(w2.viewer.infoBarKinds.contains(.scripts), "a bar says the document has scripts")
        AppModel.shared.settings.update { $0.showDocumentNotices = false }
        w2.refreshNotices()
        check(w2.viewer.infoBarKinds.isEmpty, "notices can be turned off")
        AppModel.shared.settings.update { $0.showDocumentNotices = true }
        d2.close()
        // Unsupported protection is named.
        let pub = "%PDF-1.6\n1 0 obj << /Type /Catalog /Pages 2 0 R >> endobj\n2 0 obj << /Type /Pages /Kids [] /Count 0 >> endobj\n3 0 obj << /Filter /Adobe.PubSec /V 4 /R 4 >> endobj\ntrailer << /Root 1 0 R /Encrypt 3 0 R /ID [<00><00>] >>\n%%EOF\n"
        let r = OpenCheck.check(data: Data(pub.utf8))
        check(r == .unsupportedProtection("Adobe.PubSec") && OpenCheck.message(r, name: "x")?.detail.contains("certificate") == true, "certificate-protected files say why they can’t open")
    }

    static func manyFilesTests(_ dir: URL, _ gw: RecordingGateway) throws {
        let sub = dir.appendingPathComponent("many")
        try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
        var urls: [URL] = []
        for i in 1...3 {
            let u = sub.appendingPathComponent("file\(i).pdf")
            try samplePDF(pages: i).write(to: u)
            urls.append(u)
        }
        AppModel.shared.settings.update { $0.output.folder = .besideOriginal }
        let sec = FileSecurityModel()
        sec.add(urls)
        sec.user = "pw"
        let written = sec.run()
        check(written.count == 3 && written.allSatisfy { $0.lastPathComponent.contains("locked") }, "protect three files at once")
        check(written.allSatisfy { PDFDocument(url: $0)?.isLocked == true }, "each result needs the password")
        check(urls.allSatisfy { PDFDocument(url: $0)?.isLocked == false }, "originals are untouched")
        let un = FileSecurityModel()
        un.mode = .unlock
        gw.answers = ["pw", "pw", "pw"]
        un.add(written)
        let unlocked = un.run()
        check(unlocked.count == 3 && unlocked.allSatisfy { PDFDocument(url: $0)?.isEncrypted == false }, "unlock them with their password")
        let none = FileSecurityModel(); none.mode = .unlock
        gw.answers = [nil]
        none.add([written[0]])
        check(none.items.isEmpty, "a file isn’t unlocked without its password")

        // Metadata table and renaming.
        var ch = DocumentChanges(); var m = DocumentMetadata(); m.title = "Spring Report"; ch.metadata = m
        let titled = try DocumentEditor.apply(ch, to: try PDFFile(data: Data(contentsOf: urls[0])), name: "a", producer: "t")
        try titled.write(to: urls[0])
        let mt = MetadataTableModel()
        mt.add(Array(urls.prefix(2)))
        check(mt.rows.count == 2 && mt.tsv.hasPrefix("File name\tTitle"), "metadata table with a header row")
        check(mt.tsv.contains("Spring Report"), "the table holds the titles")
        mt.useFirstLine = false
        // The second sample's title is "Self-test sample".
        check(mt.renameToTitles() == 2 && FileManager.default.fileExists(atPath: sub.appendingPathComponent("Spring Report.pdf").path)
              && FileManager.default.fileExists(atPath: sub.appendingPathComponent("Self-test sample.pdf").path), "rename files to their titles")
        check(!FileManager.default.fileExists(atPath: urls[0].path) && FileManager.default.fileExists(atPath: urls[2].path), "only the listed files are renamed")
    }
}

extension PDFFile {
    static func isProtected(_ data: Data) -> Bool { (try? PDFFile(data: data))?.security != nil }
}
