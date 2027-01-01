import Foundation

/// A PDF file read into memory (ISO 32000-2 §7.5): its cross-reference index, trailer and objects. Objects are read
/// when first asked for. A file whose index is broken is re-indexed by scanning for objects (`wasRepaired`).
/// An encrypted file can only be read after `authenticate(password:)` succeeds with a correct password.
public final class PDFFile {
    enum Entry { case offset(Int, gen: Int), compressed(stream: Int, index: Int), free }

    public let bytes: [UInt8]
    /// Bytes before "%PDF-" (some files carry junk first); every offset in the file is relative to the header.
    public let headerOffset: Int
    /// Where the newest cross-reference section starts (relative to the header) and whether it is a stream; nil
    /// for a file that had to be re-indexed.
    public private(set) var startXRef: Int?
    public private(set) var newestSectionIsStream = false
    /// How many cross-reference sections the file has (more than one: it was saved with incremental updates).
    public private(set) var sectionCount = 0
    /// Every object number in use, for numbering new objects in an incremental update.
    public var highestObjectNumber: Int { max(entries.keys.max() ?? 0, (trailer.int("Size") ?? 1) - 1) }
    /// The generation number an object has in the index.
    public func generation(of num: Int) -> Int { if case .offset(_, let g)? = entries[num] { return g }; return 0 }
    public private(set) var version: String = "1.4"
    public private(set) var trailer = PDFDict()
    var entries: [Int: Entry] = [:]
    private var cache: [Int: PDFObject] = [:]
    private var objStreamCache: [Int: [Int: PDFObject]] = [:]
    public private(set) var wasRepaired = false
    public private(set) var security: PDFSecurity?
    /// True when the file is encrypted and no correct password was given yet.
    public var needsPassword: Bool { security.map { !$0.isAuthenticated } ?? false }

    public convenience init(data: Data) throws { try self.init(bytes: [UInt8](data)) }

    public init(bytes: [UInt8]) throws {
        self.bytes = bytes
        guard let h = PDFLexer.find(bytes, Array("%PDF-".utf8), from: 0, to: min(bytes.count, 1024)) else { throw PDFError.notPDF }
        headerOffset = h
        var lx = PDFLexer(bytes, at: h + 5)
        let v = lx.word()
        if v.count >= 3, v.first?.isNumber == true { version = String(v.prefix(3)) }
        do {
            try readIndex()
            guard trailer["Root"] != nil else { throw PDFError.noTrailer }
            // A cheap sanity check: the catalogue must be a dictionary.
            guard catalogRef.map({ (try? rawObject($0))?.dictValue != nil }) ?? false else { throw PDFError.damaged("catalogue") }
        } catch {
            try rebuildIndex()
        }
        if let e = trailer["Encrypt"] {
            let enc = (e.refValue.flatMap { try? rawObject($0) } ?? e).dictValue ?? PDFDict()
            security = try PDFSecurity(encrypt: enc, id: trailerID.first ?? Data(), encryptRef: e.refValue)
            // An empty user password opens most protected files that only restrict printing or editing.
            _ = authenticate(password: "")
        }
        if let cv = catalog.name("Version"), cv > version { version = cv }
    }

    /// Tries a password (user or owner). Only a correct password unlocks the file; there is no other way in.
    @discardableResult
    public func authenticate(password: String) -> Bool {
        guard let sec = security else { return true }
        let ok = sec.authenticate(password)
        cache = [:]; objStreamCache = [:]; _pages = nil
        return ok
    }

    /// Unlocks this file with the unlocked state of `other`, when both carry the same protection (a rewrite of
    /// `other` that kept its protection). Fails otherwise.
    @discardableResult
    public func unlock(like other: PDFFile) -> Bool {
        guard let s = security, let o = other.security, s.adopt(o) else { return security == nil }
        cache = [:]; objStreamCache = [:]; _pages = nil
        return true
    }

    // MARK: index

