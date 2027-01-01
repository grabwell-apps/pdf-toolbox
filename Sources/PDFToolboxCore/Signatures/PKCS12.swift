import Foundation
import Security
import CommonCrypto
import CryptoKit

/// Digital ID files (.p12 / .pfx, RFC 7292): read with their password into a key and certificates, and written for
/// IDs made here (T-A6.8, T-A6.20). Reading needs no keychain, so nothing is added to the Mac's keychains.
public enum PKCS12 {
    static let keyBag = "1.2.840.113549.1.12.10.1.1", shroudedKeyBag = "1.2.840.113549.1.12.10.1.2", certBag = "1.2.840.113549.1.12.10.1.3"
    static let x509Cert = "1.2.840.113549.1.9.22.1", friendlyName = "1.2.840.113549.1.9.20", localKeyID = "1.2.840.113549.1.9.21"
    static let encryptedData = "1.2.840.113549.1.7.6"
    static let pbeSHA3DES = "1.2.840.113549.1.12.1.3", pbeSHA2DES = "1.2.840.113549.1.12.1.4"
    static let pbeSHARC2_128 = "1.2.840.113549.1.12.1.5", pbeSHARC2_40 = "1.2.840.113549.1.12.1.6"
    static let pbes2 = "1.2.840.113549.1.5.13", pbkdf2 = "1.2.840.113549.1.5.12"
    static let hmacSHA1 = "1.2.840.113549.2.7", hmacSHA256 = "1.2.840.113549.2.9", hmacSHA384 = "1.2.840.113549.2.10", hmacSHA512 = "1.2.840.113549.2.11"
    static let aes128CBC = "2.16.840.1.101.3.4.1.2", aes192CBC = "2.16.840.1.101.3.4.1.22", aes256CBC = "2.16.840.1.101.3.4.1.42", desEDE3CBC = "1.2.840.113549.3.7"

    public enum Failure: Error, LocalizedError, Equatable {
        case wrongPassword, unreadable, noKey, unsupported(String)
        public var errorDescription: String? {
            switch self {
            case .wrongPassword: return L("The password is wrong.")
            case .unreadable: return L("The file isn’t a digital ID file this app can read.")
            case .noKey: return L("The file has certificates but no private key, so it can’t sign.")
            case .unsupported(let s): return String(format: L("The ID file uses an encryption this app doesn’t support (%@)."), s)
            }
        }
    }

    // MARK: reading

    public static func read(_ data: Data, password: String) throws -> DigitalID {
        guard let pfx = DERNode.parse(data), pfx[0]?.int == 3, let auth = pfx[1], auth[0]?.oid == OID.data,
              let authContent = auth.context(0)?[0], authContent.tag == 0x04 else { throw Failure.unreadable }
        let safeBytes = authContent.content
        if let mac = pfx[2] {
            guard let alg = mac[0]?[0]?[0]?.oid, let want = mac[0]?[1]?.content, let salt = mac[1]?.content else { throw Failure.unreadable }
            let iter = mac[2]?.int ?? 1
            guard let got = macValue(safeBytes, password: password, salt: salt, iterations: iter, digest: alg) else { throw Failure.unsupported(alg) }
            if got != want {
                // Some tools use an empty password as no password at all.
                if password.isEmpty, let g2 = macValue(safeBytes, password: nil, salt: salt, iterations: iter, digest: alg), g2 == want {
                } else { throw Failure.wrongPassword }
            }
        }
        guard let safe = DERNode.parse(safeBytes) else { throw Failure.unreadable }
        var keys: [(Data?, Data)] = []                 // (local key id, PKCS#8)
        var certs: [(Data?, Data)] = []
        for ci in safe.children {
            var contents: Data?
            switch ci[0]?.oid {
            case OID.data?: contents = ci.context(0)?[0]?.content
            case encryptedData?:
                guard let eci = ci.context(0)?[0]?[1], let alg = eci[1], let enc = eci.context(0) else { throw Failure.unreadable }
                contents = try decrypt(enc.isConstructed ? enc.children.map(\.content).reduce(Data(), +) : enc.content, algorithm: alg, password: password)
            default: continue
            }
            guard let c = contents, let bags = DERNode.parse(c) else { throw Failure.wrongPassword }
            for bag in bags.children {
                let attrs = bag[2]
                let keyID = attrs?.children.first { $0[0]?.oid == localKeyID }?[1]?[0]?.content
                guard let value = bag.context(0)?[0] else { continue }
                switch bag[0]?.oid {
                case keyBag?: keys.append((keyID, value.raw))
                case shroudedKeyBag?:
                    guard let alg = value[0], let enc = value[1]?.content else { continue }
                    keys.append((keyID, try decrypt(enc, algorithm: alg, password: password)))
                case certBag?:
                    if value[0]?.oid == x509Cert, let der = value.context(0)?[0]?.content { certs.append((keyID, der)) }
                default: break
                }
            }
        }
        let parsed = certs.compactMap { (id, der) in Certificate(der: der).map { (id, $0) } }
        guard let (kid, pkcs8) = keys.first else { throw Failure.noKey }
        // The certificate for the key: same local key id, or the one whose public key matches.
        var leaf = parsed.first { $0.0 != nil && $0.0 == kid }?.1
        let key = try privateKey(pkcs8, certificates: parsed.map(\.1), leaf: &leaf)
        guard let cert = leaf else { throw Failure.noKey }
        let chain = parsed.map(\.1).filter { $0 != cert }
        return DigitalID(key: key, certificate: cert, chain: chain)
    }

