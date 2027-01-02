import AppKit
import SwiftUI
import UniformTypeIdentifiers
import PDFToolboxCore

/// What a page dialog works on.
struct PageContext {
    let doc: PDFFileDocument
    let current: Int
    let selected: [Int]
    var pageCount: Int { doc.pageCount }
    var labels: [String] { doc.pageLabels }
    func resolve(_ t: PageTarget) throws -> [Int] { try t.resolve(pageCount: pageCount, current: current, selected: selected) }
}

/// Shows a SwiftUI view as a sheet on a window (or as a small window when there is none).
enum DialogPresenter {
    static func present<V: View>(on parent: NSWindow?, _ make: (@escaping () -> Void) -> V) {
        let win = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 460, height: 300), styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: true)
        let close: () -> Void = { [weak win, weak parent] in
            guard let win else { return }
            if let p = parent, p.attachedSheet === win { p.endSheet(win) } else { win.close() }
        }
        // A grouped form has almost no height of its own, so a sheet that fits itself to its content squeezed the
        // form away (only the title and buttons showed). Measure what the content needs once, then ask for that
        // height (no taller than the screen; the form scrolls then), so SwiftUI keeps the sheet that big.
        let view = make(close)
        let fit = NSHostingController(rootView: view.frame(minWidth: 420).padding(4)).view.fittingSize
        let screen = (parent?.screen ?? NSScreen.main)?.visibleFrame.height ?? 800
        let height = max(0, min(fit.height, screen - 120) - 8)
        win.contentViewController = NSHostingController(rootView: view.frame(minWidth: 420, minHeight: height).padding(4))
        if let p = parent { p.beginSheet(win) } else { win.center(); win.makeKeyAndOrderFront(nil) }
    }
}

let mmPerPoint = 25.4 / 72
func pt(_ mm: Double) -> Double { mm * 72 / 25.4 }

/// The shared "which pages" control (T-A2.3, T-A2.4).
struct PageTargetView: View {
    @Binding var target: PageTarget
    let hasSelection: Bool
    var body: some View {
        Picker(L("Pages"), selection: $target.choice) {
            if hasSelection { Text(L("Selected pages")).tag(PageTarget.Choice.selected) }
            Text(L("Current page")).tag(PageTarget.Choice.current)
            Text(L("All pages")).tag(PageTarget.Choice.all)
            Text(L("These pages:")).tag(PageTarget.Choice.typed)
        }
        if target.choice == .typed {
            TextField(L("For example 1-3, 7, 10- or 2n-1, odd and not 5"), text: $target.text)
        }
        Picker(L("Of these"), selection: $target.subset) {
            Text(L("All")).tag(PageSelection.Subset.all)
            Text(L("Odd pages")).tag(PageSelection.Subset.odd)
            Text(L("Even pages")).tag(PageSelection.Subset.even)
        }.pickerStyle(.segmented)
    }
}

/// A dialog frame: title, a form, an error line and Cancel / action buttons.
struct DialogFrame<Content: View>: View {
    let title: String
    let action: String
    @Binding var error: String
    let close: () -> Void
    let run: () -> Bool
    @ViewBuilder let content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(.headline)
            Form { content }.formStyle(.grouped)
            if !error.isEmpty { Text(error).foregroundColor(.red).font(.callout).fixedSize(horizontal: false, vertical: true) }
            HStack {
                Spacer()
                Button(L("Cancel"), role: .cancel, action: close).keyboardShortcut(.cancelAction)
                Button(action) { if run() { close() } }.keyboardShortcut(.defaultAction)
            }
        }.padding(16)
    }
}

func errorText(_ e: Error) -> String {
    if let t = e as? PageToolError { return t.description }
    if let p = e as? PDFError { return p.description }
    if let r = e as? PageRange.Problem { return r.description }
    return e.localizedDescription
}

// MARK: insert blank pages (T-A2.39)

struct InsertBlankDialog: View {
    let ctx: PageContext
    let close: () -> Void
    @State private var count = 1
    @State private var size = "same"
    @State private var landscape = false
    @State private var customW = 210.0
    @State private var customH = 297.0
    @State private var after = true
    @State private var page = ""
    @State private var error = ""
    @State private var style = PaperStyle.plain
    var body: some View {
        DialogFrame(title: L("Insert Blank Pages"), action: L("Insert"), error: $error, close: close, run: run) {
            Stepper(String(format: L("Number of pages: %d"), count), value: $count, in: 1...500)
            Picker(L("Size"), selection: $size) {
                Text(L("Same as the page next to it")).tag("same")
                ForEach(PaperSize.all) { Text($0.name).tag($0.name) }
                Text(L("Custom")).tag("custom")
            }
            if size == "custom" {
                HStack { TextField(L("Width (mm)"), value: $customW, format: .number); TextField(L("Height (mm)"), value: $customH, format: .number) }
            } else if size != "same" {
                Picker(L("Orientation"), selection: $landscape) { Text(L("Portrait")).tag(false); Text(L("Landscape")).tag(true) }.pickerStyle(.segmented)
            }
            Picker(L("Paper"), selection: $style) { ForEach(PaperStyle.allCases, id: \.self) { Text($0.title).tag($0) } }
            Picker(L("Where"), selection: $after) { Text(L("After page")).tag(true); Text(L("Before page")).tag(false) }.pickerStyle(.segmented)
            TextField(L("Page"), text: $page)
        }
        .onAppear { page = String((ctx.selected.last ?? ctx.current) + 1) }
    }
    func run() -> Bool {
        guard let n = Int(page.trimmingCharacters(in: .whitespaces)), n >= 1, n <= ctx.pageCount else {
            error = String(format: L("Type a page number from 1 to %d."), ctx.pageCount); return false
        }
        var paper: PaperSize?
        if size == "custom" { paper = PaperSize("custom", pt(customW), pt(customH)) }
        else if let p = PaperSize.named(size) { paper = landscape ? p.landscape : p.portrait }
        ctx.doc.insertBlank(count: count, size: paper, at: after ? n : n - 1, style: style)
        return true
    }
}

