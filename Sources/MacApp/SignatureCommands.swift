import AppKit
import SwiftUI
import PDFKit
import UniformTypeIdentifiers
import PDFToolboxCore

/// The state of one document's certificate signatures: the last check, and a signing in progress.
final class SignatureController: ObservableObject {
    weak var window: DocumentWindowController?
    @Published var infos: [SignatureInfo] = []
    @Published var checking = false
    var checkedVersion = -1
    /// The sign dialog's model while it is open (the self-test fills it and calls `finish`).
    var pending: SignModel?
    init(window: DocumentWindowController) { self.window = window }

    var store: DigitalIDStore { AppModel.shared.digitalIDs }
    var settings: SignatureSettings { AppModel.shared.settings.settings.signatures }

    /// Checks every signature again (on open, after signing, Validate All).
    func validate() {
        guard let d = window?.pdfDoc, let f = try? d.pdfFile() else { infos = []; return }
        infos = SignatureValidator.validate(f, trusted: store.trusted(), systemRoots: settings.useSystemRoots, atPresentTime: !settings.verifyAtSigningTime)
        checkedVersion = d.dataVersion
    }
    var signed: [SignatureInfo] { infos.filter(\.isSigned) }
    var unsignedFields: [SignatureInfo] { infos.filter { !$0.isSigned } }

    /// The bar's message, by priority: problems first, then unverified identities, then all valid (T-A6.64).
    var barText: String? {
        let s = signed
        guard !s.isEmpty else { return nil }
        var text: String
        if s.contains(where: { $0.status == .invalid }) { text = L("At least one signature is invalid.") }
        else if s.contains(where: { $0.status == .validUnknownSigner }) { text = L("Signed, but at least one signer’s identity isn’t verified.") }
        else if s.contains(where: { !$0.coversWholeFile }) && s.contains(where: { $0.coversWholeFile }) == false { text = L("Signed and all signatures are valid, but there are unsigned changes after the last signature.") }
        else { text = L("Signed and all signatures are valid.") }
        if let c = s.first(where: { $0.certification != nil }) {
            text = String(format: L("Certified by %@."), c.signerName) + " " + text
        }
        return text
    }
}

/// The sign dialog's choices (T-A6.22–T-A6.27, T-A6.32, T-A6.35).
final class SignModel: ObservableObject {
    enum Mode { case sign, certify }
    let mode: Mode
    @Published var entries: [DigitalIDStore.Entry]
    @Published var idKey: String
    @Published var placement: SignatureRequest.Placement
    let fieldNames: [String]
    @Published var reason: String
    @Published var location: String
    @Published var contact: String
    @Published var layout: SignatureLook.Layout
    @Published var showName: Bool
    @Published var showDate: Bool
    @Published var showReason: Bool
    @Published var showLocation: Bool
    @Published var showDN: Bool
    @Published var format: CMS.Format
    @Published var certify: SignatureRequest.Certification = .formFilling
    @Published var lock = false
    @Published var timestampURL: String
    var onSign: (() -> Void)?

    init(mode: Mode, entries: [DigitalIDStore.Entry], placement: SignatureRequest.Placement, fields: [String], s: SignatureSettings) {
        self.mode = mode
        self.entries = entries
        idKey = entries.first?.key ?? ""
        self.placement = placement
        fieldNames = fields
        reason = s.lastReason; location = s.lastLocation; contact = s.contact
        layout = s.layout; showName = s.showName; showDate = s.showDate; showReason = s.showReason; showLocation = s.showLocation; showDN = s.showDN
        format = s.format; timestampURL = s.timestampURL
    }
    var entry: DigitalIDStore.Entry? { entries.first { $0.key == idKey } }

