import Foundation
import CoreGraphics

/// What a visible certificate signature shows (T-A6.24): an optional picture (a drawn, typed or image signature)
/// and lines of text, in one of the usual layouts.
public struct SignatureLook: Sendable {
    public enum Layout: String, CaseIterable, Codable, Sendable {
        case standard, textOnly, pictureOnly, pictureAbove
        public var title: String {
            switch self {
            case .standard: return L("Picture and text side by side")
            case .textOnly: return L("Text only")
            case .pictureOnly: return L("Picture only")
            case .pictureAbove: return L("Picture above the text")
            }
        }
    }
    public var layout: Layout = .standard
    /// PNG, JPEG or a one-page PDF.
    public var picture: Data?
    public var lines: [String] = []
    /// Large name beside the text when there is no picture.
    public var showName: String?
    public init(layout: Layout = .standard, picture: Data? = nil, lines: [String] = [], showName: String? = nil) {
        self.layout = layout; self.picture = picture; self.lines = lines; self.showName = showName
    }

    /// The usual text lines: "Digitally signed by …", the date, the reason and the location.
    public static func lines(name: String, date: Date, reason: String, location: String, dn: String? = nil, dateFormat: String = "yyyy.MM.dd HH:mm:ss ZZZZZ") -> [String] {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = dateFormat
        var out = [String(format: L("Digitally signed by %@"), name)]
        if let dn, !dn.isEmpty { out.append("DN: " + dn) }
        out.append(String(format: L("Date: %@"), f.string(from: date)))
        if !reason.isEmpty { out.append(String(format: L("Reason: %@"), reason)) }
        if !location.isEmpty { out.append(String(format: L("Location: %@"), location)) }
        return out
    }
}

/// Everything about one certificate signature to be made.
public struct SignatureRequest {
    public enum Placement: Equatable {
        /// Sign an empty signature field that is already in the document.
        case field(String)
        /// A new visible signature box on a page (page coordinates).
        case newBox(page: Int, rect: CGRect)
        /// A new invisible signature (no box on any page).
        case invisible
    }
    /// Certification (T-A6.35): what may change after this signature without breaking it.
    public enum Certification: Int, CaseIterable, Codable, Sendable {
        case noChanges = 1, formFilling = 2, formFillingAndComments = 3
        public var title: String {
            switch self {
            case .noChanges: return L("No changes allowed")
            case .formFilling: return L("Form filling, signing and page templates")
            case .formFillingAndComments: return L("Form filling, signing, page templates and commenting")
            }
        }
    }
    public var placement: Placement
    public var fieldName: String?
    public var format: CMS.Format = .pkcs7
    public var reason = "", location = "", contact = ""
    public var time = Date()
    public var look: SignatureLook?
    public var certify: Certification?
    /// Lock the document after signing (T-A6.26): no field can be changed afterwards.
    public var lock = false
    /// Room kept for the signature (bytes); grows with timestamps and revocation data.
    public var reserve = 0
    /// Asks a timestamp server to stamp the signature value; returns the token.
    public var timestamp: ((Data) throws -> Data)?
    /// Adobe-style revocation archive (OCSP responses and CRLs) to keep inside a PKCS#7 signature.
    public var revocation: Data?
    public var appName = ""
    public init(placement: Placement) { self.placement = placement }
}

/// Makes certificate signatures (T-A6.22): an incremental update adds the signature field and its dictionary, with
/// room for the signature; the byte ranges around that room are hashed and signed, and the signature is written in.
/// Earlier bytes stay untouched, so earlier signatures stay valid.
public enum PDFSigner {
    static let marker = ["1111111111", "2222222222", "3333333333"]