// MARK: insert pages from a file (T-A2.40, T-A2.41)

struct InsertFileDialog: View {
    let ctx: PageContext
    let file: PDFFile
    let fileName: String
    let close: () -> Void
    @State private var range = "all"
    @State private var subset = PageSelection.Subset.all
    @State private var whereTo = "after"
    @State private var page = ""
    @State private var error = ""
    var body: some View {
        DialogFrame(title: String(format: L("Insert Pages from “%@”"), fileName), action: L("Insert"), error: $error, close: close, run: run) {
            Text(String(format: L("%d pages"), file.pageCount)).foregroundColor(.secondary)
            TextField(L("Pages to insert"), text: $range)
            Picker(L("Of these"), selection: $subset) {
                Text(L("All")).tag(PageSelection.Subset.all); Text(L("Odd pages")).tag(PageSelection.Subset.odd); Text(L("Even pages")).tag(PageSelection.Subset.even)
            }.pickerStyle(.segmented)
            Picker(L("Where"), selection: $whereTo) {
                Text(L("At the start")).tag("first"); Text(L("At the end")).tag("last")
                Text(L("After page")).tag("after"); Text(L("Before page")).tag("before")
            }
            if whereTo == "after" || whereTo == "before" { TextField(L("Page"), text: $page) }
        }
        .onAppear { page = String((ctx.selected.last ?? ctx.current) + 1) }
    }
    func run() -> Bool {
        do {
            let pages = PageSelection.apply(subset, to: try PageSelection.evaluate(range, pageCount: file.pageCount))
            var at = ctx.pageCount
            switch whereTo {
            case "first": at = 0
            case "last": at = ctx.pageCount
            default:
                guard let n = Int(page), n >= 1, n <= ctx.pageCount else { error = String(format: L("Type a page number from 1 to %d."), ctx.pageCount); return false }
                at = whereTo == "after" ? n : n - 1
            }
            ctx.doc.insert(file, otherName: fileName, pages: pages, at: at)
            return true
        } catch { self.error = errorText(error); return false }
    }
}

// MARK: delete, extract, duplicate, move (T-A2.37, T-A2.47, T-A2.48, T-A2.51)

struct DeletePagesDialog: View {
    let ctx: PageContext
    let close: () -> Void
    @State private var target = PageTarget(choice: .typed)
    @State private var error = ""
    var body: some View {
        DialogFrame(title: L("Delete Pages"), action: L("Delete"), error: $error, close: close, run: run) {
            PageTargetView(target: $target, hasSelection: !ctx.selected.isEmpty)
        }.onAppear { target = PageTarget(choice: ctx.selected.isEmpty ? .typed : .selected) }
    }
    func run() -> Bool {
        do {
            let pages = try ctx.resolve(target)
            guard pages.count < ctx.pageCount else { error = L("A PDF needs at least one page. Leave at least one page out."); return false }
            ctx.doc.delete(pages); return true
        } catch { self.error = errorText(error); return false }
    }
}

struct ExtractPagesDialog: View {
    enum Output: String, CaseIterable { case oneFile, filePerPage }
    let ctx: PageContext
    let close: () -> Void
    @State private var target = PageTarget()
    @State private var output = Output.oneFile
    @State private var deleteAfter = false
    @State private var error = ""
    var body: some View {
        DialogFrame(title: L("Extract Pages"), action: L("Extract…"), error: $error, close: close, run: run) {
            PageTargetView(target: $target, hasSelection: !ctx.selected.isEmpty)
            Picker(L("Save as"), selection: $output) {
                Text(L("One file")).tag(Output.oneFile); Text(L("One file per page")).tag(Output.filePerPage)
            }.pickerStyle(.radioGroup)
            Toggle(L("Delete the pages from this document afterwards"), isOn: $deleteAfter)
        }
    }
    func run() -> Bool {
        do {
            let pages = try ctx.resolve(target)
            let base = (ctx.doc.displayName as NSString).deletingPathExtension
            var written: [URL] = []
            if output == .oneFile {
                guard let url = AppModel.shared.gateway.saveLocation(suggestedName: "\(base)-\(L("pages")) \(PageRange.describe(pages)).pdf", types: [.pdf]) else { return false }
                try ctx.doc.extractData(pages).write(to: url)
                written = [url]
            } else {
                guard let dir = AppModel.shared.gateway.chooseItems(folders: true, types: [], multiple: false)?.first else { return false }
                for p in pages {
                    let url = OutputNaming.freeURL(directory: dir, base: base, suffix: "\(L("page")) \(p + 1)")
                    try ctx.doc.extractData([p]).write(to: url)
                    written.append(url)
                }
            }
            if deleteAfter, pages.count < ctx.pageCount { ctx.doc.delete(pages) }
            AppModel.shared.gateway.afterSaving(written, open: false)
            return true
        } catch { self.error = errorText(error); return false }
    }
}