    /// Signing profiles (T-A6.56): the dialog's choices under a name.
    func apply(_ p: SigningProfile) {
        if entries.contains(where: { $0.key == p.idKey }) { idKey = p.idKey }
        reason = p.reason; location = p.location; contact = p.contact; layout = p.layout
        showName = p.showName; showDate = p.showDate; showReason = p.showReason; showLocation = p.showLocation; showDN = p.showDN
        format = p.format; timestampURL = p.timestampURL
    }
    func saveProfile(_ name: String) {
        var p = SigningProfile(name: name)
        p.idKey = idKey; p.reason = reason; p.location = location; p.contact = contact; p.layout = layout
        p.showName = showName; p.showDate = showDate; p.showReason = showReason; p.showLocation = showLocation; p.showDN = showDN
        p.format = format; p.timestampURL = timestampURL
        AppModel.shared.settings.update { st in st.signatures.profiles.removeAll { $0.name == name }; st.signatures.profiles.append(p) }
    }
}

extension DocumentWindowController {
    func setupSignatures() {
        sidebar.installPane(NSHostingView(rootView: SignaturesPane(controller: signatures)), as: .signatures)
        if AppModel.shared.settings.settings.signatures.verifyOnOpen { signatures.validate() }
    }

    // MARK: signing

    /// Sign › Sign with Certificate… (T-A6.22): an unsigned field opens directly, several are offered, none means a
    /// new box dragged on the page or an invisible signature.
    @objc func signWithCertificate(_ s: Any?) { beginSigning(.sign) }
    /// Sign › Certify… (T-A6.35): only the first signature can certify.
    @objc func certifyDocument(_ s: Any?) {
        signatures.validate()
        if !signatures.signed.isEmpty {
            AppModel.shared.gateway.alert(L("This document can’t be certified"), L("A certifying signature must be the first signature in a document, and this one is already signed."))
            return
        }
        beginSigning(.certify)
    }

    func beginSigning(_ mode: SignModel.Mode, field: String? = nil) {
        guard let d = pdfDoc, d.editingAllowed() else { return }
        let store = AppModel.shared.digitalIDs
        if store.signingEntries().isEmpty {
            let b = AppModel.shared.gateway.alert(L("You have no digital ID to sign with"),
                                                  L("A digital ID is a certificate with its private key. Add an ID file you have (.p12 or .pfx), or create a self-signed ID. A self-signed ID proves the document hasn’t changed, but others must trust your certificate to know it was you."),
                                                  buttons: [L("Create a Digital ID…"), L("Add an ID File…"), L("Cancel")])
            switch b {
            case 0: guard createDigitalID(nil) != nil else { return }
            case 1: guard addIDFile(nil) else { return }
            default: return
            }
        }
        // What could make the document look different from what is signed (T-A6.59): always before certifying.
        if let f = try? d.pdfFile() {
            let items = SigningReview.items(f)
            let st = AppModel.shared.settings.settings.signatures
            if !items.isEmpty, mode == .certify || st.reviewBeforeSigning {
                let list = items.map { "• " + $0.title + ($0.count > 1 ? " (\($0.count))" : "") }.joined(separator: "\n")
                guard AppModel.shared.gateway.alert(mode == .certify ? L("Review the document before certifying") : L("Review the document before signing"),
                                                    L("This document has content that could change what it shows after you sign:") + "\n\n" + list,
                                                    buttons: [mode == .certify ? L("Certify Anyway") : L("Sign Anyway"), L("Cancel")], style: .warning) == 0 else { return }
            }
        }
        signatures.validate()
        if let field { presentSignDialog(mode, placement: .field(field), fields: [field]); return }
        let empty = signatures.unsignedFields.map(\.fieldName)
        if empty.count >= 1 {
            presentSignDialog(mode, placement: .field(empty[0]), fields: empty)
            return
        }
        let choice = AppModel.shared.gateway.alert(mode == .certify ? L("Certify with a visible or an invisible signature?") : L("Where should the signature go?"),
                                                   L("Drag a box on the page for a visible signature, or sign without a box on any page."),
                                                   buttons: [L("Drag a New Box"), L("Invisible Signature"), L("Cancel")])
        switch choice {
        case 0:
            viewer.showTip(L("Drag a box where the signature goes. Esc cancels."))
            viewer.pdfView.requestArea { [weak self] hit in
                guard let self, let (page, rect) = hit, let doc = self.viewer.pdfView.document else { return }
                let i = doc.index(for: page)
                if !self.confirmBoxSize(rect, page: page) { return }
                self.presentSignDialog(mode, placement: .newBox(page: i, rect: rect), fields: [])
            }
        case 1: presentSignDialog(mode, placement: .invisible, fields: [])
        default: return
        }
    }

