import Foundation
import CryptoKit
import CommonCrypto

/// The standard security handler (ISO 32000-2 §7.6.4): RC4 40–128 bit, AES-128 and AES-256. A file is decrypted
/// only after a correct user or owner password; with only the user password, the file's permissions stay in force
/// (`permissions`, `isOwner`). There is no path that skips the password.
public final class PDFSecurity {
    public enum Method: Equatable { case rc4, aes128, aes256, identity }

    public let encrypt: PDFDict
    public let encryptRef: PDFRef?
    let id0: Data
    public let v: Int, r: Int
    public let keyLength: Int
    let o: [UInt8], u: [UInt8], oe: [UInt8], ue: [UInt8]
    public let p: Int32
    let encryptMetadata: Bool
    public let streamMethod: Method, stringMethod: Method
    /// Method for embedded files (EFF); differs from streams in "attachments only" protection.
    public let fileMethod: Method
    public private(set) var key: [UInt8]? = nil
    public private(set) var isOwner = false
    public var isAuthenticated: Bool { key != nil }

    static let padding: [UInt8] = [0x28, 0xBF, 0x4E, 0x5E, 0x4E, 0x75, 0x8A, 0x41, 0x64, 0x00, 0x4E, 0x56, 0xFF, 0xFA, 0x01, 0x08,
                                   0x2E, 0x2E, 0x00, 0xB6, 0xD0, 0x68, 0x3E, 0x80, 0x2F, 0x0C, 0xA9, 0xFE, 0x64, 0x53, 0x69, 0x7A]

    public init(encrypt e: PDFDict, id: Data, encryptRef: PDFRef?) throws {
        encrypt = e; self.encryptRef = encryptRef; id0 = id
        guard (e.name("Filter") ?? "Standard") == "Standard" else { throw PDFError.unsupportedEncryption(e.name("Filter") ?? "?") }
        v = e.int("V") ?? 0; r = e.int("R") ?? 2
        o = [UInt8](e["O"]?.stringData ?? Data()); u = [UInt8](e["U"]?.stringData ?? Data())
        oe = [UInt8](e["OE"]?.stringData ?? Data()); ue = [UInt8](e["UE"]?.stringData ?? Data())
        p = Int32(truncatingIfNeeded: e.int("P") ?? -1)
        encryptMetadata = e["EncryptMetadata"]?.boolValue ?? true
        func method(_ cfName: String?) -> Method {
            guard let n = cfName else { return .rc4 }
            if n == "Identity" { return .identity }
            switch e["CF"]?.dictValue?[n]?.dictValue?.name("CFM") {
            case "AESV2": return .aes128
            case "AESV3": return .aes256
            case "None": return .identity
            default: return .rc4
            }
        }
        switch v {
        case 1, 2:
            keyLength = v == 1 ? 5 : max(5, min(16, (e.int("Length") ?? 40) / 8))
            streamMethod = .rc4; stringMethod = .rc4; fileMethod = .rc4
        case 4, 5:
            keyLength = v == 4 ? 16 : 32
            let stm = method(e.name("StmF") ?? "Identity")
            streamMethod = stm; stringMethod = method(e.name("StrF") ?? "Identity")
            fileMethod = e.name("EFF").map { method($0) } ?? stm
        default: throw PDFError.unsupportedEncryption("V \(v)")
        }
        guard [2, 3, 4, 5, 6].contains(r) else { throw PDFError.unsupportedEncryption("R \(r)") }
    }

    /// Permission bits (ISO 32000-2 Table 22). With the owner password every action is allowed.
    public func allows(_ bit: Int) -> Bool { isOwner || (p >> (bit - 1)) & 1 == 1 }
    public var canPrint: Bool { allows(3) }
    public var canModify: Bool { allows(4) }
    public var canCopy: Bool { allows(5) }
    /// Text may be given to screen readers and read aloud (bit 10; revision 2 files follow the copy bit).
    public var canExtractForAccessibility: Bool { r >= 3 ? allows(10) || allows(5) : allows(5) }
    public var canAnnotate: Bool { allows(6) }
    public var canFillForms: Bool { r >= 3 ? allows(9) || allows(6) : allows(6) }
    /// Inserting, deleting and rotating pages; for older revisions this falls under "modify".
    public var canAssemble: Bool { r >= 3 ? allows(11) || allows(4) : allows(4) }

