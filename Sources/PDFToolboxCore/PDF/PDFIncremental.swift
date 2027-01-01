import Foundation

/// Appends an update to an existing file (ISO 32000-2 §7.5.6): the original bytes stay exactly as they were and the
/// changed or new objects follow, with their own cross-reference section pointing back to the previous one. This
/// keeps digital signatures over the earlier bytes valid. The new section uses the same form (table or stream) as
/// the file's newest one. In an encrypted file the new objects are encrypted with the file's key, so the file must
/// be unlocked first.
public final class PDFIncrementalUpdate {
    public let file: PDFFile
    private var changed: [Int: (gen: Int, object: PDFObject)] = [:]
    private var nextNumber: Int
    /// Trailer entries to change (Root, Info…); `nil` values remove an entry.
    public var trailerChanges = PDFDict()

    public init(file: PDFFile) throws {
        if file.needsPassword { throw PDFError.badPassword }
        self.file = file
        nextNumber = file.highestObjectNumber + 1
    }

    /// False for a file that had to be repaired: its old index can't be pointed back to, so it must be rewritten.
    public var canAppend: Bool { file.startXRef != nil && !file.wasRepaired }

    public var isEmpty: Bool { changed.isEmpty && trailerChanges.pairs.isEmpty }

    /// Replaces an object that is already in the file (keeps its generation).
    public func replace(_ ref: PDFRef, with object: PDFObject) {
        changed[ref.num] = (file.generation(of: ref.num), object)
    }

    /// Adds a new object and returns the reference it gets.
    @discardableResult public func add(_ object: PDFObject) -> PDFRef {
        let n = nextNumber; nextNumber += 1
        changed[n] = (0, object)
        return PDFRef(n)
    }

    /// The complete new file: the original bytes followed by the update.
    public func data() -> Data {
        var out = Data(file.bytes)
        if out.last != 10 && out.last != 13 { out.append(10) }
        let base = file.headerOffset
        let sec = file.security
        var offsets: [Int: (Int, Int)] = [:]
        for num in changed.keys.sorted() {
            let (gen, obj) = changed[num]!
            let ref = PDFRef(num, gen)
            offsets[num] = (out.count - base, gen)
            out.append(contentsOf: Array("\(num) \(gen) obj\n".utf8))
            PDFSerializer.write(sec?.isAuthenticated == true ? sec!.encryptObject(obj, ref: ref) : obj, into: &out)
            out.append(contentsOf: Array("\nendobj\n".utf8))
        }

        var trailer = PDFDict()
        for k in ["Root", "Info", "ID", "Encrypt"] { if let v = file.trailer[k] { trailer[k] = v } }
        for (k, v) in trailerChanges.pairs { trailer[k] = v }
        if trailer["ID"] == nil {
            var id = [UInt8](repeating: 0, count: 16)
            _ = SecRandomCopyBytes(kSecRandomDefault, 16, &id)
            trailer["ID"] = .array([.string(Data(id), hex: true), .string(Data(id), hex: true)])
        } else if case .array(let ids)? = trailer["ID"], let first = ids.first {
            // The first identifier never changes; the second marks this version.
            var id = [UInt8](repeating: 0, count: 16)
            _ = SecRandomCopyBytes(kSecRandomDefault, 16, &id)
            trailer["ID"] = .array([first, .string(Data(id), hex: true)])
        }
        if let prev = file.startXRef { trailer["Prev"] = .int(prev) }

        let start = out.count - base
        if file.newestSectionIsStream && file.startXRef != nil {
            // Cross-reference stream: one more object, written unencrypted (§7.6.2).
            let xrefNum = nextNumber
            let size = xrefNum + 1
            var entries = offsets
            entries[xrefNum] = (start, 0)
            var index: [PDFObject] = []
            var rows = Data()
            var run: [Int] = []
            func flush() {
                guard let f = run.first else { return }
                index += [.int(f), .int(run.count)]
                for n in run {
                    let (off, gen) = entries[n]!
                    rows.append(1)
                    for s in stride(from: 24, through: 0, by: -8) { rows.append(UInt8(truncatingIfNeeded: off >> s)) }
                    rows.append(UInt8(truncatingIfNeeded: gen))
                }
                run = []
            }
            for n in entries.keys.sorted() {
                if let l = run.last, l + 1 != n { flush() }
                run.append(n)
            }
            flush()
            var d = trailer
            d["Type"] = .name("XRef")
            d["Size"] = .int(size)
            d["W"] = .array([.int(1), .int(4), .int(1)])
            d["Index"] = .array(index)
            d["Filter"] = .name("FlateDecode")
            out.append(contentsOf: Array("\(xrefNum) 0 obj\n".utf8))
            PDFSerializer.write(.stream(d, PDFFilters.deflate(rows)), into: &out)
            out.append(contentsOf: Array("\nendobj\n".utf8))
        } else {
            out.append(contentsOf: Array("xref\n".utf8))
            var run: [Int] = []
            func flush() {
                guard let f = run.first else { return }
                out.append(contentsOf: Array("\(f) \(run.count)\n".utf8))
                for n in run {
                    let (off, gen) = offsets[n]!
                    out.append(contentsOf: Array(String(format: "%010d %05d n\r\n", off, gen).utf8))
                }
                run = []
            }
            for n in offsets.keys.sorted() {
                if let l = run.last, l + 1 != n { flush() }
                run.append(n)
            }
            flush()
            trailer["Size"] = .int(max(nextNumber, file.trailer.int("Size") ?? 0))
            out.append(contentsOf: Array("trailer\n".utf8))
            PDFSerializer.write(.dict(trailer), into: &out)
            out.append(10)
        }
        out.append(contentsOf: Array("startxref\n\(start)\n%%EOF\n".utf8))
        return out
    }
}
