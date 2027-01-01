import Foundation
import Security
import CoreGraphics

/// One signature field of a document, checked (T-A6.36–T-A6.40).
public struct SignatureInfo {
    public enum Integrity: Equatable { case intact, modified, unreadable, unsupported(String) }
    public enum Trust: Equatable { case trusted, unknownIdentity, invalidAtSigning, notChecked }
    public enum Status: Equatable { case valid, validUnknownSigner, invalid, unsigned }

    public var fieldName: String
    public var page: Int?
    public var rect: CGRect = .zero
    public var isSigned: Bool
    public var signerName = ""
    public var claimedTime: Date?
    public var timestampTime: Date?
    public var timestampAuthority: String?
    public var timestampValid = false
    public var reason = "", location = "", contact = ""
    public var format = ""
    public var byteRange: [Int] = []
    /// The signed revision ends here; later bytes are changes made after signing.
    public var revisionEnd = 0
    public var coversWholeFile = false
    public var integrity: Integrity = .unreadable
    public var trust: Trust = .notChecked
    public var trustDetail = ""
    public var signer: Certificate?
    public var certificates: [Certificate] = []
    public var certification: Int?
    public var locksDocument = false
    public var hasRevocationData = false
    /// What the revocation data in the document or the signature says about the signer, if any (T-A6.34).
    public var revocation: Revocation.Status?
    /// A document timestamp: no person signed, a timestamp server stamped the document (T-A6.33).
    public var isDocumentTimestamp = false

    /// What changed after this signature, judged against what the signer allowed (T-A6.65); nil when nothing did.
    public var changes: SignatureChanges.Report?
    var changesForbidden: Bool { (changes?.worst ?? .allowed) >= .disallowed }

    public var isVisible: Bool { rect.width > 0 && rect.height > 0 }
    public var status: Status {
        guard isSigned else { return .unsigned }
        guard integrity == .intact, !changesForbidden else { return .invalid }
        return trust == .trusted ? .valid : (trust == .invalidAtSigning ? .invalid : .validUnknownSigner)
    }
    /// One line for the signatures pane and the info bar.
    public var statusText: String {
        switch status {
        case .unsigned: return L("Not signed")
        case .valid:
            return coversWholeFile ? L("Valid: signed by a trusted identity, and the document hasn’t been changed since")
                : L("Valid: signed by a trusted identity; the changes made since are allowed")
        case .validUnknownSigner:
            return coversWholeFile ? L("The document hasn’t been changed since it was signed, but the signer’s identity isn’t verified")
                : L("The signed version is unaltered and later changes are allowed, but the signer’s identity isn’t verified")
        case .invalid:
            switch integrity {
            case .modified: return L("Invalid: the document was changed after it was signed")
            case .unsupported(let s): return String(format: L("Can’t be checked: %@"), s)
            case .unreadable: return L("Invalid: the signature can’t be read")
            case .intact where changesForbidden:
                return changes?.worst == .tampering ? L("Invalid: the document was tampered with after it was signed")
                    : L("Invalid: changes were made after signing that the signer didn’t allow")
            case .intact: return L("Invalid: the signer’s certificate wasn’t valid when it signed")
            }
        }
    }
    /// The integrity statement (T-A6.38).
    public var integrityText: String {
        guard isSigned else { return "" }
        if integrity != .intact { return statusText }
        if coversWholeFile { return L("The document hasn’t been changed since this signature was applied.") }
        return L("The signed version is unaltered, but changes were made after it was signed.")
    }
}

public enum SignatureValidator {
    /// How many signatures a document has and whether it is certified (DocMDP level).
    public static func documentState(_ f: PDFFile) -> (signatureCount: Int, certification: Int?) {
        let fields = FormReader.read(f).fields.filter { $0.kind == .signature && $0.value != .none }
        var p: Int?
        if let perms = f.dict(f.catalog["Perms"]), let sig = f.dict(perms["DocMDP"]) {
            for r in f.array(sig["Reference"]) ?? [] {
                if let rd = f.dict(r), rd.name("TransformMethod") == "DocMDP" { p = f.dict(rd["TransformParams"])?.int("P") ?? 2 }
            }
        }
        return (fields.count, p)
    }

    /// The /Contents of every signed field, in field order (the keys of the DSS's per-signature VRI entries).
    public static func signatureValues(_ f: PDFFile) -> [Data] {
        FormReader.read(f).fields.filter { $0.kind == .signature }.compactMap { fl in
            guard let r = fl.ref, let fd = f.object(r).dictValue, let sig = f.dict(fd["V"]), case .string(let c, _) = f.resolve(sig["Contents"]) else { return nil }
            return c
        }
    }

