import Foundation
import PDFKit

/// Repairing damaged files (T-A1.7): our reader re-indexes a file whose cross-reference data is broken by
/// scanning for its objects; writing it again gives a clean file. Protected files are only repaired once unlocked.
public enum Repair {
    /// True when macOS can't read the file but our reader finds pages in it.
    public static func canRepair(_ data: Data) -> Bool {
        guard let f = try? PDFFile(data: data) else { return false }
        return f.pageCount > 0
    }

    /// A clean copy of a damaged file, or nil when it can't be repaired. `password` unlocks a protected file.
    public static func repaired(_ data: Data, password: String? = nil, producer: String) -> Data? {
        guard let f = try? PDFFile(data: data), f.pageCount > 0 else { return nil }
        if f.needsPassword { guard let pw = password, f.authenticate(password: pw) else { return nil } }
        var o = PageJob.Options(); o.primary = f
        guard let out = try? PageJob(producer: producer).write((0..<f.pageCount).map { OutPage(f, $0) }, options: o),
              PDFDocument(data: out) != nil else { return nil }
        return out
    }
}
