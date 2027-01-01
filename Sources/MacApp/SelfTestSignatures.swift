import AppKit
import PDFKit
import PDFToolboxCore

/// Self-tests for M6: hand signatures, digital IDs, signing and certifying with certificates, timestamps, checking.
/// The keychain and timestamp servers are never used: IDs are made here, and a stand-in server answers.
extension SelfTest {
    static func signatureTests(_ dir: URL, _ gw: RecordingGateway) throws {
        try handSignatureTests(dir, gw)
        try digitalIDTests(dir, gw)
        try certificateSigningTests(dir, gw)
        try longTermValidationTests(dir, gw)
        try signatureExtrasTests(dir, gw)
    }

    /// Changes since signing in the pane, Validate All, Clear All, expiry text.
    static func signatureExtrasTests(_ dir: URL, _ gw: RecordingGateway) throws {
        let id = try DigitalID.makeSelfSigned(DigitalID.Request(name: "Extras Signer", email: "x@example.test"))
        let src = try PDFFile(data: samplePDF(pages: 2))
        var once = try PDFFile(data: PDFSigner.sign(src, with: id, SignatureRequest(placement: .invisible)))
        // A comment added later, in an incremental update.
        let u = try PDFIncrementalUpdate(file: once)
        var pd = once.pages[1].dict
        let a = u.add(.dict(PDFDict([("Type", .name("Annot")), ("Subtype", .name("Text")), ("Rect", .array([.int(10), .int(10), .int(30), .int(30)]))])))
        pd["Annots"] = .array([.ref(a)])
        u.replace(once.pages[1].ref!, with: .dict(pd))
        once = try PDFFile(data: u.data())
        let twice = try PDFSigner.sign(once, with: id, SignatureRequest(placement: .invisible))
        let url = dir.appendingPathComponent("extras.pdf")
        try twice.write(to: url)
        AppModel.shared.digitalIDs.trust(id.certificate)
        let (doc, wc) = try makeController(url)
        gw.buttonAnswers = [1]
        let b = gw.log.count
        wc.validateAllSignatures(nil)
        check(gw.log.dropFirst(b).contains("alert Validate all signatures?"), "Validate All asks first, as it can take a while")
        gw.buttonAnswers = [0]
        wc.validateAllSignatures(nil)
        let first = wc.signatures.signed.first
        check(first?.changes?.changes.contains { $0.kind == .annotationAdded && $0.page == 1 } == true, "the changes after a signature are listed by kind and page")
        check(first?.changes?.changes.contains { $0.kind == .signatureFieldAdded } == true && first?.status == .valid, "a later comment and signature leave an approval signature valid")
        check(first?.statusText == L("Valid: signed by a trusted identity; the changes made since are allowed"), "the status says the changes since are allowed")

        gw.buttonAnswers = [0]
        wc.clearAllSignatures(nil)
        check(wc.signatures.signed.isEmpty && wc.signatures.infos.count == 2, "Clear All Signatures empties every signature field with one question")
        let bars = wc.viewer.infoStack.arrangedSubviews.compactMap { $0.accessibilityLabel() }
        check(bars.contains(String(format: L("This document has %d signature fields to sign."), 2)), "empty signature fields bring a bar offering to sign")
        let c = gw.log.count
        wc.clearAllSignatures(nil)
        check(gw.log.dropFirst(c).contains("alert No signatures to clear"), "with nothing to clear, it says so")
        AppModel.shared.digitalIDs.untrust(id.certificate)

        // Profiles keep the dialog's choices.
        let m = SignModel(mode: .sign, entries: AppModel.shared.digitalIDs.signingEntries(), placement: .invisible, fields: [], s: AppModel.shared.settings.settings.signatures)
        m.reason = "Profile reason"; m.layout = .textOnly; m.timestampURL = "http://tsa.example.test"
        m.saveProfile("Work")
        let m2 = SignModel(mode: .sign, entries: m.entries, placement: .invisible, fields: [], s: AppModel.shared.settings.settings.signatures)
        m2.reason = ""
        if let p = AppModel.shared.settings.settings.signatures.profiles.first(where: { $0.name == "Work" }) { m2.apply(p) }
        check(m2.reason == "Profile reason" && m2.layout == .textOnly && m2.timestampURL == "http://tsa.example.test", "a signing profile brings back the reason, appearance and timestamp server")
        AppModel.shared.settings.update { $0.signatures.profiles = [] }

        // Content that could change what is shown is listed before signing.
        let risky = dir.appendingPathComponent("risky.pdf")
        var mp = MiniPDF()
        let page = mp.reserve(), pages = mp.reserve(), cat = mp.reserve(), js = mp.reserve()
        mp.set(js, "<< /S /JavaScript /JS (app.alert(1)) >>")
        mp.set(page, "<< /Type /Page /Parent \(pages) 0 R /MediaBox [0 0 300 300] >>")
        mp.set(pages, "<< /Type /Pages /Kids [\(page) 0 R] /Count 1 >>")
        mp.set(cat, "<< /Type /Catalog /Pages \(pages) 0 R /OpenAction \(js) 0 R >>")
        try mp.data(root: cat).write(to: risky)
        let (rdoc, rwc) = try makeController(risky)
        check(SigningReview.items(try rdoc.pdfFile()).first?.title == L("Scripts, which can change what the document shows"), "scripts are found before signing")
        gw.buttonAnswers = [1]
        let r0 = gw.log.count
        rwc.certifyDocument(nil)
        check(gw.log.dropFirst(r0).contains("alert Review the document before certifying") && rwc.signatures.pending == nil, "certifying first lists what could change, and can be cancelled")
        rdoc.close()

        check(DigitalIDsView.expiry(id.certificate, now: id.certificate.notAfter.addingTimeInterval(-86400)).hasPrefix(String(format: L("Expires soon (%@)"), "").dropLast()),
              "an ID within 30 days of expiry says “Expires soon”")
        check(DigitalIDsView.expiry(id.certificate, now: id.certificate.notAfter.addingTimeInterval(86400)).hasPrefix(String(format: L("Expired %@"), "").trimmingCharacters(in: .whitespaces)),
              "an expired ID says so")
        doc.close()
    }