    /// A very small box gets a warning first (under 50 pt on both sides and under 3 % of the page each way).
    func confirmBoxSize(_ r: CGRect, page: PDFPage) -> Bool {
        guard AppModel.shared.settings.settings.signatures.warnSmallBox else { return true }
        let pb = page.bounds(for: .cropBox)
        let small = (r.width < 50 && r.height < 50) && (r.width < pb.width * 0.03 || r.height < pb.height * 0.03)
        guard small else { return true }
        return AppModel.shared.gateway.alert(L("The signature box is very small"), L("The signature may be hard to read. Sign anyway, or drag a bigger box?"),
                                             buttons: [L("Sign"), L("Start Over")], style: .warning, suppressionID: "small-signature-box") == 0
    }

    func presentSignDialog(_ mode: SignModel.Mode, placement: SignatureRequest.Placement, fields: [String]) {
        let s = AppModel.shared.settings.settings.signatures
        let m = SignModel(mode: mode, entries: AppModel.shared.digitalIDs.signingEntries(), placement: placement, fields: fields, s: s)
        signatures.pending = m
        if AppModel.shared.isSelfTest { return }
        DialogPresenter.present(on: window) { close in
            SignDialog(model: m, onCancel: { [weak self] in self?.signatures.pending = nil; close() },
                       onSign: { [weak self] in close(); self?.finishSigning(m) },
                       onAddID: { [weak self] in _ = self?.addIDFile(nil); m.entries = AppModel.shared.digitalIDs.signingEntries(); m.idKey = m.entries.first?.key ?? "" },
                       onCreateID: { [weak self] in _ = self?.createDigitalID(nil); m.entries = AppModel.shared.digitalIDs.signingEntries(); m.idKey = m.entries.first?.key ?? "" })
        }
    }