    public static func sign(_ file: PDFFile, with id: DigitalID, _ r: SignatureRequest) throws -> Data {
        guard id.certificate.isValid(at: r.time) else { throw SigningError.certificateExpired }
        if let sec = file.security, !sec.isOwner, !sec.canFillForms {
            throw SigningError.notAllowed(L("The document’s security doesn’t allow signing. The permissions password is needed."))
        }
        let state = SignatureValidator.documentState(file)
        if let p = state.certification, p == 1 {
            throw SigningError.notAllowed(L("The document is certified with no changes allowed, so it can’t be signed again."))
        }
        if r.certify != nil && state.signatureCount > 0 {
            throw SigningError.notAllowed(L("Only the first signature can certify a document; this one already has signatures."))
        }
        if FormReader.read(file).hasXFA && FormReader.read(file).fields.isEmpty {
            throw SigningError.notAllowed(L("Dynamic XFA forms can’t be signed here."))
        }
        let u = try PDFIncrementalUpdate(file: file)
        var catalog = file.catalog
        var acro = file.dict(catalog["AcroForm"]) ?? PDFDict()
        let acroRef = catalog["AcroForm"]?.refValue
        var fields = file.array(acro["Fields"]) ?? []

        // The signature dictionary, with room for the signature.
        let reserve = r.reserve > 0 ? r.reserve : (8192 + id.chain.count * 2048 + (r.timestamp != nil ? 8192 : 0) + (r.revocation?.count ?? 0) * 2)
        var sig = PDFDict()
        sig["Type"] = .name("Sig")
        sig["Filter"] = .name("Adobe.PPKLite")
        sig["SubFilter"] = .name(r.format.rawValue)
        sig["ByteRange"] = .array([.int(0), .int(1111111111), .int(2222222222), .int(3333333333)])
        sig["Contents"] = .string(Data(count: reserve), hex: true)
        sig["Name"] = .text(id.certificate.name)
        sig["M"] = .text(PDFComposer.pdfDate(r.time))
        if !r.reason.isEmpty { sig["Reason"] = .text(r.reason) }
        if !r.location.isEmpty { sig["Location"] = .text(r.location) }
        if !r.contact.isEmpty { sig["ContactInfo"] = .text(r.contact) }
        if !r.appName.isEmpty { sig["Prop_Build"] = .dict(PDFDict([("App", .dict(PDFDict([("Name", .name(r.appName.replacingOccurrences(of: " ", with: "")))])))])) }
        var refs: [PDFObject] = []
        if let c = r.certify {
            refs.append(.dict(PDFDict([("Type", .name("SigRef")), ("TransformMethod", .name("DocMDP")),
                                       ("TransformParams", .dict(PDFDict([("Type", .name("TransformParams")), ("P", .int(c.rawValue)), ("V", .name("1.2"))])))])))
        }
        if r.lock {
            refs.append(.dict(PDFDict([("Type", .name("SigRef")), ("TransformMethod", .name("FieldMDP")),
                                       ("TransformParams", .dict(PDFDict([("Type", .name("TransformParams")), ("Action", .name("All")), ("V", .name("1.2"))])))])))
        }
        if !refs.isEmpty { sig["Reference"] = .array(refs) }
        let sigRef = u.add(.dict(sig))
        if r.certify != nil {
            var perms = file.dict(catalog["Perms"]) ?? PDFDict()
            perms["DocMDP"] = .ref(sigRef)
            catalog["Perms"] = .dict(perms)
        }

        func appearance(_ size: CGSize) throws -> PDFRef {
            try SignatureAppearanceWriter.make(r.look, size: size, into: u)
        }
        let form = FormReader.read(file)
        switch r.placement {
        case .field(let name):
            guard let fl = form.field(named: name), fl.kind == .signature, let fref = fl.ref else {
                throw SigningError.notAllowed(String(format: L("There is no signature field named “%@”."), name))
            }
            guard fl.value == .none else { throw SigningError.notAllowed(String(format: L("“%@” is already signed."), name)) }
            var fd = file.object(fref).dictValue ?? PDFDict()
            fd["V"] = .ref(sigRef)
            if r.lock { fd["Lock"] = .dict(PDFDict([("Type", .name("SigFieldLock")), ("Action", .name("All"))])) }
            // The field's widget (merged with the field, or its first kid) gets the appearance.
            if let wd = fl.widgets.first {
                let size = CGSize(width: wd.rect.width, height: wd.rect.height)
                if let wref = wd.ref, wref != fref {
                    var w = file.object(wref).dictValue ?? PDFDict()
                    if size.width > 0, size.height > 0 { w["AP"] = .dict(PDFDict([("N", .ref(try appearance(size)))])) }
                    u.replace(wref, with: .dict(w))
                } else if size.width > 0, size.height > 0 {
                    fd["AP"] = .dict(PDFDict([("N", .ref(try appearance(size)))]))
                }
            }
            // A description for screen readers (T-A6.72), unless the form gave one.
            if fd["TU"] == nil { fd["TU"] = .text(String(format: L("Digital signature by %@"), id.certificate.name)) }
            u.replace(fref, with: .dict(fd))
        case .newBox, .invisible:
            var page = 0, rect = CGRect.zero
            if case .newBox(let p, let rc) = r.placement { page = p; rect = rc.standardized }
            guard page < file.pageCount, let pref = file.pages[page].ref else { throw SigningError.notAllowed(L("That page doesn’t exist.")) }
            let existing = Set(form.fields.map(\.name))
            var name = r.fieldName ?? "Signature1"
            var k = 1
            while existing.contains(name) { k += 1; name = "Signature\(k)" }
            var w = PDFDict()
            w["Type"] = .name("Annot"); w["Subtype"] = .name("Widget"); w["FT"] = .name("Sig")
            w["T"] = .text(name); w["V"] = .ref(sigRef)
            w["TU"] = .text(String(format: L("Digital signature by %@"), id.certificate.name))
            w["Rect"] = .array([rect.minX, rect.minY, rect.maxX, rect.maxY].map { .real(Double($0)) })
            w["F"] = .int(132)                                   // print + locked
            w["P"] = .ref(pref)
            if r.lock { w["Lock"] = .dict(PDFDict([("Type", .name("SigFieldLock")), ("Action", .name("All"))])) }
            if rect.width > 0, rect.height > 0 { w["AP"] = .dict(PDFDict([("N", .ref(try appearance(rect.size)))])) }
            let wref = u.add(.dict(w))
            fields.append(.ref(wref))
            var pd = file.pages[page].dict
            let annots = (file.array(pd["Annots"]) ?? []) + [.ref(wref)]
            if let ar = pd["Annots"]?.refValue { u.replace(ar, with: .array(annots)) } else { pd["Annots"] = .array(annots); u.replace(pref, with: .dict(pd)) }
        }
        acro["Fields"] = .array(fields)
        acro["SigFlags"] = .int(3)                              // signatures exist; append only
        if let ar = acroRef { u.replace(ar, with: .dict(acro)) } else { catalog["AcroForm"] = .ref(u.add(.dict(acro))) }
        if let cr = file.catalogRef, catalog != file.catalog { u.replace(cr, with: .dict(catalog)) }

        var out = u.data()
        return try fill(&out, from: file.bytes.count, reserve: reserve) { signed in
            try CMS.sign(content: signed, with: id, format: r.format, time: r.time, timestamp: r.timestamp, revocation: r.revocation)
        }
    }