    /// An ID from a (stand-in) certificate authority: signing asks the authority's OCSP server, and keeps its answer.
    static func longTermValidationTests(_ dir: URL, _ gw: RecordingGateway) throws {
        let store = AppModel.shared.digitalIDs
        let root = try DigitalID.makeSelfSignedCA(DigitalID.Request(name: "Stand-in Root CA", email: "ca@example.test"))
        let leaf = try DigitalID.issue(DigitalID.Request(name: "Authority Signer", email: "as@example.test"), by: root,
                                       ocspURL: "http://ocsp.example.test", crlURL: "http://crl.example.test/root.crl")
        store.sessionIDs = [leaf]
        AppModel.shared.settings.update { $0.signatures.defaultID = "session:" + leaf.certificate.sha256Fingerprint; $0.signatures.embedRevocation = true; $0.signatures.allowedTimestampHosts = [] }
        store.trust(root.certificate)
        var served: [String] = []
        gw.postResponder = { u, _ in
            served.append(u.host ?? "")
            return Result { try Revocation.makeTestOCSPResponse(for: leaf.certificate, by: root) }
        }
        let url = dir.appendingPathComponent("ltv.pdf")
        try samplePDF(pages: 1).write(to: url)
        let (doc, wc) = try makeController(url)
        gw.buttonAnswers = [1]
        wc.signWithCertificate(nil)
        guard let m = wc.signatures.pending else { check(false, "the sign dialog opens"); return }
        check(m.entry?.certificate == leaf.certificate, "an ID from an authority can sign")
        m.timestampURL = ""
        gw.saveAnswers = [dir.appendingPathComponent("ltv-signed.pdf")]; gw.buttonAnswers = [0]
        let b = gw.log.count
        var saved: URL?
        wc.finishSigning(m) { saved = $0 }
        check(gw.log.dropFirst(b).contains("alert Check the certificates with their authorities?"), "contacting the authority's servers is asked first")
        check(served == ["ocsp.example.test"], "the certificate's OCSP server is asked about it")
        let info = wc.signatures.signed.first
        check(saved != nil && info?.revocation == .good && info?.hasRevocationData == true, "the authority's answer is kept in the document (long-term validation)")
        check(info?.status == .valid && info?.integrity == .intact, "with the root trusted, the signature is valid and intact")

        // Adding it later, to a document that has the signature already, asks the servers again (now allowed).
        served = []
        gw.saveAnswers = [dir.appendingPathComponent("ltv-again.pdf")]
        wc.addLTVInfo(done: { saved = $0 })
        check(served == ["ocsp.example.test"] && saved != nil && wc.signatures.signed.first?.integrity == .intact,
              "Add Long-Term Validation Info refreshes the answers without breaking the signature")
        gw.postResponder = nil
        store.untrust(root.certificate)
        store.sessionIDs = []
        doc.close()
    }

