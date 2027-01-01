import AVFoundation
import PDFKit
import NaturalLanguage
import PDFToolboxCore

/// Read aloud (T-A1.61): the selection, or the document from the current page on, page by page, turning pages as it
/// goes. Voice follows the text's language unless one is chosen in Settings; rate from Settings.
final class ReadAloud: NSObject, AVSpeechSynthesizerDelegate {
    static let shared = ReadAloud()
    private let synth = AVSpeechSynthesizer()
    private var queue: [(page: Int?, text: String)] = []
    private var onPage: ((Int) -> Void)?
    /// The self-test sets this so nothing is spoken: it only records what would be.
    var muted = false
    private(set) var spokenLog: [String] = []
    private(set) var isSpeaking = false

    override init() { super.init(); synth.delegate = self }

    func speak(_ text: String) { start([(nil, text)], onPage: nil) }

    func speak(document: PDFDocument, fromPage first: Int, onPage: @escaping (Int) -> Void) {
        var q: [(Int?, String)] = []
        for i in first..<document.pageCount {
            if let t = document.page(at: i)?.string?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty { q.append((i, t)) }
        }
        if q.isEmpty {
            AppModel.shared.gateway.alert(L("There’s no text to read"),
                                          L("These pages have no text layer. Scanned pages can be read once they have been recognised with OCR (a later version)."))
            return
        }
        start(q, onPage: onPage)
    }

    private func start(_ q: [(page: Int?, text: String)], onPage: ((Int) -> Void)?) {
        stop()
        queue = q; self.onPage = onPage; isSpeaking = true
        next()
    }

    private func next() {
        guard !queue.isEmpty else { isSpeaking = false; return }
        let item = queue.removeFirst()
        if let p = item.page { onPage?(p) }
        spokenLog.append(item.text)
        if muted { next(); return }
        let u = AVSpeechUtterance(string: item.text)
        let s = AppModel.shared.settings.settings
        u.rate = Float(AVSpeechUtteranceMinimumSpeechRate + (AVSpeechUtteranceMaximumSpeechRate - AVSpeechUtteranceMinimumSpeechRate) * Float(s.speechRate))
        if !s.speechVoice.isEmpty, let v = AVSpeechSynthesisVoice(identifier: s.speechVoice) { u.voice = v }
        else if let lang = NLLanguageRecognizer.dominantLanguage(for: item.text)?.rawValue { u.voice = AVSpeechSynthesisVoice(language: lang) }
        synth.speak(u)
    }

    func togglePause() {
        if synth.isPaused { synth.continueSpeaking() } else { synth.pauseSpeaking(at: .word) }
    }

    func stop() {
        queue = []
        if synth.isSpeaking { synth.stopSpeaking(at: .immediate) }
        isSpeaking = false
    }

    func speechSynthesizer(_ s: AVSpeechSynthesizer, didFinish u: AVSpeechUtterance) { if isSpeaking { next() } }

    func clearLog() { spokenLog = [] }
}

// MARK: speaking into a file (T-A1.116)

extension ReadAloud {
    /// Speaks `text` into an AIFF file with the chosen voice and rate; `done` runs on the main thread.
    func save(_ text: String, to url: URL, done: @escaping (Bool) -> Void) {
        let writer = SpeechFileWriter(done: done)
        writer.start(text, to: url, voice: AppModel.shared.settings.settings.speechVoice, rate: AppModel.shared.settings.settings.speechRate)
    }
}

/// Whether a speech file is still being written (the self-test waits on it).
enum ReadAloudWriting { static var active: Bool { !SpeechFileWriter.running.isEmpty } }

final class SpeechFileWriter: NSObject, NSSpeechSynthesizerDelegate {
    fileprivate(set) static var running: Set<SpeechFileWriter> = []
    private let synth = NSSpeechSynthesizer()
    private let done: (Bool) -> Void
    init(done: @escaping (Bool) -> Void) { self.done = done; super.init(); synth.delegate = self }
    func start(_ text: String, to url: URL, voice: String, rate: Double) {
        if !voice.isEmpty { _ = synth.setVoice(NSSpeechSynthesizer.VoiceName(rawValue: voice)) }
        synth.rate = Float(120 + rate * 240)
        Self.running.insert(self)
        if !synth.startSpeaking(text, to: url) { Self.running.remove(self); done(false) }
    }
    func speechSynthesizer(_ sender: NSSpeechSynthesizer, didFinishSpeaking ok: Bool) {
        Self.running.remove(self)
        DispatchQueue.main.async { self.done(ok) }
    }
}