    // MARK: passwords

    @discardableResult
    public func authenticate(_ password: String) -> Bool {
        if r >= 5 {
            let pw = Self.utf8Password(password)
            if let k = ownerKey256(pw) { key = k; isOwner = true; return true }
            if let k = userKey256(pw) { key = k; isOwner = false; return true }
            return false
        }
        let pw = Self.latinPassword(password)
        if let k = ownerKey(pw) { key = k; isOwner = true; return true }
        if checkUser(pw) != nil { key = checkUser(pw); isOwner = false; return true }
        return false
    }

    static func latinPassword(_ s: String) -> [UInt8] {
        let b = s.unicodeScalars.map { $0.value < 256 ? UInt8($0.value) : 0x3F }
        return Array(b.prefix(32))
    }
    static func utf8Password(_ s: String) -> [UInt8] {
        Array(Array(s.precomposedStringWithCompatibilityMapping.utf8).prefix(127))
    }
    static func padded(_ pw: [UInt8]) -> [UInt8] { Array((pw + padding).prefix(32)) }

    /// Algorithm 2: the file key from a user password (revisions 2–4).
    func fileKey(_ pw: [UInt8]) -> [UInt8] {
        var data = Self.padded(pw) + o
        withUnsafeBytes(of: p.littleEndian) { data += Array($0) }
        data += [UInt8](id0)
        if r >= 4 && !encryptMetadata { data += [0xFF, 0xFF, 0xFF, 0xFF] }
        var h = Array(Insecure.MD5.hash(data: data))
        if r >= 3 { for _ in 0..<50 { h = Array(Insecure.MD5.hash(data: Array(h.prefix(keyLength)))) } }
        return Array(h.prefix(keyLength))
    }

    /// Algorithms 4–6: the key when `pw` is the user password, else nil.
    func checkUser(_ pw: [UInt8]) -> [UInt8]? {
        let k = fileKey(pw)
        if r == 2 {
            return Self.rc4(k, Self.padding) == Array(u.prefix(32)) ? k : nil
        }
        var x = Self.rc4(k, Array(Insecure.MD5.hash(data: Self.padding + [UInt8](id0))))
        for i in 1...19 { x = Self.rc4(k.map { $0 ^ UInt8(i) }, x) }
        return Array(x.prefix(16)) == Array(u.prefix(16)) ? k : nil
    }

    /// Algorithm 7: owner password → the user password inside /O → the key.
    func ownerKey(_ pw: [UInt8]) -> [UInt8]? {
        var h = Array(Insecure.MD5.hash(data: Self.padded(pw)))
        if r >= 3 { for _ in 0..<50 { h = Array(Insecure.MD5.hash(data: h)) } }
        let rk = Array(h.prefix(keyLength))
        var userPw = Array(o.prefix(32))
        if r == 2 { userPw = Self.rc4(rk, userPw) }
        else { for i in stride(from: 19, through: 0, by: -1) { userPw = Self.rc4(rk.map { $0 ^ UInt8(i) }, userPw) } }
        return checkUser(userPw)
    }

    /// Algorithm 2.B (revision 6) or plain SHA-256 (revision 5).
    func hash256(_ pw: [UInt8], salt: [UInt8], extra: [UInt8]) -> [UInt8] { Self.hash256(pw, salt: salt, extra: extra, r: r) }
    static func hash256(_ pw: [UInt8], salt: [UInt8], extra: [UInt8], r: Int) -> [UInt8] {
        var k = Array(SHA256.hash(data: pw + salt + extra))
        guard r >= 6 else { return k }
        var round = 0
        while true {
            let block = pw + k + extra
            var k1: [UInt8] = []
            for _ in 0..<64 { k1 += block }
            let e = Self.aesCBC(encrypt: true, key: Array(k.prefix(16)), iv: Array(k[16..<32]), data: k1, padding: false) ?? []
            let mod = e.prefix(16).reduce(0) { ($0 + Int($1)) % 3 }
            switch mod {
            case 0: k = Array(SHA256.hash(data: e))
            case 1: k = Array(SHA384.hash(data: e))
            default: k = Array(SHA512.hash(data: e))
            }
            round += 1
            if round >= 64, let last = e.last, Int(last) <= round - 32 { break }
        }
        return Array(k.prefix(32))
    }

