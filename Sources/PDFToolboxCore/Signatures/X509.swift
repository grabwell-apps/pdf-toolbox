import Foundation
import Security
import CryptoKit

/// A distinguished name: the parts shown to people (name, e-mail, organisation…) and the exact encoding.
public struct DistinguishedName: Equatable {
    public var raw: Data
    public var parts: [(oid: String, value: String)]
    public static func == (a: Self, b: Self) -> Bool { a.raw == b.raw }
    public func value(_ oid: String) -> String? { parts.first { $0.oid == oid }?.value }
    public var commonName: String? { value(OID.commonName) }
    public var email: String? { value(OID.email) }
    public var organization: String? { value(OID.organization) }
    /// "CN=…, O=…, C=…" in the usual reading order.
    public var display: String {
        let short: [String: String] = [OID.commonName: "CN", OID.organization: "O", OID.organizationalUnit: "OU", OID.locality: "L",
                                       OID.state: "ST", OID.country: "C", OID.email: "E"]
        return parts.map { "\(short[$0.oid] ?? $0.oid)=\($0.value)" }.joined(separator: ", ")
    }
    init(node: DERNode) {
        raw = node.raw
        parts = node.children.flatMap { rdn in rdn.children.compactMap { atv -> (String, String)? in
            guard let o = atv[0]?.oid, let v = atv[1]?.string else { return nil }
            return (o, v)
        } }
    }
    /// Builds a name from parts in the given order (country as PrintableString, e-mail as IA5String, the rest UTF-8).
    public static func make(_ parts: [(String, String)]) -> DistinguishedName {
        let rdns = parts.filter { !$0.1.isEmpty }.map { (o, v) -> Data in
            let value = o == OID.country ? DER.printable(v) : o == OID.email ? DER.ia5(v) : DER.utf8(v)
            return DER.set([DER.sequence([DER.oid(o), value])])
        }
        return DistinguishedName(node: DERNode.parse(DER.sequence(rdns))!)
    }
}

/// An X.509 certificate (RFC 5280), read for what people see and what signing and checking need.
public struct Certificate: Equatable {
    public let der: Data
    public let tbs: Data
    public let serial: Data
    public let serialNode: Data
    public let issuer: DistinguishedName
    public let subject: DistinguishedName
    public let notBefore: Date
    public let notAfter: Date
    public let spki: Data
    public let publicKeyAlgorithm: String
    public let curve: String?
    public let publicKeyBits: Data
    public let signatureAlgorithm: String
    public let signature: Data
    public let keyUsage: Set<KeyUsage>
    public let extendedKeyUsage: [String]
    public let isCA: Bool
    public let subjectKeyID: Data?
    public let authorityKeyID: Data?
    public let ocspURLs: [String]
    public let issuerURLs: [String]
    public let crlURLs: [String]

    public enum KeyUsage: Int, CaseIterable { case digitalSignature = 0, nonRepudiation, keyEncipherment, dataEncipherment, keyAgreement, keyCertSign, cRLSign }

    public static func == (a: Self, b: Self) -> Bool { a.der == b.der }

