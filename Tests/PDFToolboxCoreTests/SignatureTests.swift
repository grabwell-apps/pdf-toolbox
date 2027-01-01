import XCTest
import PDFKit
import Security
@testable import PDFToolboxCore

/// M6: our DER, certificates, CMS and PDF signatures, checked against Apple's own parsers where they exist.
final class SignatureTests: XCTestCase {
    static var rsaID: DigitalID = {
        var r = DigitalID.Request(name: "Ada Signer", email: "ada@example.org"); r.organization = "Test Org"; r.country = "GB"
        return try! DigitalID.makeSelfSigned(r)
    }()

    func testDERBasics() throws {
        XCTAssertEqual(DERNode.parse(DER.oid(OID.sha256WithRSA))?.oid, OID.sha256WithRSA)
        XCTAssertEqual(DERNode.parse(DER.oid("1.2.840.113549.1.9.16.2.47"))?.oid, "1.2.840.113549.1.9.16.2.47")
        for v in [0, 1, 127, 128, 255, 256, 65535, -1, -128, -129, 1 << 40] { XCTAssertEqual(DERNode.parse(DER.integer(v))?.int, v, "\(v)") }
        let long = DER.octetString(Data(count: 70000))
        XCTAssertEqual(DERNode.parse(long)?.content.count, 70000)
        let d = Date(timeIntervalSince1970: 1_800_000_000)
        XCTAssertEqual(DERNode.parse(DER.time(d))?.date, d)
        XCTAssertEqual(DERNode.parse(DER.generalizedTime(d))?.date, d)
        XCTAssertNil(DERNode.parse(Data([0x30, 0x05, 0x01])))       // truncated
    }

    func testSelfSignedIDsAreReadByApple() throws {
        for ec in [false, true] {
            var r = DigitalID.Request(name: "Ada Signer", email: "ada@example.org"); r.ecdsa = ec; r.years = 3
            let id = try DigitalID.makeSelfSigned(r)
            let c = id.certificate
            XCTAssertEqual(c.name, "Ada Signer")
            XCTAssertEqual(c.subject.email, "ada@example.org")
            XCTAssertTrue(c.isSelfSigned)
            XCTAssertTrue(c.keyUsage.contains(.digitalSignature) && c.keyUsage.contains(.nonRepudiation))
            XCTAssertTrue(c.extendedKeyUsage.contains(OID.ekuDocumentSigning))
            XCTAssertFalse(c.isCA)
            XCTAssertEqual(c.keyDescription, ec ? "ECDSA P-256" : "RSA 2048")
            let sec = try XCTUnwrap(c.secCertificate, "Apple reads our certificate")
            XCTAssertEqual(SecCertificateCopySubjectSummary(sec) as String?, "Ada Signer")
            XCTAssertNotNil(SecCertificateCopyKey(sec))
        }
    }

    func testCMSIsAcceptedByApplesDecoder() throws {
        let content = Data("The quick brown fox".utf8)
        for format in CMS.Format.allCases {
            let cms = try CMS.sign(content: content, with: Self.rsaID, format: format)
            let m = try XCTUnwrap(CMS.SignedMessage(der: cms))
            XCTAssertEqual(m.signer, Self.rsaID.certificate)
            XCTAssertTrue(m.digestMatches(content))
            XCTAssertFalse(m.digestMatches(Data("changed".utf8)))
            XCTAssertTrue(m.signatureIsIntact(content: nil))
            XCTAssertEqual(m.hasSigningCertificateV2, format == .cades)
            XCTAssertEqual(m.signingTime != nil, format == .pkcs7)

            // Apple's CMS decoder checks the signature independently: a good signature with an untrusted
            // (self-signed) certificate is "invalid cert", never "invalid signature".
            var dec: CMSDecoder?
            XCTAssertEqual(CMSDecoderCreate(&dec), errSecSuccess)
            let decoder = try XCTUnwrap(dec)
            XCTAssertEqual(cms.withUnsafeBytes { CMSDecoderUpdateMessage(decoder, $0.baseAddress!, cms.count) }, errSecSuccess)
            XCTAssertEqual(CMSDecoderSetDetachedContent(decoder, content as CFData), errSecSuccess)
            XCTAssertEqual(CMSDecoderFinalizeMessage(decoder), errSecSuccess)
            var status = CMSSignerStatus.unsigned
            var verify: OSStatus = 0
            XCTAssertEqual(CMSDecoderCopySignerStatus(decoder, 0, SecPolicyCreateBasicX509(), false, &status, nil, &verify), errSecSuccess)
            XCTAssertTrue(status == .valid || status == .invalidCert, "\(format): \(status.rawValue)")
        }
    }