    /// Finds the room left for the signature in the update, writes the byte ranges, signs them and writes the
    /// signature in hex.
    static func fill(_ out: inout Data, from start: Int, reserve: Int, sign: (Data) throws -> Data) throws -> Data {
        let bytes = [UInt8](out)
        func find(_ s: String, from: Int) -> Int? {
            let n = Array(s.utf8)
            guard bytes.count >= n.count else { return nil }
            var i = from
            while i + n.count <= bytes.count {
                if bytes[i] == n[0] && Array(bytes[i..<(i + n.count)]) == n { return i }
                i += 1
            }
            return nil
        }
        guard let m1 = find(marker[0], from: start), let m3 = find(marker[2], from: m1),
              let open = bytes[start..<m1].lastIndex(of: UInt8(ascii: "[")), let close = bytes[m3...].firstIndex(of: UInt8(ascii: "]")) else {
            throw SigningError.unsupported("byte range")
        }
        let zeros = "<" + String(repeating: "0", count: reserve * 2) + ">"
        guard let c0 = find(zeros, from: start) else { throw SigningError.unsupported("contents") }
        let c1 = c0 + zeros.utf8.count
        let ranges = [0, c0, c1, bytes.count - c1]
        var text = ranges.map(String.init).joined(separator: " ")
        let width = close - open - 1
        guard text.count <= width else { throw SigningError.unsupported("byte range") }
        text += String(repeating: " ", count: width - text.count)
        out.replaceSubrange((open + 1)..<close, with: Data(text.utf8))
        var signed = out.subdata(in: 0..<c0)
        signed.append(out.subdata(in: c1..<out.count))
        let cms = try sign(signed)
        guard cms.count <= reserve else { throw SigningError.noRoom }
        let hex = cms.map { String(format: "%02X", $0) }.joined() + String(repeating: "0", count: (reserve - cms.count) * 2)
        out.replaceSubrange((c0 + 1)..<(c1 - 1), with: Data(hex.utf8))
        return out
    }
}