    /// Signs with the dialog's choices: unlocks the ID, asks a timestamp server if one is chosen, writes the signed
    /// file (a copy by default) and shows it. `done` reports the saved file, for the self-test.
    func finishSigning(_ m: SignModel, done: ((URL?) -> Void)? = nil) {
        signatures.pending = nil
        guard let d = pdfDoc, let entry = m.entry else { done?(nil); return }
        let s = AppModel.shared.settings.settings.signatures
        if s.requireReason, m.reason.trimmingCharacters(in: .whitespaces).isEmpty {
            AppModel.shared.gateway.alert(L("A reason is needed"), L("Settings › Signatures asks for a reason with every signature."))
            done?(nil); return
        }
        let id: DigitalID
        do {
            guard let unlocked = try AppModel.shared.digitalIDs.unlock(entry) else { done?(nil); return }
            id = unlocked
        } catch {
            AppModel.shared.gateway.alert(L("The digital ID can’t sign"), error.localizedDescription, style: .warning); done?(nil); return
        }
        AppModel.shared.settings.update { st in
            st.signatures.lastReason = m.reason; st.signatures.lastLocation = m.location; st.signatures.contact = m.contact
            st.signatures.layout = m.layout; st.signatures.showName = m.showName; st.signatures.showDate = m.showDate
            st.signatures.showReason = m.showReason; st.signatures.showLocation = m.showLocation; st.signatures.showDN = m.showDN
            st.signatures.format = m.format; st.signatures.timestampURL = m.timestampURL; st.signatures.defaultID = entry.key
            if !m.reason.isEmpty, !st.signatures.reasons.contains(m.reason) { st.signatures.reasons.insert(m.reason, at: 0) }
        }
        var r = SignatureRequest(placement: m.placement)
        r.format = m.format
        r.reason = m.reason; r.location = m.location; r.contact = m.contact
        r.appName = AppInfo.name
        r.certify = m.mode == .certify ? m.certify : nil
        r.lock = m.lock
        let name = id.certificate.name
        var lines: [String] = []
        let all = SignatureLook.lines(name: name, date: r.time, reason: m.showReason ? m.reason : "", location: m.showLocation ? m.location : "",
                                      dn: m.showDN ? id.certificate.subject.display : nil, dateFormat: s.dateFormat)
        for l in all {
            if l.hasPrefix(String(format: L("Date: %@"), "").trimmingCharacters(in: .whitespaces)), !m.showDate { continue }
            if l == all.first, !m.showName { continue }
            lines.append(l)
        }
        r.look = SignatureLook(layout: m.layout, picture: handSignaturePicture(s.appearanceSignature), lines: lines, showName: name)
        let tsURL = m.timestampURL.isEmpty ? nil : URL(string: m.timestampURL)
        if let u = tsURL, !allowTimestampServer(u) { r.timestamp = nil } else if let u = tsURL { r.timestamp = Self.timestampProvider(u, server: s.timestampServers.first { $0.url == m.timestampURL }) }
        guard let file = try? d.pdfFile() else { done?(nil); return }
        // Long-term validation info (T-A6.34) for IDs a certificate authority issued, when allowed.
        let chain = [id.certificate] + id.chain
        let ltv = s.embedRevocation && !id.certificate.isSelfSigned && allowServers(Self.revocationHosts(chain))
        var ltvResult: Revocation.Collected?

        let work: () -> Result<Data, Error> = {
            Result {
                let data = try PDFSigner.sign(file, with: id, r)
                guard ltv else { return data }
                let (out, got) = Self.addLTV(data, chains: [chain])
                ltvResult = got
                return out
            }
        }
        let finish: (Result<Data, Error>) -> Void = { [weak self] res in
            guard let self else { return }
            switch res {
            case .success(let data):
                done?(self.saveSigned(data))
                if let g = ltvResult, !g.isComplete { self.viewer.showTip(L("Long-term validation info is incomplete: ") + g.problems.joined(separator: " ")) }
            case .failure(SigningError.timestampFailed(let why)):
                // The server didn't answer: sign without the timestamp, or stop (T-A6.32).
                if AppModel.shared.gateway.alert(L("A timestamp couldn’t be added"), why + "\n\n" + L("Sign without a timestamp? The signing time will then come from this Mac’s clock."),
                                                 buttons: [L("Sign Without Timestamp"), L("Cancel")], style: .warning) == 0 {
                    r.timestamp = nil
                    do { done?(self.saveSigned(try PDFSigner.sign(file, with: id, r))) }
                    catch { AppModel.shared.gateway.alert(L("The document couldn’t be signed"), error.localizedDescription, style: .warning); done?(nil) }
                } else { done?(nil) }
            case .failure(let e):
                AppModel.shared.gateway.alert(L("The document couldn’t be signed"), e.localizedDescription, style: .warning); done?(nil)
            }
        }
        if AppModel.shared.isSelfTest || r.timestamp == nil { finish(work()) }
        else {
            signatures.checking = true
            DispatchQueue.global(qos: .userInitiated).async { let res = work(); DispatchQueue.main.async { self.signatures.checking = false; finish(res) } }
        }
    }

