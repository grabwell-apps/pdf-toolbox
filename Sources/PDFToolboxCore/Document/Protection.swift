import Foundation

/// Password protection of a whole file (T-A12.1–T-A12.22). Every change to existing protection needs the file to be
/// unlocked with its permissions (owner) password, or to have none: there is no way around a password.
public enum Protection {
    public struct Settings: Codable, Equatable, Sendable {
        public var level: PDFSecurity.Level = .aes256
        public var scope: PDFSecurity.Scope = .everything
        public var permissions = PDFPermissions()
        public init() {}
        public init(level: PDFSecurity.Level, scope: PDFSecurity.Scope = .everything, permissions: PDFPermissions = PDFPermissions()) {
            self.level = level; self.scope = scope; self.permissions = permissions
        }
    }

    /// What the open file's protection currently is, for the Security pane (T-A12.12).
    public struct Status: Equatable, Sendable {
        public enum Access: Equatable, Sendable { case notProtected, locked, user, owner }
        public var access: Access
        public var level: PDFSecurity.Level?
        public var scope: PDFSecurity.Scope?
        public var permissions: PDFPermissions
        public var hasOpenPassword: Bool
        /// True when the file has a permissions password distinct from an empty one.
        public var hasPermissionsPassword: Bool
        public var method: String?
        public static let none = Status(access: .notProtected, level: nil, scope: nil, permissions: .all, hasOpenPassword: false,
                                        hasPermissionsPassword: false, method: nil)
    }

    public static func status(of file: PDFFile) -> Status {
        guard let sec = file.security else {
            return Status(access: .notProtected, level: nil, scope: nil, permissions: .all, hasOpenPassword: false, hasPermissionsPassword: false, method: nil)
        }
        let access: Status.Access = !sec.isAuthenticated ? .locked : sec.isOwner ? .owner : .user
        // An empty user password opens the file at load; when that failed the file needs a password to open.
        return Status(access: access, level: sec.level, scope: sec.scope, permissions: sec.permissions,
                      hasOpenPassword: !sec.opensWithoutPassword, hasPermissionsPassword: !sec.ownerPasswordIsEmpty(),
                      method: sec.level.compatibility)
    }

    /// Refused: the permissions password is needed first.
    static func requireOwner(_ file: PDFFile, name: String) throws {
        if file.needsPassword { throw PageToolError.needsPassword(name) }
        if let sec = file.security, !sec.isOwner { throw PageToolError.notAllowed(name, "changing its protection without the permissions password") }
    }

    /// The whole file with new protection. `userPassword` empty = anyone can open it; `ownerPassword` nil or empty
    /// with restrictions = a random permissions password nobody knows (T-A12.6).
    public static func protect(_ file: PDFFile, name: String, settings: Settings, userPassword: String, ownerPassword: String?,
                               producer: String) throws -> Data {
        try requireOwner(file, name: name)
        try PDFSecurity.check(userPassword, level: settings.level)
        if let o = ownerPassword, !o.isEmpty { try PDFSecurity.check(o, level: settings.level) }
        var id0 = file.trailerID.first ?? Data()
        if id0.isEmpty { id0 = Data(PDFSecurity.random(16)) }
        let sec = try PDFSecurity.create(level: settings.level, userPassword: userPassword, ownerPassword: ownerPassword,
                                         permissions: settings.permissions, scope: settings.scope, id0: id0)
        var o = PageJob.Options()
        o.primary = file
        o.newSecurity = sec
        o.newSecurityID = id0
        return try PageJob(producer: producer).write(allPages(file), options: o)
    }

    /// The whole file without any protection; needs the permissions password (or a file that has none).
    public static func remove(_ file: PDFFile, name: String, producer: String) throws -> Data {
        try requireOwner(file, name: name)
        var o = PageJob.Options()
        o.primary = file
        o.removeProtection = true
        return try PageJob(producer: producer).write(allPages(file), options: o)
    }

    /// Selective change (T-A12.18, T-A12.20): keep or replace the open password and the permissions; values left
    /// nil keep what the file has. Needs the permissions password.
    public static func change(_ file: PDFFile, name: String, userPassword: String?, currentUserPassword: String?,
                              ownerPassword: String?, settings: Settings?, producer: String) throws -> Data {
        try requireOwner(file, name: name)
        let current = status(of: file)
        let keepUser: String
        if let u = userPassword { keepUser = u }
        else if !current.hasOpenPassword { keepUser = "" }
        else if let c = currentUserPassword, file.security?.isUserPassword(c) == true { keepUser = c }
        else { throw PageToolError.invalid("Enter the password to open to keep it, or a new one.") }
        var s = settings ?? Settings()
        if settings == nil, current.access != .notProtected {
            s.level = current.level ?? .aes256; s.scope = current.scope ?? .everything; s.permissions = current.permissions
        }
        if keepUser.isEmpty, (ownerPassword ?? "").isEmpty, s.permissions.isAll, s.scope != .attachmentsOnly {
            return try remove(file, name: name, producer: producer)
        }
        return try protect(file, name: name, settings: s, userPassword: keepUser, ownerPassword: ownerPassword, producer: producer)
    }

    static func allPages(_ file: PDFFile) -> [OutPage] { (0..<file.pageCount).map { OutPage(file, $0) } }
}

/// How strong a typed password looks (T-A12.32): a rating and the checklist behind it. Only shown to the user,
/// never a rule: any password the encryption accepts can be used.
public enum PasswordStrength: Int, Comparable, CaseIterable, Sendable {
    case weak, medium, strong, best
    public static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }

    public var title: String {
        switch self { case .weak: return L("Weak"); case .medium: return L("Medium"); case .strong: return L("Strong"); case .best: return L("Best") }
    }

    /// Each check and whether the password passes it.
    public static func checklist(_ pw: String) -> [(String, Bool)] {
        [(L("8 or more characters"), pw.count >= 8),
         (L("upper and lower case"), pw.contains(where: \.isUppercase) && pw.contains(where: \.isLowercase)),
         (L("a number"), pw.contains(where: \.isNumber)),
         (L("a symbol"), pw.contains(where: { !$0.isLetter && !$0.isNumber && !$0.isWhitespace }))]
    }

    public static func rate(_ pw: String) -> PasswordStrength {
        guard pw.count >= 6 else { return .weak }
        let score = checklist(pw).filter(\.1).count + (pw.count >= 12 ? 1 : 0)
        switch score { case ...2: return .weak; case 3: return .medium; case 4: return .strong; default: return .best }
    }
}
