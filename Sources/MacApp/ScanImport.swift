import AppKit
import Quartz
import ImageCaptureCore
import PDFToolboxCore

/// Pages from a scanner, or from an iPhone or iPad near the Mac (T-A2.43, T-A16.16, T-A4.48, T-A5.55).
/// Each scan becomes a page at the picture's own size; a scanned PDF (Scan Documents on the phone) adds its pages.
enum ScanImport {
    enum Item { case pdf(Data), image(CGImage, dpi: Double) }

    /// The captured items as one PDF, in order.
    static func pdf(_ items: [Item]) -> PDFFile? {
        var parts: [PDFFile] = []
        var pending: [(CGImage, Double)] = []
        func flush() {
            guard !pending.isEmpty else { return }
            if let f = try? PDFFile(data: PageGenerator.imagePages(pending.map(\.0), dpi: pending.map(\.1), page: .zero, fit: .pageFromImage)) { parts.append(f) }
            pending = []
        }
        for i in items {
            switch i {
            case .image(let img, let dpi): pending.append((img, dpi))
            case .pdf(let d): flush(); if let f = try? PDFFile(data: d) { parts.append(f) }
            }
        }
        flush()
        guard let first = parts.first else { return nil }
        if parts.count == 1 { return first }
        let inputs = parts.enumerated().map { PageInput(file: $0.element, name: "\($0.offset)", pages: Array(0..<$0.element.pageCount)) }
        return (try? PageTools.merge(inputs, producer: AppInfo.producer)).flatMap { try? PDFFile(data: $0) }
    }

    /// The items on a pasteboard that Continuity Camera filled: a PDF, or a picture.
    static func items(from pboard: NSPasteboard) -> [Item] {
        if let d = pboard.data(forType: .pdf) { return [.pdf(d)] }
        for t in [NSPasteboard.PasteboardType.png, .tiff, NSPasteboard.PasteboardType("public.jpeg"), NSPasteboard.PasteboardType("public.heic")] {
            if let d = pboard.data(forType: t), let src = CGImageSourceCreateWithData(d as CFData, nil) {
                return (0..<CGImageSourceGetCount(src)).compactMap { k in
                    guard let img = CGImageSourceCreateImageAtIndex(src, k, nil) else { return nil }
                    let props = CGImageSourceCopyPropertiesAtIndex(src, k, nil) as? [CFString: Any]
                    return .image(img, dpi: (props?[kCGImagePropertyDPIWidth] as? Double) ?? 72)
                }
            }
        }
        return []
    }

    static let returnTypes: [NSPasteboard.PasteboardType] = [.pdf, .png, .tiff, NSPasteboard.PasteboardType("public.jpeg"), NSPasteboard.PasteboardType("public.heic")]

    /// Opens captured pages as a new untitled document.
    @discardableResult
    static func openAsNewDocument(_ f: PDFFile) -> PDFFileDocument? {
        let d = PDFFileDocument()
        do { try d.read(from: Data(f.bytes), ofType: "com.adobe.pdf") } catch { return nil }
        NSDocumentController.shared.addDocument(d)
        d.makeWindowControllers()
        d.showWindows()
        return d
    }
}

// MARK: Continuity Camera (Import from iPhone or iPad)

extension DocumentWindowController: NSServicesMenuRequestor {
    override func validRequestor(forSendType sendType: NSPasteboard.PasteboardType?, returnType: NSPasteboard.PasteboardType?) -> Any? {
        if sendType == nil, let r = returnType, ScanImport.returnTypes.contains(r), pdfDoc != nil { return self }
        return super.validRequestor(forSendType: sendType, returnType: returnType)
    }

    func readSelection(from pboard: NSPasteboard) -> Bool {
        insertCaptured(ScanImport.items(from: pboard), name: L("Import from iPhone or iPad"))
    }

    func writeSelection(to pboard: NSPasteboard, types: [NSPasteboard.PasteboardType]) -> Bool { false }

    /// Inserts captured pages after the chosen page (one undo step); false when nothing could be read.
    @discardableResult
    func insertCaptured(_ items: [ScanImport.Item], name: String) -> Bool {
        guard let d = pdfDoc, let f = ScanImport.pdf(items) else { return false }
        let at = (selectedPageIndices.last ?? viewer.currentPageIndex) + 1
        d.insert(f, otherName: name, at: min(at, d.pdf?.pageCount ?? at), name: name)
        return true
    }

    @objc func importFromScanner(_ s: Any?) { ScannerWindowController.show(into: self) }
}

// MARK: scanner window

/// Adds finished scans one by one: into the document the scan was started from, or into a new document that the
/// first scan opens.
final class ScanCollector {
    weak var target: DocumentWindowController?
    private(set) var newDocument: PDFFileDocument?
    private(set) var pagesAdded = 0
    var openNew: (PDFFile) -> PDFFileDocument? = { ScanImport.openAsNewDocument($0) }

    init(target: DocumentWindowController?) { self.target = target }