struct DuplicatePagesDialog: View {
    let ctx: PageContext
    let close: () -> Void
    @State private var target = PageTarget()
    @State private var copies = 1
    @State private var collate = true
    @State private var error = ""
    var body: some View {
        DialogFrame(title: L("Duplicate Pages"), action: L("Duplicate"), error: $error, close: close, run: run) {
            PageTargetView(target: $target, hasSelection: !ctx.selected.isEmpty)
            Stepper(String(format: L("Copies: %d"), copies), value: $copies, in: 1...100)
            Picker(L("Order"), selection: $collate) {
                Text(L("Whole sets (1 2 3 1 2 3)")).tag(true); Text(L("Each page repeated (1 1 2 2 3 3)")).tag(false)
            }.pickerStyle(.radioGroup)
        }
    }
    func run() -> Bool {
        do { ctx.doc.duplicate(try ctx.resolve(target), copies: copies, collate: collate); return true }
        catch { self.error = errorText(error); return false }
    }
}

struct MovePagesDialog: View {
    let ctx: PageContext
    let close: () -> Void
    @State private var target = PageTarget()
    @State private var whereTo = "after"
    @State private var page = "1"
    @State private var swapA = ""
    @State private var swapB = ""
    @State private var swapMode = false
    @State private var error = ""
    var body: some View {
        DialogFrame(title: swapMode ? L("Swap Pages") : L("Move Pages"), action: swapMode ? L("Swap") : L("Move"), error: $error, close: close, run: run) {
            Picker("", selection: $swapMode) { Text(L("Move")).tag(false); Text(L("Swap two pages")).tag(true) }.pickerStyle(.segmented).labelsHidden()
            if swapMode {
                HStack { TextField(L("Page"), text: $swapA); Text(L("with")); TextField(L("Page"), text: $swapB) }
            } else {
                PageTargetView(target: $target, hasSelection: !ctx.selected.isEmpty)
                Picker(L("To"), selection: $whereTo) {
                    Text(L("The start")).tag("first"); Text(L("The end")).tag("last"); Text(L("After page")).tag("after"); Text(L("Before page")).tag("before")
                }
                if whereTo == "after" || whereTo == "before" { TextField(L("Page"), text: $page) }
            }
        }
    }
    func run() -> Bool {
        if swapMode {
            guard let a = Int(swapA), let b = Int(swapB), (1...ctx.pageCount).contains(a), (1...ctx.pageCount).contains(b) else {
                error = String(format: L("Type two page numbers from 1 to %d."), ctx.pageCount); return false
            }
            ctx.doc.swap(a - 1, b - 1); return true
        }
        do {
            let pages = try ctx.resolve(target)
            var to = 0
            switch whereTo {
            case "first": to = 0
            case "last": to = ctx.pageCount
            default:
                guard let n = Int(page), n >= 1, n <= ctx.pageCount else { error = String(format: L("Type a page number from 1 to %d."), ctx.pageCount); return false }
                to = whereTo == "after" ? n : n - 1
            }
            ctx.doc.move(pages, to: to); return true
        } catch { self.error = errorText(error); return false }
    }
}

// MARK: reorganise (T-A2.53–T-A2.55)

struct ReorganiseDialog: View {
    enum Rule: String, CaseIterable { case reverse, duplex, oddThenEven, booklet, bookmarks, custom }
    let ctx: PageContext
    let close: () -> Void
    @State private var rule = Rule.reverse
    @State private var custom = ""
    @State private var error = ""
    var body: some View {
        DialogFrame(title: L("Reorganise Pages"), action: L("Reorganise"), error: $error, close: close, run: run) {
            Picker(L("New order"), selection: $rule) {
                Text(L("Reverse (last page first)")).tag(Rule.reverse)
                Text(L("Collate a two-sided scan (all fronts, then the backs in reverse)")).tag(Rule.duplex)
                Text(L("Odd pages, then even pages")).tag(Rule.oddThenEven)
                Text(L("Booklet order (for printing two to a sheet)")).tag(Rule.booklet)
                Text(L("Bookmark order")).tag(Rule.bookmarks)
                Text(L("Custom order:")).tag(Rule.custom)
            }.pickerStyle(.radioGroup)
            if rule == .custom { TextField(L("For example 1, 3, 2, 4-8, 12-10"), text: $custom) }
            if rule == .booklet { Text(L("Blank pages are added to make a multiple of four.")).font(.caption).foregroundColor(.secondary) }
        }
    }
    func order() throws -> [Int]? {
        let n = ctx.pageCount
        switch rule {
        case .reverse: return PageOrder.reversed(n)
        case .duplex: return PageOrder.duplexCollate(n)
        case .oddThenEven: return PageOrder.oddThenEven(n)
        case .booklet: return nil
        case .bookmarks:
            let f = try ctx.doc.pdfFile()
            var seen = Set<Int>(), order: [Int] = []
            for p in f.outline.flatMap(\.allPages) where p < n && !seen.contains(p) { seen.insert(p); order.append(p) }
            // Pages before the first bookmarked page stay with their section; pages no bookmark points at follow the one before.
            var result: [Int] = []
            let starts = Set(order)
            var sections: [Int: [Int]] = [:]
            var head: [Int] = []
            var owner: Int?
            for p in 0..<n {
                if starts.contains(p) { owner = p }
                if let o = owner { sections[o, default: []].append(p) } else { head.append(p) }
            }
            result = head + order.flatMap { sections[$0] ?? [$0] }
            return result
        case .custom: return try PageSelection.evaluate(custom, pageCount: n)
        }
    }
    func run() -> Bool {
        do {
            if rule == .booklet {
                let order = PageOrder.booklet(ctx.pageCount)
                ctx.doc.rebuild(L("Booklet Order")) { _, cur in
                    order.map { $0 >= 0 ? cur[$0] : PageTools.blankPage(like: cur.first) }
                }
                return true
            }
            guard let o = try order() else { return false }
            ctx.doc.reorder(o, name: L("Reorganise Pages"))
            return true
        } catch { self.error = errorText(error); return false }
    }
}