    /// The servers the certificates name for revocation checks.
    static func revocationHosts(_ chain: [Certificate]) -> [String] {
        Array(Set(chain.filter { !$0.isSelfSigned }.flatMap { $0.ocspURLs + $0.crlURLs }.compactMap { URL(string: $0)?.host })).sorted()
    }
    /// Asks once before contacting certificate authorities' revocation servers not allowed before.
    func allowServers(_ hosts: [String]) -> Bool {
        let allowed = AppModel.shared.settings.settings.signatures.allowedTimestampHosts
        let new = hosts.filter { !allowed.contains($0) }
        if new.isEmpty { return !hosts.isEmpty }
        let b = AppModel.shared.gateway.alert(L("Check the certificates with their authorities?"),
                                              String(format: L("To keep the signature checkable for years, the app asks %@ whether the certificates are still valid and keeps the answers in the document. Only the certificates’ serial numbers are sent, never the document."), new.joined(separator: ", ")),
                                              buttons: [L("Allow"), L("Block")])
        if b == 0 { AppModel.shared.settings.update { $0.signatures.allowedTimestampHosts.append(contentsOf: new) } }
        return b == 0
    }

    /// Fetches revocation answers (blocking: called off the main thread, or in the self-test whose gateway answers at once).
    static func fetchRevocation(_ chain: [Certificate]) -> Revocation.Collected {
        func call(_ u: URL, _ body: Data, _ type: String) throws -> Data {
            var result: Result<Data, Error>?
            let sem = DispatchSemaphore(value: 0)
            AppModel.shared.gateway.post(u, body: body, contentType: type) { r in result = r; sem.signal() }
            if result == nil, sem.wait(timeout: .now() + 35) == .timedOut { throw SigningError.timestampFailed(L("The server didn’t answer in time.")) }
            return try result!.get()
        }
        return Revocation.collect(chain: chain, post: { u, b in try call(u, b, "application/ocsp-request") }, get: { u in try call(u, Data(), "") })
    }

    /// Adds the answers for these chains to the document's DSS in an incremental update.
    static func addLTV(_ data: Data, chains: [[Certificate]]) -> (Data, Revocation.Collected) {
        var all = Revocation.Collected()
        for ch in chains {
            let c = fetchRevocation(ch)
            for x in c.certificates where !all.certificates.contains(x) { all.certificates.append(x) }
            all.ocsps += c.ocsps; all.crls += c.crls; all.problems += c.problems; all.revoked += c.revoked
        }
        guard !all.ocsps.isEmpty || !all.crls.isEmpty, let f = try? PDFFile(data: data),
              let out = try? Revocation.addDSS(f, all, signatures: SignatureValidator.signatureValues(f)) else { return (data, all) }
        return (out, all)
    }

    /// Sign › Add Long-Term Validation Info (T-A6.34): revocation answers for every signature's certificates.
    @objc func addLTVInfo(_ s: Any?) { addLTVInfo(done: nil) }
    func addLTVInfo(done: ((URL?) -> Void)?) {
        guard let d = pdfDoc, let f = try? d.pdfFile() else { done?(nil); return }
        signatures.validate()
        let chains = signatures.signed.compactMap { i -> [Certificate]? in
            guard let signer = i.signer, !signer.isSelfSigned else { return nil }
            return [signer] + i.certificates.filter { $0 != signer }
        }
        guard !chains.isEmpty else {
            AppModel.shared.gateway.alert(L("No signature needs long-term validation info"), L("Only signatures with certificates from a certificate authority can be checked with their authority. Self-signed certificates have no one to ask."))
            done?(nil); return
        }
        guard allowServers(Self.revocationHosts(chains.flatMap { $0 })) else { done?(nil); return }
        let bytes = Data(f.bytes)
        let finish: ((Data, Revocation.Collected)) -> Void = { [weak self] res in
            guard let self else { return }
            let (out, got) = res
            if out == bytes {
                AppModel.shared.gateway.alert(L("No long-term validation info could be added"), got.problems.joined(separator: "\n"), style: .warning); done?(nil); return
            }
            done?(self.saveSigned(out))
            if !got.isComplete { AppModel.shared.gateway.alert(L("Some certificates couldn’t be checked"), got.problems.joined(separator: "\n"), style: .warning) }
            else if !got.revoked.isEmpty { AppModel.shared.gateway.alert(L("A certificate has been revoked"), got.revoked.joined(separator: ", "), style: .warning) }
        }
        if AppModel.shared.isSelfTest { finish(Self.addLTV(bytes, chains: chains)) }
        else { DispatchQueue.global(qos: .userInitiated).async { let r = Self.addLTV(bytes, chains: chains); DispatchQueue.main.async { finish(r) } } }
    }