    /// Checks every signature field. `trusted` are the certificates the user trusts; `systemRoots` adds the Mac's
    /// trusted roots (T-A6.69). Nothing is fetched from the network here.
    public static func validate(_ f: PDFFile, trusted: [Certificate] = [], systemRoots: Bool = true, atPresentTime: Bool = false) -> [SignatureInfo] {
        let bytes = Data(f.bytes)
        var out: [SignatureInfo] = []
        for fl in FormReader.read(f).fields where fl.kind == .signature {
            var info = SignatureInfo(fieldName: fl.name, isSigned: false)
            if let w = fl.widgets.first { info.page = w.page; info.rect = w.rect }
            guard let fref = fl.ref, let fd = f.object(fref).dictValue, let sig = f.dict(fd["V"]) else { out.append(info); continue }
            info.isSigned = true
            info.signerName = sig["Name"]?.textValue ?? ""
            info.claimedTime = sig["M"]?.textValue.flatMap(PDFDate.parse)
            info.reason = sig["Reason"]?.textValue ?? ""
            info.location = sig["Location"]?.textValue ?? ""
            info.contact = sig["ContactInfo"]?.textValue ?? ""
            info.format = sig.name("SubFilter") ?? ""
            info.locksDocument = fd["Lock"] != nil
            for r in f.array(sig["Reference"]) ?? [] {
                guard let rd = f.dict(r) else { continue }
                if rd.name("TransformMethod") == "DocMDP" { info.certification = f.dict(rd["TransformParams"])?.int("P") ?? 2 }
                if rd.name("TransformMethod") == "FieldMDP", f.dict(rd["TransformParams"])?.name("Action") == "All" { info.locksDocument = true }
            }
            let br = (f.array(sig["ByteRange"]) ?? []).compactMap(\.intValue)
            info.byteRange = br
            guard br.count == 4, br[0] == 0, br[1] > 0, br[2] > br[1], br[3] >= 0, br[2] + br[3] <= bytes.count,
                  case .string(let contents, _) = f.resolve(sig["Contents"]) else { out.append(info); continue }
            info.revisionEnd = br[2] + br[3]
            info.coversWholeFile = info.revisionEnd == bytes.count || Self.onlyTrailingWhitespace(bytes, from: info.revisionEnd)
            var signed = bytes.subdata(in: 0..<br[1])
            signed.append(bytes.subdata(in: br[2]..<(br[2] + br[3])))
            if info.format == "ETSI.RFC3161" {
                info.isDocumentTimestamp = true
                let tok = trimmed(contents)
                if let ts = CMS.TimestampInfo(token: tok) {
                    info.timestampTime = ts.time; info.claimedTime = ts.time
                    info.timestampAuthority = ts.authority?.name
                    info.signer = ts.authority; info.certificates = ts.token.certificates
                    info.signerName = ts.authority?.name ?? L("Timestamp server")
                    info.timestampValid = ts.covers(signed)
                    info.integrity = info.timestampValid ? .intact : .modified
                    if let a = ts.authority {
                        (info.trust, info.trustDetail) = evaluate(a, others: ts.token.certificates, trusted: trusted, systemRoots: systemRoots, at: ts.time)
                    }
                }
                out.append(info); continue
            }
            guard info.format == CMS.Format.pkcs7.rawValue || info.format == CMS.Format.cades.rawValue || info.format == "adbe.pkcs7.sha1" else {
                info.integrity = .unsupported(String(format: L("signatures of the kind “%@” aren’t supported"), info.format))
                out.append(info); continue
            }
            let der = trimmed(contents)
            guard let msg = CMS.SignedMessage(der: der) else { out.append(info); continue }
            info.signer = msg.signer
            info.certificates = msg.certificates
            if info.signerName.isEmpty { info.signerName = msg.signer?.name ?? "" }
            if info.claimedTime == nil { info.claimedTime = msg.signingTime }
            info.hasRevocationData = msg.revocationArchive != nil || f.dict(f.catalog["DSS"]) != nil
            let intact: Bool
            if info.format == "adbe.pkcs7.sha1" {
                // The signed content is the SHA-1 digest of the byte ranges.
                intact = msg.content == Digest.hash(signed, oid: OID.sha1) && (msg.signedAttributes == nil || msg.digestMatches(msg.content ?? Data())) && msg.signatureIsIntact(content: msg.content)
            } else {
                intact = msg.digestMatches(signed) && msg.signatureIsIntact(content: nil)
            }
            info.integrity = intact ? .intact : .modified
            if let tok = msg.timestampToken, let ts = CMS.TimestampInfo(token: tok) {
                info.timestampTime = ts.time
                info.timestampAuthority = ts.authority?.name
                info.timestampValid = ts.covers(msg.signature)
            }
            if let signer = msg.signer {
                let at = atPresentTime ? Date() : ((info.timestampValid ? info.timestampTime : nil) ?? info.claimedTime ?? Date())
                (info.trust, info.trustDetail) = evaluate(signer, others: msg.certificates, trusted: trusted, systemRoots: systemRoots, at: at)
                // Revocation answers kept in the DSS or inside the signature (Adobe's archive attribute).
                let store = Revocation.dss(f)
                var ocsps = store.ocsps, crls = store.crls
                if let arch = msg.revocationArchive {
                    crls += arch.context(0)?[0]?.children.map(\.raw) ?? []
                    ocsps += arch.context(1)?[0]?.children.map(\.raw) ?? []
                }
                let pool = msg.certificates + store.certs.compactMap(Certificate.init(der:))
                if let issuer = pool.first(where: { $0.subject == signer.issuer && $0 != signer && (try? signer.verifySignature(by: $0)) == true }) {
                    info.revocation = Revocation.status(of: signer, issuer: issuer, ocsps: ocsps, crls: crls)
                    info.hasRevocationData = info.revocation != nil
                    if case .revoked(let d) = info.revocation, d.map({ $0 <= at }) ?? true {
                        info.trust = .invalidAtSigning
                        info.trustDetail = L("The signer’s certificate had been revoked when it signed.")
                    }
                }
            }
            out.append(info)
        }
        // Changes after each signature, judged against the certification level and the signature's locks.
        let level = out.first { $0.certification != nil }?.certification
        for i in out.indices where out[i].isSigned && !out[i].coversWholeFile && out[i].integrity == .intact {
            let r = SignatureChanges.analyse(f, after: out[i], certification: level, locked: out[i].locksDocument ? nil : [])
            if !r.isUnchanged { out[i].changes = r }
        }
        return out
    }