    /// Adds one finished scan file, removes the file, and returns the line for the window's status.
    func add(_ url: URL) -> String {
        defer { try? FileManager.default.removeItem(at: url) }
        let items: [ScanImport.Item]
        if url.pathExtension.lowercased() == "pdf", let d = try? Data(contentsOf: url) { items = [.pdf(d)] }
        else { items = PageGenerator.loadImages(url).map { .image($0.image, dpi: $0.dpi) } }
        let count = ScanImport.pdf(items)?.pageCount ?? 0
        let before = pagesAdded
        if let t = target ?? newDocument?.windowControllers.first as? DocumentWindowController {
            if t.insertCaptured(items, name: L("Insert Scanned Pages")) { pagesAdded += count }
        } else if let f = ScanImport.pdf(items), let d = openNew(f) {
            newDocument = d
            pagesAdded += f.pageCount
        }
        return pagesAdded > before
            ? String(format: L("%d pages added. Put the next page in and Scan again, or click Done."), pagesAdded)
            : L("The scan couldn’t be read as a picture.")
    }
}

/// A window with the scanners the Mac can see and the system's scan controls. Every finished scan is added
/// straight away (into the document it was opened from, or a new document on the first scan), and the window
/// stays open for the next page (T-A16.16).
final class ScannerWindowController: NSWindowController, NSWindowDelegate, IKDeviceBrowserViewDelegate, IKScannerDeviceViewDelegate {
    private static var open: [ScannerWindowController] = []
    private let collector: ScanCollector
    private let browser = IKDeviceBrowserView()
    private let scanView = IKScannerDeviceView()
    private let status = NSTextField(labelWithString: "")
    private let folder = FileManager.default.temporaryDirectory.appendingPathComponent("\(AppInfo.bundleID).scans-\(UUID().uuidString)")

    static func show(into target: DocumentWindowController?) {
        let c = ScannerWindowController(target: target)
        open.append(c)
        c.showWindow(nil)
    }

    init(target: DocumentWindowController?) {
        collector = ScanCollector(target: target)
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 860, height: 560), styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: false)
        w.title = target == nil ? L("New from Scanner") : L("Import from Scanner")
        w.contentMinSize = NSSize(width: 640, height: 420)
        super.init(window: w)
        w.delegate = self
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        browser.displaysLocalScanners = true
        browser.displaysNetworkScanners = true
        browser.displaysLocalCameras = false
        browser.displaysNetworkCameras = false
        browser.mode = .table
        browser.delegate = self
        scanView.delegate = self
        scanView.transferMode = .fileBased
        scanView.downloadsDirectory = folder
        scanView.documentName = "scan"
        scanView.hasDisplayModeSimple = true
        scanView.hasDisplayModeAdvanced = true
        scanView.mode = .simple
        status.stringValue = L("Choose a scanner on the left, then Scan. Each scan is added as a page; scan as many pages as you like.")
        status.lineBreakMode = .byWordWrapping
        let split = NSSplitView()
        split.isVertical = true
        split.dividerStyle = .thin
        split.addArrangedSubview(browser)
        split.addArrangedSubview(scanView)
        browser.widthAnchor.constraint(greaterThanOrEqualToConstant: 180).isActive = true
        let done = NSButton(title: L("Done"), target: self, action: #selector(finish(_:)))
        done.keyEquivalent = "\r"
        let bottom = NSStackView(views: [status, done])
        bottom.edgeInsets = NSEdgeInsets(top: 8, left: 12, bottom: 10, right: 12)
        status.setContentHuggingPriority(.defaultLow, for: .horizontal)
        status.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let stack = NSStackView(views: [split, bottom])
        stack.orientation = .vertical
        stack.spacing = 0
        split.setContentHuggingPriority(.defaultLow, for: .vertical)
        w.contentView = stack
        DispatchQueue.main.async { split.setPosition(220, ofDividerAt: 0) }
        w.center()
    }
    required init?(coder: NSCoder) { fatalError() }

    func deviceBrowserView(_ deviceBrowserView: IKDeviceBrowserView, selectionDidChange device: ICDevice?) {
        scanView.scannerDevice = device as? ICScannerDevice
    }

    func deviceBrowserView(_ deviceBrowserView: IKDeviceBrowserView, didEncounterError error: Error) {
        status.stringValue = error.localizedDescription
    }

    func scannerDeviceView(_ scannerDeviceView: IKScannerDeviceView, didScanTo url: URL, error: Error?) {
        if let error { status.stringValue = String(format: L("The scan didn’t finish: %@"), error.localizedDescription); return }
        add(url)
    }

    func scannerDeviceView(_ scannerDeviceView: IKScannerDeviceView, didEncounterError error: Error) {
        status.stringValue = error.localizedDescription
    }

    func add(_ url: URL) {
        status.stringValue = collector.add(url)
        if collector.newDocument != nil { window?.makeKeyAndOrderFront(nil) }
    }

    @objc func finish(_ s: Any?) { window?.performClose(nil) }

    func windowWillClose(_ notification: Notification) {
        try? FileManager.default.removeItem(at: folder)
        Self.open.removeAll { $0 === self }
    }
}