    func userKey256(_ pw: [UInt8]) -> [UInt8]? {
        guard u.count >= 48, ue.count >= 32 else { return nil }
        guard hash256(pw, salt: Array(u[32..<40]), extra: []) == Array(u.prefix(32)) else { return nil }
        let ik = hash256(pw, salt: Array(u[40..<48]), extra: [])
        return Self.aesCBC(encrypt: false, key: ik, iv: [UInt8](repeating: 0, count: 16), data: Array(ue.prefix(32)), padding: false)
    }
    func ownerKey256(_ pw: [UInt8]) -> [UInt8]? {
        guard o.count >= 48, oe.count >= 32, u.count >= 48 else { return nil }
        let u48 = Array(u.prefix(48))
        guard hash256(pw, salt: Array(o[32..<40]), extra: u48) == Array(o.prefix(32)) else { return nil }
        let ik = hash256(pw, salt: Array(o[40..<48]), extra: u48)
        return Self.aesCBC(encrypt: false, key: ik, iv: [UInt8](repeating: 0, count: 16), data: Array(oe.prefix(32)), padding: false)
    }

    // MARK: objects

    func objectKey(_ ref: PDFRef, aes: Bool) -> [UInt8] {
        guard let k = key else { return [] }
        if r >= 5 { return k }
        var d = k
        d += [UInt8(ref.num & 0xFF), UInt8(ref.num >> 8 & 0xFF), UInt8(ref.num >> 16 & 0xFF), UInt8(ref.gen & 0xFF), UInt8(ref.gen >> 8 & 0xFF)]
        if aes { d += [0x73, 0x41, 0x6C, 0x54] }
        return Array(Insecure.MD5.hash(data: d).prefix(min(k.count + 5, 16)))
    }

    func crypt(_ data: Data, ref: PDFRef, method: Method, decrypt: Bool) -> Data {
        switch method {
        case .identity: return data
        case .rc4: return Data(Self.rc4(objectKey(ref, aes: false), [UInt8](data)))
        case .aes128, .aes256:
            let k = objectKey(ref, aes: true)
            if decrypt {
                let b = [UInt8](data)
                guard b.count >= 32, b.count % 16 == 0 else { return b.count == 16 || b.isEmpty ? Data() : data }
                return Data(Self.aesCBC(encrypt: false, key: k, iv: Array(b.prefix(16)), data: Array(b.dropFirst(16)), padding: true) ?? [])
            }
            var iv = [UInt8](repeating: 0, count: 16)
            _ = SecRandomCopyBytes(kSecRandomDefault, 16, &iv)
            return Data(iv + (Self.aesCBC(encrypt: true, key: k, iv: iv, data: [UInt8](data), padding: true) ?? []))
        }
    }

    /// Decrypts every string and stream inside an object read from the file.
    public func decrypt(_ o: PDFObject, ref: PDFRef) -> PDFObject { transform(o, ref: ref, decrypt: true) }
    /// Encrypts for writing, with the object's new number.
    public func encryptObject(_ o: PDFObject, ref: PDFRef) -> PDFObject { transform(o, ref: ref, decrypt: false) }

