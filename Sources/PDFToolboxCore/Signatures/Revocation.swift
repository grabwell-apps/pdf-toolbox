import Foundation
import Security
import CryptoKit

/// Revocation data for long-term validation (T-A6.34, PAdES LTV): OCSP answers and CRLs for each certificate of a
/// signer's chain, fetched from the addresses in the certificates and kept in the document's Document Security Store
/// (DSS), so the signature can still be checked after the certificates expire or the servers are gone.
public enum Revocation {
    public enum Status: Equatable, Sendable {
        case good, revoked(Date?), unknown
        public var text: String {
            switch self {
            case .good: return L("not revoked")
            case .revoked(let d): return d.map { String(format: L("revoked on %@"), $0.formatted(date: .long, time: .shortened)) } ?? L("revoked")
            case .unknown: return L("unknown to the server")
            }
        }
    }

    // MARK: OCSP

    /// The CertID of RFC 6960 (SHA-1, as every responder accepts).
    static func certID(_ c: Certificate, issuer: Certificate) -> Data {
        DER.sequence([DER.algorithm(OID.sha1, nullParams: true),
                      DER.octetString(Digest.hash(issuer.subject.raw, oid: OID.sha1)!),
                      DER.octetString(Digest.hash(issuer.publicKeyBits, oid: OID.sha1)!),
                      c.serialNode])
    }
    public static func ocspRequest(for c: Certificate, issuer: Certificate) -> Data {
        DER.sequence([DER.sequence([DER.sequence([DER.sequence([certID(c, issuer: issuer)])])])])
    }

    public struct OCSPAnswer {
        public let raw: Data
        public let status: Status
        public let producedAt: Date?
        public let thisUpdate: Date?
        public let nextUpdate: Date?
        /// The answer was signed by the issuer, or by a responder the issuer authorised.
        public let signatureValid: Bool
    }

    /// Reads an OCSP response (the whole OCSPResponse) for `c`, checking who signed it.
    public static func parseOCSP(_ der: Data, for c: Certificate, issuer: Certificate) -> OCSPAnswer? {
        guard let r = DERNode.parse(der), r[0]?.content == Data([0]), let rb = r.context(0)?[0], rb[0]?.oid == OID.ocspBasic,
              let octet = rb[1], let basic = DERNode.parse(octet.content) else { return nil }
        let b = basic.children
        guard b.count >= 3 else { return nil }
        let tbs = b[0], alg = b[1][0]?.oid ?? "", sig = b[2].bitStringBytes ?? Data()
        let responders = basic.context(0)?[0]?.children.compactMap { Certificate(der: $0.raw) } ?? []
        var t = tbs.children
        if t.first?.contextNumber == 0 { t.removeFirst() }               // version
        guard t.count >= 3 else { return nil }
        let produced = t[1].date
        let want = certID(c, issuer: issuer)
        guard let single = t[2].children.first(where: { $0[0]?.raw == want }) else { return nil }
        let s = single.children
        guard s.count >= 3 else { return nil }
        var status = Status.unknown
        switch s[1].tag {
        case 0x80: status = .good
        case 0xa1: status = .revoked(s[1][0]?.date)
        default: status = .unknown
        }
        let next = s.dropFirst(3).first { $0.contextNumber == 0 }?[0]?.date
        // Signed by the issuer, or by a certificate the issuer gave the OCSP-signing purpose.
        var valid = false
        if let a = SignatureAlgorithm(oid: alg) {
            var keys: [Certificate] = [issuer]
            keys += responders.filter { $0.extendedKeyUsage.contains("1.3.6.1.5.5.7.3.9") && (try? $0.verifySignature(by: issuer)) == true }
            valid = keys.contains { k in k.publicKey.map { SecKeyVerifySignature($0, a.secAlgorithm, tbs.raw as CFData, sig as CFData, nil) } ?? false }
        }
        return OCSPAnswer(raw: r.raw, status: status, producedAt: produced, thisUpdate: s[2].date, nextUpdate: next, signatureValid: valid)
    }

    // MARK: CRL

    public struct CRL {
        public let raw: Data
        public let issuer: DistinguishedName
        public let thisUpdate: Date?
        public let nextUpdate: Date?
        public let revoked: [Data: Date?]
        let tbs: Data, algorithm: String, signature: Data
        public func verified(by issuerCert: Certificate) -> Bool {
            guard issuerCert.subject == issuer, let a = SignatureAlgorithm(oid: algorithm), let k = issuerCert.publicKey else { return false }
            return SecKeyVerifySignature(k, a.secAlgorithm, tbs as CFData, signature as CFData, nil)
        }
        public func status(of c: Certificate) -> Status {
            if let d = revoked[c.serial] { return .revoked(d) }
            return .good
        }
    }