/// The appearance stream of a visible signature.
enum SignatureAppearanceWriter {
    static func make(_ look: SignatureLook?, size: CGSize, into u: PDFIncrementalUpdate) throws -> PDFRef {
        let look = look ?? SignatureLook()
        var ops = ""
        var xobjects: [(String, PDFObject)] = []
        var fontNeeded = false
        func n(_ v: CGFloat) -> String { PDFSerializer.number(Double(v)) }
        var textBox = CGRect(origin: .zero, size: size).insetBy(dx: 2, dy: 2)
        var pictureBox: CGRect?
        switch look.layout {
        case .textOnly: break
        case .pictureOnly: pictureBox = textBox; textBox = .zero
        case .standard:
            if look.picture != nil || look.showName != nil {
                pictureBox = CGRect(x: textBox.minX, y: textBox.minY, width: textBox.width * 0.45, height: textBox.height)
                textBox = CGRect(x: textBox.minX + textBox.width * 0.48, y: textBox.minY, width: textBox.width * 0.52, height: textBox.height)
            }
        case .pictureAbove:
            if look.picture != nil || look.showName != nil {
                pictureBox = CGRect(x: textBox.minX, y: textBox.minY + textBox.height * 0.45, width: textBox.width, height: textBox.height * 0.55)
                textBox = CGRect(x: textBox.minX, y: textBox.minY, width: textBox.width, height: textBox.height * 0.43)
            }
        }
        if let pb = pictureBox {
            if let pic = look.picture {
                let pdf: Data
                if pic.starts(with: Array("%PDF".utf8)) { pdf = pic } else { pdf = try StampLibrary.asPDF(pic) }
                if let psize = StampLibrary.pageSize(pdf), psize.width > 0, psize.height > 0 {
                    let ref = try FormImport.add(AppearanceBuilder.Result(pdf: pdf, bbox: CGRect(origin: .zero, size: psize), matrix: .identity), to: u)
                    let s = min(pb.width / psize.width, pb.height / psize.height)
                    let w = psize.width * s, h = psize.height * s
                    ops += "q \(n(s)) 0 0 \(n(s)) \(n(pb.midX - w / 2)) \(n(pb.midY - h / 2)) cm /Pic Do Q\n"
                    xobjects.append(("Pic", .ref(ref)))
                }
            } else if let name = look.showName, let enc = FieldAppearance.winAnsi(name) {
                fontNeeded = true
                let w1 = FieldAppearance.width(name, size: 1)
                let fs = max(4, min(pb.height * 0.6, w1 > 0 ? pb.width / w1 : 12))
                ops += "BT /Helv \(n(fs)) Tf 0 g \(n(pb.minX)) \(n(pb.midY - fs * 0.35)) Td \(FieldAppearance.literal(enc)) Tj ET\n"
            }
        }
        let lines = look.lines.filter { !$0.isEmpty }
        if textBox.width > 4, textBox.height > 4, !lines.isEmpty {
            fontNeeded = true
            let widest = lines.map { FieldAppearance.width($0, size: 1) }.max() ?? 1
            let fs = max(3, min(textBox.height / (CGFloat(lines.count) * 1.2), widest > 0 ? textBox.width / widest : 10, 12))
            var y = textBox.maxY - fs
            ops += "BT /Helv \(n(fs)) Tf 0 g\n"
            for (i, line) in lines.enumerated() {
                let enc = FieldAppearance.winAnsi(line) ?? FieldAppearance.winAnsi(line.folding(options: .diacriticInsensitive, locale: nil)) ?? []
                ops += i == 0 ? "\(n(textBox.minX)) \(n(y)) Td " : "0 \(n(-fs * 1.2)) Td "
                ops += FieldAppearance.literal(enc) + " Tj\n"
                y -= fs * 1.2
            }
            ops += "ET\n"
        }
        var res = PDFDict()
        if fontNeeded { res["Font"] = .dict(PDFDict([("Helv", .dict(FieldAppearance.helvetica))])) }
        if !xobjects.isEmpty { res["XObject"] = .dict(PDFDict(xobjects)) }
        let d = PDFDict([("Type", .name("XObject")), ("Subtype", .name("Form")),
                         ("BBox", .array([.int(0), .int(0), .real(Double(size.width)), .real(Double(size.height))])),
                         ("Resources", .dict(res))])
        return u.add(.stream(d, Data(ops.utf8)))
    }
}

