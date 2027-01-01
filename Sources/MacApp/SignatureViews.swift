import AppKit
import SwiftUI
import UniformTypeIdentifiers
import PDFToolboxCore

// MARK: - Signatures pane (T-A6.36–T-A6.40)

struct SignaturesPane: View {
    @ObservedObject var controller: SignatureController
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Button(L("Validate All")) { controller.window?.validateAllSignatures(nil) }
                Spacer()
                Button(L("Sign…")) { controller.window?.signWithCertificate(nil) }
            }.controlSize(.small).padding(.horizontal, 8)
            if controller.infos.isEmpty {
                Text(L("This document has no signatures or signature fields. Choose Sign › Sign with Certificate to sign it.")).foregroundStyle(.secondary).padding()
                Spacer()
            } else {
                if let t = controller.barText { Text(t).font(.caption).foregroundStyle(.secondary).padding(.horizontal, 8) }
                List {
                    ForEach(Array(controller.infos.enumerated()), id: \.offset) { n, info in
                        SignatureRow(info: info, revision: controller.signed.firstIndex { $0.fieldName == info.fieldName }.map { $0 + 1 })
                            .contextMenu { menu(info) }
                            .onTapGesture(count: 2) { controller.window?.signatureDetails(info) }
                    }
                }
            }
        }
    }

    @ViewBuilder func menu(_ info: SignatureInfo) -> some View {
        if info.isSigned {
            Button(L("Show Signature Properties…")) { controller.window?.signatureDetails(info) }
            Button(L("Validate Signature")) { controller.validate() }
            Button(L("View Signed Version")) { controller.window?.viewSignedVersion(info) }
            if !info.coversWholeFile { Button(L("Compare with Signed Version")) { controller.window?.compareWithSignedVersion(info) } }
            if let c = info.signer {
                if AppModel.shared.digitalIDs.isTrusted(c) {
                    Button(L("Remove Trust in Signer")) { AppModel.shared.digitalIDs.untrust(c); controller.validate(); controller.window?.refreshNotices() }
                } else {
                    Button(L("Trust Signer’s Certificate")) { controller.window?.trustSigner(info) }
                }
            }
            if !info.isDocumentTimestamp { Divider(); Button(L("Clear Signature…")) { controller.window?.clearSignature(info.fieldName) } }
        } else {
            Button(L("Sign This Field…")) { controller.window?.beginSigning(.sign, field: info.fieldName) }
        }
        if let p = info.page { Button(L("Go to Signature")) { controller.window?.viewer.go(toPage: p) } }
    }
}

struct SignatureRow: View {
    let info: SignatureInfo
    let revision: Int?
    var body: some View {
        HStack(alignment: .top) {
            Image(systemName: Self.symbol(info)).foregroundStyle(Self.colour(info))
            VStack(alignment: .leading, spacing: 2) {
                if info.isSigned {
                    Text(info.isDocumentTimestamp ? String(format: L("Document timestamp by %@"), info.timestampAuthority ?? info.signerName)
                         : String(format: L("Rev. %d: Signed by %@"), revision ?? 1, info.signerName)).lineLimit(2)
                    if let t = info.timestampTime ?? info.claimedTime {
                        Text((info.timestampTime != nil ? L("Timestamped: ") : L("Signed (signer’s clock): ")) + t.formatted(date: .abbreviated, time: .standard))
                            .font(.caption2).foregroundStyle(.secondary)
                    }
                    Text(info.statusText).font(.caption2).foregroundStyle(.secondary).lineLimit(3)
                    if let r = info.changes, !r.changes.isEmpty {
                        Text(String(format: L("Changed since: %@"), r.byKind.map { $0.0.title.lowercased() }.joined(separator: ", "))).font(.caption2).foregroundStyle(.secondary).lineLimit(2)
                    }
                    if let c = info.certification { Text(String(format: L("Certified: %@"), (SignatureRequest.Certification(rawValue: c)?.title ?? ""))).font(.caption2) }
                } else {
                    Text(String(format: L("%@ (not signed)"), info.fieldName))
                }
                if let p = info.page { Text(String(format: L("Field %@ on page %d"), info.fieldName, p + 1)).font(.caption2).foregroundStyle(.tertiary) }
                else if info.isSigned { Text(L("Invisible signature")).font(.caption2).foregroundStyle(.tertiary) }
            }
        }
    }
    static func symbol(_ i: SignatureInfo) -> String {
        switch i.status {
        case .valid: return "checkmark.seal.fill"
        case .validUnknownSigner: return "exclamationmark.triangle.fill"
        case .invalid: return "xmark.seal.fill"
        case .unsigned: return "signature"
        }
    }
    static func colour(_ i: SignatureInfo) -> Color {
        switch i.status { case .valid: return .green; case .validUnknownSigner: return .orange; case .invalid: return .red; case .unsigned: return .secondary }
    }
}

// MARK: - Sign dialog (T-A6.22–T-A6.27, T-A6.32, T-A6.35)