    static func privateKey(_ pkcs8: Data, certificates: [Certificate], leaf: inout Certificate?) throws -> SecKey {
        guard let pki = DERNode.parse(pkcs8), let alg = pki[1]?[0]?.oid, let inner = pki[2]?.content else { throw Failure.wrongPassword }
        func make(_ bits: Data, _ type: CFString) -> SecKey? {
            SecKeyCreateWithData(bits as CFData, [kSecAttrKeyType: type, kSecAttrKeyClass: kSecAttrKeyClassPrivate] as CFDictionary, nil)
        }
        if alg == OID.rsaEncryption {
            guard let k = make(inner, kSecAttrKeyTypeRSA) else { throw Failure.unreadable }
            if leaf == nil, let pub = SecKeyCopyPublicKey(k).flatMap({ SecKeyCopyExternalRepresentation($0, nil) as Data? }) {
                leaf = certificates.first { $0.publicKeyBits == pub }
            }
            return k
        }
        if alg == OID.ecPublicKey {
            guard let ec = DERNode.parse(inner), let d = ec[1]?.content else { throw Failure.unreadable }
            var pub = ec.context(1)?[0]?.bitStringBytes
            if leaf == nil, let p = pub { leaf = certificates.first { $0.publicKeyBits == p } }
            if pub == nil { pub = leaf?.publicKeyBits }
            guard let p = pub, let k = make(p + d, kSecAttrKeyTypeECSECPrimeRandom) else { throw Failure.unreadable }
            return k
        }
        throw Failure.unsupported(alg)
    }

    // MARK: writing

    /// An ID file protected by `password`: the key and certificates encrypted with SHA-1 and Triple DES and checked
    /// with HMAC-SHA1, the form every Mac and Windows app reads.
    public static func write(_ id: DigitalID, password: String, name: String? = nil, iterations: Int = 2048) throws -> Data {
        guard let raw = SecKeyCopyExternalRepresentation(id.key, nil) as Data? else { throw SigningError.keyRefused(L("The key can’t be saved.")) }
        let pkcs8: Data
        if id.certificate.publicKeyAlgorithm == OID.ecPublicKey {
            let coordLen = (raw.count - 1) / 3
            let pub = raw.prefix(1 + coordLen * 2), d = raw.suffix(coordLen)
            let curve = id.certificate.curve ?? OID.p256
            let ecKey = DER.sequence([DER.integer(1), DER.octetString(Data(d)), DER.explicit(1, DER.bitString(Data(pub)))])
            pkcs8 = DER.sequence([DER.integer(0), DER.sequence([DER.oid(OID.ecPublicKey), DER.oid(curve)]), DER.octetString(ecKey)])
        } else {
            pkcs8 = DER.sequence([DER.integer(0), DER.algorithm(OID.rsaEncryption, nullParams: true), DER.octetString(raw)])
        }
        let keyID = Data(Insecure.SHA1.hash(data: id.certificate.der))
        func attrs(_ withName: Bool) -> Data {
            var a = [DER.sequence([DER.oid(localKeyID), DER.set([DER.octetString(keyID)])])]
            if withName, let n = name ?? Optional(id.certificate.name) {
                var bmp = Data(); for u in n.utf16 { bmp.append(UInt8(u >> 8)); bmp.append(UInt8(u & 0xff)) }
                a.append(DER.sequence([DER.oid(friendlyName), DER.set([DER.tlv(0x1e, bmp)])]))
            }
            return DER.set(a)
        }
        func pbeParams() -> (Data, Data) {
            var salt = [UInt8](repeating: 0, count: 8); _ = SecRandomCopyBytes(kSecRandomDefault, 8, &salt)
            return (Data(salt), DER.sequence([DER.oid(pbeSHA3DES), DER.sequence([DER.octetString(Data(salt)), DER.integer(iterations)])]))
        }
        // Key bag.
        let (ksalt, kalg) = pbeParams()
        let encKey = try pkcs12Crypt(pkcs8, password: password, salt: ksalt, iterations: iterations, encrypt: true, alg: pbeSHA3DES)
        let keyBagDER = DER.sequence([DER.oid(shroudedKeyBag), DER.explicit(0, DER.sequence([kalg, DER.octetString(encKey)])), attrs(true)])
        let keySafe = DER.sequence([keyBagDER])
        // Certificate bags, encrypted.
        var certBags = [DER.sequence([DER.oid(certBag), DER.explicit(0, DER.sequence([DER.oid(x509Cert), DER.explicit(0, DER.octetString(id.certificate.der))])), attrs(true)])]
        for c in id.chain { certBags.append(DER.sequence([DER.oid(certBag), DER.explicit(0, DER.sequence([DER.oid(x509Cert), DER.explicit(0, DER.octetString(c.der))]))])) }
        let certSafe = DER.sequence(certBags)
        let (csalt, calg) = pbeParams()
        let encCerts = try pkcs12Crypt(certSafe, password: password, salt: csalt, iterations: iterations, encrypt: true, alg: pbeSHA3DES)
        let encData = DER.sequence([DER.integer(0), DER.sequence([DER.oid(OID.data), calg, DER.implicitPrimitive(0, content: encCerts)])])
        let authSafe = DER.sequence([
            DER.sequence([DER.oid(encryptedData), DER.explicit(0, encData)]),
            DER.sequence([DER.oid(OID.data), DER.explicit(0, DER.octetString(keySafe))]),
        ])
        var msalt = [UInt8](repeating: 0, count: 8); _ = SecRandomCopyBytes(kSecRandomDefault, 8, &msalt)
        let mac = macValue(authSafe, password: password, salt: Data(msalt), iterations: iterations, digest: OID.sha1)!
        let macData = DER.sequence([DER.sequence([DER.algorithm(OID.sha1, nullParams: true), DER.octetString(mac)]), DER.octetString(Data(msalt)), DER.integer(iterations)])
        return DER.sequence([DER.integer(3), DER.sequence([DER.oid(OID.data), DER.explicit(0, DER.octetString(authSafe))]), macData])
    }