extension PDFSigner {
    /// Clears a signed field (T-A6.41) so it can be signed again: an update removes the signature value and its
    /// picture. The signature is gone for good; the field stays.
    public static func clear(_ file: PDFFile, field name: String) throws -> Data {
        guard let fl = FormReader.read(file).field(named: name), fl.kind == .signature, let fref = fl.ref else {
            throw SigningError.notAllowed(String(format: L("There is no signature field named “%@”."), name))
        }
        let u = try PDFIncrementalUpdate(file: file)
        var fd = file.object(fref).dictValue ?? PDFDict()
        fd["V"] = nil
        fd["Lock"] = nil
        let blank = PDFDict([("Type", .name("XObject")), ("Subtype", .name("Form")), ("BBox", .array([.int(0), .int(0), .int(1), .int(1)]))])
        for wd in fl.widgets {
            if let wref = wd.ref, wref != fref {
                var w = file.object(wref).dictValue ?? PDFDict()
                w["AP"] = .dict(PDFDict([("N", .ref(u.add(.stream(blank, Data()))))]))
                u.replace(wref, with: .dict(w))
            } else {
                fd["AP"] = .dict(PDFDict([("N", .ref(u.add(.stream(blank, Data()))))]))
            }
        }
        u.replace(fref, with: .dict(fd))
        // A certification goes with its signature.
        if let perms = file.dict(file.catalog["Perms"]), let cert = perms["DocMDP"]?.refValue, file.object(fref).dictValue?["V"]?.refValue == cert {
            var cat = file.catalog
            var p = perms; p["DocMDP"] = nil
            cat["Perms"] = p.pairs.isEmpty ? nil : .dict(p)
            if let cr = file.catalogRef { u.replace(cr, with: .dict(cat)) }
        }
        return u.data()
    }

    /// The document as it was when a signature was applied (T-A6.66): the bytes up to the end of its revision.
    public static func signedVersion(_ file: PDFFile, _ info: SignatureInfo) -> Data? {
        guard info.revisionEnd > 0, info.revisionEnd <= file.bytes.count else { return nil }
        return Data(file.bytes[0..<info.revisionEnd])
    }
}