    public var trailerID: [Data] { trailer["ID"]?.arrayValue?.compactMap(\.stringData) ?? [] }
    public var catalogRef: PDFRef? { trailer["Root"]?.refValue }

    func readIndex() throws {
        guard let sx = PDFLexer.findLast(bytes, Array("startxref".utf8), before: bytes.count) else { throw PDFError.noTrailer }
        var lx = PDFLexer(bytes, at: sx + 9)
        guard let first = Int(lx.word()) else { throw PDFError.noTrailer }
        var offset: Int? = first
        startXRef = first
        if first >= 0, headerOffset + first < bytes.count {
            var probe = PDFLexer(bytes, at: headerOffset + first); probe.skipWhite()
            newestSectionIsStream = probe.word(peek: true) != "xref"
        }
        var seen = Set<Int>()
        var newest: PDFDict? = nil
        while let off = offset, !seen.contains(off) {
            seen.insert(off)
            let section = try readSection(at: headerOffset + off)
            sectionCount += 1
            if newest == nil { newest = section }
            if let xs = section.int("XRefStm") { _ = try? readSection(at: headerOffset + xs) }   // hybrid files
            offset = section.int("Prev")
        }
        guard var t = newest else { throw PDFError.noTrailer }
        if t["Root"] == nil, let r = findRootInSections() { t["Root"] = .ref(r) }
        trailer = t
    }

    private func findRootInSections() -> PDFRef? { nil }

    /// Reads one cross-reference section (table or stream). Newer sections are read first, so entries already
    /// present are kept.
    func readSection(at pos: Int) throws -> PDFDict {
        guard pos >= 0, pos < bytes.count else { throw PDFError.syntax("offset outside the file", at: pos) }
        var lx = PDFLexer(bytes, at: pos)
        lx.skipWhite()
        if lx.word(peek: true) == "xref" {
            _ = lx.word()
            while true {
                let save = lx.i
                let w = lx.word()
                if w == "trailer" { break }
                guard let start = Int(w), let count = Int(lx.word()) else { lx.i = save; throw PDFError.syntax("bad xref table", at: save) }
                for k in 0..<count {
                    guard let o = Int(lx.word()), let g = Int(lx.word()) else { throw PDFError.syntax("bad xref entry", at: lx.i) }
                    let type = lx.word()
                    let num = start + k
                    if entries[num] == nil { entries[num] = type == "n" ? .offset(o, gen: g) : .free }
                }
            }
            guard case .dict(let d) = try lx.parseObject() else { throw PDFError.noTrailer }
            return d
        }
        // A cross-reference stream.
        let (_, obj) = try lx.parseIndirect()
        guard case .stream(let d, let raw) = obj, d.name("Type") == "XRef" else { throw PDFError.syntax("no xref at offset", at: pos) }
        let data = [UInt8](try PDFFilters.decode(raw, dict: d).data)
        let w = d["W"]?.arrayValue?.compactMap(\.intValue) ?? []
        guard w.count == 3 else { throw PDFError.syntax("bad /W", at: pos) }
        var index = d["Index"]?.arrayValue?.compactMap(\.intValue) ?? []
        if index.isEmpty { index = [0, d.int("Size") ?? 0] }
        let rowLen = w.reduce(0, +)
        var p = 0
        func field(_ n: Int, default def: Int) -> Int {
            if n == 0 { return def }
            var v = 0
            for _ in 0..<n { v = v << 8 | Int(data[p]); p += 1 }
            return v
        }
        var k = 0
        while k + 1 < index.count {
            let start = index[k], count = index[k + 1]
            for j in 0..<count {
                guard p + rowLen <= data.count else { break }
                let t = field(w[0], default: 1), f2 = field(w[1], default: 0), f3 = field(w[2], default: 0)
                let num = start + j
                if entries[num] == nil {
                    switch t {
                    case 1: entries[num] = .offset(f2, gen: f3)
                    case 2: entries[num] = .compressed(stream: f2, index: f3)
                    default: entries[num] = .free
                    }
                }
            }
            k += 2
        }
        return d
    }