    static func handSignatureTests(_ dir: URL, _ gw: RecordingGateway) throws {
        let drawn = try HandSignatureLibrary.drawn([[CGPoint(x: 10, y: 40), CGPoint(x: 60, y: 10), CGPoint(x: 110, y: 45)], [CGPoint(x: 130, y: 30)]], color: .black)
        let size = StampLibrary.pageSize(drawn) ?? .zero
        check(size.width > 100 && size.width < 140 && size.height > 30 && size.height < 60, "a drawn signature becomes a picture cropped to its strokes")
        check((try? HandSignatureLibrary.drawn([], color: .black)) == nil, "an empty drawing can't be saved")
        let typed = try HandSignatureLibrary.typed("Ada Lovelace", font: "SnellRoundhand", color: .blue)
        check((StampLibrary.pageSize(typed)?.width ?? 0) > 100, "a typed signature is drawn in a handwriting font")

        // A scanned signature: dark ink on white paper; the white goes clear and the picture is cropped to the ink.
        let img = NSImage(size: NSSize(width: 200, height: 100), flipped: false) { r in
            NSColor.white.setFill(); r.fill(); NSColor.black.setFill(); NSRect(x: 50, y: 40, width: 100, height: 10).fill(); return true
        }
        let png = NSBitmapImageRep(data: img.tiffRepresentation!)!.representation(using: .png, properties: [:])!
        let pic = try HandSignatureLibrary.picture(png)
        let ps = StampLibrary.pageSize(pic) ?? .zero
        check(ps.width < 130 && ps.height < 30, "a picture of a signature is cropped to its ink")

        let lib = AppModel.shared.handSignatures
        for e in lib.entries { try lib.remove(e.id) }
        let url = dir.appendingPathComponent("hand.pdf")
        try samplePDF(pages: 2).write(to: url)
        let (doc, wc) = try makeController(url)
        let m = HandSignatureModel(kind: .signature)
        m.tab = .type; m.text = "Ada Lovelace"; m.useForCertificates = true
        let e = wc.newHandSignature(.signature, given: m)
        check(e != nil && lib.signatures.count == 1, "Sign › Add My Signature saves a typed signature in the library")
        check(AppModel.shared.settings.settings.signatures.appearanceSignature == e?.id, "a signature can be chosen as the picture of certificate signatures")
        wc.placeHandSignature(nil)
        if case .hand(let id) = wc.comments.stamp { check(id == e?.id && wc.comments.tool == .stamp, "with one signature saved, it is ready to place at once") }
        else { check(false, "with one signature saved, it is ready to place at once") }
        let a = wc.comments.stampAnnotation(page: 0, at: CGPoint(x: 300, y: 200), size: nil)
        check(abs(a.rect.width - 150) < 0.5 && a.stampPDF != nil && a.subject == L("Signature"), "a click places the signature 150 pt wide, as a picture")
        _ = wc.comments.commit(L("Add Comment"), upserts: [a])
        check(wc.comments.all.contains { $0.id == a.id }, "the placed signature can be moved, resized and undone like a comment")

        let m2 = HandSignatureModel(kind: .signature)
        m2.tab = .draw; m2.strokes = [[CGPoint(x: 0, y: 0), CGPoint(x: 40, y: 20)]]
        wc.newHandSignature(.signature, given: m2)
        wc.placeHandSignature(nil)
        check((wc.handMenuForTest?.items.filter { $0.action == #selector(DocumentWindowController.placeChosenHand(_:)) }.count ?? 0) == 2,
              "with several signatures saved, a menu offers each with its picture")
        let mi = HandSignatureModel(kind: .initials)
        check(mi.text == NSFullUserName().split(separator: " ").compactMap { $0.first.map(String.init) }.joined(), "initials are suggested from the user's name")
        mi.tab = .type
        wc.newHandSignature(.initials, given: mi)
        wc.placeHandInitials(nil)
        check(abs(wc.comments.stampAnnotation(page: 0, at: CGPoint(x: 100, y: 100), size: nil).rect.width - 60) < 0.5, "initials are placed 60 pt wide")
        wc.comments.setTool(nil)
        check(AppModel.shared.handSignatures.picture(named: e!.id) != nil, "the library gives a signature's picture for certificate signatures")

        // A one-time signature is placed once, then forgotten.
        let once = HandSignatureModel(kind: .signature)
        once.tab = .type; once.keep = false
        let oe = wc.newHandSignature(.signature, given: once)
        check(oe?.oneTime == true && !lib.of(.signature).contains { $0.id == oe?.id }, "a one-time signature isn't offered with the saved ones")
        wc.armHand(oe!.id)
        let oa = wc.comments.stampAnnotation(page: 0, at: CGPoint(x: 200, y: 300), size: nil)
        check(oa.stampPDF != nil && !lib.entries.contains { $0.id == oe?.id }, "a one-time signature is forgotten once placed")
        check(oa.contents.isEmpty == false, "a placed signature has a description for screen readers")

        // A company stamp is a third kind, placed 120 pt wide.
        let st = HandSignatureModel(kind: .stamp)
        check(st.tab == .picture, "a company stamp starts from a picture")
        st.picture = png
        let se = wc.newHandSignature(.stamp, given: st)
        wc.placeCompanyStamp(nil)
        check(se != nil && abs(wc.comments.stampAnnotation(page: 0, at: CGPoint(x: 100, y: 100), size: nil).rect.width - 120) < 0.5, "Add Company Stamp places the stamp 120 pt wide")
        wc.comments.setTool(nil)

        // Moving signatures to another Mac.
        let file = dir.appendingPathComponent("My Signatures.gpdfsignatures")
        gw.saveAnswers = [file]
        HandSignatureManager.export()
        let count = lib.entries.count
        for x in lib.entries { try lib.remove(x.id) }
        gw.chooseAnswers = [[file]]
        HandSignatureManager.importFile()
        check(lib.entries.count == count && gw.log.last == "alert " + String(format: L("%d signatures imported"), count), "saved signatures can be exported and imported on another Mac")
        gw.chooseAnswers = [[file]]
        HandSignatureManager.importFile()
        check(lib.entries.count == count, "importing the same file again adds nothing twice")
        doc.close()
    }

    static func digitalIDTests(_ dir: URL, _ gw: RecordingGateway) throws {
        let store = AppModel.shared.digitalIDs
        let url = dir.appendingPathComponent("ids.pdf")
        try samplePDF(pages: 1).write(to: url)
        let (doc, wc) = try makeController(url)

        let bad = CreateIDModel(); bad.name = "Test Signer"; bad.email = "nobody"; bad.password = "secret1"; bad.confirm = "secret1"
        check(bad.problem != nil, "a new ID needs a real e-mail address")
        bad.email = "signer@example.test"; bad.confirm = "other"
        check(bad.problem != nil, "the password must be typed twice the same")
        bad.confirm = "secret1"; bad.country = "GBR"
        check(bad.problem != nil, "the country is a two-letter code")
        bad.country = "gb"
        check(bad.problem == nil, "a complete form can make an ID")

        let p12 = dir.appendingPathComponent("Test Signer.p12")
        gw.saveAnswers = [p12]
        let id = wc.createDigitalID(bad)
        check(id != nil && FileManager.default.fileExists(atPath: p12.path), "Create Digital ID saves an ID file protected by the password")
        check(id?.certificate.subject.value(OID.country) == "GB" && id?.certificate.isSelfSigned == true, "the ID holds the details typed, and is self-signed")
        check(store.signingEntries().first?.key == "file:" + p12.path, "a new ID becomes the default for signing")

        let session = CreateIDModel(); session.name = "Session Person"; session.email = "s@example.test"; session.saveToFile = false; session.ecdsa = true
        check(wc.createDigitalID(session) != nil && store.sessionIDs.count == 1, "an ID can be kept for this session only, with no file")
        store.remove(store.entries().first { if case .session = $0.storage { return true } else { return false } }!)
        check(store.sessionIDs.isEmpty, "an ID can be removed from the list")

        // Adding an ID file asks for its password again until it is right.
        let copy = dir.appendingPathComponent("copy.pfx")
        try FileManager.default.copyItem(at: p12, to: copy)
        let asked = gw.log.count
        gw.answers = ["wrong", "secret1"]
        check(wc.addIDFile(copy), "Add ID File adds a .pfx after its password")
        check(gw.log.dropFirst(asked).filter { $0 == "ask Add Digital ID" }.count == 2, "a wrong password is asked again")
        store.remove(store.entries().first { $0.key == "file:" + copy.path }!)

        let cer = dir.appendingPathComponent("me.cer")
        gw.saveAnswers = [cer]
        CertificateView.export(id!.certificate)
        check(DigitalIDStore.certificate(from: (try? Data(contentsOf: cer)) ?? Data()) == id!.certificate, "Export Certificate saves only the public certificate")
        check(SettingsView.duration(1800) == String(format: L("%d minutes"), 30) && SettingsView.duration(-1) == L("Until the app quits"),
              "the password can be remembered for a time chosen from a list")
        doc.close()
    }

    static func certificateSigningTests(_ dir: URL, _ gw: RecordingGateway) throws {
        let store = AppModel.shared.digitalIDs
        guard let entry = store.signingEntries().first else { check(false, "an ID to sign with"); return }
        AppModel.shared.settings.update { $0.signatures.saveSignedAsCopy = true; $0.signatures.passwordSeconds = 0; $0.signatures.allowedTimestampHosts = [] }
        let url = dir.appendingPathComponent("contract.pdf")
        try samplePDF(pages: 2).write(to: url)
        var (doc, wc) = try makeController(url)

        // Invisible signature: no fields, so the user picks where it goes.
        gw.buttonAnswers = [1]
        wc.signWithCertificate(nil)
        guard let m = wc.signatures.pending else { check(false, "the sign dialog opens"); return }
        check(m.placement == .invisible && m.entry?.key == entry.key, "with no signature field, an invisible signature can be chosen")
        m.reason = "I approve this document"; m.timestampURL = ""
        let signed1 = dir.appendingPathComponent("contract-signed.pdf")
        gw.saveAnswers = [signed1]; gw.answers = ["secret1"]
        var saved: URL?
        let asked = gw.log.count
        wc.finishSigning(m) { saved = $0 }
        check(saved == signed1 && FileManager.default.fileExists(atPath: signed1.path), "signing saves a signed copy, keeping the original")
        check(gw.log.dropFirst(asked).contains("ask Digital ID Password"), "the ID file's password is asked when signing")
        check(doc.fileURL == signed1, "the window shows the signed copy")
        check(wc.signatures.signed.count == 1 && wc.signatures.signed[0].integrity == .intact, "the new signature checks as intact")
        check(wc.signatures.signed[0].status == .validUnknownSigner && wc.signatures.barText?.contains(L("isn’t verified")) == true,
              "a self-signed signer shows as not verified until trusted")
        check(wc.signatures.signed[0].reason == "I approve this document", "the reason is kept in the signature")
        check(AppModel.shared.settings.settings.signatures.reasons.first == "I approve this document", "a new reason is remembered for next time")
        check(wc.sidebar.pane == .signatures, "the Signatures pane opens after signing")

        gw.buttonAnswers = [0]
        wc.trustSigner(wc.signatures.signed[0])
        check(wc.signatures.signed[0].status == .valid && wc.signatures.barText == L("Signed and all signatures are valid."), "trusting the signer's certificate makes the signature valid")

        // Certifying is refused once a document is signed.
        let before = gw.log.count
        wc.certifyDocument(nil)
        check(gw.log.dropFirst(before).contains("alert This document can’t be certified") && wc.signatures.pending == nil, "only the first signature can certify")

        // A second signature in a new box, with a timestamp from a server.
        let tsa = try DigitalID.makeSelfSigned(DigitalID.Request(name: "Stand-in Timestamp Authority", email: "tsa@example.test"))
        gw.postResponder = { _, body in Result { try CMS.makeTestTimestampResponse(toRequest: body, by: tsa) } }
        gw.buttonAnswers = [0]
        wc.signWithCertificate(nil)
        check(wc.viewer.pdfView.hasAreaRequest, "Drag a New Box waits for a box on the page")
        let page = wc.viewer.pdfView.document!.page(at: 1)!
        gw.buttonAnswers = [1]
        wc.viewer.pdfView.answerAreaRequest(page, CGRect(x: 40, y: 40, width: 20, height: 10))
        check(gw.log.last == "alert The signature box is very small" && wc.signatures.pending == nil, "a very small box is warned about and can be dragged again")
        gw.buttonAnswers = [0]
        wc.signWithCertificate(nil)
        wc.viewer.pdfView.answerAreaRequest(page, CGRect(x: 350, y: 40, width: 200, height: 60))
        guard let m2 = wc.signatures.pending else { check(false, "the sign dialog opens for the box"); return }
        if case .newBox(let p, let r) = m2.placement { check(p == 1 && r.width == 200, "the box is on the page it was dragged on") } else { check(false, "the box is on the page it was dragged on") }
        m2.timestampURL = "http://tsa.example.test"
        let signed2 = dir.appendingPathComponent("contract-signed-2.pdf")
        gw.saveAnswers = [signed2]; gw.answers = ["secret1"]; gw.buttonAnswers = [0]
        let b2 = gw.log.count
        wc.finishSigning(m2) { saved = $0 }
        check(gw.log.dropFirst(b2).contains("alert Contact the timestamp server tsa.example.test?") && gw.log.dropFirst(b2).contains("post tsa.example.test"),
              "the first use of a timestamp server is asked, then only a fingerprint is sent to it")
        check(AppModel.shared.settings.settings.signatures.allowedTimestampHosts == ["tsa.example.test"], "an allowed server isn't asked about again")
        let s2 = wc.signatures.signed
        check(saved == signed2 && s2.count == 2, "a second signature is added after the first")
        check(s2.last?.timestampTime != nil && s2.last?.timestampValid == true, "the second signature carries the server's timestamp")
        check(s2.first?.coversWholeFile == false && s2.first?.integrity == .intact, "the first signature stays intact, covering the earlier version")
        check(s2.last?.page == 1 && s2.last?.isVisible == true, "the visible signature is on the chosen page")

        // The version the first signature covers opens read-only.
        let v = gw.log.count
        wc.viewSignedVersion(s2[0])
        check(gw.log.dropFirst(v).contains { $0.hasPrefix("after-saving open") && $0.contains("signed version") }, "View Signed Version opens the document as it was signed")

        // A document timestamp at the end.
        AppModel.shared.settings.update { $0.signatures.timestampURL = "http://tsa.example.test" }
        let signed3 = dir.appendingPathComponent("contract-stamped.pdf")
        gw.saveAnswers = [signed3]
        wc.timestampDocument(done: { saved = $0 })
        check(saved == signed3 && wc.signatures.signed.last?.isDocumentTimestamp == true, "Add Document Timestamp adds a timestamp over the whole document")
        check(wc.signatures.signed.dropLast().allSatisfy { $0.integrity == .intact }, "earlier signatures stay intact after the timestamp")

        // Clearing a signature (it was the last real one before the timestamp, which then no longer covers the file).
        let name = wc.signatures.signed[1].fieldName
        gw.buttonAnswers = [0]
        wc.clearSignature(name)
        check(wc.signatures.infos.first { $0.fieldName == name }?.isSigned == false, "Clear Signature empties the field so it can be signed again")
        doc.close()

        // Certifying a fresh document, then the bar says who certified it.
        let url2 = dir.appendingPathComponent("policy.pdf")
        try samplePDF(pages: 1).write(to: url2)
        (doc, wc) = try makeController(url2)
        gw.postResponder = nil
        gw.buttonAnswers = [1]
        wc.certifyDocument(nil)
        guard let m3 = wc.signatures.pending else { check(false, "the certify dialog opens"); return }
        check(m3.mode == .certify, "Certify Document opens the dialog in certify mode")
        m3.certify = .formFillingAndComments; m3.timestampURL = ""
        let cert1 = dir.appendingPathComponent("policy-certified.pdf")
        gw.saveAnswers = [cert1]; gw.answers = ["secret1"]
        wc.finishSigning(m3) { saved = $0 }
        check(wc.signatures.signed.first?.certification == 3, "the certification level is kept")
        check(wc.signatures.barText?.hasPrefix(String(format: L("Certified by %@."), entry.certificate.name)) == true, "the bar names who certified the document")

        // The password can be remembered for a while.
        AppModel.shared.settings.update { $0.signatures.passwordSeconds = 300 }
        store.forgetPasswords()
        gw.answers = ["secret1"]
        _ = try store.unlock(entry)
        let u = gw.log.count
        check(try store.unlock(entry) != nil && !gw.log.dropFirst(u).contains("ask Digital ID Password"), "a remembered password isn't asked again")
        store.forgetPasswords()
        doc.close()
    }
}