    public static func parseCRL(_ der: Data) -> CRL? {
        guard let n = DERNode.parse(der), let tbs = n[0], let algN = n[1], let sig = n[2]?.bitStringBytes else { return nil }
        var t = tbs.children
        if t.first?.tag == 0x02 { t.removeFirst() }
        guard t.count >= 3 else { return nil }
        let issuer = DistinguishedName(node: t[1])
        let this = t[2].date
        var k = 3, next: Date?
        if k < t.count, t[k].tag == 0x17 || t[k].tag == 0x18 { next = t[k].date; k += 1 }
        var revoked: [Data: Date?] = [:]
        if k < t.count, t[k].tag == 0x30 {
            for e in t[k].children { if let s = e[0] { revoked[s.unsignedBytes] = e[1]?.date } }
        }
        return CRL(raw: n.raw, issuer: issuer, thisUpdate: this, nextUpdate: next, revoked: revoked, tbs: tbs.raw, algorithm: algN[0]?.oid ?? "", signature: sig)
    }

    // MARK: gathering

    public struct Collected {
        public var certificates: [Certificate] = []
        public var ocsps: [Data] = []
        public var crls: [Data] = []
        /// Certificates nothing could be found for, with why.
        public var problems: [String] = []
        public var revoked: [String] = []
        public var isComplete: Bool { problems.isEmpty }
        public init() {}
    }

    /// Asks each certificate's OCSP responder (then its CRL address) about every certificate of the chain below the
    /// root. `post` sends an OCSP request; `get` downloads a CRL. Both are done by the app (off the main thread).
    public static func collect(chain: [Certificate], post: (URL, Data) throws -> Data, get: (URL) throws -> Data) -> Collected {
        var out = Collected()
        out.certificates = chain
        for c in chain where !c.isSelfSigned {
            guard let issuer = chain.first(where: { $0.subject == c.issuer && (try? c.verifySignature(by: $0)) == true }) else {
                out.problems.append(String(format: L("%@: the certificate that issued it isn’t known."), c.name)); continue
            }
            var done = false
            for u in c.ocspURLs.compactMap(URL.init(string:)) where !done {
                if let d = try? post(u, ocspRequest(for: c, issuer: issuer)), let a = parseOCSP(d, for: c, issuer: issuer), a.signatureValid {
                    out.ocsps.append(a.raw); done = true
                    if case .revoked = a.status { out.revoked.append(c.name) }
                }
            }
            for u in c.crlURLs.compactMap(URL.init(string:)) where !done {
                if let d = try? get(u), let crl = parseCRL(d), crl.verified(by: issuer) {
                    out.crls.append(crl.raw); done = true
                    if case .revoked = crl.status(of: c) { out.revoked.append(c.name) }
                }
            }
            if !done {
                out.problems.append(c.ocspURLs.isEmpty && c.crlURLs.isEmpty
                    ? String(format: L("%@: the certificate gives no address to check it."), c.name)
                    : String(format: L("%@: no valid answer from its revocation servers."), c.name))
            }
        }
        return out
    }

    /// The revocation status of `c` from data already in the document (or the signature), if any says.
    public static func status(of c: Certificate, issuer: Certificate, ocsps: [Data], crls: [Data]) -> Status? {
        for d in ocsps { if let a = parseOCSP(d, for: c, issuer: issuer), a.signatureValid { return a.status } }
        for d in crls { if let l = parseCRL(d), l.verified(by: issuer) { return l.status(of: c) } }
        return nil
    }

    // MARK: the Document Security Store

    /// What the document's DSS holds.
    public static func dss(_ f: PDFFile) -> (certs: [Data], ocsps: [Data], crls: [Data]) {
        guard let d = f.dict(f.catalog["DSS"]) else { return ([], [], []) }
        func streams(_ k: String) -> [Data] { (f.array(d[k]) ?? []).compactMap { try? f.streamData($0) } }
        return (streams("Certs"), streams("OCSPs"), streams("CRLs"))
    }