    /// Re-indexes a damaged file by finding every "n g obj" (the last copy of an object wins) and the newest
    /// trailer, or the catalogue itself when no trailer survives.
    func rebuildIndex() throws {
        entries = [:]; cache = [:]; objStreamCache = [:]
        startXRef = nil; sectionCount = 0
        wasRepaired = true
        var found: [Int: (Int, Int)] = [:]
        let objKW = Array(" obj".utf8)
        var j = headerOffset
        while let hit = PDFLexer.find(bytes, objKW, from: j) {
            j = hit + 4
            // Walk back over "n g" before " obj".
            var s = hit - 1
            while s >= 0, (48...57).contains(bytes[s]) { s -= 1 }
            guard s < hit - 1, s >= 0, bytes[s] == 32 || PDFLexer.isWhite(bytes[s]) else { continue }
            let genStart = s + 1
            var t = s - 1
            while t >= 0, PDFLexer.isWhite(bytes[t]) { t -= 1 }
            var u = t
            while u >= 0, (48...57).contains(bytes[u]) { u -= 1 }
            guard u < t, let num = Int(String(decoding: bytes[(u + 1)...t], as: UTF8.self)),
                  let gen = Int(String(decoding: bytes[genStart..<hit], as: UTF8.self)) else { continue }
            if j < bytes.count, PDFLexer.isRegular(bytes[j]) { continue }   // "objx" isn't the keyword
            found[num] = (u + 1 - headerOffset, gen)
        }
        for (n, (o, g)) in found { entries[n] = .offset(o, gen: g) }
        // Objects inside object streams.
        for (n, _) in found {
            if case .stream(let d, _)? = try? rawObject(PDFRef(n, found[n]!.1)), d.name("Type") == "ObjStm" {
                for (inner, idx) in (try? objStreamIndex(n)) ?? [] where entries[inner] == nil || found[inner] == nil {
                    entries[inner] = .compressed(stream: n, index: idx)
                }
            }
        }
        var t = PDFDict()
        var k = bytes.count
        while let tr = PDFLexer.findLast(bytes, Array("trailer".utf8), before: k) {
            var lx = PDFLexer(bytes, at: tr + 7)
            if case .dict(let d)? = try? lx.parseObject(), d["Root"] != nil { t = d; break }
            k = tr
        }
        if t["Root"] == nil {
            for (n, (_, g)) in found.sorted(by: { $0.key > $1.key }) {
                if let d = (try? rawObject(PDFRef(n, g)))?.dictValue {
                    if d.name("Type") == "XRef", d["Root"] != nil { t = d; break }
                }
            }
        }
        if t["Root"] == nil, let cat = entries.keys.sorted().first(where: { (try? rawObject(PDFRef($0)))?.dictValue?.name("Type") == "Catalog" }) {
            t["Root"] = .ref(PDFRef(cat))
        }
        guard t["Root"] != nil else { throw PDFError.damaged("no catalogue found") }
        if t["Info"] == nil, let info = trailer["Info"] { t["Info"] = info }
        t["Prev"] = nil; t["XRefStm"] = nil
        trailer = t
    }

    // MARK: objects

    public var objectNumbers: [Int] { entries.compactMap { if case .free = $0.value { return nil }; return $0.key }.sorted() }
    public var maxObjectNumber: Int { entries.keys.max() ?? 0 }