    func transform(_ o: PDFObject, ref: PDFRef, decrypt: Bool, depth: Int = 0) -> PDFObject {
        guard depth < 64 else { return o }
        switch o {
        case .string(let d, let hex): return .string(crypt(d, ref: ref, method: stringMethod, decrypt: decrypt), hex: hex)
        case .array(let a): return .array(a.map { transform($0, ref: ref, decrypt: decrypt, depth: depth + 1) })
        case .dict(let d): return .dict(transformDict(d, ref: ref, decrypt: decrypt, depth: depth))
        case .stream(let d, let data):
            let type = d.name("Type")
            if type == "XRef" { return o }
            // Metadata stays readable when the file says so.
            if type == "Metadata" && !encryptMetadata { return .stream(transformDict(d, ref: ref, decrypt: decrypt, depth: depth), data) }
            var m = type == "EmbeddedFile" ? fileMethod : streamMethod
            if let f = d["Filter"], (f.nameValue == "Crypt" || f.arrayValue?.first?.nameValue == "Crypt") {
                let parms = d["DecodeParms"]?.dictValue ?? d["DecodeParms"]?.arrayValue?.first?.dictValue
                if (parms?.name("Name") ?? "Identity") == "Identity" { m = .identity }
            }
            return .stream(transformDict(d, ref: ref, decrypt: decrypt, depth: depth), crypt(data, ref: ref, method: m, decrypt: decrypt))
        default: return o
        }
    }
    func transformDict(_ d: PDFDict, ref: PDFRef, decrypt: Bool, depth: Int) -> PDFDict {
        var n = PDFDict()
        // Signature contents are never encrypted.
        let isSig = d.name("Type") == "Sig" || d["ByteRange"] != nil
        for (k, v) in d.pairs { n[k] = isSig && k == "Contents" ? v : transform(v, ref: ref, decrypt: decrypt, depth: depth + 1) }
        return n
    }

    // MARK: primitives

    static func rc4(_ key: [UInt8], _ data: [UInt8]) -> [UInt8] {
        guard !key.isEmpty else { return data }
        var s = [UInt8](0...255), j = 0
        for i in 0..<256 { j = (j + Int(s[i]) + Int(key[i % key.count])) & 0xFF; s.swapAt(i, j) }
        var i = 0; j = 0
        return data.map { b in
            i = (i + 1) & 0xFF; j = (j + Int(s[i])) & 0xFF; s.swapAt(i, j)
            return b ^ s[(Int(s[i]) + Int(s[j])) & 0xFF]
        }
    }

    static func aesCBC(encrypt: Bool, key: [UInt8], iv: [UInt8], data: [UInt8], padding: Bool) -> [UInt8]? {
        var out = [UInt8](repeating: 0, count: data.count + 32)
        var moved = 0
        let status = CCCrypt(CCOperation(encrypt ? kCCEncrypt : kCCDecrypt), CCAlgorithm(kCCAlgorithmAES),
                             CCOptions(padding ? kCCOptionPKCS7Padding : 0), key, key.count, iv, data, data.count, &out, out.count, &moved)
        if status != kCCSuccess {
            // Some writers pad wrongly: fall back to no padding and keep the bytes.
            guard padding, !encrypt else { return nil }
            return aesCBC(encrypt: false, key: key, iv: iv, data: data, padding: false)
        }
        return Array(out.prefix(moved))
    }
}

/// What a protected PDF lets someone do who has only the open password (ISO 32000-2 Table 22), in the terms PDF
/// apps show.
public struct PDFPermissions: Codable, Equatable, Sendable {
    public enum Printing: String, CaseIterable, Codable, Sendable { case none, lowResolution, highResolution }
    public enum Changes: String, CaseIterable, Codable, Sendable {
        case none
        /// Inserting, deleting and rotating pages.
        case pages
        /// Filling in form fields and signing.
        case fillForms
        /// Commenting, filling in form fields and signing.
        case commentAndFill
        /// Anything except taking pages out.
        case allButExtracting
    }
    public var printing: Printing = .highResolution
    public var changes: Changes = .allButExtracting
    public var copying = true
    /// Screen readers may read the text (bit 10).
    public var accessibility = true
    public init() {}
    public init(printing: Printing, changes: Changes, copying: Bool, accessibility: Bool = true) {
        self.printing = printing; self.changes = changes; self.copying = copying; self.accessibility = accessibility
    }
    public static let all = PDFPermissions()
    public var isAll: Bool { self == .all }