// MARK: page size, margins, crop (T-A2.60–T-A2.67, T-A4.28)

struct PageSizeDialog: View {
    enum Kind: String { case paper, custom, percent, likePage }
    let ctx: PageContext
    let close: () -> Void
    @State private var target = PageTarget(choice: .all)
    @State private var kind = Kind.paper
    @State private var paper = "A4"
    @State private var orientation = SheetLayout.Orientation.automatic
    @State private var w = 210.0
    @State private var h = 297.0
    @State private var percent = 100.0
    @State private var likePage = "1"
    @State private var fit = OutPage.ResizeMode.fit
    @State private var error = ""
    var body: some View {
        DialogFrame(title: L("Change Page Size"), action: L("Change"), error: $error, close: close, run: run) {
            PageTargetView(target: $target, hasSelection: !ctx.selected.isEmpty)
            Picker(L("New size"), selection: $kind) {
                Text(L("Standard paper")).tag(Kind.paper); Text(L("Custom")).tag(Kind.custom)
                Text(L("Percentage")).tag(Kind.percent); Text(L("Same as page")).tag(Kind.likePage)
            }
            switch kind {
            case .paper:
                Picker(L("Paper"), selection: $paper) { ForEach(PaperSize.all) { Text($0.name).tag($0.name) } }
                Picker(L("Orientation"), selection: $orientation) {
                    Text(L("Like each page")).tag(SheetLayout.Orientation.automatic); Text(L("Portrait")).tag(SheetLayout.Orientation.portrait)
                    Text(L("Landscape")).tag(SheetLayout.Orientation.landscape)
                }
            case .custom: HStack { TextField(L("Width (mm)"), value: $w, format: .number); TextField(L("Height (mm)"), value: $h, format: .number) }
            case .percent: TextField(L("Percent"), value: $percent, format: .number)
            case .likePage: TextField(L("Page"), text: $likePage)
            }
            Picker(L("Content"), selection: $fit) {
                Text(L("Scale to fit the new size")).tag(OutPage.ResizeMode.fit); Text(L("Keep its size, centred")).tag(OutPage.ResizeMode.center)
            }.pickerStyle(.radioGroup)
        }
    }
    func run() -> Bool {
        do {
            let pages = try ctx.resolve(target)
            var like: (Double, Double)?
            if kind == .likePage {
                guard let n = Int(likePage), n >= 1, n <= ctx.pageCount else { error = String(format: L("Type a page number from 1 to %d."), ctx.pageCount); return false }
                like = OutPage(try ctx.doc.pdfFile(), n - 1).displayedSize
            }
            let (k, p, o, cw, ch, pc, mode) = (kind, paper, orientation, w, h, percent, fit)
            ctx.doc.transform(pages, name: L("Change Page Size")) { _, page in
                let (dw, dh) = page.displayedSize
                switch k {
                case .paper:
                    let ps = PaperSize.named(p) ?? .a4
                    let land = o == .landscape || (o == .automatic && dw > dh)
                    let s = land ? ps.landscape : ps.portrait
                    return page.resized(to: s.width, s.height, mode: mode)
                case .custom: return page.resized(to: pt(cw), pt(ch), mode: mode)
                case .percent: return page.resized(to: dw * pc / 100, dh * pc / 100, mode: .fit)
                case .likePage: return page.resized(to: like!.0, like!.1, mode: mode)
                }
            }
            return true
        } catch { self.error = errorText(error); return false }
    }
}

