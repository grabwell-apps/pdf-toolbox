import AppKit
import SwiftUI
import PDFKit
import AVFoundation
import PDFToolboxCore

/// The note window of a comment (T-A8.16, T-A8.85, T-A8.86): its text, the replies under it, its review status.
/// It opens beside the comment and saves when it closes.
final class NoteEditorModel: ObservableObject {
    let id: String
    unowned let controller: CommentController
    @Published var text: String
    @Published var reply = ""
    let original: String
    init(_ a: Annotation, controller: CommentController) {
        id = a.id; self.controller = controller; text = a.contents; original = a.contents
    }
    var annotation: Annotation? { controller.annotation(id) }
    var replies: [Annotation] { annotation.map { controller.commentList.replies(to: $0) } ?? [] }
    var status: String? { annotation.flatMap { controller.commentList.status($0) } }
    var history: [Annotation] { annotation.map { controller.commentList.statusHistory($0) } ?? [] }
    var readOnly: Bool { annotation.map { $0.isLockedContents || $0.isReadOnly } ?? true }

    /// Saves the text (when changed) and a reply (when typed).
    func save() {
        guard let a = annotation else { return }
        if text != a.contents, !readOnly { controller.setContents(a, text) }
        sendReply()
    }
    func sendReply() {
        let r = reply.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !r.isEmpty, let a = controller.annotation(id) else { return }
        reply = ""
        controller.reply(to: a, text: r)
        objectWillChange.send()
    }
    func setStatus(_ s: String) { if let a = annotation { controller.setStatus(s, for: [a]); objectWillChange.send() } }
}

struct NoteEditorView: View {
    @ObservedObject var model: NoteEditorModel
    var focusReply = false
    @FocusState private var replyFocused: Bool
    let df: DateFormatter = { let f = DateFormatter(); f.dateStyle = .medium; f.timeStyle = .short; return f }()

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let a = model.annotation {
                if AppModel.shared.settings.settings.comments.popupShowsMeta {
                    HStack {
                        Text(a.author.isEmpty ? L("No Author") : a.author).font(.headline)
                        Spacer()
                        if let d = a.modified ?? a.created { Text(df.string(from: d)).font(.caption).foregroundColor(.secondary) }
                    }
                    Text(L(a.subject.isEmpty ? a.kindName : a.subject)).font(.caption).foregroundColor(.secondary)
                }
                TextEditor(text: $model.text)
                    .font(.system(size: AppModel.shared.settings.settings.comments.popupFontSize))
                    .frame(minHeight: 80)
                    .disabled(model.readOnly)
                    .overlay(RoundedRectangle(cornerRadius: 4).stroke(Color.secondary.opacity(0.3)))
                if !model.replies.isEmpty {
                    Divider()
                    ScrollView {
                        VStack(alignment: .leading, spacing: 6) {
                            ForEach(model.replies) { r in
                                VStack(alignment: .leading, spacing: 1) {
                                    HStack {
                                        Text(String(format: L("Reply to: %@"), a.author)).font(.caption2).foregroundColor(.secondary)
                                        Spacer()
                                        if let d = r.created { Text(df.string(from: d)).font(.caption2).foregroundColor(.secondary) }
                                    }
                                    Text(r.author).font(.caption.bold())
                                    Text(r.contents).font(.callout)
                                }
                            }
                        }
                    }.frame(maxHeight: 140)
                }
                HStack {
                    TextField(L("Reply"), text: $model.reply).textFieldStyle(.roundedBorder).focused($replyFocused)
                        .onSubmit { model.sendReply() }
                    Button(L("Reply")) { model.sendReply() }.disabled(model.reply.trimmingCharacters(in: .whitespaces).isEmpty)
                }
                HStack {
                    Menu(model.status.map { String(format: L("Status: %@"), L($0)) } ?? L("Set Status")) {
                        ForEach(CommentList.reviewStates, id: \.self) { s in Button(L(s)) { model.setStatus(s) } }
                    }.fixedSize()
                    Spacer()
                }
                if !model.history.isEmpty {
                    DisclosureGroup(L("Status history")) {
                        ForEach(model.history) { h in
                            Text("\(L(h.state ?? "")) — \(h.author)\(h.created.map { ", " + df.string(from: $0) } ?? "")").font(.caption)
                        }
                    }.font(.caption)
                }
            } else {
                Text(L("This comment no longer exists.")).foregroundColor(.secondary)
            }
        }
        .padding(12)
        .frame(width: 300)
        .onAppear { if focusReply { replyFocused = true } }
    }
}