    /// An object as stored, before decryption.
    func rawObject(_ r: PDFRef) throws -> PDFObject {
        guard let e = entries[r.num] else { return .null }
        switch e {
        case .free: return .null
        case .offset(let off, _):
            let pos = headerOffset + off
            guard pos >= 0, pos < bytes.count else { throw PDFError.missingObject(r) }
            var lx = PDFLexer(bytes, at: pos)
            lx.lengthResolver = { [weak self] lr in (try? self?.rawObject(lr))??.intValue }
            let (got, obj) = try lx.parseIndirect()
            guard got.num == r.num else { throw PDFError.missingObject(r) }
            return obj
        case .compressed(let s, let idx):
            if let o = objStreamCache[s]?[r.num] { return o }
            try loadObjectStream(s)
            _ = idx
            return objStreamCache[s]?[r.num] ?? .null
        }
    }

    func objStreamIndex(_ s: Int) throws -> [(Int, Int)] {
        guard case .stream(let d, _) = try rawObject(PDFRef(s)) else { return [] }
        let n = d.int("N") ?? 0
        let data = try streamData(ref: PDFRef(s))
        var lx = PDFLexer([UInt8](data))
        return (0..<n).compactMap { k in
            guard let num = Int(lx.word()), Int(lx.word()) != nil else { return nil }
            return (num, k)
        }
    }

    func loadObjectStream(_ s: Int) throws {
        guard case .stream(let d, _) = try rawObject(PDFRef(s)) else { objStreamCache[s] = [:]; return }
        let n = d.int("N") ?? 0, first = d.int("First") ?? 0
        let data = [UInt8](try streamData(ref: PDFRef(s)))
        var lx = PDFLexer(data)
        var pairs: [(Int, Int)] = []
        for _ in 0..<n { if let num = Int(lx.word()), let off = Int(lx.word()) { pairs.append((num, off)) } }
        var map: [Int: PDFObject] = [:]
        for (num, off) in pairs {
            var ol = PDFLexer(data, at: first + off)
            map[num] = (try? ol.parseObject()) ?? .null
        }
        objStreamCache[s] = map
    }

    /// An object, decrypted when the file is encrypted. Missing objects are null (as the standard says).
    public func object(_ r: PDFRef) -> PDFObject {
        if let c = cache[r.num] { return c }
        var o = (try? rawObject(r)) ?? .null
        if let sec = security, sec.isAuthenticated, r != sec.encryptRef, !isInObjectStream(r) {
            o = sec.decrypt(o, ref: r)
        }
        cache[r.num] = o
        return o
    }
    func isInObjectStream(_ r: PDFRef) -> Bool { if case .compressed? = entries[r.num] { return true }; return false }

    /// Follows references until a direct object.
    public func resolve(_ o: PDFObject?) -> PDFObject {
        var cur = o ?? .null
        var hops = 0
        while case .ref(let r) = cur, hops < 32 { cur = object(r); hops += 1 }
        return cur
    }
    public func dict(_ o: PDFObject?) -> PDFDict? { resolve(o).dictValue }
    public func array(_ o: PDFObject?) -> [PDFObject]? { resolve(o).arrayValue }

    /// The decoded bytes of a stream (by reference), with decryption and every non-image filter applied.
    public func streamData(ref: PDFRef) throws -> Data {
        let o = isInObjectStream(ref) ? ((try? rawObject(ref)) ?? .null) : object(ref)
        return try streamData(o)
    }
    public func streamData(_ o: PDFObject) throws -> Data {
        guard case .stream(let d, let raw) = resolve(o) else { return Data() }
        var dd = d
        if case .ref(let r)? = d["Length"] { dd["Length"] = object(r) }
        return try PDFFilters.decode(raw, dict: resolveFilterParams(dd)).data
    }
    /// Filter names and parameters may themselves be references.
    func resolveFilterParams(_ d: PDFDict) -> PDFDict {
        var out = d
        out["Filter"] = resolveDeep(d["Filter"], depth: 2)
        out["DecodeParms"] = resolveDeep(d["DecodeParms"], depth: 2)
        return out
    }
    func resolveDeep(_ o: PDFObject?, depth: Int) -> PDFObject? {
        guard let o else { return nil }
        let r = resolve(o)
        guard depth > 0 else { return r }
        switch r {
        case .array(let a): return .array(a.map { resolveDeep($0, depth: depth - 1) ?? .null })
        case .dict(let d): var n = PDFDict(); for (k, v) in d.pairs { n[k] = resolveDeep(v, depth: depth - 1) }; return .dict(n)
        default: return r
        }
    }

