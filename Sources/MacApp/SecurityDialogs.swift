import AppKit
import SwiftUI
import PDFToolboxCore

/// A password with a confirmation field and a show/hide switch (T-A12.1, T-A12.5).
struct PasswordPair: View {
    let label: String
    @Binding var password: String
    @Binding var confirm: String
    @Binding var show: Bool
    var body: some View {
        Group {
            if show {
                TextField(label, text: $password)
            } else {
                SecureField(label, text: $password)
                SecureField(L("Confirm"), text: $confirm)
            }
            Toggle(L("Show password"), isOn: $show).toggleStyle(.checkbox).font(.caption)
            if !password.isEmpty { PasswordStrengthView(password: password) }
        }
    }
}

/// A four-step strength bar with the checks behind it (T-A12.32).
struct PasswordStrengthView: View {
    let password: String
    var body: some View {
        let r = PasswordStrength.rate(password)
        let colour: Color = [.red, .orange, .green, .blue][r.rawValue]
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 3) {
                ForEach(0..<4, id: \.self) { i in Capsule().fill(i <= r.rawValue ? colour : Color.secondary.opacity(0.25)).frame(height: 4) }
                Text(r.title).font(.caption.bold()).foregroundColor(colour).frame(width: 60, alignment: .leading)
            }
            Text(PasswordStrength.checklist(password).map { ($0.1 ? "✓ " : "✗ ") + $0.0 }.joined(separator: "   "))
                .font(.caption2).foregroundColor(.secondary)
        }
    }
}

extension PDFSecurity.Level {
    var title: String {
        switch self {
        case .rc4_40: return L("40-bit RC4")
        case .rc4_128: return L("128-bit RC4")
        case .aes128: return L("128-bit AES")
        case .aes256: return L("256-bit AES (recommended)")
        }
    }
}
extension PDFSecurity.Scope {
    var title: String {
        switch self {
        case .everything: return L("All contents")
        case .allButMetadata: return L("All contents except metadata (search tools can read it)")
        case .attachmentsOnly: return L("Only file attachments")
        }
    }
}
extension PDFPermissions.Printing {
    var title: String {
        switch self { case .none: return L("Not allowed"); case .lowResolution: return L("Low resolution (150 dpi)"); case .highResolution: return L("High resolution") }
    }
}
extension PDFPermissions.Changes {
    var title: String {
        switch self {
        case .none: return L("None")
        case .pages: return L("Inserting, deleting and rotating pages")
        case .fillForms: return L("Filling in form fields and signing")
        case .commentAndFill: return L("Commenting, filling in form fields and signing")
        case .allButExtracting: return L("Any except extracting pages")
        }
    }
}

/// Protect with Password and Change Protection (T-A12.1–T-A12.8, T-A12.15–T-A12.18).
struct ProtectDialog: View {
    enum OpenChoice: Hashable { case none, keep, set }
    enum OwnerChoice: Hashable { case keep, set }

    let doc: PDFFileDocument
    let close: () -> Void
    /// The file's current protection, read when the dialog opens.
    let status: Protection.Status
    /// The current passwords this session knows (only when they were typed correctly).
    let knownUser: String?
    let knownOwner: String?

    @State private var settings = Protection.Settings()
    @State private var openChoice = OpenChoice.set
    @State private var user = ""
    @State private var userConfirm = ""
    @State private var restrict = false
    @State private var ownerChoice = OwnerChoice.set
    @State private var owner = ""
    @State private var ownerConfirm = ""
    @State private var error = ""
    @State private var showUser = false
    @State private var showOwner = false

    init(doc: PDFFileDocument, close: @escaping () -> Void) {
        self.doc = doc; self.close = close
        let f = try? doc.pdfFile()
        let st = f.map(Protection.status(of:)) ?? Protection.Status.none
        status = st
        let pw = doc.password
        knownUser = pw.flatMap { p in f?.security?.isUserPassword(p) == true ? p : nil } ?? (st.hasOpenPassword ? nil : "")
        knownOwner = (f?.security?.isOwner == true && st.hasPermissionsPassword) ? pw : nil
        var s = Protection.Settings()
        if st.access != .notProtected {
            s.level = st.level ?? .aes256; s.scope = st.scope ?? .everything; s.permissions = st.permissions
        }
        _settings = State(initialValue: s)
        _restrict = State(initialValue: !s.permissions.isAll)
        _openChoice = State(initialValue: st.hasOpenPassword ? (knownUser != nil ? .keep : .set) : (st.access == .notProtected ? .set : .none))
        _ownerChoice = State(initialValue: knownOwner != nil ? .keep : .set)
    }

    var isChange: Bool { status.access != .notProtected }

