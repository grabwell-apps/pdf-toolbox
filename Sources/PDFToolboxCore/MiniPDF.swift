import Foundation

/// Writes a small PDF from object bodies written by hand, with a correct cross-reference table. Used for test files
/// that need structures PDFKit can't write (outlines, named destinations, embedded files, article threads).
public struct MiniPDF {
    public private(set) var objects: [String] = []
    public init() {}

    /// Adds an object and returns its number. Bodies may refer to later objects as "n 0 R".
    @discardableResult
    public mutating func add(_ body: String) -> Int { objects.append(body); return objects.count }
    /// Reserves a number now and fills the body in later (for objects that point at each other).
    public mutating func reserve() -> Int { add("null") }
    public mutating func set(_ n: Int, _ body: String) { objects[n - 1] = body }

    /// A stream object body with the right /Length.
    public static func stream(_ content: String, extra: String = "") -> String {
        "<< /Length \(content.utf8.count) \(extra)>>\nstream\n\(content)\nendstream"
    }
    /// A PDF text string, with ( ) and \ escaped.
    public static func text(_ s: String) -> String {
        "(" + s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "(", with: "\\(").replacingOccurrences(of: ")", with: "\\)") + ")"
    }

    public func data(root: Int, info: Int? = nil) -> Data {
        var out = "%PDF-1.7\n"
        var offsets: [Int] = []
        for (n, o) in objects.enumerated() {
            offsets.append(out.utf8.count)
            out += "\(n + 1) 0 obj\n\(o)\nendobj\n"
        }
        let xref = out.utf8.count
        out += "xref\n0 \(objects.count + 1)\n0000000000 65535 f \n"
        for o in offsets { out += String(format: "%010d 00000 n \n", o) }
        out += "trailer\n<< /Size \(objects.count + 1) /Root \(root) 0 R" + (info.map { " /Info \($0) 0 R" } ?? "") + " >>\nstartxref\n\(xref)\n%%EOF\n"
        return Data(out.utf8)
    }
}