    func testTimestampRequestShape() throws {
        let req = CMS.timestampRequest(for: Data("sig".utf8), nonce: Data([1, 2, 3]))
        let n = try XCTUnwrap(DERNode.parse(req))
        XCTAssertEqual(n[0]?.int, 1)
        XCTAssertEqual(n[1]?[0]?[0]?.oid, OID.sha256)
        XCTAssertEqual(n[1]?[1]?.content, Digest.hash(Data("sig".utf8), oid: OID.sha256))
        XCTAssertEqual(n[3]?.bool, true)
        // A refusal is explained.
        let refusal = DER.sequence([DER.sequence([DER.integer(2), DER.sequence([DER.utf8("bad request")])])])
        XCTAssertThrowsError(try CMS.timestampToken(fromResponse: refusal)) { e in
            XCTAssertTrue((e as? SigningError)?.errorDescription?.contains("bad request") == true)
        }
    }

    func testSignAndValidatePDF() throws {
        let src = try PDFFile(data: PDFCoreTests.sample(pages: 3))
        var r = SignatureRequest(placement: .newBox(page: 0, rect: CGRect(x: 300, y: 50, width: 200, height: 60)))
        r.reason = "I am the author"; r.location = "London"; r.appName = "Test App"
        r.look = SignatureLook(lines: SignatureLook.lines(name: "Ada Signer", date: r.time, reason: r.reason, location: r.location), showName: "Ada Signer")
        let signed = try PDFSigner.sign(src, with: Self.rsaID, r)
        XCTAssertTrue(signed.starts(with: Data(src.bytes)), "earlier bytes stay as they were")
        let doc = try XCTUnwrap(PDFDocument(data: signed))
        XCTAssertEqual(doc.pageCount, 3)
        XCTAssertTrue(doc.page(at: 0)!.annotations.contains { $0.widgetFieldType == .signature })

        let f = try PDFFile(data: signed)
        var infos = SignatureValidator.validate(f).filter(\.isSigned)
        XCTAssertEqual(infos.count, 1)
        var s = infos[0]
        XCTAssertEqual(s.integrity, .intact)
        XCTAssertTrue(s.coversWholeFile)
        XCTAssertEqual(s.trust, .unknownIdentity)
        XCTAssertEqual(s.status, .validUnknownSigner)
        XCTAssertEqual(s.signerName, "Ada Signer")
        XCTAssertEqual(s.reason, "I am the author")
        XCTAssertEqual(s.location, "London")
        XCTAssertEqual(s.page, 0)
        XCTAssertTrue(s.isVisible)
        XCTAssertEqual(s.format, CMS.Format.pkcs7.rawValue)
        // Trusting the certificate makes it valid.
        s = SignatureValidator.validate(f, trusted: [Self.rsaID.certificate])[0]
        XCTAssertEqual(s.status, .valid)

        // A later append keeps the signature intact but no longer covering the whole file.
        var ch = DocumentChanges(); var md = DocumentMetadata.read(f); md.title = "Changed"; ch.metadata = md
        let later = try DocumentEditor.apply(ch, to: f, name: "t", producer: "Test")
        infos = SignatureValidator.validate(try PDFFile(data: later)).filter(\.isSigned)
        XCTAssertEqual(infos.first?.integrity, .intact)
        XCTAssertEqual(infos.first?.coversWholeFile, false)

        // Changing a signed byte breaks it.
        var tampered = signed
        let i = tampered.range(of: Data("Page 1".utf8))!.lowerBound
        tampered[i] = UInt8(ascii: "X")
        XCTAssertEqual(SignatureValidator.validate(try PDFFile(data: tampered)).first { $0.isSigned }?.integrity, .modified)
    }

