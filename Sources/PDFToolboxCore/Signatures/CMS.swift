import Foundation
import Security

/// CMS signed data (RFC 5652), detached, as PDF signatures carry it: PKCS#7 ("adbe.pkcs7.detached") or CAdES
/// ("ETSI.CAdES.detached", the PAdES baseline). Timestamp tokens (RFC 3161) are CMS signed data too.
public enum CMS {
    public enum Format: String, CaseIterable, Codable, Sendable {
        case pkcs7 = "adbe.pkcs7.detached", cades = "ETSI.CAdES.detached"
        public var title: String { self == .pkcs7 ? L("PKCS#7 (works with every reader)") : L("CAdES (PAdES baseline)") }
    }

    public static func attribute(_ oid: String, _ value: Data) -> Data { DER.sequence([DER.oid(oid), DER.set([value])]) }

    /// The signed attributes for a detached signature over data with this digest.
    public static func signedAttributes(digest: Data, digestOID: String, signer: Certificate, format: Format, time: Date) -> Data {
        var attrs = [attribute(OID.contentType, DER.oid(OID.data)), attribute(OID.messageDigest, DER.octetString(digest))]
        switch format {
        case .pkcs7:
            attrs.append(attribute(OID.signingTime, DER.time(time)))
        case .cades:
            // signing-certificate-v2: the signer's certificate hash ties the signature to it (no signing-time: the
            // claimed time is the PDF's /M).
            let certHash = Digest.hash(signer.der, oid: OID.sha256) ?? Data()
            let issuerSerial = DER.sequence([DER.sequence([DER.explicit(4, signer.issuer.raw)]), signer.serialNode])
            let essCertIDv2 = DER.sequence([DER.octetString(certHash), issuerSerial])
            attrs.append(attribute(OID.signingCertificateV2, DER.sequence([DER.sequence([essCertIDv2])])))
        }
        return DER.set(attrs)
    }

    /// Detached signed data over `content`; `timestamp` turns the signature value into a timestamp token
    /// (requested from a timestamp server) that is stored with it.
    public static func sign(content: Data, with id: DigitalID, format: Format, time: Date = Date(),
                            timestamp: ((Data) throws -> Data)? = nil, revocation: Data? = nil) throws -> Data {
        let alg = id.algorithm
        guard let digest = Digest.hash(content, oid: alg.digestOID) else { throw SigningError.unsupported("digest") }
        var attrsSet = signedAttributes(digest: digest, digestOID: alg.digestOID, signer: id.certificate, format: format, time: time)
        if let rev = revocation, format == .pkcs7 {
            // Adobe's revocation archive is a signed attribute in PKCS#7 signatures; add it before signing.
            let node = DERNode.parse(attrsSet)!
            attrsSet = DER.set(node.children.map(\.raw) + [attribute(OID.adobeRevocationInfo, rev)])
        }
        let signature = try id.sign(attrsSet)
        var unsigned: [Data] = []
        if let ts = timestamp {
            let token = try ts(signature)
            unsigned.append(attribute(OID.timeStampToken, token))
        }
        var signerInfo = [DER.integer(1),
                          DER.sequence([id.certificate.issuer.raw, id.certificate.serialNode]),
                          Digest.identifier(alg.digestOID),
                          DER.implicitConstructed(0, content: DERNode.parse(attrsSet)!.content),
                          alg.isRSA ? DER.algorithm(OID.rsaEncryption, nullParams: true) : DER.algorithm(alg.oid),
                          DER.octetString(signature)]
        if !unsigned.isEmpty { signerInfo.append(DER.implicitConstructed(1, content: unsigned.reduce(Data(), +))) }
        let certs = ([id.certificate] + id.chain).map(\.der)
        let signedData = DER.sequence([
            DER.integer(1),
            DER.set([Digest.identifier(alg.digestOID)]),
            DER.sequence([DER.oid(OID.data)]),
            DER.implicitConstructed(0, content: certs.reduce(Data(), +)),
            DER.set([DER.sequence(signerInfo)]),
        ])
        return DER.sequence([DER.oid(OID.signedData), DER.explicit(0, signedData)])
    }

    /// A parsed signed-data message.
    public struct SignedMessage {
        public let certificates: [Certificate]
        public let signer: Certificate?
        public let digestOID: String
        public let signatureAlgorithm: SignatureAlgorithm?
        public let signedAttributes: DERNode?
        public let signature: Data
        public let unsignedAttributes: DERNode?
        /// Content carried inside (timestamp tokens carry their TSTInfo); nil when detached.
        public let content: Data?
        public let contentType: String