struct CropDialog: View {
    enum Mode: String { case crop, addMargins, toContent }
    let ctx: PageContext
    let close: () -> Void
    var initialRect: PDFRect?
    @State private var target = PageTarget(choice: .all)
    @State private var mode = Mode.crop
    @State private var left = 10.0
    @State private var top = 10.0
    @State private var right = 10.0
    @State private var bottom = 10.0
    @State private var same = true
    @State private var mirror = false
    @State private var keep = 2.0
    @State private var sameBox = false
    @State private var error = ""
    var body: some View {
        DialogFrame(title: L("Crop and Margins"), action: L("Apply"), error: $error, close: close, run: run) {
            PageTargetView(target: $target, hasSelection: !ctx.selected.isEmpty)
            Picker(L("Do"), selection: $mode) {
                Text(L("Crop margins")).tag(Mode.crop); Text(L("Add margins")).tag(Mode.addMargins); Text(L("Crop to the content (remove white margins)")).tag(Mode.toContent)
            }.pickerStyle(.radioGroup)
            if mode == .toContent {
                TextField(L("Space to keep around the content (mm)"), value: $keep, format: .number)
                Toggle(L("Same box on every page (fits the largest content)"), isOn: $sameBox)
            } else {
                Toggle(L("Same on all sides"), isOn: $same)
                if same { TextField(L("Millimetres"), value: $left, format: .number) }
                else {
                    HStack { TextField(L("Left"), value: $left, format: .number); TextField(L("Right"), value: $right, format: .number) }
                    HStack { TextField(L("Top"), value: $top, format: .number); TextField(L("Bottom"), value: $bottom, format: .number) }
                }
                Toggle(L("Mirror left and right on even pages"), isOn: $mirror)
            }
            Text(L("Cropping hides what is outside; it stays in the file. To remove it for good, use Redact.")).font(.caption).foregroundColor(.secondary)
        }
    }
    func run() -> Bool {
        do {
            let pages = try ctx.resolve(target)
            let l = pt(left), r = pt(same ? left : right), t = pt(same ? left : top), b = pt(same ? left : bottom)
            switch mode {
            case .crop:
                let mir = mirror
                ctx.doc.transform(pages, name: L("Crop Pages")) { i, p in
                    let (w, h) = p.displayedSize
                    let (ll, rr) = mir && i % 2 == 1 ? (r, l) : (l, r)
                    guard w - ll - rr > 1, h - t - b > 1 else { return p }
                    return p.cropped(to: PDFRect(ll, b, w - ll - rr, h - t - b))
                }
            case .addMargins:
                let mir = mirror
                ctx.doc.transform(pages, name: L("Add Margins")) { i, p in
                    let (ll, rr) = mir && i % 2 == 1 ? (r, l) : (l, r)
                    return p.withMargins(left: ll, bottom: b, right: rr, top: t)
                }
            case .toContent:
                guard let data = ctx.doc.currentData, let doc = PageRender.document(data, password: ctx.doc.password) else { return false }
                var boxes: [Int: PDFRect] = [:]
                for p in pages { if let r = PageRender.contentBounds(doc, page: p) { boxes[p] = r } }
                let k = pt(keep)
                var union: PDFRect?
                if sameBox, let first = boxes.values.first {
                    union = boxes.values.reduce(first) { a, r in
                        let x0 = min(a.x, r.x), y0 = min(a.y, r.y)
                        return PDFRect(x0, y0, max(a.x + a.w, r.x + r.w) - x0, max(a.y + a.h, r.y + r.h) - y0)
                    }
                }
                ctx.doc.transform(pages, name: L("Crop to Content")) { i, p in
                    guard let c = union ?? boxes[i] else { return p }
                    let (w, h) = p.displayedSize
                    let x0 = max(0, c.x - k), y0 = max(0, c.y - k)
                    return p.cropped(to: PDFRect(x0, y0, min(w, c.x + c.w + k) - x0, min(h, c.y + c.h + k) - y0))
                }
            }
            return true
        } catch { self.error = errorText(error); return false }
    }
}

// MARK: page labels (T-A2.74)

struct LabelRangeRow: Identifiable, Equatable {
    let id = UUID()
    var startPage = 1
    var style = "D"
    var prefix = ""
    var first = 1
}

struct PageLabelsDialog: View {
    let ctx: PageContext
    let close: () -> Void
    @State private var rows: [LabelRangeRow] = []
    @State private var error = ""
    var ranges: [PDFPageLabelRange] {
        rows.map { PDFPageLabelRange(start: $0.startPage - 1, style: PDFPageLabelRange.Style(rawValue: $0.style), prefix: $0.prefix, firstNumber: $0.first) }
    }
    var body: some View {
        DialogFrame(title: L("Page Labels"), action: L("Apply"), error: $error, close: close, run: run) {
            Text(L("Page labels are the page numbers a reader shows (i, ii, iii for a preface, then 1, 2, 3…).")).font(.caption).foregroundColor(.secondary)
            ForEach($rows) { $r in
                HStack {
                    TextField(L("From page"), value: $r.startPage, format: .number).frame(width: 70)
                    Picker("", selection: $r.style) {
                        Text("1, 2, 3").tag("D"); Text("i, ii, iii").tag("r"); Text("I, II, III").tag("R"); Text("a, b, c").tag("a"); Text("A, B, C").tag("A")
                        Text(L("No number")).tag("")
                    }.labelsHidden().frame(width: 110)
                    TextField(L("Prefix"), text: $r.prefix).frame(width: 70)
                    TextField(L("Start at"), value: $r.first, format: .number).frame(width: 60)
                    Button { rows.removeAll { $0.id == r.id } } label: { Image(systemName: "minus.circle") }.buttonStyle(.borderless).disabled(rows.count <= 1)
                }
            }
            Button(L("Add Range")) { rows.append(LabelRangeRow(startPage: min(ctx.pageCount, (rows.last?.startPage ?? 0) + 1))) }
            let preview = PDFPageLabelRange.labels(ranges, pageCount: min(ctx.pageCount, 12)) ?? []
            Text(L("Preview: ") + preview.joined(separator: ", ") + (ctx.pageCount > 12 ? "…" : "")).font(.callout)
            HStack {
                Button(L("Remove All Labels")) { rows = [LabelRangeRow()] }
                Button(L("From Bookmarks")) {
                    let r = PDFPageLabelRange.fromBookmarks((try? ctx.doc.pdfFile())?.outline ?? [], pageCount: ctx.pageCount)
                    if r.isEmpty { error = L("This document has no bookmarks to make labels from.") }
                    else { error = ""; rows = r.map { LabelRangeRow(startPage: $0.start + 1, style: $0.style?.rawValue ?? "", prefix: $0.prefix, first: $0.firstNumber) } }
                }
            }
        }
        .onAppear {
            let r = (try? ctx.doc.pdfFile())?.pageLabelRanges ?? []
            rows = r.isEmpty ? [LabelRangeRow()] : r.map { LabelRangeRow(startPage: $0.start + 1, style: $0.style?.rawValue ?? "", prefix: $0.prefix, first: $0.firstNumber) }
        }
    }
    func run() -> Bool {
        let starts = rows.map(\.startPage)
        guard starts.allSatisfy({ (1...ctx.pageCount).contains($0) }), Set(starts).count == starts.count else {
            error = String(format: L("Each range needs its own first page, from 1 to %d."), ctx.pageCount); return false
        }
        var r = ranges.sorted { $0.start < $1.start }
        if r.first?.start != 0 { r.insert(PDFPageLabelRange(start: 0, style: .decimal), at: 0) }
        let plain = r.count == 1 && r[0].style == .decimal && r[0].prefix.isEmpty && r[0].firstNumber == 1
        ctx.doc.setLabels(plain ? [] : r)
        return true
    }
}

