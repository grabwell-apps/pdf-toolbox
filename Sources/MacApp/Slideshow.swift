import AppKit
import PDFKit
import QuartzCore
import PDFToolboxCore

/// Slideshow (T-A1.63, T-A16.15): the document full screen on a black background, one page at a time. Arrow keys,
/// Space, Page Up/Down, Home/End and clicks move; P pauses and resumes the automatic advance; Esc ends.
final class SlideshowController: NSObject {
    let document: PDFDocument
    private(set) var page: Int
    var onEnd: ((Int) -> Void)?
    private var window: NSWindow?
    private let view = SlideshowView()
    private var timer: Timer?
    private(set) var paused = false
    var seconds: Double { AppModel.shared.settings.settings.slideshowSeconds }
    var loops: Bool { AppModel.shared.settings.settings.slideshowLoop }

    init(document: PDFDocument, startPage: Int) {
        self.document = document
        page = max(0, min(startPage, document.pageCount - 1))
        super.init()
        view.displayMode = .singlePage
        view.autoScales = true
        view.backgroundColor = .black
        view.displaysPageBreaks = false
        view.document = document
        view.owner = self
    }

    /// Puts the slideshow on the screen of the key window. Not called by the self-test.
    func present() {
        let screen = NSApp.keyWindow?.screen ?? NSScreen.main!
        let w = NSWindow(contentRect: screen.frame, styleMask: [.borderless], backing: .buffered, defer: false, screen: screen)
        w.level = .mainMenu + 1
        w.backgroundColor = .black
        w.contentView = view
        w.isReleasedWhenClosed = false
        window = w
        show(page)
        w.makeKeyAndOrderFront(nil)
        w.makeFirstResponder(view)
        NSCursor.setHiddenUntilMouseMoves(true)
        restartTimer()
    }

    func show(_ i: Int) {
        let forward = i >= page
        page = i
        if window != nil, let t = Self.transition(AppModel.shared.settings.settings.slideshowTransition, forward: forward) {
            view.wantsLayer = true
            view.layer?.add(t, forKey: "page")
        }
        if let p = document.page(at: i) { view.go(to: p) }
    }

    /// The transition between pages (T-A1.65): the user's default for every page. Transitions a PDF sets per page
    /// are read once our own PDF reader arrives (M3).
    static let transitions = ["none", "fade", "push", "moveIn", "reveal"]
    static func transitionTitle(_ id: String) -> String {
        switch id { case "fade": return L("Dissolve"); case "push": return L("Push"); case "moveIn": return L("Cover"); case "reveal": return L("Uncover"); default: return L("None") }
    }
    static func transition(_ id: String, forward: Bool) -> CATransition? {
        let t = CATransition()
        t.duration = 0.45
        t.subtype = forward ? .fromRight : .fromLeft
        switch id {
        case "fade": t.type = .fade
        case "push": t.type = .push
        case "moveIn": t.type = .moveIn
        case "reveal": t.type = .reveal
        default: return nil
        }
        return t
    }

    /// Moves by `d` pages; past the end it loops or ends, before the start it stays.
    func step(_ d: Int) {
        let n = page + d
        if n >= document.pageCount { loops ? show(0) : end(); return }
        show(max(0, n))
        restartTimer()
    }
    func togglePause() { paused.toggle(); restartTimer() }

    private func restartTimer() {
        timer?.invalidate(); timer = nil
        guard seconds > 0, !paused, window != nil else { return }
        timer = Timer.scheduledTimer(withTimeInterval: seconds, repeats: true) { [weak self] _ in self?.step(1) }
    }

    func end() {
        timer?.invalidate(); timer = nil
        window?.orderOut(nil); window = nil
        onEnd?(page)
    }

    func handle(key: String, code: UInt16) {
        switch code {
        case 53: end()                                   // Esc
        case 123, 126, 116: step(-1)                     // left, up, page up
        case 124, 125, 121, 49, 36: step(1)              // right, down, page down, space, return
        case 115: show(0); restartTimer()                // home
        case 119: show(document.pageCount - 1); restartTimer()  // end
        default: if key.lowercased() == "p" { togglePause() }
        }
    }
}

final class SlideshowView: PDFView {
    weak var owner: SlideshowController?
    override var acceptsFirstResponder: Bool { true }
    override func keyDown(with e: NSEvent) { owner?.handle(key: e.charactersIgnoringModifiers ?? "", code: e.keyCode) }
    override func mouseDown(with e: NSEvent) { owner?.step(1) }
    override func rightMouseDown(with e: NSEvent) { owner?.step(-1) }
}