    /// The /P value: reserved bits set as the standard asks.
    public var p: Int32 {
        var bits: UInt32 = 0xFFFF_F0C0
        func set(_ b: Int) { bits |= 1 << UInt32(b - 1) }
        if printing != .none { set(3) }
        if printing == .highResolution { set(12) }
        if copying { set(5) }
        if accessibility || copying { set(10) }
        switch changes {
        case .none: break
        case .pages: set(11)
        case .fillForms: set(9)
        case .commentAndFill: set(6); set(9)
        case .allButExtracting: set(4); set(6); set(9); set(11)
        }
        return Int32(bitPattern: bits)
    }

    public init(p: Int32) {
        let u = UInt32(bitPattern: p)
        func has(_ b: Int) -> Bool { u >> UInt32(b - 1) & 1 == 1 }
        printing = !has(3) ? .none : has(12) ? .highResolution : .lowResolution
        copying = has(5)
        accessibility = has(10)
        if has(4) { changes = .allButExtracting }
        else if has(6) { changes = .commentAndFill }
        else if has(9) { changes = .fillForms }
        else if has(11) { changes = .pages }
        else { changes = .none }
    }
}

extension PDFSecurity {
    public enum Level: String, CaseIterable, Codable, Sendable {
        case rc4_40, rc4_128, aes128, aes256
        /// FIPS mode allows AES only (T-A12.38).
        public var isFIPSApproved: Bool { self == .aes128 || self == .aes256 }
        public static func offered(fips: Bool) -> [Level] { fips ? allCases.filter(\.isFIPSApproved) : allCases }
        /// The reader version each level needs, as apps show it.
        public var compatibility: String {
            switch self {
            case .rc4_40: return "Acrobat 3 and later (weak)"
            case .rc4_128: return "Acrobat 5 and later"
            case .aes128: return "Acrobat 7 and later"
            case .aes256: return "Acrobat X and later"
            }
        }
    }
    public enum Scope: String, CaseIterable, Codable, Sendable {
        case everything
        /// Everything except the XMP metadata, so search tools can read it.
        case allButMetadata
        /// Only attached files; the document itself opens without a password.
        case attachmentsOnly
    }

    public enum PasswordProblem: Error, Equatable, CustomStringConvertible {
        case tooLong(Int), notLatin, nothingToProtect
        public var description: String {
            switch self {
            case .tooLong(let n): return "Passwords can be at most \(n) characters long at this encryption level."
            case .notLatin: return "At this encryption level passwords can only use Latin letters, digits and punctuation. Choose 256-bit AES for other characters."
            case .nothingToProtect: return "Type a password to open the file, or choose restrictions with a permissions password."
            }
        }
    }

    /// Checks a password for a level (older levels take at most 32 Latin-1 characters; AES-256 up to 127 bytes of UTF-8).
    public static func check(_ pw: String, level: Level) throws {
        if level == .aes256 {
            if utf8Password(pw).count < Array(pw.precomposedStringWithCompatibilityMapping.utf8).count { throw PasswordProblem.tooLong(127) }
            return
        }
        if pw.unicodeScalars.contains(where: { $0.value > 255 }) { throw PasswordProblem.notLatin }
        if pw.unicodeScalars.count > 32 { throw PasswordProblem.tooLong(32) }
    }

    static func random(_ n: Int) -> [UInt8] {
        var b = [UInt8](repeating: 0, count: n)
        _ = SecRandomCopyBytes(kSecRandomDefault, n, &b)
        return b
    }