// MARK: blank and duplicate pages (T-A2.49, T-A2.50)

struct FindPagesDialog: View {
    enum Kind { case blank, duplicates }
    let ctx: PageContext
    let kind: Kind
    let close: () -> Void
    @State private var tolerance = 1
    @State private var found: [Int]?
    @State private var groups: [[Int]] = []
    @State private var error = ""
    var tolerances: [Double] { kind == .blank ? [0, 0.002, 0.01] : [0.5, 2, 6] }
    var body: some View {
        DialogFrame(title: kind == .blank ? L("Remove Blank Pages") : L("Find Duplicate Pages"),
                    action: found == nil ? L("Find") : L("Delete"), error: $error, close: close, run: run) {
            Picker(kind == .blank ? L("What counts as blank") : L("How alike"), selection: $tolerance) {
                Text(kind == .blank ? L("Strict: nothing at all") : L("Exactly the same")).tag(0)
                Text(kind == .blank ? L("Normal: a few specks") : L("Nearly the same")).tag(1)
                Text(kind == .blank ? L("Tolerant: light marks and scanner noise") : L("Similar")).tag(2)
            }.pickerStyle(.radioGroup).onChange(of: tolerance) { found = nil }
            if let f = found {
                if f.isEmpty { Text(kind == .blank ? L("No blank pages found.") : L("No duplicate pages found.")) }
                else if kind == .blank { Text(String(format: L("Blank pages: %@"), f.map { String($0 + 1) }.joined(separator: ", "))) }
                else {
                    ForEach(groups, id: \.self) { g in Text(String(format: L("Page %d is repeated on %@"), g[0] + 1, g.dropFirst().map { String($0 + 1) }.joined(separator: ", "))) }
                }
            }
        }
    }
    func run() -> Bool {
        if let f = found {
            guard !f.isEmpty else { return true }
            guard f.count < ctx.pageCount else { error = L("Every page matched; nothing was deleted."); return false }
            ctx.doc.delete(f); return true
        }
        guard let data = ctx.doc.currentData, let doc = PageRender.document(data, password: ctx.doc.password) else { return false }
        if kind == .blank { found = PageRender.blankPages(doc, tolerance: tolerances[tolerance]) }
        else {
            groups = PageRender.duplicateGroups((0..<doc.numberOfPages).map { PageRender.fingerprint(doc, page: $0) }, tolerance: tolerances[tolerance])
            found = groups.flatMap { $0.dropFirst() }.sorted()
        }
        return false
    }
}

// MARK: contents page from bookmarks (T-A2.76)

struct ContentsDialog: View {
    let ctx: PageContext
    let close: () -> Void
    @State private var title = L("Contents")
    @State private var depth = 2
    @State private var atStart = true
    @State private var error = ""
    var body: some View {
        DialogFrame(title: L("Contents Page from Bookmarks"), action: L("Insert"), error: $error, close: close, run: run) {
            TextField(L("Title"), text: $title)
            Stepper(String(format: L("Bookmark levels: %d"), depth), value: $depth, in: 1...6)
            Picker(L("Where"), selection: $atStart) { Text(L("At the start")).tag(true); Text(L("Before the current page")).tag(false) }.pickerStyle(.segmented)
        }
    }
    func run() -> Bool {
        guard let f = try? ctx.doc.pdfFile(), !f.outline.isEmpty else { error = L("This document has no bookmarks to list."); return false }
        let at = atStart ? 0 : ctx.current, t = title, d = depth
        ctx.doc.rebuild(L("Insert Contents Page"), goTo: at) { f, cur in try PageTools.contentsFromBookmarks(f, pages: cur, at: at, depth: d, title: t) }
        return true
    }
}

// MARK: overlay and underlay (T-A2.72)

struct OverlayDialog: View {
    let ctx: PageContext
    let close: () -> Void
    @State private var file: PDFFile?
    @State private var fileName = ""
    @State private var under = false
    @State private var cycle = false
    @State private var sourcePage = 1
    @State private var target = PageTarget(choice: .all)
    @State private var error = ""
    var body: some View {
        DialogFrame(title: L("Overlay Pages"), action: L("Apply"), error: $error, close: close, run: run) {
            HStack {
                Text(file == nil ? L("No file chosen") : fileName).lineLimit(1).truncationMode(.middle)
                Spacer()
                Button(L("Choose PDF…")) {
                    if let u = AppModel.shared.gateway.chooseItems(folders: false, types: [.pdf], multiple: false)?.first, let f = InputOpener.open(u, needOwner: true) {
                        file = f; fileName = u.lastPathComponent
                    }
                }
            }
            Picker(L("Put it"), selection: $under) { Text(L("Over the page (stamp)")).tag(false); Text(L("Under the page (letterhead)")).tag(true) }.pickerStyle(.segmented)
            Picker(L("Use"), selection: $cycle) { Text(L("One page for every page")).tag(false); Text(L("Its pages in turn (1 on 1, 2 on 2…)")).tag(true) }
            if !cycle { Stepper(String(format: L("Its page %d"), sourcePage), value: $sourcePage, in: 1...max(1, file?.pageCount ?? 1)) }
            PageTargetView(target: $target, hasSelection: !ctx.selected.isEmpty)
        }
    }
    func run() -> Bool {
        guard let f = file else { error = L("Choose the PDF to put on the pages."); return false }
        do {
            let pages = Set(try ctx.resolve(target))
            let u = under, c = cycle, sp = sourcePage - 1
            ctx.doc.rebuildWithJob(under ? L("Underlay Pages") : L("Overlay Pages")) { _, cur, job in
                var k = 0
                return try cur.enumerated().map { i, p in
                    guard pages.contains(i) else { return p }
                    defer { k += 1 }
                    let src = c ? k % f.pageCount : min(sp, f.pageCount - 1)
                    return try job.layered(p, with: OutPage(f, src), under: u)
                }
            }
            return true
        } catch { self.error = errorText(error); return false }
    }
}