/// Shows the note window as a popover next to the comment.
enum NoteEditor {
    static var open: [String: (NSPopover, NoteEditorModel)] = [:]

    static func show(for a: Annotation, controller c: CommentController, focusReply: Bool = false) {
        let model = NoteEditorModel(a, controller: c)
        guard !AppModel.shared.isSelfTest, let pv = c.pdfView, let page = pv.document?.page(at: a.page) else { return }
        let pop = NSPopover()
        pop.behavior = .transient
        pop.contentViewController = NSHostingController(rootView: NoteEditorView(model: model, focusReply: focusReply))
        let delegate = Closer(model: model)
        pop.delegate = delegate
        objc_setAssociatedObject(pop, &Closer.key, delegate, .OBJC_ASSOCIATION_RETAIN)
        let r = pv.convert(a.rect, from: page)
        open[a.id] = (pop, model)
        pop.show(relativeTo: r.insetBy(dx: -2, dy: -2), of: pv, preferredEdge: .maxX)
    }

    final class Closer: NSObject, NSPopoverDelegate {
        static var key = 0
        let model: NoteEditorModel
        init(model: NoteEditorModel) { self.model = model }
        func popoverDidClose(_ notification: Notification) {
            model.save()
            NoteEditor.open[model.id] = nil
        }
    }
}

/// Typing in a text box, callout or typewriter comment right on the page (T-A8.18–T-A8.23): a text view placed
/// over the comment at the current zoom, with the comment's font and colour; ends on Esc, ⌘↩ or a click elsewhere.
final class InlineTextEditor: NSObject, NSTextViewDelegate {
    let id: String
    let annotation: Annotation
    weak var pdfView: PDFView?
    weak var page: PDFPage?
    let scroll = NSScrollView()
    let text = NSTextView()
    var onEnd: ((String) -> Void)?
    private var ended = false

    init(annotation: Annotation, pdfView: PDFView, page: PDFPage) {
        self.annotation = annotation; self.id = annotation.id; self.pdfView = pdfView; self.page = page
    }

    func begin() {
        guard let pv = pdfView, let page else { return }
        let s = pv.scaleFactor
        let r = pv.convert(annotation.frame, from: page).insetBy(dx: -2, dy: -2)
        scroll.frame = r
        scroll.hasVerticalScroller = false
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        text.frame = NSRect(origin: .zero, size: r.size)
        text.isRichText = false
        text.allowsUndo = true
        text.drawsBackground = annotation.color != nil
        text.backgroundColor = annotation.color.map { NSColor(cgColor: $0.cg) ?? .white } ?? .clear
        var font = NSFont(name: annotation.fontName, size: annotation.fontSize * s) ?? .systemFont(ofSize: annotation.fontSize * s)
        if annotation.bold { font = NSFontManager.shared.convert(font, toHaveTrait: .boldFontMask) }
        if annotation.italic { font = NSFontManager.shared.convert(font, toHaveTrait: .italicFontMask) }
        text.font = font
        text.textColor = NSColor(cgColor: annotation.textColor.cg)
        text.alignment = annotation.alignment == 1 ? .center : annotation.alignment == 2 ? .right : .natural
        text.textContainerInset = NSSize(width: 2 * s, height: 2 * s)
        text.string = annotation.contents
        text.delegate = self
        text.isVerticallyResizable = true
        scroll.documentView = text
        scroll.wantsLayer = true
        scroll.layer?.borderColor = NSColor.controlAccentColor.cgColor
        scroll.layer?.borderWidth = 1
        pv.addSubview(scroll)
        pv.window?.makeFirstResponder(text)
        text.selectAll(nil)
    }

    func textDidEndEditing(_ notification: Notification) { end() }

    func textView(_ textView: NSTextView, doCommandBy sel: Selector) -> Bool {
        if sel == #selector(NSResponder.cancelOperation(_:)) { end(); return true }
        if sel == #selector(NSResponder.insertNewline(_:)), NSApp.currentEvent?.modifierFlags.contains(.command) == true { end(); return true }
        return false
    }

    func end() {
        guard !ended else { return }
        ended = true
        let s = text.string
        scroll.removeFromSuperview()
        onEnd?(s)
    }
}

/// Sound comments (T-A8.101): record from the microphone or pick a sound file; play them back.
enum SoundRecorder {
    struct Recording { var samples: Data; var rate: Double }

