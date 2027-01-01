import AppKit
import Security
import PDFToolboxCore

/// The digital IDs the app can sign with (T-A6.18, T-A6.53): ID files the user added or made here (their certificate
/// is remembered, the key is read with the password when signing), identities in the Mac's keychains, and IDs made
/// for this session only. Trusted certificates (T-A6.42) live as .cer files in the app's data folder.
final class DigitalIDStore {
    enum Storage { case file(URL), keychain(SecIdentity), session(DigitalID) }
    struct Entry {
        let key: String
        let certificate: Certificate
        let storage: Storage
        var storageTitle: String {
            switch storage {
            case .file(let u): return String(format: L("ID file: %@"), u.lastPathComponent)
            case .keychain: return L("Keychain")
            case .session: return L("This session only")
            }
        }
        var expired: Bool { !certificate.isValid(at: Date()) }
    }

    var sessionIDs: [DigitalID] = []
    private var passwords: [String: (String, Date)] = [:]
    var settings: SignatureSettings { AppModel.shared.settings.settings.signatures }
    func update(_ change: (inout SignatureSettings) -> Void) { AppModel.shared.settings.update { change(&$0.signatures) } }

    func entries() -> [Entry] {
        var out: [Entry] = []
        for r in settings.idFiles {
            guard let c = Certificate(der: r.certificate) else { continue }
            out.append(Entry(key: "file:" + r.path, certificate: c, storage: .file(URL(fileURLWithPath: r.path))))
        }
        for (c, ident) in AppModel.shared.gateway.keychainIdentities() {
            out.append(Entry(key: "keychain:" + c.sha256Fingerprint, certificate: c, storage: .keychain(ident)))
        }
        for id in sessionIDs { out.append(Entry(key: "session:" + id.certificate.sha256Fingerprint, certificate: id.certificate, storage: .session(id))) }
        return out
    }
    /// The IDs that can sign now, the default first.
    func signingEntries() -> [Entry] {
        let all = entries().filter { !$0.expired && ($0.certificate.keyUsage.isEmpty || $0.certificate.keyUsage.contains(.digitalSignature) || $0.certificate.keyUsage.contains(.nonRepudiation)) }
        return all.sorted { a, _ in a.key == settings.defaultID }
    }

    /// Opens an ID for signing; asks for an ID file's password unless it is remembered (T-A16.31).
    func unlock(_ e: Entry) throws -> DigitalID? {
        switch e.storage {
        case .session(let id): return id
        case .keychain(let ident):
            var key: SecKey?
            guard SecIdentityCopyPrivateKey(ident, &key) == errSecSuccess, let k = key else { throw SigningError.keyRefused(L("The keychain didn’t give the key.")) }
            var chain: [Certificate] = []
            if let tr = trustChain(for: e.certificate) { chain = tr }
            return DigitalID(key: k, certificate: e.certificate, chain: chain)
        case .file(let url):
            guard let data = try? Data(contentsOf: url) else {
                throw SigningError.notAllowed(String(format: L("The ID file “%@” can’t be found."), url.lastPathComponent))
            }
            let keep = settings.passwordSeconds
            if let (pw, when) = passwords[url.path], keep != 0, keep < 0 || Date().timeIntervalSince(when) < Double(keep),
               let id = try? PKCS12.read(data, password: pw) { return id }
            var detail = String(format: L("Type the password of the digital ID “%@”."), e.certificate.name)
            while true {
                guard let pw = AppModel.shared.gateway.ask(L("Digital ID Password"), detail, secure: true, okTitle: L("Sign")) else { return nil }
                do {
                    let id = try PKCS12.read(data, password: pw)
                    if keep != 0 { passwords[url.path] = (pw, Date()) }
                    return id
                } catch PKCS12.Failure.wrongPassword {
                    detail = L("The password is wrong. Try again.")
                }
            }
        }
    }
    func forgetPasswords() { passwords = [:] }