struct SignDialog: View {
    @ObservedObject var model: SignModel
    let onCancel: () -> Void, onSign: () -> Void, onAddID: () -> Void, onCreateID: () -> Void
    var settings: SignatureSettings { AppModel.shared.settings.settings.signatures }
    var invisible: Bool { model.placement == .invisible }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(model.mode == .certify ? L("Certify Document") : L("Sign Document")).font(.headline)
                Spacer()
                Menu(L("Profiles")) {
                    ForEach(settings.profiles) { p in Button(p.name) { model.apply(p) } }
                    if !settings.profiles.isEmpty { Divider() }
                    Button(L("Save Choices as Profile…")) {
                        if let n = AppModel.shared.gateway.ask(L("Save Signing Profile"), L("A profile keeps the digital ID, reason, location, appearance, format and timestamp server, to use again in one step."), placeholder: L("Profile name"), okTitle: L("Save")), !n.trimmingCharacters(in: .whitespaces).isEmpty {
                            model.saveProfile(n.trimmingCharacters(in: .whitespaces))
                        }
                    }
                    ForEach(settings.profiles) { p in Button(String(format: L("Delete “%@”"), p.name)) { AppModel.shared.settings.update { $0.signatures.profiles.removeAll { $0.name == p.name } } } }
                }.fixedSize()
            }
            Form {
                HStack {
                    Picker(L("Sign as:"), selection: $model.idKey) {
                        ForEach(model.entries, id: \.key) { e in
                            Text("\(e.certificate.name)\(model.entries.filter { $0.certificate.name == e.certificate.name }.count > 1 ? " #" + e.certificate.serial.prefix(4).map { String(format: "%02X", $0) }.joined() : "") — \(e.storageTitle), \(DigitalIDsView.expiry(e.certificate))").tag(e.key)
                        }
                    }
                    Button(L("Add…")) { onAddID() }
                    Button(L("Create…")) { onCreateID() }
                }
                if let e = model.entry {
                    Text(String(format: L("Issued by %@"), e.certificate.issuer.display)).font(.caption).foregroundStyle(.secondary)
                    if e.certificate.isSelfSigned { Text(L("A self-signed ID: others see the signature as valid only after they trust your certificate.")).font(.caption).foregroundStyle(.secondary) }
                }
                placementRow
                HStack {
                    TextField(L("Reason:"), text: $model.reason)
                    Menu(L("Saved")) {
                        ForEach(settings.reasons, id: \.self) { r in Button(r) { model.reason = r } }
                        if settings.reasons.contains(model.reason) {
                            Divider()
                            Button(String(format: L("Delete “%@” from the List"), model.reason)) {
                                let r = model.reason
                                if AppModel.shared.gateway.alert(String(format: L("Delete the saved reason “%@”?"), r), "", buttons: [L("Delete"), L("Cancel")]) == 0 {
                                    AppModel.shared.settings.update { $0.signatures.reasons.removeAll { $0 == r } }; model.reason = ""
                                }
                            }
                        }
                    }.fixedSize()
                }
                if settings.showLocationAndContact {
                    TextField(L("Location:"), text: $model.location)
                    TextField(L("Contact:"), text: $model.contact)
                }
                Picker(L("Appearance:"), selection: $model.layout) { ForEach(SignatureLook.Layout.allCases, id: \.self) { Text($0.title).tag($0) } }.disabled(invisible)
                HStack {
                    Toggle(L("Name"), isOn: $model.showName); Toggle(L("Date"), isOn: $model.showDate); Toggle(L("Reason"), isOn: $model.showReason)
                    Toggle(L("Location"), isOn: $model.showLocation); Toggle(L("Distinguished name"), isOn: $model.showDN)
                }.disabled(invisible || model.layout == .pictureOnly)
                Picker(L("Format:"), selection: $model.format) { ForEach(CMS.Format.allCases, id: \.self) { Text($0.title).tag($0) } }
                Picker(L("Timestamp:"), selection: $model.timestampURL) {
                    Text(L("None (this Mac’s clock)")).tag("")
                    ForEach(settings.timestampServers) { s in Text(s.name).tag(s.url) }
                }
                if model.mode == .certify {
                    Picker(L("Allowed after certifying:"), selection: $model.certify) {
                        ForEach(SignatureRequest.Certification.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                } else if case .field = model.placement {
                    Toggle(L("Lock the document after signing"), isOn: $model.lock)
                }
            }
            HStack {
                Spacer()
                Button(L("Cancel")) { onCancel() }.keyboardShortcut(.cancelAction)
                Button(model.mode == .certify ? L("Certify") : L("Sign")) { onSign() }.keyboardShortcut(.defaultAction).disabled(model.entry == nil)
            }
        }.padding().frame(minWidth: 560)
    }

    @ViewBuilder var placementRow: some View {
        switch model.placement {
        case .field(let name):
            if model.fieldNames.count > 1 {
                Picker(L("Field:"), selection: Binding(get: { name }, set: { model.placement = .field($0) })) {
                    ForEach(model.fieldNames, id: \.self) { Text($0).tag($0) }
                }
            } else { LabeledContent(L("Field:"), value: name) }
        case .newBox(let page, _): LabeledContent(L("Placement:"), value: String(format: L("A new box on page %d"), page + 1))
        case .invisible: LabeledContent(L("Placement:"), value: L("Invisible (no box on any page)"))
        }
    }
}

// MARK: - Signature properties and certificates (T-A6.37, T-A6.42, T-A6.54)

enum SignatureDetailsWindow {
    static var open: [NSWindow] = []
    static func show(_ info: SignatureInfo, controller: DocumentWindowController) {
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 620, height: 560), styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: true)
        w.title = String(format: L("Signature Properties — %@"), info.fieldName)
        w.isReleasedWhenClosed = false
        w.contentMinSize = NSSize(width: 480, height: 380)
        w.contentView = NSHostingView(rootView: SignatureDetailsView(info: info, controller: controller))
        open.removeAll { !$0.isVisible }
        open.append(w)
        if !AppModel.shared.isSelfTest { w.center(); w.makeKeyAndOrderFront(nil) }
    }
}

