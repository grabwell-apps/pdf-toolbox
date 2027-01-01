import Foundation

/// Redaction preferences (T-A7.13–T-A7.15, T-A7.39, T-A7.51, T-A7.52, T-A7.59).
public struct RedactionSettings: Codable, Equatable, Sendable {
    /// How applied areas look: fill, overlay text, its colour, size and alignment.
    public var look = RedactionLook()
    /// The outline of a mark before it is applied (RRGGBB).
    public var outline = "E61919"
    /// Stay in the mark tool after one mark (T-A7.3).
    public var stayInTool = true
    /// Apply at once instead of leaving marks to review (T-A7.50).
    public var instant = false
    /// Remove hidden information in the same step as applying (T-A7.51).
    public var sanitizeAfterApply = true
    /// Comments, fields and links that overlap a mark go with it (T-A7.19).
    public var removeOverlapping = true
    /// Propose a new name with this ending when saving a redacted document (T-A7.52).
    public var renameOnSave = true
    public var suffix = "_Redacted"
    /// Ask before saving or closing with marks not applied yet (T-A7.5).
    public var warnUnapplied = true
    /// Say when a box or highlight looks like redaction but hides nothing (T-A7.24).
    public var warnLookalike = true
    /// The last search (terms, options, patterns), remembered (T-A7.6).
    public var search = RedactSearch.Query()
    public var locale = RedactSearch.Locale.automatic
    /// Code sets the user made (the two built-in sets are always there) (T-A7.47).
    public var codeSets: [RedactionCodeSet] = []
    /// Kinds ticked in Remove Hidden Information.
    public var sanitizeKinds = DocumentSanitizer.Kind.usual

    public init() {}

    public init(from decoder: Decoder) throws {
        self.init()
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func get<T: Decodable>(_ k: CodingKeys, _ into: inout T) { if let v = try? c.decode(T.self, forKey: k) { into = v } }
        get(.look, &look); get(.outline, &outline); get(.stayInTool, &stayInTool); get(.instant, &instant)
        get(.sanitizeAfterApply, &sanitizeAfterApply); get(.removeOverlapping, &removeOverlapping); get(.renameOnSave, &renameOnSave)
        get(.suffix, &suffix); get(.warnUnapplied, &warnUnapplied); get(.warnLookalike, &warnLookalike); get(.search, &search)
        get(.locale, &locale); get(.codeSets, &codeSets); get(.sanitizeKinds, &sanitizeKinds);
    }

    public var allCodeSets: [RedactionCodeSet] { RedactionCodeSet.builtIn + codeSets }

    /// The name proposed for the redacted copy: "report.pdf" → "report_Redacted.pdf" (only once).
    public func redactedName(_ name: String) -> String {
        let base = (name as NSString).deletingPathExtension, ext = (name as NSString).pathExtension
        guard renameOnSave, !suffix.isEmpty, !base.hasSuffix(suffix) else { return name }
        return base + suffix + (ext.isEmpty ? ".pdf" : "." + ext)
    }
}