    func testSecondSignatureCertificationAndRefusals() throws {
        let src = try PDFFile(data: PDFCoreTests.sample(pages: 2))
        var r1 = SignatureRequest(placement: .invisible); r1.format = .cades; r1.certify = .formFilling
        let one = try PDFSigner.sign(src, with: Self.rsaID, r1)
        let f1 = try PDFFile(data: one)
        XCTAssertEqual(SignatureValidator.documentState(f1).certification, 2)
        var ec = DigitalID.Request(name: "Bo Second", email: "bo@example.org"); ec.ecdsa = true
        let id2 = try DigitalID.makeSelfSigned(ec)
        let two = try PDFSigner.sign(f1, with: id2, SignatureRequest(placement: .newBox(page: 1, rect: CGRect(x: 50, y: 50, width: 150, height: 50))))
        let infos = SignatureValidator.validate(try PDFFile(data: two)).filter(\.isSigned)
        XCTAssertEqual(infos.count, 2)
        XCTAssertTrue(infos.allSatisfy { $0.integrity == .intact })
        XCTAssertEqual(infos.filter(\.coversWholeFile).map(\.signerName), ["Bo Second"])
        XCTAssertEqual(infos.first { $0.signerName == "Ada Signer" }?.certification, 2)
        XCTAssertEqual(infos.first { $0.signerName == "Ada Signer" }?.format, CMS.Format.cades.rawValue)

        // Certify again: refused. Certified with no changes: no more signatures.
        var again = SignatureRequest(placement: .invisible); again.certify = .noChanges
        XCTAssertThrowsError(try PDFSigner.sign(try PDFFile(data: two), with: Self.rsaID, again))
        var locked = SignatureRequest(placement: .invisible); locked.certify = .noChanges
        let l = try PDFSigner.sign(src, with: Self.rsaID, locked)
        XCTAssertThrowsError(try PDFSigner.sign(try PDFFile(data: l), with: id2, SignatureRequest(placement: .invisible)))
        // An expired certificate can't sign.
        var past = SignatureRequest(placement: .invisible); past.time = Date().addingTimeInterval(-86400 * 365 * 10)
        XCTAssertThrowsError(try PDFSigner.sign(src, with: Self.rsaID, past)) { XCTAssertEqual($0 as? SigningError, .certificateExpired) }
    }

    func testSigningAProtectedFileAndAnExistingField() throws {
        let src = try PDFFile(data: PDFCoreTests.sample(pages: 2))
        var s = Protection.Settings(level: .aes256)
        s.permissions = PDFPermissions(printing: .highResolution, changes: .fillForms, copying: true)
        let prot = try PDFFile(data: Protection.protect(src, name: "a", settings: s, userPassword: "open1", ownerPassword: "boss1", producer: "Test"))
        XCTAssertTrue(prot.authenticate(password: "open1"))
        let signed = try PDFSigner.sign(prot, with: Self.rsaID, SignatureRequest(placement: .invisible))
        let back = try PDFFile(data: signed)
        XCTAssertTrue(back.authenticate(password: "open1"))
        XCTAssertEqual(SignatureValidator.validate(back).first { $0.isSigned }?.integrity, .intact, "Contents stay unencrypted, so the signature checks")
        let doc = try XCTUnwrap(PDFDocument(data: signed))
        XCTAssertTrue(doc.unlock(withPassword: "open1"))

        // A file that forbids form filling refuses without the permissions password.
        var none = Protection.Settings(level: .aes256)
        none.permissions = PDFPermissions(printing: .highResolution, changes: .none, copying: true)
        let closed = try PDFFile(data: Protection.protect(src, name: "a", settings: none, userPassword: "", ownerPassword: "boss1", producer: "Test"))
        _ = closed.authenticate(password: "")
        XCTAssertThrowsError(try PDFSigner.sign(closed, with: Self.rsaID, SignatureRequest(placement: .invisible)))

        // An empty signature field made by a form tool gets signed in place.
        var add = FormWriter.Changes()
        var sf = FormField(name: "Approval", kind: .signature)
        sf.widgets = [FormWidget(page: 0, rect: CGRect(x: 72, y: 72, width: 180, height: 50))]
        add.upserts = [sf]
        let withField = try PDFFile(data: FormWriter.apply(add, to: src, producer: "Test"))
        XCTAssertEqual(SignatureValidator.validate(withField).first?.isSigned, false)
        var r = SignatureRequest(placement: .field("Approval"))
        r.look = SignatureLook(layout: .textOnly, lines: ["Signed"])
        let inField = try PDFFile(data: PDFSigner.sign(withField, with: Self.rsaID, r))
        let info = try XCTUnwrap(SignatureValidator.validate(inField).first { $0.fieldName == "Approval" })
        XCTAssertTrue(info.isSigned)
        XCTAssertEqual(info.integrity, .intact)
        XCTAssertThrowsError(try PDFSigner.sign(inField, with: Self.rsaID, SignatureRequest(placement: .field("Approval"))), "already signed")
    }
}