struct SignatureDetailsView: View {
    let info: SignatureInfo
    weak var controller: DocumentWindowController?
    var body: some View {
        TabView {
            ScrollView {
                VStack(alignment: .leading, spacing: 6) {
                    Label(info.statusText, systemImage: SignatureRow.symbol(info)).foregroundStyle(SignatureRow.colour(info)).font(.headline)
                    Group {
                        row(L("Signer"), info.signerName)
                        row(L("Document"), info.integrityText)
                        row(L("Identity"), info.trustDetail)
                        if let t = info.timestampTime { row(L("Timestamp"), t.formatted(date: .long, time: .complete) + (info.timestampAuthority.map { " — " + $0 } ?? "") + (info.timestampValid ? "" : " " + L("(the timestamp can’t be verified)"))) }
                        if let t = info.claimedTime { row(L("Signing time (signer’s clock)"), t.formatted(date: .long, time: .complete)) }
                        if !info.reason.isEmpty { row(L("Reason"), info.reason) }
                        if !info.location.isEmpty { row(L("Location"), info.location) }
                        if !info.contact.isEmpty { row(L("Contact"), info.contact) }
                        row(L("Format"), info.format)
                        if let c = info.certification { row(L("Certification"), SignatureRequest.Certification(rawValue: c)?.title ?? "\(c)") }
                        if info.locksDocument { row(L("Locks"), L("The document was locked by this signature.")) }
                        row(L("Covers"), info.coversWholeFile ? L("The whole document as it is now") : L("An earlier version of the document; changes were made after signing."))
                        row(L("Revocation"), info.revocation.map { String(format: L("The certificate was %@, according to data kept in the document."), $0.text) } ?? L("No revocation data in the document. Sign › Add Long-Term Validation Info can add it."))
                    }
                    if !info.coversWholeFile {
                        Text(L("Changes since this signature")).font(.headline).padding(.top, 8)
                        if let r = info.changes {
                            if let why = r.unavailable { Text(why).foregroundStyle(.secondary) }
                            ForEach(Array(r.byKind.enumerated()), id: \.offset) { _, item in
                                let (kind, list) = item
                                let worst = list.map(\.verdict).max() ?? .allowed
                                HStack(alignment: .top) {
                                    Image(systemName: worst >= .disallowed ? "xmark.circle.fill" : worst == .noted ? "info.circle" : "checkmark.circle")
                                        .foregroundStyle(worst >= .disallowed ? .red : worst == .noted ? .orange : .green)
                                    VStack(alignment: .leading) {
                                        Text("\(kind.title) (\(list.count)): \(worst.title)")
                                        let where_ = list.compactMap { c in c.page.map { String(format: L("page %d"), $0 + 1) + (c.detail.isEmpty ? "" : " — " + c.detail) } ?? (c.detail.isEmpty ? nil : c.detail) }
                                        if !where_.isEmpty { Text(where_.prefix(8).joined(separator: "; ")).font(.caption).foregroundStyle(.secondary) }
                                    }
                                }
                            }
                        } else { Text(L("Only data that doesn’t change what is shown was added.")).foregroundStyle(.secondary) }
                    }
                    HStack {
                        if !info.coversWholeFile {
                            Button(L("View Signed Version")) { controller?.viewSignedVersion(info) }
                            Button(L("Compare with Signed Version")) { controller?.compareWithSignedVersion(info) }
                        }
                        if info.signer != nil { Button(L("Trust Signer’s Certificate…")) { controller?.trustSigner(info) } }
                    }.padding(.top, 8)
                }.padding().frame(maxWidth: .infinity, alignment: .leading)
            }.tabItem { Text(L("Summary")) }
            CertificateView(chain: info.certificates.isEmpty ? info.signer.map { [$0] } ?? [] : info.certificates).tabItem { Text(L("Certificates")) }
        }.padding(8)
    }
    func row(_ k: String, _ v: String) -> some View {
        HStack(alignment: .top) { Text(k).foregroundStyle(.secondary).frame(width: 170, alignment: .trailing); Text(v).textSelection(.enabled) }
    }
}

/// A certificate chain and the chosen certificate's details, with Trust and Export.
struct CertificateView: View {
    let chain: [Certificate]
    @State var pick = 0
    @State var trusted = false
    var body: some View {
        HSplitView {
            List(selection: Binding(get: { pick }, set: { pick = $0 ?? 0; refresh() })) {
                ForEach(Array(chain.enumerated()), id: \.offset) { n, c in Text(c.name).tag(n) }
            }.frame(minWidth: 160)
            if chain.indices.contains(pick) {
                let c = chain[pick]
                ScrollView {
                    VStack(alignment: .leading, spacing: 4) {
                        Self.details(c)
                        HStack {
                            Button(trusted ? L("Remove Trust") : L("Trust This Certificate")) {
                                if trusted { AppModel.shared.digitalIDs.untrust(c) } else { AppModel.shared.digitalIDs.trust(c) }
                                refresh()
                            }
                            Button(L("Export Certificate…")) { Self.export(c) }
                        }.padding(.top, 6)
                    }.padding().frame(maxWidth: .infinity, alignment: .leading)
                }
            } else { Text(L("No certificate")).foregroundStyle(.secondary) }
        }.onAppear(perform: refresh)
    }
    func refresh() { if chain.indices.contains(pick) { trusted = AppModel.shared.digitalIDs.isTrusted(chain[pick]) } }

    static func details(_ c: Certificate) -> some View {
        let f = DateFormatter(); f.dateStyle = .long; f.timeStyle = .short
        let usage = c.keyUsage.sorted { $0.rawValue < $1.rawValue }.map { "\($0)" }.joined(separator: ", ")
        let rows: [(String, String)] = [
            (L("Subject"), c.subject.display), (L("Issuer"), c.issuer.display),
            (L("Serial number"), c.serial.map { String(format: "%02X", $0) }.joined(separator: " ")),
            (L("Valid from"), f.string(from: c.notBefore)), (L("Valid until"), f.string(from: c.notAfter)),
            (L("Public key"), c.keyDescription), (L("Key usage"), usage.isEmpty ? L("Any") : usage),
            (L("Extended key usage"), c.extendedKeyUsage.isEmpty ? L("Any") : c.extendedKeyUsage.joined(separator: ", ")),
            (L("Certificate authority"), c.isCA ? L("Yes") : L("No")), (L("Self-signed"), c.isSelfSigned ? L("Yes") : L("No")),
            (L("OCSP"), c.ocspURLs.joined(separator: "\n")), (L("CRL"), c.crlURLs.joined(separator: "\n")),
            (L("SHA-256 fingerprint"), c.sha256Fingerprint), (L("SHA-1 fingerprint"), c.sha1Fingerprint),
        ]
        return VStack(alignment: .leading, spacing: 4) {
            ForEach(rows.filter { !$0.1.isEmpty }, id: \.0) { r in
                HStack(alignment: .top) { Text(r.0).foregroundStyle(.secondary).frame(width: 140, alignment: .trailing); Text(r.1).textSelection(.enabled).font(r.0.contains("SHA") ? .system(.caption, design: .monospaced) : .body) }
            }
        }
    }