// MARK: halve pages, tiles (T-A2.34, T-A2.35)

struct HalveDialog: View {
    let ctx: PageContext
    let close: () -> Void
    @State private var target = PageTarget(choice: .all)
    @State private var across = true
    @State private var parts = 2
    @State private var rtl = false
    @State private var error = ""
    var body: some View {
        DialogFrame(title: L("Split Pages into Parts"), action: L("Split"), error: $error, close: close, run: run) {
            PageTargetView(target: $target, hasSelection: !ctx.selected.isEmpty)
            Picker(L("Cut"), selection: $across) { Text(L("Into left and right parts")).tag(true); Text(L("Into top and bottom parts")).tag(false) }.pickerStyle(.radioGroup)
            Stepper(String(format: L("Parts: %d"), parts), value: $parts, in: 2...8)
            if across { Toggle(L("Right part first (right-to-left books)"), isOn: $rtl) }
        }
    }
    func run() -> Bool {
        do {
            let pages = try ctx.resolve(target)
            let a = across, n = parts, r = rtl
            ctx.doc.expand(pages, name: L("Split Pages")) { p in
                let (w, h) = p.displayedSize
                let cuts = (1..<n).map { Double($0) * (a ? w : h) / Double(n) }
                return PageJob.tiles(p, verticalCuts: a ? cuts : [], horizontalCuts: a ? [] : cuts, rightToLeft: r)
            }
            return true
        } catch { self.error = errorText(error); return false }
    }
}

// MARK: pages per sheet, booklet, poster, tall page (T-A2.68–T-A2.71, T-A15.40, T-A15.41)

struct SheetLayoutForm: View {
    @Binding var s: SheetLayout
    var body: some View {
        Picker(L("Make"), selection: $s.mode) {
            Text(L("Pages per sheet")).tag(SheetLayout.Mode.perSheet); Text(L("Booklet")).tag(SheetLayout.Mode.booklet)
            Text(L("Poster")).tag(SheetLayout.Mode.poster); Text(L("One tall page")).tag(SheetLayout.Mode.tallPage)
        }.pickerStyle(.segmented)
        switch s.mode {
        case .perSheet:
            Picker(L("Pages on each sheet"), selection: $s.perSheet) {
                ForEach([2, 3, 4, 6, 8, 9, 12, 16], id: \.self) { Text("\($0)").tag($0) }
                Text(L("Custom")).tag(0)
            }
            if s.perSheet == 0 { HStack { Stepper(String(format: L("Rows: %d"), s.rows), value: $s.rows, in: 1...10); Stepper(String(format: L("Columns: %d"), s.cols), value: $s.cols, in: 1...10) } }
            paperRow
            Picker(L("Order"), selection: $s.order) { Text(L("Across, then down")).tag(PageLayoutMath.Order.rows); Text(L("Down, then across")).tag(PageLayoutMath.Order.columns) }
            Toggle(L("Right to left"), isOn: $s.rightToLeft)
            HStack { TextField(L("Margin (mm)"), value: $s.marginMM, format: .number); TextField(L("Gap (mm)"), value: $s.gapMM, format: .number) }
            Toggle(L("Frame around each page"), isOn: $s.frame)
        case .booklet:
            Picker(L("Sheet"), selection: $s.paper) { ForEach(PaperSize.all) { Text($0.name).tag($0.name) } }
            Text(L("Two pages on each side of a landscape sheet; print on both sides, flipping on the short edge, then fold.")).font(.caption).foregroundColor(.secondary)
            Stepper(s.sheetsPerSignature == 0 ? L("Sheets per booklet: all") : String(format: L("Sheets per booklet: %d"), s.sheetsPerSignature),
                    value: $s.sheetsPerSignature, in: 0...50)
            Toggle(L("Bound on the right (right-to-left)"), isOn: $s.rightToLeft)
        case .poster:
            paperRow
            TextField(L("Size (% of the page)"), value: $s.posterScalePercent, format: .number)
            TextField(L("Overlap (mm)"), value: $s.overlapMM, format: .number)
            Toggle(L("Cut marks"), isOn: $s.cutMarks)
        case .tallPage:
            TextField(L("Gap between pages (mm)"), value: $s.gapMM, format: .number)
        }
    }
    var paperRow: some View {
        HStack {
            Picker(L("Paper"), selection: $s.paper) { ForEach(PaperSize.all) { Text($0.name).tag($0.name) } }
            Picker("", selection: $s.orientation) {
                Text(L("Automatic")).tag(SheetLayout.Orientation.automatic); Text(L("Portrait")).tag(SheetLayout.Orientation.portrait)
                Text(L("Landscape")).tag(SheetLayout.Orientation.landscape)
            }.labelsHidden()
        }
    }
}