    // MARK: cryptography (RFC 7292 appendix B and RFC 8018)

    static func bmpPassword(_ p: String?) -> Data {
        guard let p else { return Data() }
        var d = Data()
        for u in p.utf16 { d.append(UInt8(u >> 8)); d.append(UInt8(u & 0xff)) }
        d.append(contentsOf: [0, 0])
        return d
    }
    static func hash(_ d: Data, _ oid: String) -> Data? { Digest.hash(d, oid: oid) }

    /// The PKCS#12 key derivation: `id` 1 for keys, 2 for IVs, 3 for MAC keys.
    static func kdf(password: String?, salt: Data, iterations: Int, id: UInt8, length n: Int, digest: String = OID.sha1) -> Data? {
        let u: Int, v: Int
        switch digest {
        case OID.sha1: u = 20; v = 64
        case OID.sha256: u = 32; v = 64
        case OID.sha384: u = 48; v = 128
        case OID.sha512: u = 64; v = 128
        default: return nil
        }
        let D = Data(repeating: id, count: v)
        func fill(_ d: Data) -> Data {
            guard !d.isEmpty else { return Data() }
            let len = v * ((d.count + v - 1) / v)
            var out = Data(); out.reserveCapacity(len)
            while out.count < len { out.append(d[d.startIndex + (out.count % d.count)]) }
            return out
        }
        var I = [UInt8](fill(salt) + fill(bmpPassword(password)))
        var out = Data()
        while out.count < n {
            var A = hash(D + Data(I), digest)!
            for _ in 1..<max(1, iterations) { A = hash(A, digest)! }
            out.append(A)
            if out.count >= n { break }
            let B = [UInt8](fill(A))
            for j in stride(from: 0, to: I.count, by: v) {
                var carry = 1
                for k in stride(from: v - 1, through: 0, by: -1) {
                    let s = Int(I[j + k]) + Int(B[k]) + carry
                    I[j + k] = UInt8(s & 0xff); carry = s >> 8
                }
            }
        }
        _ = u
        return out.prefix(n)
    }

    static func macValue(_ data: Data, password: String?, salt: Data, iterations: Int, digest: String) -> Data? {
        let (len, alg): (Int, CCHmacAlgorithm)
        switch digest {
        case OID.sha1: (len, alg) = (20, CCHmacAlgorithm(kCCHmacAlgSHA1))
        case OID.sha256: (len, alg) = (32, CCHmacAlgorithm(kCCHmacAlgSHA256))
        case OID.sha384: (len, alg) = (48, CCHmacAlgorithm(kCCHmacAlgSHA384))
        case OID.sha512: (len, alg) = (64, CCHmacAlgorithm(kCCHmacAlgSHA512))
        default: return nil
        }
        guard let key = kdf(password: password, salt: salt, iterations: iterations, id: 3, length: len, digest: digest) else { return nil }
        var out = [UInt8](repeating: 0, count: len)
        key.withUnsafeBytes { k in data.withUnsafeBytes { d in CCHmac(alg, k.baseAddress, key.count, d.baseAddress, data.count, &out) } }
        return Data(out)
    }