    public init?(der: Data) {
        guard let cert = DERNode.parse(der), cert.tag == 0x30, let tbsN = cert[0], let algN = cert[1], let sigN = cert[2],
              let sigBits = sigN.bitStringBytes else { return nil }
        self.der = cert.raw
        tbs = tbsN.raw
        signatureAlgorithm = algN[0]?.oid ?? ""
        signature = sigBits
        var f = tbsN.children
        if f.first?.contextNumber == 0 { f.removeFirst() }                 // version
        guard f.count >= 6, f[0].tag == 0x02 else { return nil }
        serial = f[0].unsignedBytes; serialNode = f[0].raw
        issuer = DistinguishedName(node: f[2])
        guard let nb = f[3][0]?.date, let na = f[3][1]?.date else { return nil }
        notBefore = nb; notAfter = na
        subject = DistinguishedName(node: f[4])
        spki = f[5].raw
        publicKeyAlgorithm = f[5][0]?[0]?.oid ?? ""
        curve = f[5][0]?[1]?.oid
        publicKeyBits = f[5][1]?.bitStringBytes ?? Data()
        var ku = Set<KeyUsage>(), eku: [String] = [], ca = false, ski: Data?, aki: Data?, ocsp: [String] = [], issuers: [String] = [], crls: [String] = []
        if let ext = f.first(where: { $0.contextNumber == 3 })?[0] {
            for e in ext.children {
                guard let id = e[0]?.oid, let value = e.children.last, value.tag == 0x04, let inner = DERNode.parse(value.content) else { continue }
                switch id {
                case OID.keyUsage:
                    if let bits = inner.bitStringBytes {
                        for u in KeyUsage.allCases where bits.count > u.rawValue / 8 && bits[bits.startIndex + u.rawValue / 8] & (0x80 >> UInt8(u.rawValue % 8)) != 0 { ku.insert(u) }
                    }
                case OID.extKeyUsage: eku = inner.children.compactMap(\.oid)
                case OID.basicConstraints: ca = inner[0]?.bool ?? false
                case OID.subjectKeyIdentifier: ski = inner.content
                case OID.authorityKeyIdentifier: aki = inner.context(0)?.content
                case OID.authorityInfoAccess:
                    for ad in inner.children {
                        guard let m = ad[0]?.oid, let loc = ad[1], loc.contextNumber == 6, let u = String(data: loc.content, encoding: .ascii) else { continue }
                        if m == OID.ocsp { ocsp.append(u) } else if m == OID.caIssuers { issuers.append(u) }
                    }
                case OID.crlDistributionPoints:
                    // DistributionPoint → [0] name → [0] fullName → [6] URI
                    for dp in inner.children {
                        for gn in dp.context(0)?.context(0)?.children ?? [] where gn.contextNumber == 6 {
                            if let u = String(data: gn.content, encoding: .ascii) { crls.append(u) }
                        }
                    }
                default: break
                }
            }
        }
        keyUsage = ku; extendedKeyUsage = eku; isCA = ca; subjectKeyID = ski; authorityKeyID = aki
        ocspURLs = ocsp; issuerURLs = issuers; crlURLs = crls
    }

    public var isSelfSigned: Bool { subject == issuer && (try? verifySignature(by: self)) == true }
    public func isValid(at d: Date) -> Bool { d >= notBefore && d <= notAfter }
    /// What people call the certificate: its common name, else its e-mail, else the whole name.
    public var name: String { subject.commonName ?? subject.email ?? subject.display }

    public var sha1Fingerprint: String { Insecure.SHA1.hash(data: der).map { String(format: "%02X", $0) }.joined(separator: " ") }
    public var sha256Fingerprint: String { SHA256.hash(data: der).map { String(format: "%02X", $0) }.joined(separator: " ") }
    public var keyDescription: String {
        if publicKeyAlgorithm == OID.ecPublicKey { return curve == OID.p384 ? "ECDSA P-384" : "ECDSA P-256" }
        if let k = publicKey, let attrs = SecKeyCopyAttributes(k) as? [CFString: Any], let bits = attrs[kSecAttrKeySizeInBits] as? Int { return "RSA \(bits)" }
        return "RSA"
    }

    /// The public key as a Security key.
    public var publicKey: SecKey? {
        let type = publicKeyAlgorithm == OID.ecPublicKey ? kSecAttrKeyTypeECSECPrimeRandom : kSecAttrKeyTypeRSA
        return SecKeyCreateWithData(publicKeyBits as CFData, [kSecAttrKeyType: type, kSecAttrKeyClass: kSecAttrKeyClassPublic] as CFDictionary, nil)
    }

    /// Whether `issuerCert`'s key made this certificate's signature.
    public func verifySignature(by issuerCert: Certificate) throws -> Bool {
        guard let key = issuerCert.publicKey, let alg = SignatureAlgorithm(oid: signatureAlgorithm)?.secAlgorithm else { return false }
        return SecKeyVerifySignature(key, alg, tbs as CFData, signature as CFData, nil)
    }