struct SheetLayoutDialog: View {
    let ctx: PageContext
    let close: () -> Void
    @State private var s = SheetLayout()
    @State private var newFile = true
    @State private var target = PageTarget(choice: .all)
    @State private var error = ""
    var body: some View {
        DialogFrame(title: L("Pages per Sheet, Booklet and Poster"), action: newFile ? L("Save As…") : L("Apply"), error: $error, close: close, run: run) {
            HStack { Spacer(); PresetMenu(tool: "sheetLayout", value: $s) }
            SheetLayoutForm(s: $s)
            PageTargetView(target: $target, hasSelection: !ctx.selected.isEmpty)
            Picker(L("Result"), selection: $newFile) { Text(L("A new file")).tag(true); Text(L("Change this document")).tag(false) }.pickerStyle(.segmented)
        }
    }
    func run() -> Bool {
        do {
            let pages = try ctx.resolve(target)
            let layout = s
            if newFile {
                let base = (ctx.doc.displayName as NSString).deletingPathExtension
                guard let url = AppModel.shared.gateway.saveLocation(suggestedName: "\(base)-\(layout.mode.rawValue).pdf", types: [.pdf]) else { return false }
                let f = try ctx.doc.pdfFile()
                try PageJob.check(f, name: ctx.doc.displayName, assemble: true)
                let job = PageJob(producer: AppInfo.producer)
                let out = try layout.apply(pages.map { OutPage(f, $0) }, job: job)
                var o = PageJob.Options(); o.primary = f
                try job.write(out, options: o).write(to: url)
                AppModel.shared.gateway.afterSaving([url], open: true)
            } else {
                let set = Set(pages)
                ctx.doc.rebuildWithJob(L("Pages per Sheet")) { _, cur, job in
                    try layout.apply(cur.enumerated().filter { set.contains($0.offset) }.map(\.element), job: job)
                }
            }
            return true
        } catch { self.error = errorText(error); return false }
    }
}

// MARK: select pages (T-A2.5–T-A2.7)

struct SelectPagesDialog: View {
    let ctx: PageContext
    let close: () -> Void
    let select: ([Int]) -> Void
    @State private var expression = ""
    @State private var kinds: Set<PageContentQuery.Kind> = []
    @State private var error = ""
    var body: some View {
        DialogFrame(title: L("Select Pages"), action: L("Select"), error: $error, close: close, run: run) {
            TextField(L("Pages, for example 1-10 and odd, or 3n, or not 5"), text: $expression)
            HStack {
                ForEach(["odd", "even", "first", "last", "and", "or", "not"], id: \.self) { w in
                    Button(w) { expression += (expression.isEmpty || expression.hasSuffix(" ") ? "" : " ") + w + " " }.buttonStyle(.bordered).controlSize(.small)
                }
            }
            Section(L("Or pages with")) {
                ForEach(PageContentQuery.Kind.allCases, id: \.self) { k in
                    Toggle(title(k), isOn: Binding(get: { kinds.contains(k) }, set: { if $0 { kinds.insert(k) } else { kinds.remove(k) } }))
                }
            }
        }
    }
    func title(_ k: PageContentQuery.Kind) -> String {
        switch k {
        case .comments: return L("Comments"); case .links: return L("Links"); case .formFields: return L("Form fields")
        case .bookmarks: return L("Bookmarks pointing at them"); case .images: return L("Pictures"); case .noText: return L("No text (scans or blank pages)")
        }
    }
    func run() -> Bool {
        do {
            var pages = Set<Int>()
            if !expression.trimmingCharacters(in: .whitespaces).isEmpty {
                pages.formUnion(try PageSelection.evaluate(expression, pageCount: ctx.pageCount, current: ctx.current, selected: ctx.selected))
            }
            if !kinds.isEmpty {
                let f = try ctx.doc.pdfFile()
                let texts = kinds.contains(.noText) ? PDFTextReader.pages(ctx.doc.currentData ?? Data(), password: ctx.doc.password) : []
                for k in kinds { pages.formUnion(PageContentQuery.pages(f, kind: k, texts: texts)) }
            }
            select(pages.sorted())
            return true
        } catch { self.error = errorText(error); return false }
    }
}

// MARK: presets (T-A15.25)

/// Save the tool's current settings under a name, apply a saved one, rename, duplicate or delete.
struct PresetMenu<T: Codable>: View {
    let tool: String
    @Binding var value: T
    @State private var revision = 0
    var store: PresetStore { AppModel.shared.presets }
    var names: [String] { _ = revision; return store.names(tool) }
    var body: some View {
        Menu(L("Presets")) {
            ForEach(names, id: \.self) { n in Button(n) { if let v = store.load(T.self, name: n, tool: tool) { value = v } } }
            if !names.isEmpty { Divider() }
            Button(L("Save Settings as Preset…")) {
                if let n = AppModel.shared.gateway.ask(L("Save Preset"), L("Name these settings."), placeholder: L("Preset name")), !n.isEmpty {
                    store.save(value, name: n, tool: tool); revision += 1
                }
            }
            if !names.isEmpty {
                Menu(L("Manage Presets")) {
                    ForEach(names, id: \.self) { n in
                        Menu(n) {
                            Button(L("Rename…")) {
                                if let new = AppModel.shared.gateway.ask(L("Rename Preset"), n, initial: n) { store.rename(n, to: new, tool: tool); revision += 1 }
                            }
                            Button(L("Duplicate")) { store.duplicate(n, tool: tool); revision += 1 }
                            Button(L("Delete")) { store.remove(n, tool: tool); revision += 1 }
                        }
                    }
                }
            }
        }
        .fixedSize()
    }
}