    /// Adds an ID file (.p12 / .pfx) after checking its password.
    @discardableResult
    func addFile(_ url: URL, password: String) throws -> Certificate {
        let id = try PKCS12.read(Data(contentsOf: url), password: password)
        update { s in
            s.idFiles.removeAll { $0.path == url.path }
            s.idFiles.append(IDFileRecord(path: url.path, certificate: id.certificate.der))
            if s.defaultID.isEmpty { s.defaultID = "file:" + url.path }
        }
        return id.certificate
    }
    func remove(_ e: Entry) {
        switch e.storage {
        case .file(let u): update { $0.idFiles.removeAll { $0.path == u.path } }; passwords[u.path] = nil
        case .session(let id): sessionIDs.removeAll { $0.certificate == id.certificate }
        case .keychain: break                                   // keychain items are managed in Keychain Access
        }
        if settings.defaultID == e.key { update { $0.defaultID = "" } }
    }
    /// A new self-signed ID (T-A6.20), saved as a password-protected ID file, or kept for this session.
    func create(_ r: DigitalID.Request, saveTo url: URL?, password: String) throws -> DigitalID {
        let id = try DigitalID.makeSelfSigned(r)
        if let url {
            try PKCS12.write(id, password: password).write(to: url, options: .atomic)
            update { s in
                s.idFiles.removeAll { $0.path == url.path }
                s.idFiles.append(IDFileRecord(path: url.path, certificate: id.certificate.der))
                s.defaultID = "file:" + url.path
            }
        } else {
            sessionIDs.append(id)
            update { $0.defaultID = "session:" + id.certificate.sha256Fingerprint }
        }
        return id
    }

    /// The certificates above `c` that the Mac knows (for keychain IDs).
    func trustChain(for c: Certificate) -> [Certificate]? {
        guard let sc = c.secCertificate else { return nil }
        var trust: SecTrust?
        guard SecTrustCreateWithCertificates(sc, SecPolicyCreateBasicX509(), &trust) == errSecSuccess, let t = trust else { return nil }
        SecTrustSetNetworkFetchAllowed(t, false)
        _ = SecTrustEvaluateWithError(t, nil)
        guard let certs = SecTrustCopyCertificateChain(t) as? [SecCertificate] else { return nil }
        return certs.dropFirst().compactMap { Certificate(der: SecCertificateCopyData($0) as Data) }.filter { !$0.isSelfSigned }
    }

    // MARK: trusted certificates

    var trustFolder: URL {
        let u = AppModel.shared.dataFolder.appendingPathComponent("Trusted Certificates", isDirectory: true)
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }
    func trusted() -> [Certificate] {
        ((try? FileManager.default.contentsOfDirectory(at: trustFolder, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.pathExtension == "cer" }.compactMap { (try? Data(contentsOf: $0)).flatMap(Self.certificate(from:)) }
    }
    func trust(_ c: Certificate) {
        try? c.der.write(to: trustFolder.appendingPathComponent(c.sha256Fingerprint.replacingOccurrences(of: " ", with: "").prefix(32) + ".cer"))
    }
    func untrust(_ c: Certificate) {
        try? FileManager.default.removeItem(at: trustFolder.appendingPathComponent(c.sha256Fingerprint.replacingOccurrences(of: " ", with: "").prefix(32) + ".cer"))
    }
    func isTrusted(_ c: Certificate) -> Bool { trusted().contains(c) }

    /// A certificate from DER or PEM.
    static func certificate(from d: Data) -> Certificate? {
        if let c = Certificate(der: d) { return c }
        guard let s = String(data: d, encoding: .ascii), let r1 = s.range(of: "-----BEGIN CERTIFICATE-----"), let r2 = s.range(of: "-----END CERTIFICATE-----") else { return nil }
        let b64 = s[r1.upperBound..<r2.lowerBound].components(separatedBy: .whitespacesAndNewlines).joined()
        return Data(base64Encoded: b64).flatMap(Certificate.init(der:))
    }
    /// The public certificate as a .cer file to give to others (T-A6.54).
    static func pem(_ c: Certificate) -> String {
        "-----BEGIN CERTIFICATE-----\n" + c.der.base64EncodedString(options: [.lineLength64Characters, .endLineWithLineFeed]) + "\n-----END CERTIFICATE-----\n"
    }
}

extension SystemGateway {
    /// Signing identities in the Mac's keychains.
    @objc func keychainIdentitiesRaw() -> [Any] {
        let q: [CFString: Any] = [kSecClass: kSecClassIdentity, kSecReturnRef: true, kSecMatchLimit: kSecMatchLimitAll]
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let arr = out as? [SecIdentity] else { return [] }
        return arr
    }
}