    public var secCertificate: SecCertificate? { SecCertificateCreateWithData(nil, der as CFData) }
}

/// The signature algorithms we make and check.
public enum SignatureAlgorithm {
    case rsaSHA256, rsaSHA384, rsaSHA512, rsaSHA1, ecdsaSHA256, ecdsaSHA384, ecdsaSHA512
    public init?(oid: String) {
        switch oid {
        case OID.sha256WithRSA: self = .rsaSHA256
        case OID.sha384WithRSA: self = .rsaSHA384
        case OID.sha512WithRSA: self = .rsaSHA512
        case OID.sha1WithRSA: self = .rsaSHA1
        case OID.ecdsaSHA256: self = .ecdsaSHA256
        case OID.ecdsaSHA384: self = .ecdsaSHA384
        case OID.ecdsaSHA512: self = .ecdsaSHA512
        default: return nil
        }
    }
    /// From CMS: a digest algorithm and a signature algorithm that may name only the key type (rsaEncryption).
    public init?(digest: String, signature: String) {
        if let s = SignatureAlgorithm(oid: signature) { self = s; return }
        let rsa = signature == OID.rsaEncryption, ec = signature == OID.ecPublicKey
        guard rsa || ec else { return nil }
        switch digest {
        case OID.sha256: self = rsa ? .rsaSHA256 : .ecdsaSHA256
        case OID.sha384: self = rsa ? .rsaSHA384 : .ecdsaSHA384
        case OID.sha512: self = rsa ? .rsaSHA512 : .ecdsaSHA512
        case OID.sha1 where rsa: self = .rsaSHA1
        default: return nil
        }
    }
    public var oid: String {
        switch self {
        case .rsaSHA256: return OID.sha256WithRSA
        case .rsaSHA384: return OID.sha384WithRSA
        case .rsaSHA512: return OID.sha512WithRSA
        case .rsaSHA1: return OID.sha1WithRSA
        case .ecdsaSHA256: return OID.ecdsaSHA256
        case .ecdsaSHA384: return OID.ecdsaSHA384
        case .ecdsaSHA512: return OID.ecdsaSHA512
        }
    }
    public var isRSA: Bool { [.rsaSHA256, .rsaSHA384, .rsaSHA512, .rsaSHA1].contains(self) }
    public var digestOID: String {
        switch self {
        case .rsaSHA256, .ecdsaSHA256: return OID.sha256
        case .rsaSHA384, .ecdsaSHA384: return OID.sha384
        case .rsaSHA512, .ecdsaSHA512: return OID.sha512
        case .rsaSHA1: return OID.sha1
        }
    }
    public var secAlgorithm: SecKeyAlgorithm {
        switch self {
        case .rsaSHA256: return .rsaSignatureMessagePKCS1v15SHA256
        case .rsaSHA384: return .rsaSignatureMessagePKCS1v15SHA384
        case .rsaSHA512: return .rsaSignatureMessagePKCS1v15SHA512
        case .rsaSHA1: return .rsaSignatureMessagePKCS1v15SHA1
        case .ecdsaSHA256: return .ecdsaSignatureMessageX962SHA256
        case .ecdsaSHA384: return .ecdsaSignatureMessageX962SHA384
        case .ecdsaSHA512: return .ecdsaSignatureMessageX962SHA512
        }
    }
    /// The AlgorithmIdentifier written in a certificate or a CMS SignerInfo.
    public var identifier: Data { DER.algorithm(oid, nullParams: isRSA) }
}

public enum Digest {
    public static func hash(_ d: Data, oid: String) -> Data? {
        switch oid {
        case OID.sha256: return Data(SHA256.hash(data: d))
        case OID.sha384: return Data(SHA384.hash(data: d))
        case OID.sha512: return Data(SHA512.hash(data: d))
        case OID.sha1: return Data(Insecure.SHA1.hash(data: d))
        default: return nil
        }
    }
    public static func identifier(_ oid: String) -> Data { DER.algorithm(oid) }
}