    /// Asks before contacting a timestamp server the first time (T-A6.63).
    func allowTimestampServer(_ u: URL) -> Bool {
        let host = u.host ?? u.absoluteString
        if AppModel.shared.settings.settings.signatures.allowedTimestampHosts.contains(host) { return true }
        let b = AppModel.shared.gateway.alert(String(format: L("Contact the timestamp server %@?"), host),
                                              L("The server stamps the signature with its own trusted time. Only a fingerprint of the signature is sent, never the document. Block signs without a timestamp, using this Mac’s clock."),
                                              buttons: [L("Allow"), L("Block")])
        if b == 0 { AppModel.shared.settings.update { $0.signatures.allowedTimestampHosts.append(host) } }
        return b == 0
    }

    /// Asks the server for a timestamp over `data` and waits for the answer (called off the main thread).
    static func timestampProvider(_ u: URL, server: TimestampServer?) -> (Data) throws -> Data {
        { data in
            var nonce = [UInt8](repeating: 0, count: 8); _ = SecRandomCopyBytes(kSecRandomDefault, 8, &nonce); nonce[0] &= 0x7f
            let req = CMS.timestampRequest(for: data, nonce: Data(nonce))
            var result: Result<Data, Error>?
            let sem = DispatchSemaphore(value: 0)
            AppModel.shared.gateway.post(u, body: req, contentType: "application/timestamp-query", user: server?.user, password: nil) { r in
                result = r; sem.signal()
            }
            if result == nil, sem.wait(timeout: .now() + 35) == .timedOut { throw SigningError.timestampFailed(L("The server didn’t answer in time.")) }
            switch result! {
            case .success(let d): return try CMS.timestampToken(fromResponse: d)
            case .failure(let e): throw SigningError.timestampFailed(e.localizedDescription)
            }
        }
    }

    /// Writes the signed bytes: a new file by default (T-A6.58), then shows it in this window.
    func saveSigned(_ data: Data) -> URL? {
        guard let d = pdfDoc else { return nil }
        let s = AppModel.shared.settings.settings.signatures
        var target = d.fileURL
        if s.saveSignedAsCopy || target == nil {
            let base: String = d.fileURL?.deletingPathExtension().lastPathComponent ?? d.displayName ?? "Document"
            guard let u = AppModel.shared.gateway.saveLocation(suggestedName: base + L("-signed") + ".pdf", types: [.pdf]) else { return nil }
            target = u
        }
        guard let url = target else { return nil }
        do { try data.write(to: url, options: .atomic) }
        catch { AppModel.shared.gateway.alert(L("The signed file couldn’t be saved"), error.localizedDescription, style: .warning); return nil }
        d.adoptSigned(data, at: url)
        signatures.validate()
        refreshNotices()
        sidebar.show(.signatures)
        return url
    }

    /// The saved hand signature used as the picture in certificate signatures, if any.
    func handSignaturePicture(_ name: String) -> Data? {
        guard !name.isEmpty else { return nil }
        return AppModel.shared.handSignatures.picture(named: name)
    }

    // MARK: document timestamp, validation, clearing