    /// New protection for a file whose first ID is `id0`. Without an owner password a random one is made, so the
    /// permissions can't be changed by anyone (T-A12.6). Returns a handler already opened as the owner.
    public static func create(level: Level, userPassword: String, ownerPassword: String?, permissions: PDFPermissions,
                              scope: Scope = .everything, id0: Data) throws -> PDFSecurity {
        try check(userPassword, level: level)
        if let o = ownerPassword { try check(o, level: level) }
        if userPassword.isEmpty && (ownerPassword ?? "").isEmpty && permissions.isAll && scope != .attachmentsOnly { throw PasswordProblem.nothingToProtect }
        let owner = (ownerPassword?.isEmpty ?? true) ? (userPassword.isEmpty || !permissions.isAll ? randomPassword() : userPassword) : ownerPassword!
        let p = scope == .attachmentsOnly ? PDFPermissions.all.p : permissions.p
        var e = PDFDict()
        e["Filter"] = .name("Standard")
        e["P"] = .int(Int(p))
        func cf(_ cfm: String, _ len: Int) -> PDFObject {
            .dict(PDFDict([("StdCF", .dict(PDFDict([("Type", .name("CryptFilter")), ("CFM", .name(cfm)), ("AuthEvent", .name(scope == .attachmentsOnly ? "EFOpen" : "DocOpen")), ("Length", .int(len))])))]))
        }
        switch level {
        case .rc4_40, .rc4_128:
            let r = level == .rc4_40 ? 2 : 3, keyLen = level == .rc4_40 ? 5 : 16
            e["V"] = .int(level == .rc4_40 ? 1 : 2); e["R"] = .int(r); e["Length"] = .int(keyLen * 8)
            let o = ownerValue(owner: latinPassword(owner), user: latinPassword(userPassword), r: r, keyLength: keyLen)
            e["O"] = .string(Data(o), hex: true)
            let tmp = try PDFSecurity(encrypt: e.with("U", .string(Data(count: 32), hex: true)), id: id0, encryptRef: nil)
            let key = tmp.fileKey(latinPassword(userPassword))
            e["U"] = .string(Data(userValue(key: key, r: r, id0: id0)), hex: true)
        case .aes128:
            e["V"] = .int(4); e["R"] = .int(4); e["Length"] = .int(128)
            e["CF"] = cf("AESV2", 16)
            e["StmF"] = .name(scope == .attachmentsOnly ? "Identity" : "StdCF"); e["StrF"] = .name(scope == .attachmentsOnly ? "Identity" : "StdCF")
            if scope == .attachmentsOnly { e["EFF"] = .name("StdCF") }
            if scope == .allButMetadata { e["EncryptMetadata"] = .bool(false) }
            let o = ownerValue(owner: latinPassword(owner), user: latinPassword(userPassword), r: 4, keyLength: 16)
            e["O"] = .string(Data(o), hex: true)
            let tmp = try PDFSecurity(encrypt: e.with("U", .string(Data(count: 32), hex: true)), id: id0, encryptRef: nil)
            let key = tmp.fileKey(latinPassword(userPassword))
            e["U"] = .string(Data(userValue(key: key, r: 4, id0: id0)), hex: true)
        case .aes256:
            e["V"] = .int(5); e["R"] = .int(6); e["Length"] = .int(256)
            e["CF"] = cf("AESV3", 32)
            e["StmF"] = .name(scope == .attachmentsOnly ? "Identity" : "StdCF"); e["StrF"] = .name(scope == .attachmentsOnly ? "Identity" : "StdCF")
            if scope == .attachmentsOnly { e["EFF"] = .name("StdCF") }
            if scope == .allButMetadata { e["EncryptMetadata"] = .bool(false) }
            let key = random(32), zero = [UInt8](repeating: 0, count: 16)
            let up = utf8Password(userPassword), op = utf8Password(owner)
            let uvs = random(8), uks = random(8)
            let u = hash256(up, salt: uvs, extra: [], r: 6) + uvs + uks
            let ue = aesCBC(encrypt: true, key: hash256(up, salt: uks, extra: [], r: 6), iv: zero, data: key, padding: false) ?? []
            let ovs = random(8), oks = random(8)
            let o = hash256(op, salt: ovs, extra: u, r: 6) + ovs + oks
            let oe = aesCBC(encrypt: true, key: hash256(op, salt: oks, extra: u, r: 6), iv: zero, data: key, padding: false) ?? []
            var perms: [UInt8] = []
            withUnsafeBytes(of: p.littleEndian) { perms += Array($0) }
            perms += [0xFF, 0xFF, 0xFF, 0xFF, scope == .allButMetadata ? 0x46 : 0x54, 0x61, 0x64, 0x62] + random(4)
            let permsEnc = aesCBC(encrypt: true, key: key, iv: zero, data: perms, padding: false) ?? []
            e["O"] = .string(Data(o), hex: true); e["U"] = .string(Data(u), hex: true)
            e["OE"] = .string(Data(oe), hex: true); e["UE"] = .string(Data(ue), hex: true)
            e["Perms"] = .string(Data(permsEnc), hex: true)
        }
        let sec = try PDFSecurity(encrypt: e, id: id0, encryptRef: nil)
        guard sec.authenticate(owner), sec.isOwner else { throw PDFError.unsupportedEncryption("could not open the new protection") }
        return sec
    }