/// A digital ID: a private key with its certificate and the certificates above it.
public struct DigitalID {
    public let key: SecKey
    public let certificate: Certificate
    public let chain: [Certificate]
    public init(key: SecKey, certificate: Certificate, chain: [Certificate] = []) { self.key = key; self.certificate = certificate; self.chain = chain }

    public var algorithm: SignatureAlgorithm {
        if certificate.publicKeyAlgorithm == OID.ecPublicKey { return certificate.curve == OID.p384 ? .ecdsaSHA384 : .ecdsaSHA256 }
        return .rsaSHA256
    }
    public func sign(_ message: Data) throws -> Data {
        var err: Unmanaged<CFError>?
        guard let s = SecKeyCreateSignature(key, algorithm.secAlgorithm, message as CFData, &err) as Data? else {
            throw SigningError.keyRefused(err?.takeRetainedValue().localizedDescription ?? "")
        }
        return s
    }

    /// Details for a new self-signed ID (T-A6.20).
    public struct Request {
        public var name: String
        public var email: String
        public var organization = "", unit = "", locality = "", state = "", country = ""
        public var years = 5
        public var ecdsa = false
        public var rsaBits = 2048
        public init(name: String, email: String) { self.name = name; self.email = email }
    }

    /// A new key pair and a self-signed certificate for signing documents. The key stays in memory: the app decides
    /// where it is kept (an ID file it writes, or the keychain).
    public static func makeSelfSigned(_ r: Request, now: Date = Date()) throws -> DigitalID {
        try make(r, issuer: nil, now: now)
    }
    /// A self-signed certificate authority (tests and the self-test's stand-in authority).
    public static func makeSelfSignedCA(_ r: Request, now: Date = Date()) throws -> DigitalID {
        try make(r, issuer: nil, isCA: true, now: now)
    }
    /// A certificate issued by `ca` (tests and the self-test's stand-in authority; real IDs come from a CA).
    public static func issue(_ r: Request, by ca: DigitalID, isCA: Bool = false, ocspURL: String? = nil, crlURL: String? = nil, now: Date = Date()) throws -> DigitalID {
        try make(r, issuer: ca, isCA: isCA, ocspURL: ocspURL, crlURL: crlURL, now: now)
    }