    /// Sign › Add Document Timestamp (T-A6.33).
    @objc func timestampDocument(_ s: Any?) { timestampDocument(done: nil) }
    func timestampDocument(done: ((URL?) -> Void)?) {
        guard let d = pdfDoc, d.editingAllowed(), let f = try? d.pdfFile() else { done?(nil); return }
        let st = AppModel.shared.settings.settings.signatures
        let url = st.timestampURL.isEmpty ? st.timestampServers.first?.url : st.timestampURL
        guard let us = url, let u = URL(string: us) else {
            AppModel.shared.gateway.alert(L("No timestamp server is set"), L("Choose one in Settings › Signatures.")); done?(nil); return
        }
        guard allowTimestampServer(u) else { done?(nil); return }
        let provider = Self.timestampProvider(u, server: st.timestampServers.first { $0.url == us })
        let work = { Result { try PDFSigner.timestampDocument(f, token: provider) } }
        let finish: (Result<Data, Error>) -> Void = { [weak self] r in
            switch r {
            case .success(let data): done?(self?.saveSigned(data))
            case .failure(let e): AppModel.shared.gateway.alert(L("The document couldn’t be timestamped"), e.localizedDescription, style: .warning); done?(nil)
            }
        }
        if AppModel.shared.isSelfTest { finish(work()) }
        else { DispatchQueue.global(qos: .userInitiated).async { let r = work(); DispatchQueue.main.async { finish(r) } } }
    }

    /// Sign › Validate All Signatures (T-A6.36).
    @objc func validateAllSignatures(_ s: Any?) {
        // Asks first, as checking many signatures can take a while (T-A6.36).
        guard AppModel.shared.gateway.alert(L("Validate all signatures?"), L("Every signature is checked again, with the changes made since each was applied. This can take a while in long documents."),
                                            buttons: [L("Validate"), L("Cancel")], suppressionID: "validate-all") == 0 else { return }
        signatures.validate()
        refreshNotices()
        sidebar.show(.signatures)
        if signatures.signed.isEmpty { viewer.showTip(L("This document has no signatures.")) }
    }

    /// Clears a signature so the field can be signed again (T-A6.41).
    func clearSignature(_ field: String) {
        guard let d = pdfDoc else { return }
        guard AppModel.shared.gateway.alert(String(format: L("Clear the signature in “%@”?"), field),
                                            L("The signature is removed for good and the field can be signed again. This can’t be undone after the document is saved."),
                                            buttons: [L("Clear"), L("Cancel")], style: .warning) == 0 else { return }
        _ = d.changeDocument(L("Clear Signature")) { f in try PDFSigner.clear(f, field: field) }
        signatures.validate(); refreshNotices()
    }

    /// Sign › Clear All Signatures (T-A6.41): one question for all of them.
    @objc func clearAllSignatures(_ s: Any?) {
        guard let d = pdfDoc else { return }
        signatures.validate()
        let names = signatures.signed.map(\.fieldName)
        guard !names.isEmpty else { AppModel.shared.gateway.alert(L("No signatures to clear"), L("This document has no signatures.")); return }
        guard AppModel.shared.gateway.alert(String(format: L("Clear all %d signatures?"), names.count),
                                            L("The signatures are removed and their fields can be signed again. This can’t be undone after the document is saved."),
                                            buttons: [L("Clear All"), L("Cancel")], style: .warning) == 0 else { return }
        _ = d.changeDocument(L("Clear All Signatures")) { f in
            var cur = f
            for n in names { cur = try PDFFile(data: PDFSigner.clear(cur, field: n)) }
            return Data(cur.bytes)
        }
        signatures.validate(); refreshNotices()
    }

    /// Opens the document as it was when this signature was applied, read-only (T-A6.66).
    func viewSignedVersion(_ info: SignatureInfo) {
        guard let d = pdfDoc, let f = try? d.pdfFile(), let data = PDFSigner.signedVersion(f, info) else { return }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathComponent(
            String(format: L("%@ (signed version)"), d.displayName.replacingOccurrences(of: ".pdf", with: "")) + ".pdf")
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: url)
        if AppModel.shared.isSelfTest { AppModel.shared.gateway.afterSaving([url], open: true); return }
        NSDocumentController.shared.openDocument(withContentsOf: url, display: true) { doc, _, _ in
            (doc as? PDFFileDocument)?.pdfaView = true
            (doc?.windowControllers.first as? DocumentWindowController)?.refreshNotices()
        }
    }

    @objc func showSignaturesPane(_ s: Any?) { sidebar.show(.signatures) }

    func signatureDetails(_ info: SignatureInfo) {
        SignatureDetailsWindow.show(info, controller: self)
    }
}