    /// Saves the public certificate as a .cer file to give to others (T-A6.54); never the key.
    static func export(_ c: Certificate) {
        guard let u = AppModel.shared.gateway.saveLocation(suggestedName: c.name + ".cer", types: [UTType(filenameExtension: "cer") ?? .data]) else { return }
        do { try c.der.write(to: u, options: .atomic); AppModel.shared.gateway.afterSaving([u], open: false) }
        catch { AppModel.shared.gateway.alert(L("The certificate couldn’t be saved"), error.localizedDescription, style: .warning) }
    }
}

// MARK: - Creating and adding digital IDs (T-A6.18–T-A6.21)

final class CreateIDModel: ObservableObject {
    @Published var name = NSFullUserName()
    @Published var email = ""
    @Published var organization = ""
    @Published var unit = ""
    @Published var country = ""
    @Published var years = 5
    @Published var ecdsa = false
    @Published var saveToFile = true
    @Published var password = ""
    @Published var confirm = ""

    /// What stops the ID being made, if anything: name and e-mail are needed, the country is a two-letter code, and an
    /// ID file needs a password of six or more characters typed twice the same.
    var problem: String? {
        if name.trimmingCharacters(in: .whitespaces).isEmpty { return L("Type your name.") }
        let e = email.trimmingCharacters(in: .whitespaces)
        if e.isEmpty || !e.contains("@") || e.hasPrefix("@") || e.hasSuffix("@") { return L("Type a valid e-mail address.") }
        if !country.isEmpty && (country.count != 2 || !country.allSatisfy(\.isLetter)) { return L("The country is a two-letter code, such as GB or US.") }
        if saveToFile {
            if password.count < 6 { return L("The password needs at least 6 characters.") }
            if password != confirm { return L("The two passwords aren’t the same.") }
        }
        return nil
    }
    var request: DigitalID.Request {
        var r = DigitalID.Request(name: name.trimmingCharacters(in: .whitespaces), email: email.trimmingCharacters(in: .whitespaces))
        r.organization = organization; r.unit = unit; r.country = country.uppercased(); r.years = years; r.ecdsa = ecdsa
        return r
    }
}

struct CreateIDView: View {
    @ObservedObject var model: CreateIDModel
    let close: (Bool) -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(L("Create a Self-Signed Digital ID")).font(.headline)
            Text(L("The ID is a certificate with your details and a private key. Documents you sign can be checked for changes by anyone; others know it was you once they trust your certificate (send them its .cer file).")).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Form {
                TextField(L("Name:"), text: $model.name)
                TextField(L("E-mail:"), text: $model.email)
                TextField(L("Organisation:"), text: $model.organization)
                TextField(L("Department:"), text: $model.unit)
                TextField(L("Country (two letters):"), text: $model.country)
                Picker(L("Valid for:"), selection: $model.years) { ForEach([1, 2, 3, 5, 10, 20], id: \.self) { Text(String(format: L("%d years"), $0)).tag($0) } }
                Picker(L("Key:"), selection: $model.ecdsa) { Text(L("RSA 2048-bit (works everywhere)")).tag(false); Text(L("ECDSA P-256 (smaller, newer readers)")).tag(true) }
                Picker(L("Keep it:"), selection: $model.saveToFile) { Text(L("In an ID file protected by a password")).tag(true); Text(L("For this session only")).tag(false) }
                if model.saveToFile {
                    SecureField(L("Password:"), text: $model.password)
                    SecureField(L("Confirm password:"), text: $model.confirm)
                }
            }
            if let p = model.problem { Text(p).font(.caption).foregroundStyle(.red) }
            HStack { Spacer(); Button(L("Cancel")) { close(false) }.keyboardShortcut(.cancelAction); Button(L("Create")) { close(true) }.keyboardShortcut(.defaultAction).disabled(model.problem != nil) }
        }.padding().frame(minWidth: 480)
    }
}

extension DialogPresenter {
    /// A modal window that returns when `close` is called with the user's answer.
    static func runModal<V: View>(title: String = "", _ make: (@escaping (Bool) -> Void) -> V) -> Bool {
        let win = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 480, height: 300), styleMask: [.titled], backing: .buffered, defer: true)
        win.title = title
        var ok = false
        let close: (Bool) -> Void = { [weak win] r in ok = r; NSApp.stopModal(); win?.orderOut(nil) }
        win.contentViewController = NSHostingController(rootView: make(close).padding(4))
        win.center()
        NSApp.runModal(for: win)
        return ok
    }
}

extension DocumentWindowController {
    @objc func createDigitalIDMenu(_ s: Any?) { _ = createDigitalID(nil) }
    @objc func addIDFileMenu(_ s: Any?) { _ = addIDFile(nil) }