extension PDFSigner {
    /// A document timestamp (T-A6.33, RFC 3161 in PAdES): an invisible signature field whose value is a timestamp
    /// token over the document, made by a timestamp server; it proves the document existed unchanged at that time.
    public static func timestampDocument(_ file: PDFFile, reserve: Int = 12288, token: (Data) throws -> Data) throws -> Data {
        if let sec = file.security, !sec.isOwner, !sec.canFillForms {
            throw SigningError.notAllowed(L("The document’s security doesn’t allow signing. The permissions password is needed."))
        }
        if let p = SignatureValidator.documentState(file).certification, p == 1 {
            throw SigningError.notAllowed(L("The document is certified with no changes allowed, so it can’t be signed again."))
        }
        let u = try PDFIncrementalUpdate(file: file)
        var catalog = file.catalog
        var acro = file.dict(catalog["AcroForm"]) ?? PDFDict()
        let acroRef = catalog["AcroForm"]?.refValue
        var fields = file.array(acro["Fields"]) ?? []
        var sig = PDFDict()
        sig["Type"] = .name("DocTimeStamp")
        sig["Filter"] = .name("Adobe.PPKLite")
        sig["SubFilter"] = .name("ETSI.RFC3161")
        sig["ByteRange"] = .array([.int(0), .int(1111111111), .int(2222222222), .int(3333333333)])
        sig["Contents"] = .string(Data(count: reserve), hex: true)
        let sigRef = u.add(.dict(sig))
        guard let pref = file.pages.first?.ref else { throw SigningError.notAllowed(L("That page doesn’t exist.")) }
        let existing = Set(FormReader.read(file).fields.map(\.name))
        var name = "Timestamp1", k = 1
        while existing.contains(name) { k += 1; name = "Timestamp\(k)" }
        let w = PDFDict([("Type", .name("Annot")), ("Subtype", .name("Widget")), ("FT", .name("Sig")), ("T", .text(name)),
                         ("V", .ref(sigRef)), ("Rect", .array([.int(0), .int(0), .int(0), .int(0)])), ("F", .int(132)), ("P", .ref(pref))])
        let wref = u.add(.dict(w))
        fields.append(.ref(wref))
        var pd = file.pages[0].dict
        let annots = (file.array(pd["Annots"]) ?? []) + [.ref(wref)]
        if let ar = pd["Annots"]?.refValue { u.replace(ar, with: .array(annots)) } else { pd["Annots"] = .array(annots); u.replace(pref, with: .dict(pd)) }
        acro["Fields"] = .array(fields)
        acro["SigFlags"] = .int(3)
        if let ar = acroRef { u.replace(ar, with: .dict(acro)) } else { catalog["AcroForm"] = .ref(u.add(.dict(acro))); if let cr = file.catalogRef { u.replace(cr, with: .dict(catalog)) } }
        var out = u.data()
        return try fill(&out, from: file.bytes.count, reserve: reserve, sign: token)
    }
}

extension CMS {
    /// A timestamp token over `data`, signed by `authority`. Only for tests and the self-test's stand-in server:
    /// real timestamps come from a timestamp server.
    public static func makeTestTimestampToken(over data: Data, by authority: DigitalID, time: Date = Date()) throws -> Data {
        try makeTestTimestampToken(sha256: Digest.hash(data, oid: OID.sha256)!, by: authority, time: time)
    }
    /// The same, from a request: what a stand-in timestamp server answers to `request` (granted).
    public static func makeTestTimestampResponse(toRequest request: Data, by authority: DigitalID, time: Date = Date()) throws -> Data {
        guard let req = DERNode.parse(request), let hash = req[1]?[1]?.content else { throw SigningError.timestampFailed("bad request") }
        return makeTestTimestampResponse(try makeTestTimestampToken(sha256: Data(hash), by: authority, time: time))
    }
    public static func makeTestTimestampToken(sha256 imprint: Data, by authority: DigitalID, time: Date = Date()) throws -> Data {
        let tst = DER.sequence([DER.integer(1), DER.oid("1.2.3.4.1"),
                                DER.sequence([Digest.identifier(OID.sha256), DER.octetString(imprint)]),
                                DER.integer(Int.random(in: 1...Int(Int32.max))), DER.generalizedTime(time)])
        let alg = authority.algorithm
        let attrs = DER.set([attribute(OID.contentType, DER.oid(OID.tstInfo)),
                             attribute(OID.messageDigest, DER.octetString(Digest.hash(tst, oid: alg.digestOID)!))])
        let sig = try authority.sign(attrs)
        let si = DER.sequence([DER.integer(1), DER.sequence([authority.certificate.issuer.raw, authority.certificate.serialNode]),
                               Digest.identifier(alg.digestOID), DER.implicitConstructed(0, content: DERNode.parse(attrs)!.content),
                               alg.isRSA ? DER.algorithm(OID.rsaEncryption, nullParams: true) : DER.algorithm(alg.oid), DER.octetString(sig)])
        let sd = DER.sequence([DER.integer(3), DER.set([Digest.identifier(alg.digestOID)]),
                               DER.sequence([DER.oid(OID.tstInfo), DER.explicit(0, DER.octetString(tst))]),
                               DER.implicitConstructed(0, content: authority.certificate.der), DER.set([si])])
        return DER.sequence([DER.oid(OID.signedData), DER.explicit(0, sd)])
    }
    /// A timestamp server's answer carrying `token` (granted).
    public static func makeTestTimestampResponse(_ token: Data) -> Data { DER.sequence([DER.sequence([DER.integer(0)]), token]) }
}