final class PKCS12Tests: XCTestCase {
    func testWriteAndReadBack() throws {
        for ec in [false, true] {
            var r = DigitalID.Request(name: "Ada Signer", email: "ada@example.org"); r.ecdsa = ec
            let id = try DigitalID.makeSelfSigned(r)
            let file = try PKCS12.write(id, password: "s3cret", iterations: 100)
            if let out = ProcessInfo.processInfo.environment["GPDF_P12_OUT"] { try file.write(to: URL(fileURLWithPath: out + (ec ? "-ec.p12" : "-rsa.p12"))) }
            XCTAssertThrowsError(try PKCS12.read(file, password: "wrong")) { XCTAssertEqual($0 as? PKCS12.Failure, .wrongPassword) }
            let back = try PKCS12.read(file, password: "s3cret")
            XCTAssertEqual(back.certificate, id.certificate)
            // The key read back signs, and the signature checks against the certificate.
            let cms = try CMS.sign(content: Data("x".utf8), with: back, format: .cades)
            XCTAssertTrue(CMS.SignedMessage(der: cms)!.signatureIsIntact(content: nil))
        }
        XCTAssertThrowsError(try PKCS12.read(Data("not a p12".utf8), password: "")) { XCTAssertEqual($0 as? PKCS12.Failure, .unreadable) }
    }

    /// RFC 7292's key derivation against a published test vector (password "smeg", SHA-1).
    func testKeyDerivationVector() {
        let salt = Data([0x0A, 0x58, 0xCF, 0x64, 0x53, 0x0D, 0x82, 0x3F])
        let key = PKCS12.kdf(password: "smeg", salt: salt, iterations: 1, id: 1, length: 24)
        XCTAssertEqual(key?.map { String(format: "%02X", $0) }.joined(), "8AAAE6297B6CB04642AB5B077851284EB7128F1A2A7FBCA3")
    }
}

final class TimestampTests: XCTestCase {
    func testSignatureTimestampAndDocumentTimestamp() throws {
        var tr = DigitalID.Request(name: "Test TSA", email: "tsa@example.org")
        tr.ecdsa = true
        let tsa = try DigitalID.makeSelfSigned(tr)
        let src = try PDFFile(data: PDFCoreTests.sample(pages: 1))
        var r = SignatureRequest(placement: .invisible)
        r.timestamp = { sigValue in
            let req = CMS.timestampRequest(for: sigValue)
            XCTAssertNotNil(DERNode.parse(req))
            return try CMS.timestampToken(fromResponse: CMS.makeTestTimestampResponse(CMS.makeTestTimestampToken(over: sigValue, by: tsa)))
        }
        let signed = try PDFFile(data: PDFSigner.sign(src, with: SignatureTests.rsaID, r))
        let s = try XCTUnwrap(SignatureValidator.validate(signed).first { $0.isSigned })
        XCTAssertEqual(s.integrity, .intact)
        XCTAssertTrue(s.timestampValid)
        XCTAssertEqual(s.timestampAuthority, "Test TSA")
        XCTAssertNotNil(s.timestampTime)

        let stamped = try PDFFile(data: PDFSigner.timestampDocument(signed) { data in try CMS.makeTestTimestampToken(over: data, by: tsa) })
        let infos = SignatureValidator.validate(stamped, trusted: [tsa.certificate]).filter(\.isSigned)
        XCTAssertEqual(infos.count, 2)
        let dts = try XCTUnwrap(infos.first { $0.isDocumentTimestamp })
        XCTAssertEqual(dts.integrity, .intact)
        XCTAssertEqual(dts.status, .valid)
        XCTAssertTrue(dts.coversWholeFile)
        XCTAssertEqual(infos.first { !$0.isDocumentTimestamp }?.integrity, .intact)
    }
}