    /// Makes a self-signed ID from the form (or from `given`, for the self-test), saved where the user picks.
    @discardableResult
    func createDigitalID(_ given: CreateIDModel?) -> DigitalID? {
        let m: CreateIDModel
        if let given { m = given } else {
            guard !AppModel.shared.isSelfTest else { return nil }
            let mm = CreateIDModel()
            guard DialogPresenter.runModal(title: L("Create Digital ID"), { close in CreateIDView(model: mm, close: close) }) else { return nil }
            m = mm
        }
        if let p = m.problem { AppModel.shared.gateway.alert(L("The digital ID can’t be made"), p, style: .warning); return nil }
        var url: URL?
        if m.saveToFile {
            guard let u = AppModel.shared.gateway.saveLocation(suggestedName: m.request.name + ".p12", types: [UTType(filenameExtension: "p12") ?? .data]) else { return nil }
            url = u
        }
        do { return try AppModel.shared.digitalIDs.create(m.request, saveTo: url, password: m.password) }
        catch { AppModel.shared.gateway.alert(L("The digital ID can’t be made"), error.localizedDescription, style: .warning); return nil }
    }

    /// Adds an ID file the user has (.p12 / .pfx), checking its password first (T-A6.19).
    func addIDFile(_ given: URL?) -> Bool {
        let types = ["p12", "pfx"].compactMap { UTType(filenameExtension: $0) }
        guard let url = given ?? AppModel.shared.gateway.chooseItems(folders: false, types: types, multiple: false)?.first else { return false }
        var detail = String(format: L("Type the password of “%@”."), url.lastPathComponent)
        while true {
            guard let pw = AppModel.shared.gateway.ask(L("Add Digital ID"), detail, secure: true, okTitle: L("Add")) else { return false }
            do {
                let c = try AppModel.shared.digitalIDs.addFile(url, password: pw)
                if !c.isValid(at: Date()) {
                    AppModel.shared.gateway.alert(L("This digital ID has expired"), String(format: L("It was valid until %@. It was added, but it can’t sign."), c.notAfter.formatted(date: .long, time: .omitted)), style: .warning)
                }
                return true
            } catch PKCS12.Failure.wrongPassword {
                detail = L("The password is wrong. Try again.")
            } catch {
                AppModel.shared.gateway.alert(L("The ID file can’t be read"), error.localizedDescription, style: .warning); return false
            }
        }
    }

    /// Trusts the signer's certificate (or the top of its chain) after showing its fingerprint (T-A6.42).
    func trustSigner(_ info: SignatureInfo) {
        guard let c = info.certificates.last(where: { $0.isSelfSigned }) ?? info.signer else { return }
        guard AppModel.shared.gateway.alert(String(format: L("Trust “%@”?"), c.name),
                                            String(format: L("Signatures made with this certificate (and any it issued) will then show as valid. Check the fingerprint with its owner first:\n\nSHA-256 %@"), c.sha256Fingerprint),
                                            buttons: [L("Trust"), L("Cancel")]) == 0 else { return }
        AppModel.shared.digitalIDs.trust(c)
        signatures.validate(); refreshNotices()
    }

    @objc func manageDigitalIDs(_ s: Any?) { DigitalIDsWindow.show() }
}

// MARK: - Digital IDs and trusted certificates window (T-A6.53, T-A6.42)

final class DigitalIDsModel: ObservableObject {
    @Published var entries: [DigitalIDStore.Entry] = []
    @Published var trusted: [Certificate] = []
    @Published var pick: String?
    @Published var pickTrusted: String?
    func reload() {
        entries = AppModel.shared.digitalIDs.entries()
        trusted = AppModel.shared.digitalIDs.trusted()
    }
    var store: DigitalIDStore { AppModel.shared.digitalIDs }
    var picked: DigitalIDStore.Entry? { entries.first { $0.key == pick } }
}

enum DigitalIDsWindow {
    static var window: NSWindow?
    static let model = DigitalIDsModel()
    static func show() {
        model.reload()
        if let w = window { w.makeKeyAndOrderFront(nil); return }
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 720, height: 420), styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: true)
        w.title = L("Digital IDs")
        w.isReleasedWhenClosed = false
        w.contentMinSize = NSSize(width: 560, height: 300)
        w.contentView = NSHostingView(rootView: DigitalIDsView(model: model))
        window = w
        if !AppModel.shared.isSelfTest { w.center(); w.makeKeyAndOrderFront(nil) }
    }
}