    static func cipher(_ data: Data, key: Data, iv: Data, algorithm: CCAlgorithm, encrypt: Bool) throws -> Data {
        var out = [UInt8](repeating: 0, count: data.count + 32)
        var moved = 0
        let st = key.withUnsafeBytes { k in iv.withUnsafeBytes { i in data.withUnsafeBytes { d in
            CCCrypt(CCOperation(encrypt ? kCCEncrypt : kCCDecrypt), algorithm, CCOptions(kCCOptionPKCS7Padding),
                    k.baseAddress, key.count, i.baseAddress, d.baseAddress, data.count, &out, out.count, &moved)
        } } }
        guard st == kCCSuccess else { throw Failure.wrongPassword }
        return Data(out.prefix(moved))
    }

    static func pkcs12Crypt(_ data: Data, password: String?, salt: Data, iterations: Int, encrypt: Bool, alg: String) throws -> Data {
        let (keyLen, ivLen, cc): (Int, Int, CCAlgorithm)
        switch alg {
        case pbeSHA3DES: (keyLen, ivLen, cc) = (24, 8, CCAlgorithm(kCCAlgorithm3DES))
        case pbeSHA2DES: (keyLen, ivLen, cc) = (16, 8, CCAlgorithm(kCCAlgorithm3DES))
        case pbeSHARC2_128: (keyLen, ivLen, cc) = (16, 8, CCAlgorithm(kCCAlgorithmRC2))
        case pbeSHARC2_40: (keyLen, ivLen, cc) = (5, 8, CCAlgorithm(kCCAlgorithmRC2))
        default: throw Failure.unsupported(alg)
        }
        guard var key = kdf(password: password, salt: salt, iterations: iterations, id: 1, length: keyLen),
              let iv = kdf(password: password, salt: salt, iterations: iterations, id: 2, length: ivLen) else { throw Failure.unsupported(alg) }
        if alg == pbeSHA2DES { key += key.prefix(8) }               // two-key Triple DES
        return try cipher(data, key: key, iv: iv, algorithm: cc, encrypt: encrypt)
    }

    static func decrypt(_ data: Data, algorithm: DERNode, password: String) throws -> Data {
        guard let oid = algorithm[0]?.oid else { throw Failure.unreadable }
        if oid == pbes2 {
            guard let kdfN = algorithm[1]?[0], kdfN[0]?.oid == pbkdf2, let p = kdfN[1], let salt = p[0]?.content, let iter = p[1]?.int,
                  let scheme = algorithm[1]?[1], let encOID = scheme[0]?.oid, let iv = scheme[1]?.content else { throw Failure.unreadable }
            let prf = p.children.first { $0.tag == 0x30 }?[0]?.oid ?? hmacSHA1
            let (keyLen, cc): (Int, CCAlgorithm)
            switch encOID {
            case aes128CBC: (keyLen, cc) = (16, CCAlgorithm(kCCAlgorithmAES))
            case aes192CBC: (keyLen, cc) = (24, CCAlgorithm(kCCAlgorithmAES))
            case aes256CBC: (keyLen, cc) = (32, CCAlgorithm(kCCAlgorithmAES))
            case desEDE3CBC: (keyLen, cc) = (24, CCAlgorithm(kCCAlgorithm3DES))
            default: throw Failure.unsupported(encOID)
            }
            let prfAlg: CCPseudoRandomAlgorithm
            switch prf {
            case hmacSHA1: prfAlg = CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA1)
            case hmacSHA256: prfAlg = CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256)
            case hmacSHA384: prfAlg = CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA384)
            case hmacSHA512: prfAlg = CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA512)
            default: throw Failure.unsupported(prf)
            }
            var key = [UInt8](repeating: 0, count: keyLen)
            let pw = Array(password.utf8)
            let st = salt.withUnsafeBytes { s in
                CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2), pw.map { Int8(bitPattern: $0) }, pw.count,
                                     s.bindMemory(to: UInt8.self).baseAddress, salt.count, prfAlg, UInt32(iter), &key, keyLen)
            }
            guard st == kCCSuccess else { throw Failure.unreadable }
            return try cipher(data, key: Data(key), iv: iv, algorithm: cc, encrypt: false)
        }
        guard let salt = algorithm[1]?[0]?.content, let iter = algorithm[1]?[1]?.int else { throw Failure.unreadable }
        return try pkcs12Crypt(data, password: password, salt: salt, iterations: iter, encrypt: false, alg: oid)
    }
}