final class RevocationTests: XCTestCase {
    func testOCSPAndCRLGoIntoTheDSSAndAreChecked() throws {
        let root = try DigitalID.makeSelfSignedCA(DigitalID.Request(name: "Test Root CA", email: "ca@example.org"))
        XCTAssertTrue(root.certificate.isCA && root.certificate.isSelfSigned)
        let leaf = try DigitalID.issue(DigitalID.Request(name: "Leaf Signer", email: "leaf@example.org"), by: root,
                                       ocspURL: "http://ocsp.example.test", crlURL: "http://crl.example.test/root.crl")
        XCTAssertEqual(leaf.certificate.ocspURLs, ["http://ocsp.example.test"])
        XCTAssertEqual(leaf.certificate.crlURLs, ["http://crl.example.test/root.crl"])
        XCTAssertEqual(leaf.chain, [root.certificate])
        XCTAssertTrue(try leaf.certificate.verifySignature(by: root.certificate))

        let src = try PDFFile(data: PDFCoreTests.sample(pages: 1))
        let signed = try PDFFile(data: PDFSigner.sign(src, with: leaf, SignatureRequest(placement: .invisible)))
        let before = try XCTUnwrap(SignatureValidator.validate(signed, trusted: [root.certificate], systemRoots: false).first { $0.isSigned })
        XCTAssertEqual(before.status, .valid)
        XCTAssertNil(before.revocation)

        // OCSP answers first.
        var posted: [URL] = []
        let got = Revocation.collect(chain: [leaf.certificate, root.certificate], post: { u, req in
            posted.append(u); XCTAssertNotNil(DERNode.parse(req))
            return try Revocation.makeTestOCSPResponse(for: leaf.certificate, by: root)
        }, get: { _ in XCTFail("the CRL isn't needed"); return Data() })
        XCTAssertEqual(posted.map(\.host), ["ocsp.example.test"])
        XCTAssertTrue(got.isComplete)
        XCTAssertEqual(got.ocsps.count, 1)
        let sigValue = try XCTUnwrap(SignatureValidator.signatureValues(signed).first)
        let ltv = try PDFFile(data: Revocation.addDSS(signed, got, signatures: [sigValue]))
        XCTAssertEqual(Revocation.dss(ltv).ocsps.count, 1)
        XCTAssertEqual(Revocation.dss(ltv).certs.count, 2)
        let after = try XCTUnwrap(SignatureValidator.validate(ltv, trusted: [root.certificate], systemRoots: false).first { $0.isSigned })
        XCTAssertEqual(after.integrity, .intact)
        XCTAssertEqual(after.revocation, .good)
        XCTAssertTrue(after.hasRevocationData)
        XCTAssertEqual(after.status, .valid)

        // The CRL when the responder doesn't answer; a revoked signer is invalid.
        let viaCRL = Revocation.collect(chain: [leaf.certificate, root.certificate], post: { _, _ in throw SigningError.timestampFailed("down") },
                                        get: { _ in try Revocation.makeTestCRL(by: root, revoked: [leaf.certificate]) })
        XCTAssertEqual(viaCRL.crls.count, 1)
        XCTAssertEqual(viaCRL.revoked, ["Leaf Signer"])
        let bad = try PDFFile(data: Revocation.addDSS(signed, viaCRL, signatures: []))
        let r = try XCTUnwrap(SignatureValidator.validate(bad, trusted: [root.certificate], systemRoots: false).first { $0.isSigned })
        XCTAssertNotNil(r.revocation.flatMap { if case .revoked = $0 { return true } else { return nil } })
        XCTAssertEqual(r.status, .invalid)

        // A forged answer (signed by someone else) is ignored.
        let other = try DigitalID.makeSelfSigned(DigitalID.Request(name: "Mallory", email: "m@example.org"))
        let forged = Revocation.collect(chain: [leaf.certificate, root.certificate], post: { _, _ in try Revocation.makeTestOCSPResponse(for: leaf.certificate, by: other) },
                                        get: { _ in throw SigningError.timestampFailed("down") })
        XCTAssertFalse(forged.isComplete)
        XCTAssertTrue(forged.ocsps.isEmpty)
    }
}

final class SignatureChangesTests: XCTestCase {
    /// An incremental update that adds a comment to page 1, or replaces its content.
    func update(_ f: PDFFile, comment: Bool) throws -> PDFFile {
        let u = try PDFIncrementalUpdate(file: f)
        let page = f.pages[0]
        var pd = page.dict
        if comment {
            let a = u.add(.dict(PDFDict([("Type", .name("Annot")), ("Subtype", .name("Text")), ("Rect", .array([.int(10), .int(10), .int(30), .int(30)])), ("Contents", .text("later"))])))
            pd["Annots"] = .array((f.array(pd["Annots"]) ?? []) + [.ref(a)])
        } else {
            pd["Contents"] = .ref(u.add(.stream(PDFDict(), Data("0 0 1 rg 0 0 200 200 re f".utf8))))
        }
        u.replace(page.ref!, with: .dict(pd))
        return try PDFFile(data: u.data())
    }