struct DigitalIDsView: View {
    @ObservedObject var model: DigitalIDsModel
    /// "Expired", "Expires soon" within 30 days, else the date (T-A6.18).
    static func expiry(_ c: Certificate, now: Date = Date()) -> String {
        let d = c.notAfter.formatted(date: .abbreviated, time: .omitted)
        if c.notAfter < now { return String(format: L("Expired %@"), d) }
        if c.notAfter.timeIntervalSince(now) < 30 * 86400 { return String(format: L("Expires soon (%@)"), d) }
        return d
    }
    var front: DocumentWindowController? { NSDocumentController.shared.currentDocument?.windowControllers.first as? DocumentWindowController }
    var body: some View {
        TabView {
            VStack {
                Table(model.entries, selection: $model.pick) {
                    TableColumn(L("Name")) { e in HStack { if e.key == AppModel.shared.digitalIDs.settings.defaultID { Image(systemName: "star.fill").foregroundStyle(.yellow) }; Text(e.certificate.name) } }
                    TableColumn(L("Issuer")) { e in Text(e.certificate.isSelfSigned ? L("Self-signed") : e.certificate.issuer.commonName ?? e.certificate.issuer.display) }
                    TableColumn(L("Kept in")) { e in Text(e.storageTitle) }
                    TableColumn(L("Expires")) { e in Text(DigitalIDsView.expiry(e.certificate)).foregroundStyle(e.expired ? .red : e.certificate.notAfter.timeIntervalSinceNow < 30 * 86400 ? .orange : .primary) }
                }
                HStack {
                    Button(L("Add ID File…")) { _ = front?.addIDFile(nil) ?? false; model.reload() }
                    Button(L("Create…")) { _ = front?.createDigitalID(nil); model.reload() }
                    Button(L("Remove")) {
                        guard let e = model.picked else { return }
                        if AppModel.shared.gateway.alert(String(format: L("Remove “%@” from the list?"), e.certificate.name), L("An ID file stays on disk; only this list forgets it. Keychain IDs are managed in Keychain Access."), buttons: [L("Remove"), L("Cancel")]) == 0 {
                            model.store.remove(e); model.reload()
                        }
                    }.disabled(model.picked == nil)
                    Button(L("Use by Default")) { if let e = model.picked { model.store.update { $0.defaultID = e.key }; model.reload() } }.disabled(model.picked == nil)
                    Button(L("Export Certificate…")) { if let e = model.picked { CertificateView.export(e.certificate) } }.disabled(model.picked == nil)
                    Spacer()
                    Button(L("Forget Passwords")) { model.store.forgetPasswords() }
                }
                if let e = model.picked { ScrollView { CertificateView.details(e.certificate).padding(6) }.frame(maxHeight: 180) }
            }.padding(8).tabItem { Text(L("My Digital IDs")) }
            VStack {
                List(selection: $model.pickTrusted) {
                    ForEach(model.trusted, id: \.sha256Fingerprint) { c in
                        VStack(alignment: .leading) { Text(c.name); Text(c.issuer.display).font(.caption2).foregroundStyle(.secondary) }.tag(c.sha256Fingerprint)
                    }
                }
                HStack {
                    Button(L("Import…")) {
                        let types = ["cer", "crt", "pem", "der"].compactMap { UTType(filenameExtension: $0) }
                        for u in AppModel.shared.gateway.chooseItems(folders: false, types: types, multiple: true) ?? [] {
                            if let d = try? Data(contentsOf: u), let c = DigitalIDStore.certificate(from: d) { model.store.trust(c) }
                            else { AppModel.shared.gateway.alert(L("This isn’t a certificate"), u.lastPathComponent, style: .warning) }
                        }
                        model.reload()
                    }
                    Button(L("Remove")) {
                        if let c = model.trusted.first(where: { $0.sha256Fingerprint == model.pickTrusted }) { model.store.untrust(c); model.reload() }
                    }.disabled(model.pickTrusted == nil)
                    Spacer()
                }
                Text(L("Certificates here are trusted for signatures, in addition to the Mac’s own trusted roots (Settings › Signatures).")).font(.caption).foregroundStyle(.secondary)
            }.padding(8).tabItem { Text(L("Trusted Certificates")) }
        }.padding(6)
    }
}

extension DigitalIDStore.Entry: Identifiable { var id: String { key } }

// MARK: - Hand signatures (T-A6.1–T-A6.8)

final class HandSignatureModel: ObservableObject {
    enum Tab: Int { case draw, type, picture }
    @Published var tab: Tab = .draw
    @Published var kind: HandSignatureLibrary.Kind
    @Published var strokes: [[CGPoint]] = []
    @Published var text = NSFullUserName()
    @Published var font = HandSignatureLibrary.scriptFonts.first { NSFont(name: $0, size: 12) != nil } ?? "Helvetica"
    @Published var colour = 0
    @Published var picture: Data?
    @Published var clearBackground = true
    @Published var useForCertificates = false
    /// Off: used once and not kept (T-A6.10).
    @Published var keep = true
    static let colours: [(String, AnnotColor)] = [(L("Black"), .black), (L("Blue"), AnnotColor(0.05, 0.2, 0.65)), (L("Dark Blue"), AnnotColor(0.0, 0.1, 0.35))]
    init(kind: HandSignatureLibrary.Kind) {
        self.kind = kind
        if kind == .stamp { tab = .picture }
        if kind == .initials { text = text.split(separator: " ").compactMap { $0.first.map(String.init) }.joined() }
    }
    var canSave: Bool {
        switch tab { case .draw: return !strokes.flatMap { $0 }.isEmpty; case .type: return !text.trimmingCharacters(in: .whitespaces).isEmpty; case .picture: return picture != nil }
    }
    func make() throws -> (Data, HandSignatureLibrary.Source) {
        let c = Self.colours[colour].1
        switch tab {
        case .draw: return (try HandSignatureLibrary.drawn(strokes, color: c), .drawn)
        case .type: return (try HandSignatureLibrary.typed(text, font: font, color: c), .typed)
        case .picture: return (try HandSignatureLibrary.picture(picture ?? Data(), clearBackground: clearBackground), .picture)
        }
    }
}

