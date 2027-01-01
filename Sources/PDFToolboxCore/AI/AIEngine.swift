import Foundation
#if canImport(FoundationModels)
import FoundationModels
#endif

/// Whether the Mac's own language model can be used (on the Mac only, nothing is uploaded).
public enum AIAvailability: Equatable, Sendable {
    case available
    /// macOS older than 26: the AI tools are hidden.
    case unsupportedSystem
    case deviceNotEligible
    case appleIntelligenceOff
    case modelNotReady
    /// Turned off in the app's settings.
    case turnedOff

    public var isAvailable: Bool { self == .available }
    /// The Mac can run the AI tools once the user fixes something in System Settings (or waits for the model):
    /// the tools are then shown, disabled with the reason, instead of hidden (M14 checklist item 3).
    public var isFixable: Bool { self == .appleIntelligenceOff || self == .modelNotReady }
    /// What the user is told, with what to do about it.
    public var message: String {
        switch self {
        case .available: L("Ready. Everything runs on this Mac; nothing is sent anywhere.")
        case .unsupportedSystem: L("The AI tools need macOS 26 or later.")
        case .deviceNotEligible: L("This Mac can’t run Apple’s on-device model (it needs Apple silicon).")
        case .appleIntelligenceOff: L("Turn on Apple Intelligence in System Settings to use the AI tools.")
        case .modelNotReady: L("The on-device model is still downloading or getting ready. Try again in a few minutes.")
        case .turnedOff: L("The AI tools are turned off in Settings › AI.")
        }
    }
}

/// Why a request didn't give an answer.
public enum AIError: Error, Equatable, CustomStringConvertible {
    case unavailable(AIAvailability)
    case noText
    case tooLong
    case refused(String)
    case unsupportedLanguage
    case busy
    case cancelled
    case failed(String)

    public var description: String {
        switch self {
        case .unavailable(let a): a.message
        case .noText: L("This document has no text to work with. Make it searchable (OCR) first, or let the AI tools read the pages.")
        case .tooLong: L("That is more text than the on-device model can take at once. Select a shorter part or fewer pages.")
        case .refused(let why): why.isEmpty ? L("The model declined to answer this.") : why
        case .unsupportedLanguage: L("The on-device model doesn’t support this language yet.")
        case .busy: L("The model is answering another request. Try again in a moment.")
        case .cancelled: L("Stopped.")
        case .failed(let s): s
        }
    }
}

/// A language model the AI tools talk to. The app uses the Mac's own model; tests use `ScriptedAIEngine`.
public protocol AIEngine: Sendable {
    var availability: AIAvailability { get }
    /// Tokens one request may hold in all (instructions, text and answer).
    var contextTokens: Int { get }
    /// One request; `partial` gets the answer so far while it is written (may be called on any thread).
    func respond(instructions: String, prompt: String, partial: (@Sendable (String) -> Void)?) async throws -> String
}

public extension AIEngine {
    func respond(instructions: String, prompt: String) async throws -> String {
        try await respond(instructions: instructions, prompt: prompt, partial: nil)
    }
    /// A rough token count: about three characters per token for alphabetic text, one per character for CJK.
    static func estimateTokens(_ s: String) -> Int { AITokens.estimate(s) }
}

public enum AITokens {
    public static func estimate(_ s: String) -> Int {
        var ideographs = 0, other = 0
        for u in s.unicodeScalars {
            if (0x3040...0x9FFF).contains(u.value) || (0xAC00...0xD7AF).contains(u.value) { ideographs += 1 } else { other += 1 }
        }
        return ideographs + Int((Double(other) / 3.0).rounded(.up))
    }
}

public enum AIEngines {
    /// The Mac's own model, or nil on macOS older than 26 (the AI tools are then hidden).
    public static func onDevice() -> AIEngine? {
        #if canImport(FoundationModels)
        if #available(macOS 26.0, *) { return OnDeviceModel() }
        #endif
        return nil
    }
    public static var systemAvailability: AIAvailability { onDevice()?.availability ?? .unsupportedSystem }
}

#if canImport(FoundationModels)
/// Apple's on-device model (FoundationModels' SystemLanguageModel). Never the Private Cloud Compute model: this keeps
/// everything on the Mac.
@available(macOS 26.0, *)
public struct OnDeviceModel: AIEngine {
    public init() {}
    public var availability: AIAvailability {
        switch SystemLanguageModel.default.availability {
        case .available: return .available
        case .unavailable(.deviceNotEligible): return .deviceNotEligible
        case .unavailable(.appleIntelligenceNotEnabled): return .appleIntelligenceOff
        case .unavailable(.modelNotReady): return .modelNotReady
        case .unavailable: return .modelNotReady
        }
    }
    public var contextTokens: Int { SystemLanguageModel.default.contextSize }

    public func respond(instructions: String, prompt: String, partial: (@Sendable (String) -> Void)?) async throws -> String {
        let a = availability
        guard a == .available else { throw AIError.unavailable(a) }
        let session = LanguageModelSession(model: .default, instructions: instructions)
        do {
            if let partial {
                var last = ""
                for try await snap in session.streamResponse(to: prompt) {
                    if Task.isCancelled { throw AIError.cancelled }
                    last = snap.content
                    partial(last)
                }
                return last
            }
            return try await session.respond(to: prompt).content
        } catch let e as LanguageModelSession.GenerationError {
            switch e {
            case .exceededContextWindowSize: throw AIError.tooLong
            case .guardrailViolation: throw AIError.refused(L("The on-device model’s safety rules stopped this request."))
            case .refusal: throw AIError.refused("")
            case .unsupportedLanguageOrLocale: throw AIError.unsupportedLanguage
            case .rateLimited, .concurrentRequests: throw AIError.busy
            case .assetsUnavailable: throw AIError.unavailable(.modelNotReady)
            default: throw AIError.failed(e.localizedDescription)
            }
        } catch is CancellationError {
            throw AIError.cancelled
        }
    }
}
#endif

/// A stand-in model that answers from a script: for unit tests and the self-test (no model needed, nothing runs).
public final class ScriptedAIEngine: AIEngine, @unchecked Sendable {
    public var availability: AIAvailability
    public var contextTokens: Int
    /// Answers given in order; when they run out, `answer` is asked.
    public var answers: [String] = []
    public var answer: (String, String) -> String = { _, prompt in "Answer to: " + String(prompt.suffix(60)) }
    public var error: AIError?
    /// Every request: (instructions, prompt).
    public private(set) var requests: [(instructions: String, prompt: String)] = []
    private let lock = NSLock()

    public init(availability: AIAvailability = .available, contextTokens: Int = 4096) {
        self.availability = availability; self.contextTokens = contextTokens
    }
    public func respond(instructions: String, prompt: String, partial: (@Sendable (String) -> Void)?) async throws -> String {
        let (fail, next) = lock.withLock { () -> (AIError?, String?) in
            requests.append((instructions, prompt))
            return (error, answers.isEmpty ? nil : answers.removeFirst())
        }
        guard availability == .available else { throw AIError.unavailable(availability) }
        if let fail { throw fail }
        if AITokens.estimate(instructions) + AITokens.estimate(prompt) > contextTokens { throw AIError.tooLong }
        let a = next ?? answer(instructions, prompt)
        partial?(String(a.prefix(a.count / 2)))
        partial?(a)
        return a
    }
}