    /// Adds certificates and revocation answers to the DSS in an incremental update (earlier signatures stay intact).
    /// `signatures` are the signature values (the /Contents) they belong to, for the per-signature VRI entries.
    public static func addDSS(_ f: PDFFile, _ c: Collected, signatures: [Data]) throws -> Data {
        let u = try PDFIncrementalUpdate(file: f)
        var catalog = f.catalog
        let have = Revocation.dss(f)
        var dss = f.dict(catalog["DSS"]) ?? PDFDict()
        func add(_ key: String, _ items: [Data], existing: [Data]) -> [PDFObject] {
            var arr = f.array(dss[key]) ?? []
            var refs: [PDFObject] = []
            for d in items {
                if let i = existing.firstIndex(of: d), i < arr.count { refs.append(arr[i]); continue }
                let r = PDFObject.ref(u.add(.stream(PDFDict(), d)))
                arr.append(r); refs.append(r)
            }
            if !arr.isEmpty { dss[key] = .array(arr) }
            return refs
        }
        let certRefs = add("Certs", c.certificates.map(\.der), existing: have.certs)
        let ocspRefs = add("OCSPs", c.ocsps, existing: have.ocsps)
        let crlRefs = add("CRLs", c.crls, existing: have.crls)
        var vri = f.dict(dss["VRI"]) ?? PDFDict()
        for s in signatures {
            let key = Digest.hash(s, oid: OID.sha1)!.map { String(format: "%02X", $0) }.joined()
            var e = PDFDict([("Type", .name("VRI"))])
            if !certRefs.isEmpty { e["Cert"] = .array(certRefs) }
            if !ocspRefs.isEmpty { e["OCSP"] = .array(ocspRefs) }
            if !crlRefs.isEmpty { e["CRL"] = .array(crlRefs) }
            e["TU"] = .string(Data(PDFDate.format(Date()).utf8), hex: false)
            vri[key] = .dict(e)
        }
        if !signatures.isEmpty { dss["VRI"] = .dict(vri) }
        dss["Type"] = .name("DSS")
        if let r = catalog["DSS"]?.refValue { u.replace(r, with: .dict(dss)) } else { catalog["DSS"] = .ref(u.add(.dict(dss))) }
        // The DSS is a PDF 2.0 feature that older readers know as an extension.
        var ext = f.dict(catalog["Extensions"]) ?? PDFDict()
        if ext["ESIC"] == nil { ext["ESIC"] = .dict(PDFDict([("BaseVersion", .name("1.7")), ("ExtensionLevel", .int(5))])); catalog["Extensions"] = .dict(ext) }
        guard let cr = f.catalogRef else { throw SigningError.notAllowed(L("The document has no catalogue.")) }
        u.replace(cr, with: .dict(catalog))
        return u.data()
    }

    // MARK: stand-ins for tests and the self-test

    /// An OCSP answer about `c`, signed by its issuer `ca`.
    public static func makeTestOCSPResponse(for c: Certificate, by ca: DigitalID, status: Status = .good, now: Date = Date()) throws -> Data {
        let st: Data
        switch status {
        case .good: st = DER.implicitPrimitive(0, content: Data())
        case .revoked(let d): st = DER.implicitConstructed(1, content: DER.generalizedTime(d ?? now))
        case .unknown: st = DER.implicitPrimitive(2, content: Data())
        }
        let single = DER.sequence([certID(c, issuer: ca.certificate), st, DER.generalizedTime(now), DER.explicit(0, DER.generalizedTime(now.addingTimeInterval(7 * 86400)))])
        let keyHash = Digest.hash(ca.certificate.publicKeyBits, oid: OID.sha1)!
        let tbs = DER.sequence([DER.explicit(2, DER.octetString(keyHash)), DER.generalizedTime(now), DER.sequence([single])])
        let sig = try ca.sign(tbs)
        let basic = DER.sequence([tbs, ca.algorithm.identifier, DER.bitString(sig)])
        return DER.sequence([DER.tlv(0x0a, Data([0])), DER.explicit(0, DER.sequence([DER.oid(OID.ocspBasic), DER.octetString(basic)]))])
    }
    /// A CRL from `ca` listing `revoked`.
    public static func makeTestCRL(by ca: DigitalID, revoked: [Certificate] = [], now: Date = Date()) throws -> Data {
        var f = [DER.integer(1), ca.algorithm.identifier, ca.certificate.subject.raw, DER.time(now), DER.time(now.addingTimeInterval(7 * 86400))]
        if !revoked.isEmpty { f.append(DER.sequence(revoked.map { DER.sequence([$0.serialNode, DER.time(now)]) })) }
        let tbs = DER.sequence(f)
        return DER.sequence([tbs, ca.algorithm.identifier, DER.bitString(try ca.sign(tbs))])
    }
}