struct HandSignatureView: View {
    @ObservedObject var model: HandSignatureModel
    let close: (Bool) -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Picker("", selection: $model.kind) { Text(L("Signature")).tag(HandSignatureLibrary.Kind.signature); Text(L("Initials")).tag(HandSignatureLibrary.Kind.initials); Text(L("Company Stamp")).tag(HandSignatureLibrary.Kind.stamp) }.pickerStyle(.segmented).labelsHidden()
            Picker("", selection: $model.tab) { Text(L("Draw")).tag(HandSignatureModel.Tab.draw); Text(L("Type")).tag(HandSignatureModel.Tab.type); Text(L("Picture")).tag(HandSignatureModel.Tab.picture) }.pickerStyle(.segmented).labelsHidden()
            Group {
                switch model.tab {
                case .draw: DrawPad(strokes: $model.strokes, colour: Color(cgColor: HandSignatureModel.colours[model.colour].1.cg))
                case .type:
                    VStack(alignment: .leading) {
                        TextField(L("Your name"), text: $model.text)
                        Picker(L("Style:"), selection: $model.font) {
                            ForEach(HandSignatureLibrary.scriptFonts.filter { NSFont(name: $0, size: 12) != nil }, id: \.self) { f in Text(model.text.isEmpty ? f : model.text).font(.custom(f, size: 18)).tag(f) }
                        }
                        Text(model.text).font(.custom(model.font, size: 40)).foregroundStyle(Color(cgColor: HandSignatureModel.colours[model.colour].1.cg)).frame(maxWidth: .infinity, minHeight: 110)
                            .background(RoundedRectangle(cornerRadius: 6).fill(Color.white))
                    }
                case .picture:
                    VStack(alignment: .leading) {
                        HStack {
                            Button(L("Choose Picture…")) {
                                let types: [UTType] = [.png, .jpeg, .tiff, .heic, .pdf]
                                if let u = AppModel.shared.gateway.chooseItems(folders: false, types: types, multiple: false)?.first { model.picture = try? Data(contentsOf: u) }
                            }
                            Toggle(L("Make a white background clear"), isOn: $model.clearBackground)
                        }
                        if let d = model.picture, let img = NSImage(data: d) { Image(nsImage: img).resizable().scaledToFit().frame(maxHeight: 130) }
                        else { Text(L("A scan or photo of your signature on white paper works best.")).foregroundStyle(.secondary).frame(maxWidth: .infinity, minHeight: 130) }
                    }
                }
            }.frame(height: 170)
            HStack {
                Picker(L("Colour:"), selection: $model.colour) { ForEach(0..<HandSignatureModel.colours.count, id: \.self) { Text(HandSignatureModel.colours[$0].0).tag($0) } }.fixedSize().disabled(model.tab == .picture)
                if model.kind == .signature { Toggle(L("Use in certificate signatures"), isOn: $model.useForCertificates).disabled(!model.keep) }
                Toggle(L("Keep for next time"), isOn: $model.keep)
            }
            HStack { Spacer(); Button(L("Cancel")) { close(false) }.keyboardShortcut(.cancelAction); Button(L("Save")) { close(true) }.keyboardShortcut(.defaultAction).disabled(!model.canSave) }
        }.padding().frame(minWidth: 520)
    }
}

/// A pad to draw on with the mouse, trackpad or a pen tablet.
struct DrawPad: View {
    @Binding var strokes: [[CGPoint]]
    let colour: Color
    var body: some View {
        ZStack(alignment: .topTrailing) {
            Canvas { ctx, size in
                ctx.stroke(Path { p in p.move(to: CGPoint(x: 20, y: size.height - 36)); p.addLine(to: CGPoint(x: size.width - 20, y: size.height - 36)) }, with: .color(.gray.opacity(0.4)))
                for s in strokes where !s.isEmpty {
                    var path = Path(); path.move(to: s[0]); for q in s.dropFirst() { path.addLine(to: q) }
                    if s.count == 1 { path.addEllipse(in: CGRect(x: s[0].x - 1.5, y: s[0].y - 1.5, width: 3, height: 3)) }
                    ctx.stroke(path, with: .color(colour), style: StrokeStyle(lineWidth: 2.5, lineCap: .round, lineJoin: .round))
                }
            }
            .background(RoundedRectangle(cornerRadius: 6).fill(Color.white))
            .gesture(DragGesture(minimumDistance: 0).onChanged { v in
                if strokes.last?.first != v.startLocation { strokes.append([v.startLocation]) }
                strokes[strokes.count - 1].append(v.location)
            })
            Button(L("Clear")) { strokes = [] }.padding(6).disabled(strokes.isEmpty)
        }
    }
}

extension DocumentWindowController {
    /// Sign › Add Signature / Add Initials (T-A6.5): none saved → make one first; one → place it; several → choose.
    @objc func placeHandSignature(_ s: Any?) { placeHand(.signature) }
    @objc func placeHandInitials(_ s: Any?) { placeHand(.initials) }
    @objc func placeChosenHand(_ i: NSMenuItem) { if let id = i.representedObject as? String { armHand(id) } }