    static func make(_ r: Request, issuer ca: DigitalID?, isCA: Bool = false, ocspURL: String? = nil, crlURL: String? = nil, now: Date) throws -> DigitalID {
        let attrs: [CFString: Any] = r.ecdsa
            ? [kSecAttrKeyType: kSecAttrKeyTypeECSECPrimeRandom, kSecAttrKeySizeInBits: 256, kSecAttrIsPermanent: false]
            : [kSecAttrKeyType: kSecAttrKeyTypeRSA, kSecAttrKeySizeInBits: r.rsaBits, kSecAttrIsPermanent: false]
        var err: Unmanaged<CFError>?
        guard let key = SecKeyCreateRandomKey(attrs as CFDictionary, &err), let pub = SecKeyCopyPublicKey(key),
              let pubBits = SecKeyCopyExternalRepresentation(pub, nil) as Data? else {
            throw SigningError.keyRefused(err?.takeRetainedValue().localizedDescription ?? "")
        }
        let name = DistinguishedName.make([(OID.commonName, r.name), (OID.organizationalUnit, r.unit), (OID.organization, r.organization),
                                           (OID.locality, r.locality), (OID.state, r.state), (OID.country, r.country), (OID.email, r.email)])
        let spki = r.ecdsa
            ? DER.sequence([DER.sequence([DER.oid(OID.ecPublicKey), DER.oid(OID.p256)]), DER.bitString(pubBits)])
            : DER.sequence([DER.algorithm(OID.rsaEncryption, nullParams: true), DER.bitString(pubBits)])
        let alg: SignatureAlgorithm = ca?.algorithm ?? (r.ecdsa ? .ecdsaSHA256 : .rsaSHA256)
        var serial = [UInt8](repeating: 0, count: 16)
        _ = SecRandomCopyBytes(kSecRandomDefault, serial.count, &serial)
        serial[0] &= 0x7f
        let ski = Data(Insecure.SHA1.hash(data: pubBits))
        // Key usage: digital signature + non-repudiation; extended: e-mail protection and document signing.
        // A CA: certificate and CRL signing instead.
        let ku = isCA ? DER.bitString(Data([0x06]), unusedBits: 1) : DER.bitString(Data([0xc0]), unusedBits: 6)
        var extList = [
            DER.sequence([DER.oid(OID.keyUsage), DER.boolean(true), DER.octetString(ku)]),
            DER.sequence([DER.oid(OID.subjectKeyIdentifier), DER.octetString(DER.octetString(ski))]),
            DER.sequence([DER.oid(OID.basicConstraints)] + (isCA ? [DER.boolean(true)] : []) + [DER.octetString(DER.sequence(isCA ? [DER.boolean(true)] : []))]),
        ]
        if !isCA { extList.insert(DER.sequence([DER.oid(OID.extKeyUsage), DER.octetString(DER.sequence([DER.oid(OID.ekuEmailProtection), DER.oid(OID.ekuDocumentSigning)]))]), at: 1) }
        if let ca, let aki = ca.certificate.subjectKeyID {
            extList.append(DER.sequence([DER.oid(OID.authorityKeyIdentifier), DER.octetString(DER.sequence([DER.implicitPrimitive(0, content: aki)]))]))
        }
        if let u = ocspURL {
            extList.append(DER.sequence([DER.oid(OID.authorityInfoAccess), DER.octetString(DER.sequence([DER.sequence([DER.oid(OID.ocsp), DER.implicitPrimitive(6, content: Data(u.utf8))])]))]))
        }
        if let u = crlURL {
            extList.append(DER.sequence([DER.oid(OID.crlDistributionPoints), DER.octetString(DER.sequence([DER.sequence([DER.explicit(0, DER.implicitConstructed(0, content: DER.implicitPrimitive(6, content: Data(u.utf8))))])]))]))
        }
        let exts = DER.sequence(extList)
        let end = Calendar(identifier: .gregorian).date(byAdding: .year, value: max(1, r.years), to: now) ?? now
        let tbs = DER.sequence([
            DER.explicit(0, DER.integer(2)),
            DER.unsignedInteger(Data(serial)),
            alg.identifier,
            ca?.certificate.subject.raw ?? name.raw,
            DER.sequence([DER.time(now.addingTimeInterval(-60)), DER.time(end)]),
            name.raw,
            spki,
            DER.explicit(3, exts),
        ])
        guard let sig = SecKeyCreateSignature(ca?.key ?? key, alg.secAlgorithm, tbs as CFData, &err) as Data? else {
            throw SigningError.keyRefused(err?.takeRetainedValue().localizedDescription ?? "")
        }
        let der = DER.sequence([tbs, alg.identifier, DER.bitString(sig)])
        guard let cert = Certificate(der: der) else { throw SigningError.badCertificate }
        return DigitalID(key: key, certificate: cert, chain: ca.map { [$0.certificate] + $0.chain } ?? [])
    }
}

public enum SigningError: Error, LocalizedError, Equatable {
    case keyRefused(String), badCertificate, noRoom, certificateExpired, notAllowed(String), timestampFailed(String), unsupported(String)
    public var errorDescription: String? {
        switch self {
        case .keyRefused(let s): return L("The digital ID couldn’t sign.") + (s.isEmpty ? "" : " " + s)
        case .badCertificate: return L("The certificate can’t be read.")
        case .noRoom: return L("The signature is larger than the space kept for it.")
        case .certificateExpired: return L("The digital ID’s certificate has expired or isn’t valid yet.")
        case .notAllowed(let s): return s
        case .timestampFailed(let s): return L("A timestamp couldn’t be added.") + (s.isEmpty ? "" : " " + s)
        case .unsupported(let s): return s
        }
    }
}