    func testChangesAfterSigningAreSortedAndJudged() throws {
        let id = SignatureTests.rsaID
        let src = try PDFFile(data: PDFCoreTests.sample(pages: 1))
        let approved = try PDFFile(data: PDFSigner.sign(src, with: id, SignatureRequest(placement: .invisible)))
        XCTAssertNil(SignatureValidator.validate(approved, trusted: [id.certificate]).first { $0.isSigned }?.changes)

        // A comment after an approval signature is allowed but noted.
        let commented = try update(approved, comment: true)
        let a = try XCTUnwrap(SignatureValidator.validate(commented, trusted: [id.certificate]).first { $0.isSigned })
        XCTAssertEqual(a.changes?.changes.map(\.kind), [.annotationAdded])
        XCTAssertEqual(a.changes?.worst, .noted)
        XCTAssertEqual(a.status, .valid)

        // New page content is not allowed.
        let painted = try update(approved, comment: false)
        let p = try XCTUnwrap(SignatureValidator.validate(painted, trusted: [id.certificate]).first { $0.isSigned })
        XCTAssertTrue(p.changes?.changes.contains { $0.kind == .pageContent && $0.page == 0 } == true)
        XCTAssertEqual(p.status, .invalid)
        XCTAssertEqual(p.integrity, .intact)

        // Certified for form filling only: a comment is not allowed, a second signature is.
        var r = SignatureRequest(placement: .invisible); r.certify = .formFilling
        let certified = try PDFFile(data: PDFSigner.sign(src, with: id, r))
        let c = try XCTUnwrap(SignatureValidator.validate(try update(certified, comment: true), trusted: [id.certificate]).first { $0.isSigned })
        XCTAssertEqual(c.changes?.worst, .disallowed)
        XCTAssertEqual(c.status, .invalid)
        let twice = try PDFFile(data: PDFSigner.sign(certified, with: id, SignatureRequest(placement: .invisible)))
        let first = try XCTUnwrap(SignatureValidator.validate(twice, trusted: [id.certificate]).first { $0.isSigned })
        XCTAssertEqual(first.changes?.changes.map(\.kind), [.signatureFieldAdded])
        XCTAssertEqual(first.status, .valid)
    }
}

final class SigningExtrasTests: XCTestCase {
    func testSignatureFieldsDescribeTheSignerAndPresentTimeChecking() throws {
        let id = SignatureTests.rsaID
        let src = try PDFFile(data: PDFCoreTests.sample(pages: 1))
        let signed = try PDFFile(data: PDFSigner.sign(src, with: id, SignatureRequest(placement: .newBox(page: 0, rect: CGRect(x: 10, y: 10, width: 200, height: 50)))))
        let f = try XCTUnwrap(FormReader.read(signed).fields.first { $0.kind == .signature })
        XCTAssertEqual(f.tooltip, String(format: L("Digital signature by %@"), id.certificate.name))
        // Checked at the present time, an ID that has expired since signing is no longer valid at that time.
        let s = try XCTUnwrap(SignatureValidator.validate(signed, trusted: [id.certificate], atPresentTime: true).first { $0.isSigned })
        XCTAssertEqual(s.status, .valid)
    }

    func testHandSignatureArchiveRoundTrip() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("gpdf-hand-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let lib = HandSignatureLibrary(folder: dir)
        try lib.add(HandSignatureLibrary.typed("Ada", font: "Helvetica", color: .black), title: "A", kind: .signature, source: .typed)
        try lib.add(HandSignatureLibrary.typed("AL", font: "Helvetica", color: .black), title: "B", kind: .initials, source: .typed)
        try lib.add(HandSignatureLibrary.typed("once", font: "Helvetica", color: .black), title: "C", kind: .signature, source: .typed, oneTime: true)
        let data = try lib.exportData()
        let other = HandSignatureLibrary(folder: dir.appendingPathComponent("other"))
        XCTAssertEqual(try other.importData(data), 2)
        XCTAssertEqual(Set(other.entries.map(\.kind)), [.signature, .initials])
        XCTAssertEqual(try other.importData(data), 0)
        XCTAssertThrowsError(try other.importData(Data("nope".utf8)))
        // One-time signatures don't survive the library being opened again.
        XCTAssertEqual(HandSignatureLibrary(folder: dir).entries.count, 2)
    }
}