    func placeHand(_ kind: HandSignatureLibrary.Kind) {
        guard let d = pdfDoc, d.editingAllowed() else { return }
        let lib = AppModel.shared.handSignatures
        let saved = lib.of(kind)
        if saved.isEmpty {
            guard let e = newHandSignature(kind, given: nil) else { return }
            armHand(e.id)
        } else if saved.count == 1 {
            armHand(saved[0].id)
        } else {
            let m = NSMenu()
            for e in saved {
                let i = NSMenuItem(title: e.title, action: #selector(placeChosenHand(_:)), keyEquivalent: ""); i.target = self; i.representedObject = e.id
                if let d = lib.data(e), let img = NSImage(data: d) { img.size = NSSize(width: 90, height: 90 * e.height / max(1, e.width)); i.image = img }
                m.addItem(i)
            }
            m.addItem(.separator())
            let n = NSMenuItem(title: kind == .signature ? L("New Signature…") : kind == .initials ? L("New Initials…") : L("New Company Stamp…"), action: #selector(newHandFromMenu(_:)), keyEquivalent: "")
            n.target = self; n.tag = kind == .signature ? 0 : kind == .initials ? 1 : 2; m.addItem(n)
            if AppModel.shared.isSelfTest { handMenuForTest = m; return }
            m.popUp(positioning: nil, at: window?.mouseLocationOutsideOfEventStream ?? .zero, in: window?.contentView)
        }
    }
    @objc func newHandFromMenu(_ i: NSMenuItem) { if let e = newHandSignature(i.tag == 0 ? .signature : i.tag == 1 ? .initials : .stamp, given: nil) { armHand(e.id) } }
    @objc func placeCompanyStamp(_ s: Any?) { placeHand(.stamp) }

    /// The stamp tool armed with a hand signature: a click places it at its usual size, a drag sets the size.
    func armHand(_ id: String) {
        comments.stamp = .hand(id)
        comments.setTool(.stamp)
        viewer.showTip(L("Click where the signature goes, or drag a box. It can be moved and resized afterwards."))
    }

    /// Makes and saves a hand signature or initials (from the form, or from `given` for the self-test).
    @discardableResult
    func newHandSignature(_ kind: HandSignatureLibrary.Kind, given: HandSignatureModel?) -> HandSignatureLibrary.Entry? {
        let m: HandSignatureModel
        if let given { m = given } else {
            guard !AppModel.shared.isSelfTest else { return nil }
            let mm = HandSignatureModel(kind: kind)
            guard DialogPresenter.runModal(title: kind == .signature ? L("New Signature") : kind == .initials ? L("New Initials") : L("New Company Stamp"), { close in HandSignatureView(model: mm, close: close) }) else { return nil }
            m = mm
        }
        do {
            let (pdf, src) = try m.make()
            let lib = AppModel.shared.handSignatures
            let title: String
            switch m.kind {
            case .signature: title = String(format: L("Signature %d"), lib.of(.signature).count + 1)
            case .initials: title = String(format: L("Initials %d"), lib.of(.initials).count + 1)
            case .stamp: title = String(format: L("Company Stamp %d"), lib.of(.stamp).count + 1)
            }
            let e = try lib.add(pdf, title: m.keep ? title : L("One-time signature"), kind: m.kind, source: src, oneTime: !m.keep)
            if m.useForCertificates, m.keep { AppModel.shared.settings.update { $0.signatures.appearanceSignature = e.id } }
            return e
        } catch {
            AppModel.shared.gateway.alert(L("The signature couldn’t be saved"), L("Draw, type or choose a signature first."), style: .warning)
            return nil
        }
    }

    @objc func manageHandSignatures(_ s: Any?) {
        DialogPresenter.present(on: window) { close in HandSignatureManager(window: self, close: close) }
    }
}

struct HandSignatureManager: View {
    weak var window: DocumentWindowController?
    let close: () -> Void
    @State var entries = AppModel.shared.handSignatures.entries
    @State var certPicture = AppModel.shared.settings.settings.signatures.appearanceSignature
    var body: some View {
        VStack(alignment: .leading) {
            Text(L("My Signatures and Initials")).font(.headline)
            if entries.isEmpty { Text(L("None saved yet.")).foregroundStyle(.secondary).frame(maxWidth: .infinity, minHeight: 80) }
            List {
                ForEach(entries) { e in
                    HStack {
                        if let d = AppModel.shared.handSignatures.data(e), let img = NSImage(data: d) { Image(nsImage: img).resizable().scaledToFit().frame(width: 120, height: 44).background(Color.white) }
                        VStack(alignment: .leading) {
                            Text(e.title)
                            Text(e.kind == .signature ? L("Signature") : e.kind == .initials ? L("Initials") : L("Company Stamp")).font(.caption2).foregroundStyle(.secondary)
                            if e.id == certPicture { Text(L("Used in certificate signatures")).font(.caption2).foregroundStyle(.secondary) }
                        }
                        Spacer()
                        Button(L("Place")) { close(); window?.armHand(e.id) }
                        Menu("…") {
                            Button(L("Rename…")) {
                                if let t = AppModel.shared.gateway.ask(L("Rename"), "", initial: e.title, okTitle: L("Rename")), !t.isEmpty { try? AppModel.shared.handSignatures.rename(e.id, title: t); reload() }
                            }
                            if e.kind == .signature {
                                Button(e.id == certPicture ? L("Don’t Use in Certificate Signatures") : L("Use in Certificate Signatures")) {
                                    let v = e.id == certPicture ? "" : e.id
                                    AppModel.shared.settings.update { $0.signatures.appearanceSignature = v }; reload()
                                }
                            }
                            Button(L("Delete…")) {
                                if AppModel.shared.gateway.alert(String(format: L("Delete “%@”?"), e.title), L("Signatures already placed in documents stay."), buttons: [L("Delete"), L("Cancel")], style: .warning) == 0 {
                                    try? AppModel.shared.handSignatures.remove(e.id)
                                    if e.id == certPicture { AppModel.shared.settings.update { $0.signatures.appearanceSignature = "" } }
                                    reload()
                                }
                            }
                        }.fixedSize()
                    }
                }
            }.frame(minHeight: 200)
            HStack {
                Button(L("New Signature…")) { window?.newHandSignature(.signature, given: nil); reload() }
                Button(L("New Initials…")) { window?.newHandSignature(.initials, given: nil); reload() }
                Button(L("New Company Stamp…")) { window?.newHandSignature(.stamp, given: nil); reload() }
                Spacer()
                Button(L("Export…")) { HandSignatureManager.export() }.disabled(entries.isEmpty)
                Button(L("Import…")) { HandSignatureManager.importFile(); reload() }
                Button(L("Done")) { close() }.keyboardShortcut(.defaultAction)
            }
        }.padding().frame(minWidth: 520)
    }
    /// Saves every kept signature in one file, to move them to another Mac (T-A6.8).
    static func export() {
        let lib = AppModel.shared.handSignatures
        guard let u = AppModel.shared.gateway.saveLocation(suggestedName: L("My Signatures") + ".gpdfsignatures", types: [UTType(filenameExtension: "gpdfsignatures") ?? .json]) else { return }
        do { try lib.exportData().write(to: u, options: .atomic); AppModel.shared.gateway.afterSaving([u], open: false) }
        catch { AppModel.shared.gateway.alert(L("The signatures couldn’t be exported"), error.localizedDescription, style: .warning) }
    }
    static func importFile() {
        guard let u = AppModel.shared.gateway.chooseItems(folders: false, types: [UTType(filenameExtension: "gpdfsignatures") ?? .json], multiple: false)?.first else { return }
        do {
            let n = try AppModel.shared.handSignatures.importData(Data(contentsOf: u))
            AppModel.shared.gateway.alert(n == 1 ? L("1 signature imported") : String(format: L("%d signatures imported"), n), n == 0 ? L("They are all here already.") : "")
        } catch { AppModel.shared.gateway.alert(L("This isn’t a signatures file"), u.lastPathComponent, style: .warning) }
    }
    func reload() { entries = AppModel.shared.handSignatures.entries; certPicture = AppModel.shared.settings.settings.signatures.appearanceSignature }
}