    // MARK: document structure

    public var catalog: PDFDict { dict(trailer["Root"]) ?? PDFDict() }
    public var info: PDFDict? { dict(trailer["Info"]) }

    /// Attributes a page inherits from its parents in the page tree.
    public static let inheritable = ["Resources", "MediaBox", "CropBox", "Rotate"]

    private var _pages: [(PDFRef?, PDFDict)]?
    /// Every page in order: its reference (nil for a page written inline, which is unusual) and its dictionary
    /// with inherited attributes filled in.
    public var pages: [(ref: PDFRef?, dict: PDFDict)] {
        if let p = _pages { return p.map { (ref: $0.0, dict: $0.1) } }
        var out: [(PDFRef?, PDFDict)] = []
        var visited = Set<Int>()
        func walk(_ node: PDFObject, inherited: PDFDict, depth: Int) {
            guard depth < 64 else { return }
            let ref = node.refValue
            if let r = ref { if visited.contains(r.num) { return }; visited.insert(r.num) }
            guard var d = dict(node) else { return }
            var inh = inherited
            for k in Self.inheritable { if let v = d[k] { inh[k] = v } }
            let type = d.name("Type")
            if let kids = array(d["Kids"]), type != "Page" {
                for k in kids { walk(k, inherited: inh, depth: depth + 1) }
            } else if type == "Page" || d["Contents"] != nil || d["MediaBox"] != nil || inh["MediaBox"] != nil {
                for k in Self.inheritable where d[k] == nil { d[k] = inh[k] }
                out.append((ref, d))
            }
        }
        walk(catalog["Pages"] ?? .null, inherited: PDFDict(), depth: 0)
        _pages = out
        return out.map { (ref: $0.0, dict: $0.1) }
    }
    public var pageCount: Int { pages.count }
    public lazy var pageIndexByRef: [PDFRef: Int] = {
        var m: [PDFRef: Int] = [:]
        for (i, p) in pages.enumerated() { if let r = p.ref, m[r] == nil { m[r] = i } }
        return m
    }()

    /// A box of a page as [x0 y0 x1 y1], normalised so x0 < x1 and y0 < y1.
    public func box(_ name: String, page i: Int) -> [Double]? {
        guard i >= 0, i < pages.count, let a = array(pages[i].dict[name]) else { return nil }
        let n = a.compactMap { resolve($0).numberValue }
        guard n.count == 4 else { return nil }
        return [min(n[0], n[2]), min(n[1], n[3]), max(n[0], n[2]), max(n[1], n[3])]
    }
    public func mediaBox(_ i: Int) -> [Double] { box("MediaBox", page: i) ?? [0, 0, 612, 792] }
    public func cropBox(_ i: Int) -> [Double] {
        let m = mediaBox(i)
        guard let c = box("CropBox", page: i) else { return m }
        let r = [max(m[0], c[0]), max(m[1], c[1]), min(m[2], c[2]), min(m[3], c[3])]
        return r[2] > r[0] && r[3] > r[1] ? r : m
    }
    public func rotation(_ i: Int) -> Int {
        let r = resolve(pages[i].dict["Rotate"]).intValue ?? 0
        return ((r % 360) + 360) % 360 / 90 * 90
    }

    /// The decoded page content: all content streams joined with a line break between them.
    public func pageContent(_ i: Int) throws -> Data {
        let c = pages[i].dict["Contents"]
        var out = Data()
        switch resolve(c) {
        case .array(let a):
            for (n, part) in a.enumerated() { if n > 0 { out.append(10) }; out.append(try streamData(part)) }
        case .stream: out = try streamData(c ?? .null)
        default: break
        }
        return out
    }
}