    static func randomPassword() -> String { random(24).map { String(format: "%02x", $0) }.joined().prefix(32).description }

    /// Algorithm 3: the /O value.
    static func ownerValue(owner: [UInt8], user: [UInt8], r: Int, keyLength: Int) -> [UInt8] {
        var h = Array(Insecure.MD5.hash(data: padded(owner.isEmpty ? user : owner)))
        if r >= 3 { for _ in 0..<50 { h = Array(Insecure.MD5.hash(data: h)) } }
        let rk = Array(h.prefix(keyLength))
        var x = rc4(rk, padded(user))
        if r >= 3 { for i in 1...19 { x = rc4(rk.map { $0 ^ UInt8(i) }, x) } }
        return x
    }

    /// Algorithms 4 and 5: the /U value.
    static func userValue(key: [UInt8], r: Int, id0: Data) -> [UInt8] {
        if r == 2 { return rc4(key, padding) }
        var x = rc4(key, Array(Insecure.MD5.hash(data: padding + [UInt8](id0))))
        for i in 1...19 { x = rc4(key.map { $0 ^ UInt8(i) }, x) }
        return x + random(16)
    }

    /// The protection level of this handler, as offered when protecting.
    public var level: Level {
        switch (v, r) {
        case (1, _), (_, 2): return .rc4_40
        case (2, _), (_, 3): return .rc4_128
        case (4, _): return streamMethod == .rc4 ? .rc4_128 : .aes128
        default: return .aes256
        }
    }
    public var permissions: PDFPermissions { PDFPermissions(p: p) }
    public var scope: Scope {
        if streamMethod == .identity && fileMethod != .identity { return .attachmentsOnly }
        return encryptMetadata ? .everything : .allButMetadata
    }
    /// Takes over the unlocked state of another handler for the same protection (same dictionary and file
    /// identifier), e.g. after rewriting a file that keeps its protection. The other handler must have been
    /// unlocked with a correct password.
    func adopt(_ other: PDFSecurity) -> Bool {
        guard other.isAuthenticated, other.encrypt == encrypt, other.id0 == id0 else { return false }
        key = other.key; isOwner = other.isOwner
        return true
    }

    /// True when `password` is the password to open (checked without changing what is unlocked).
    public func isUserPassword(_ password: String) -> Bool {
        r >= 5 ? userKey256(Self.utf8Password(password)) != nil : checkUser(Self.latinPassword(password)) != nil
    }
    /// True when the file opens without asking for a password.
    public var opensWithoutPassword: Bool { isUserPassword("") || ownerPasswordIsEmpty() }
    /// True when the empty password opens it as owner too (no permissions password).
    public func ownerPasswordIsEmpty() -> Bool {
        if r >= 5 { return ownerKey256(Self.utf8Password("")) != nil }
        return ownerKey([]) != nil
    }
}

extension PDFDict {
    func with(_ k: String, _ v: PDFObject) -> PDFDict { var d = self; d[k] = v; return d }
}