        public init?(der: Data) {
            guard let ci = DERNode.parse(der), ci[0]?.oid == OID.signedData, let sd = ci.context(0)?[0] else { return nil }
            var f = sd.children
            guard f.count >= 4 else { return nil }
            let encap = f[2]
            contentType = encap[0]?.oid ?? ""
            content = encap.context(0)?[0]?.content
            f.removeFirst(3)
            var certs: [Certificate] = []
            if let c = f.first(where: { $0.contextNumber == 0 }) { certs = c.children.compactMap { Certificate(der: $0.raw) } }
            certificates = certs
            guard let infos = f.last, infos.tag == 0x31, let si = infos[0] else { return nil }
            let s = si.children
            guard s.count >= 5 else { return nil }
            let sid = s[1]
            if sid.tag == 0x30, let issuer = sid[0], let serial = sid[1] {
                signer = certs.first { $0.issuer.raw == issuer.raw && $0.serial == serial.unsignedBytes }
            } else if sid.contextNumber == 0 {
                signer = certs.first { $0.subjectKeyID == sid.content }
            } else { signer = nil }
            digestOID = s[2][0]?.oid ?? ""
            var k = 3
            if s[k].contextNumber == 0 { signedAttributes = s[k]; k += 1 } else { signedAttributes = nil }
            guard k + 1 < s.count else { return nil }
            signatureAlgorithm = SignatureAlgorithm(digest: digestOID, signature: s[k][0]?.oid ?? "")
            signature = s[k + 1].content
            unsignedAttributes = k + 2 < s.count && s[k + 2].contextNumber == 1 ? s[k + 2] : nil
        }

        func attribute(_ oid: String, in set: DERNode?) -> DERNode? {
            set?.children.first { $0[0]?.oid == oid }?[1]?[0]
        }
        public var messageDigest: Data? { attribute(OID.messageDigest, in: signedAttributes)?.content }
        public var signingTime: Date? { attribute(OID.signingTime, in: signedAttributes)?.date }
        public var hasSigningCertificateV2: Bool { attribute(OID.signingCertificateV2, in: signedAttributes) != nil }
        public var timestampToken: Data? { attribute(OID.timeStampToken, in: unsignedAttributes)?.raw }
        public var revocationArchive: DERNode? { attribute(OID.adobeRevocationInfo, in: signedAttributes) }

        /// Whether the signer's key made the signature over the signed attributes (or the content itself).
        public func signatureIsIntact(content detached: Data?) -> Bool {
            guard let cert = signer, let key = cert.publicKey, let alg = signatureAlgorithm else { return false }
            let message: Data
            if let sa = signedAttributes {
                var raw = sa.raw
                raw[raw.startIndex] = 0x31            // signed over as a SET, stored as [0]
                message = raw
            } else if let d = detached ?? content { message = d } else { return false }
            return SecKeyVerifySignature(key, alg.secAlgorithm, message as CFData, signature as CFData, nil)
        }
        /// Whether the content's digest is the one that was signed.
        public func digestMatches(_ data: Data) -> Bool {
            guard let want = messageDigest, let got = Digest.hash(data, oid: digestOID) else { return false }
            return want == got
        }
    }

    /// TSTInfo of a timestamp token: when, by whom (the token's signer), over which digest.
    public struct TimestampInfo {
        public let time: Date
        public let digestOID: String
        public let imprint: Data
        public let token: SignedMessage
        public var authority: Certificate? { token.signer }

        public init?(token der: Data) {
            guard let m = SignedMessage(der: der), m.contentType == OID.tstInfo, let c = m.content, let info = DERNode.parse(c) else { return nil }
            let f = info.children
            guard f.count >= 5, let alg = f[2][0]?[0]?.oid, let imp = f[2][1]?.content, let t = f[4].date else { return nil }
            time = t; digestOID = alg; imprint = imp; token = m
        }
        /// The token is signed by its authority and was made over these bytes (a signature value).
        public func covers(_ data: Data) -> Bool {
            guard Digest.hash(data, oid: digestOID) == imprint, let c = token.content else { return false }
            return token.digestMatches(c) && token.signatureIsIntact(content: c)
        }
    }

    /// An RFC 3161 request for a timestamp over `data` (the signature value), asking for the server's certificate.
    public static func timestampRequest(for data: Data, nonce: Data? = nil) -> Data {
        let imprint = DER.sequence([Digest.identifier(OID.sha256), DER.octetString(Digest.hash(data, oid: OID.sha256)!)])
        var f = [DER.integer(1), imprint]
        if let n = nonce { f.append(DER.unsignedInteger(n)) }
        f.append(DER.boolean(true))
        return DER.sequence(f)
    }
    /// The token from a timestamp server's answer, or why there is none.
    public static func timestampToken(fromResponse der: Data) throws -> Data {
        guard let r = DERNode.parse(der), let status = r[0], let code = status[0]?.int else { throw SigningError.timestampFailed(L("The server’s answer can’t be read.")) }
        guard code == 0 || code == 1 else {
            let text = status[1]?.children.compactMap(\.string).joined(separator: " ") ?? ""
            throw SigningError.timestampFailed(text.isEmpty ? String(format: L("The server refused (status %d)."), code) : text)
        }
        guard let token = r[1]?.raw else { throw SigningError.timestampFailed(L("The answer has no timestamp.")) }
        return token
    }
}