    /// Asks for a sound file (the self-test answers through the gateway). Recording from the microphone uses the
    /// Record button in the panel macOS shows.
    static func ask() -> Recording? {
        let choice = AppModel.shared.gateway.alert(L("Sound Comment"), L("Record from the microphone, or choose a sound file."),
                                                   buttons: [L("Choose File…"), L("Record…"), L("Cancel")])
        switch choice {
        case 0:
            guard let url = AppModel.shared.gateway.chooseItems(folders: false, types: [.audio], multiple: false)?.first else { return nil }
            return load(url)
        case 1:
            return RecorderPanel.run()
        default: return nil
        }
    }

    /// Reads a sound file as 16-bit mono samples, big-endian, as sound comments store them.
    static func load(_ url: URL) -> Recording? {
        guard let file = try? AVAudioFile(forReading: url) else { return nil }
        let rate = min(44100, file.processingFormat.sampleRate)
        guard let fmt = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: rate, channels: 1, interleaved: true),
              let conv = AVAudioConverter(from: file.processingFormat, to: fmt) else { return nil }
        let frames = AVAudioFrameCount(min(Double(file.length), rate * 600))   // ten minutes at most
        guard let inBuf = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)),
              (try? file.read(into: inBuf)) != nil,
              let out = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: frames + 4096) else { return nil }
        var given = false
        _ = conv.convert(to: out, error: nil) { _, status in
            if given { status.pointee = .endOfStream; return nil }
            given = true; status.pointee = .haveData; return inBuf
        }
        guard let p = out.int16ChannelData?[0] else { return nil }
        var d = Data(capacity: Int(out.frameLength) * 2)
        for i in 0..<Int(out.frameLength) { let v = UInt16(bitPattern: p[i]); d.append(UInt8(v >> 8)); d.append(UInt8(v & 0xFF)) }
        return Recording(samples: d, rate: rate)
    }

    static var player: AVAudioPlayer?

    /// Plays a sound comment (16-bit big-endian samples) through a WAV wrapper.
    static func play(_ a: Annotation, file: PDFFile?) {
        guard !AppModel.shared.isSelfTest, let f = file, let s = a.raw["Sound"], let d = f.dict(s), let raw = try? f.streamData(s) else { NSSound.beep(); return }
        let rate = Int(f.resolve(d["R"]).numberValue ?? 22050)
        let bits = f.resolve(d["B"]).intValue ?? 8, channels = f.resolve(d["C"]).intValue ?? 1
        player = try? AVAudioPlayer(data: wav(raw, rate: rate, bits: bits, channels: channels, bigEndian: true))
        player?.play()
    }

    static func wav(_ samples: Data, rate: Int, bits: Int, channels: Int, bigEndian: Bool) -> Data {
        var pcm = samples
        if bits == 16, bigEndian { var b = [UInt8](samples); var i = 0; while i + 1 < b.count { b.swapAt(i, i + 1); i += 2 }; pcm = Data(b) }
        var h = Data()
        func u32(_ v: Int) { var x = UInt32(v).littleEndian; h.append(Data(bytes: &x, count: 4)) }
        func u16(_ v: Int) { var x = UInt16(v).littleEndian; h.append(Data(bytes: &x, count: 2)) }
        h.append(contentsOf: Array("RIFF".utf8)); u32(36 + pcm.count); h.append(contentsOf: Array("WAVEfmt ".utf8))
        u32(16); u16(1); u16(channels); u32(rate); u32(rate * channels * bits / 8); u16(channels * bits / 8); u16(bits)
        h.append(contentsOf: Array("data".utf8)); u32(pcm.count)
        return h + pcm
    }
}

/// A small window with Record and Stop: records from the microphone (macOS asks for permission the first time).
final class RecorderPanel: NSObject, AVAudioRecorderDelegate {
    static func run() -> SoundRecorder.Recording? {
        guard !AppModel.shared.isSelfTest else { return nil }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("gpdf-sound-\(UUID().uuidString).caf")
        defer { try? FileManager.default.removeItem(at: url) }
        let settings: [String: Any] = [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 22050, AVNumberOfChannelsKey: 1, AVLinearPCMBitDepthKey: 16]
        guard let rec = try? AVAudioRecorder(url: url, settings: settings) else { return nil }
        let a = NSAlert()
        a.messageText = L("Recording…")
        a.informativeText = L("Speak now. Click Stop when you’re done.")
        a.addButton(withTitle: L("Stop")); a.addButton(withTitle: L("Cancel"))
        rec.record()
        let r = a.runModal()
        rec.stop()
        guard r == .alertFirstButtonReturn else { return nil }
        return SoundRecorder.load(url)
    }
}
