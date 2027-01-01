import Foundation

/// A prompt the user saved to run on any document (T-A2.92 custom prompts: Name / Prompt / Description).
public struct AICustomPrompt: Codable, Equatable, Sendable, Identifiable {
    public var id = UUID()
    public var name: String
    public var prompt: String
    public var description: String
    public init(name: String, prompt: String, description: String = "") { self.name = name; self.prompt = prompt; self.description = description }
}

/// Settings › AI (T-A15.62). Everything runs on this Mac: there is no provider, model or key to choose.
public struct AISettings: Codable, Equatable, Sendable {
    /// The AI tools appear in menus and the context menu; off hides them (not greyed).
    public var enabled = true
    /// The language answers are written in; empty = the language of the question.
    public var answerLanguage = ""
    /// Pages without text are read from their picture (on-device OCR, not saved into the file) before the AI tools
    /// use them (T-A4.51).
    public var readScannedPages = true
    /// Requests that change the document ask first (always on for deleting pages).
    public var confirmChanges = true
    /// Typed requests may change the document (rotate, delete, insert pages…). Off: the assistant only answers and
    /// opens tools.
    public var allowChanges = true
    /// The first-use notice about what the assistant does and that nothing leaves the Mac was seen.
    public var privacyNoticeSeen = false
    /// The last language pair used for Translate (remembered, W2). Empty source = detect.
    public var translateFrom = ""
    public var translateTo = ""
    public var customPrompts: [AICustomPrompt] = []
    public init() {}

    private enum K: String, CodingKey { case enabled, answerLanguage, readScannedPages, confirmChanges, allowChanges, privacyNoticeSeen, translateFrom, translateTo, customPrompts }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: K.self)
        func v<T: Decodable>(_ k: K, _ d: T) -> T { ((try? c.decodeIfPresent(T.self, forKey: k)) ?? nil) ?? d }
        enabled = v(.enabled, enabled); answerLanguage = v(.answerLanguage, answerLanguage)
        readScannedPages = v(.readScannedPages, readScannedPages); confirmChanges = v(.confirmChanges, confirmChanges)
        allowChanges = v(.allowChanges, allowChanges); privacyNoticeSeen = v(.privacyNoticeSeen, privacyNoticeSeen)
        translateFrom = v(.translateFrom, translateFrom); translateTo = v(.translateTo, translateTo)
        customPrompts = v(.customPrompts, customPrompts)
    }
}