    var body: some View {
        DialogFrame(title: isChange ? L("Change Protection") : L("Protect with Password"), action: isChange ? L("Change") : L("Protect"),
                    error: $error, close: close, run: run) {
            Section(L("Password to open")) {
                Picker(L("Opening"), selection: $openChoice) {
                    Text(L("No password")).tag(OpenChoice.none)
                    if status.hasOpenPassword && knownUser != nil { Text(L("Keep the current password")).tag(OpenChoice.keep) }
                    Text(status.hasOpenPassword ? L("New password") : L("Require a password")).tag(OpenChoice.set)
                }
                if openChoice == .set { PasswordPair(label: L("Password to open"), password: $user, confirm: $userConfirm, show: $showUser) }
                Text(L("If the password to open is forgotten, the document can’t be recovered.")).font(.caption).foregroundColor(.secondary)
            }
            Section(L("Permissions")) {
                Toggle(L("Restrict printing, changes and copying"), isOn: $restrict).disabled(settings.scope == .attachmentsOnly)
                if restrict && settings.scope != .attachmentsOnly {
                    Picker(L("Printing"), selection: $settings.permissions.printing) {
                        ForEach(PDFPermissions.Printing.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                    Picker(L("Changes allowed"), selection: $settings.permissions.changes) {
                        ForEach(PDFPermissions.Changes.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                    Toggle(L("Allow copying of text, images and other content"), isOn: $settings.permissions.copying)
                    Toggle(L("Allow screen readers and other accessibility tools to read the text"), isOn: $settings.permissions.accessibility)
                        .disabled(settings.permissions.copying)
                    if !settings.permissions.copying && !settings.permissions.accessibility {
                        Text(L("Without this, people who use screen readers can’t read the document, and it fails accessibility rules such as Section 508."))
                            .font(.caption).foregroundColor(.orange)
                    }
                    if knownOwner != nil {
                        Picker(L("Permissions password"), selection: $ownerChoice) {
                            Text(L("Keep the current one")).tag(OwnerChoice.keep)
                            Text(L("New password")).tag(OwnerChoice.set)
                        }.pickerStyle(.segmented)
                    }
                    if ownerChoice == .set || knownOwner == nil {
                        PasswordPair(label: L("Permissions password"), password: $owner, confirm: $ownerConfirm, show: $showOwner)
                        if owner.isEmpty {
                            Text(L("Without a permissions password, a random one is set: nobody can change these permissions later, not even you."))
                                .font(.caption).foregroundColor(.orange)
                        }
                    }
                }
            }
            Section(L("Encryption")) {
                Picker(L("Level"), selection: $settings.level) {
                    ForEach(PDFSecurity.Level.offered(fips: AppModel.shared.settings.settings.fipsMode), id: \.self) { Text($0.title).tag($0) }
                }
                Text(String(format: L("Opens in %@."), settings.level.compatibility)).font(.caption).foregroundColor(.secondary)
                Picker(L("Encrypt"), selection: $settings.scope) {
                    ForEach(PDFSecurity.Scope.allCases, id: \.self) { s in
                        if s != .attachmentsOnly || settings.level == .aes128 || settings.level == .aes256 { Text(s.title).tag(s) }
                    }
                }
                if settings.scope == .attachmentsOnly {
                    Text(L("The document opens without a password; its attachments need the password to open. Permissions don’t apply in this mode."))
                        .font(.caption).foregroundColor(.secondary)
                }
            }
            Section {
                Text(L("Permissions are respected by most PDF apps, but not all of them, and nothing stops a file from being copied. Use a password to open for documents that must stay private."))
                    .font(.caption).foregroundColor(.secondary)
                HStack { Spacer(); PresetMenu(tool: "security", value: $settings) }
            }
        }
        .frame(minWidth: 480, minHeight: 560)
        .onAppear { if AppModel.shared.settings.settings.fipsMode, !settings.level.isFIPSApproved { settings.level = .aes256 } }
        .onChange(of: settings.level) { _, l in if settings.scope == .attachmentsOnly && (l == .rc4_40 || l == .rc4_128) { settings.scope = .everything } }
    }

    func run() -> Bool {
        error = ""
        if AppModel.shared.settings.settings.fipsMode, !settings.level.isFIPSApproved { error = L("FIPS mode allows only AES encryption."); return false }
        var userPW: String
        switch openChoice {
        case .none: userPW = ""
        case .keep: userPW = knownUser ?? ""
        case .set:
            guard !user.isEmpty else { error = L("Type the password to open, or choose No password."); return false }
            guard user == userConfirm || showUser else { error = L("The passwords to open don’t match."); return false }
            userPW = user
        }
        if settings.scope == .attachmentsOnly {
            guard !userPW.isEmpty else { error = L("Protecting only attachments needs a password to open them."); return false }
            settings.permissions = .all
        }
        var perms = restrict ? settings.permissions : PDFPermissions.all
        if perms.copying { perms.accessibility = true }
        var ownerPW: String? = nil
        if restrict && settings.scope != .attachmentsOnly {
            if ownerChoice == .keep, let k = knownOwner { ownerPW = k }
            else {
                guard owner == ownerConfirm || showOwner else { error = L("The permissions passwords don’t match."); return false }
                ownerPW = owner.isEmpty ? nil : owner
            }
        } else if !userPW.isEmpty {
            // No restrictions: the permissions password is the open password (it unlocks everything anyway).
            ownerPW = userPW
        }
        if let o = ownerPW, !userPW.isEmpty, o == userPW, restrict { error = L("The permissions password must be different from the password to open."); return false }
        if userPW.isEmpty && !restrict && settings.scope != .attachmentsOnly {
            error = isChange ? L("Nothing would be protected. To take the protection off, use Remove Protection.") : PDFSecurity.PasswordProblem.nothingToProtect.description
            return false
        }
        do {
            try PDFSecurity.check(userPW, level: settings.level)
            if let o = ownerPW { try PDFSecurity.check(o, level: settings.level) }
        } catch { self.error = "\(error)"; return false }
        var s = settings; s.permissions = perms
        let keepWorking = ownerPW ?? userPW
        return doc.changeDocument(isChange ? L("Change Protection") : L("Protect with Password"), owner: isChange, newPassword: keepWorking) { f in
            try Protection.protect(f, name: doc.displayName, settings: s, userPassword: userPW, ownerPassword: ownerPW, producer: AppInfo.producer)
        }
    }
}

// MARK: commands

extension DocumentWindowController {
    @objc func protectDocument(_ s: Any?) {
        guard let d = pdfDoc else { return }
        if let f = try? d.pdfFile(), !Self.goAheadDespiteSignatures(f, name: d.displayName, window: window) { return }
        DialogPresenter.present(on: window) { close in ProtectDialog(doc: d, close: close) }
    }

    /// Password security rewrites the file, so signatures stop being valid: say so first (T-A12.33).
    static func goAheadDespiteSignatures(_ f: PDFFile, name: String, window: NSWindow?) -> Bool {
        guard DocumentNotice.notices(f).contains(where: { $0.kind == .signed }) else { return true }
        return AppModel.shared.gateway.alert(String(format: L("“%@” is digitally signed"), name),
            L("Adding or changing password protection rewrites the file, so its signatures will no longer be valid. Protect it anyway?"),
            buttons: [L("Protect Anyway"), L("Cancel")], style: .warning, window: window) == 0
    }

    @objc func changeProtection(_ s: Any?) {
        guard let d = pdfDoc, let f = try? d.pdfFile() else { return }
        if f.security == nil { protectDocument(s); return }
        if !Self.goAheadDespiteSignatures(f, name: d.displayName, window: window) { return }
        if f.security?.isOwner != true, !d.askOwnerPassword(f, reason: L("is protected: changing its protection needs the permissions password")) { return }
        DialogPresenter.present(on: window) { close in ProtectDialog(doc: d, close: close) }
    }

    /// Removes the protection, only with the permissions password (T-A12.19).
    @objc func removeProtection(_ s: Any?) {
        guard let d = pdfDoc, let f = try? d.pdfFile() else { return }
        guard f.security != nil else {
            AppModel.shared.gateway.alert(L("This document isn’t protected"), L("It has no password and no permissions to remove."))
            return
        }
        let r = AppModel.shared.gateway.alert(L("Remove the protection?"),
                                              L("The document will open without a password and every action will be allowed. Save it to keep the change."),
                                              buttons: [L("Remove Protection"), L("Cancel")], style: .warning, suppressionID: nil, window: window)
        guard r == 0 else { return }
        d.changeDocument(L("Remove Protection"), owner: true, newPassword: "") { f in
            try Protection.remove(f, name: d.displayName, producer: AppInfo.producer)
        }
    }

    /// Lifts the document's restrictions for this session with the right permissions password (T-A1.70).
    @objc func enterPermissionsPassword(_ s: Any?) {
        guard let d = pdfDoc, let f = try? d.pdfFile(), let sec = f.security else { return }
        if sec.isOwner {
            AppModel.shared.gateway.alert(L("Every action is already allowed"), L("The document was unlocked with its permissions password."))
            return
        }
        if d.askOwnerPassword(f, reason: L("has restricted permissions")) { refreshNotices() }
    }

    func validateDocumentItem(_ item: NSMenuItem) -> Bool? {
        let protected = pdfDoc?.pdf?.isEncrypted ?? false
        switch item.action {
        case #selector(protectDocument(_:)): item.title = protected ? L("Protect Again with a New Password…") : L("Protect with Password…"); return pdfDoc?.pdf != nil
        case #selector(changeProtection(_:)), #selector(removeProtection(_:)), #selector(enterPermissionsPassword(_:)): return protected
        case #selector(showProperties(_:)): return pdfDoc?.pdf != nil
        default: return nil
        }
    }
}