    static func onlyTrailingWhitespace(_ d: Data, from i: Int) -> Bool {
        d[i...].allSatisfy { $0 == 10 || $0 == 13 || $0 == 32 || $0 == 0 }
    }
    /// The DER inside the zero-padded /Contents.
    static func trimmed(_ d: Data) -> Data {
        guard let n = DERNode.parse(d) else { return d }
        return n.raw
    }

    /// Whether the signer's certificate leads to a trusted root, judged at the signing time.
    public static func evaluate(_ signer: Certificate, others: [Certificate], trusted: [Certificate], systemRoots: Bool, at date: Date) -> (SignatureInfo.Trust, String) {
        guard signer.isValid(at: date) else { return (.invalidAtSigning, L("The certificate wasn’t valid at the signing time.")) }
        if trusted.contains(signer) { return (.trusted, L("The signer’s certificate is in your trusted certificates.")) }
        let certs = ([signer] + others.filter { $0 != signer }).compactMap(\.secCertificate)
        var trust: SecTrust?
        guard SecTrustCreateWithCertificates(certs as CFArray, SecPolicyCreateBasicX509(), &trust) == errSecSuccess, let t = trust else {
            return (.unknownIdentity, "")
        }
        SecTrustSetNetworkFetchAllowed(t, false)
        SecTrustSetVerifyDate(t, date as CFDate)
        let anchors = trusted.compactMap(\.secCertificate)
        if !anchors.isEmpty || !systemRoots {
            SecTrustSetAnchorCertificates(t, anchors as CFArray)
            SecTrustSetAnchorCertificatesOnly(t, !systemRoots)
        }
        var err: CFError?
        if SecTrustEvaluateWithError(t, &err) { return (.trusted, L("The certificate chain leads to a trusted root.")) }
        if signer.isSelfSigned { return (.unknownIdentity, L("The certificate is self-signed and isn’t in your trusted certificates.")) }
        return (.unknownIdentity, (err as Error?)?.localizedDescription ?? L("The certificate chain doesn’t lead to a trusted root."))
    }
}
