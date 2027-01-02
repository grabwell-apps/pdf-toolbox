import AppKit
import PDFKit
import UniformTypeIdentifiers
import PDFToolboxCore

/// Mouse, keyboard and drawing for commenting: placing new comments with the armed tool, selecting, moving,
/// resizing and rotating, and the overlay that shows it all while it happens.
extension CommentController {
    func locate(_ event: NSEvent) -> (page: PDFPage, index: Int, point: CGPoint)? {
        guard let pv = pdfView, let d = pv.document else { return nil }
        let p = pv.convert(event.locationInWindow, from: nil)
        guard let page = pv.page(for: p, nearest: false) else { return nil }
        return (page, d.index(for: page), pv.convert(p, to: page))
    }
    /// Screen points → page points at the current zoom.
    var pagePerPoint: Double { 1 / max(0.05, pdfView?.scaleFactor ?? 1) }

    /// The topmost comment under `p` on page `i` (links and form fields aren't comments).
    func hit(_ p: CGPoint, page i: Int) -> Annotation? {
        let tol = 4 * pagePerPoint
        // Inside a selected comment counts as a hit, also inside an unfilled shape (so it can be dragged from anywhere).
        if let s = selected.last(where: { $0.page == i && !$0.isLocked && $0.kind?.isTextMarkup == false && $0.rect.contains(p) }) { return s }
        return onPage(i).reversed().first { $0.isComment && !$0.isHidden && !$0.noView && !$0.isReply && !$0.isStatusReply && $0.hitTest(p, tolerance: tol) }
    }

    // MARK: handles

    func handles(_ a: Annotation) -> [(Handle, CGPoint)] {
        guard editable(a), !a.isLocked, let k = a.kind else { return [] }
        if k.isTextMarkup || k.isIcon || k == .caret { return [] }
        if k.hasPoints {
            var h = a.points.enumerated().map { (Handle.vertex($0.offset), $0.element) }
            if k == .line, a.leaderLength != 0, a.points.count == 2 { h = h.map { $0 } }
            return h
        }
        if k == .freeText, a.callout.count >= 2 {
            var h = boxHandles(a.frame, rotation: 0, rotatable: false)
            h.append((.calloutTip, a.callout[0]))
            if a.callout.count == 3 { h.append((.calloutKnee, a.callout[1])) }
            return h
        }
        let box = k == .ink ? a.rect : a.frame
        return boxHandles(box, rotation: k.isBoxed ? a.rotation : 0, rotatable: k.isBoxed)
    }

    func boxHandles(_ r: CGRect, rotation: Double, rotatable: Bool) -> [(Handle, CGPoint)] {
        let c = CGPoint(x: r.midX, y: r.midY)
        let t = CGAffineTransform(translationX: c.x, y: c.y).rotated(by: rotation * .pi / 180).translatedBy(x: -c.x, y: -c.y)
        var out: [(Handle, CGPoint)] = [
            (.corner(0), CGPoint(x: r.minX, y: r.minY)), (.corner(1), CGPoint(x: r.maxX, y: r.minY)),
            (.corner(2), CGPoint(x: r.maxX, y: r.maxY)), (.corner(3), CGPoint(x: r.minX, y: r.maxY)),
            (.edge(0), CGPoint(x: r.midX, y: r.minY)), (.edge(1), CGPoint(x: r.maxX, y: r.midY)),
            (.edge(2), CGPoint(x: r.midX, y: r.maxY)), (.edge(3), CGPoint(x: r.minX, y: r.midY)),
        ]
        if rotatable { out.append((.rotate, CGPoint(x: r.midX, y: r.maxY + 18 * pagePerPoint))) }
        return out.map { ($0.0, $0.1.applying(t)) }
    }

    func handleHit(_ p: CGPoint, page i: Int) -> (Annotation, Handle)? {
        let r = 6 * pagePerPoint
        for a in selected where a.page == i {
            for (h, q) in handles(a) where hypot(q.x - p.x, q.y - p.y) <= r { return (a, h) }
        }
        return nil
    }

    // MARK: mouse

    /// Returns true when the comment layer took the click (otherwise PDFKit gets it: text selection, links).
    func mouseDown(_ e: NSEvent) -> Bool {
        endTextEdit()
        // An on-screen-only measurement goes at the next click.
        if case .none = drag, !previews.isEmpty { previews = []; refreshOverlays() }
        // A stylus touching the page with the Hand tool switches to the pen (T-A8.34).
        if settings.stylusSwitchesToPen, tool == nil, e.subtype == .tabletPoint, pdfView?.tool == .hand { setTool(.pen) }
        guard let (_, i, raw) = locate(e) else {
            if case .clicks = drag { return true }
            return false
        }
        let p = snap(raw, page: i)
        if case .clicks(let t, let pg, var pts, _) = drag {
            if pg != i { return true }
            if e.clickCount >= 2 { finishClicks(); return true }
            var q = p
            if e.modifierFlags.contains(.shift), let last = pts.last { q = Snapping.angleStep(p, from: last) }
            pts.append(q)
            drag = .clicks(tool: t, page: pg, points: pts, hover: nil)
            refreshOverlays()
            // Angles and three-point circles finish themselves at the third click.
            if [.angle, .radius, .diameter].contains(t), pts.count == 3 { finishClicks() }
            return true
        }
        if calibrating { drag = .calibrate(page: i, start: p, current: p); return true }
        if let t = tool {
            // Not in exclusive mode, a comment under the pointer is picked rather than drawn over (T-A8.3).
            // Count marks go on top of other markups (rooms, areas), so the count tool never picks.
            if !settings.exclusiveMode, !t.usesTextSelection, t != .eraser, t != .count, let h = hit(raw, page: i) {
                return pick(h, e, page: i, point: p)
            }
            if t.usesTextSelection { return false }
            switch t {
            case .pen, .freehandHighlight, .sketch:
                drag = .stroke(tool: t, page: i, points: [p], pressure: [pressure(e)])
            case .eraser:
                drag = .erasing(page: i, points: [raw])
            case _ where t.usesClicks || ((t == .radius || t == .diameter) && e.modifierFlags.contains(.option)):
                drag = .clicks(tool: t, page: i, points: [p], hover: nil)
            default:
                drag = .creating(tool: t, page: i, start: p, current: p)
            }
            refreshOverlays()
            return true
        }
        guard let pv = pdfView, pv.tool == .select || pv.tool == .hand else { return false }
        if let (a, h) = handleHit(raw, page: i) {
            drag = .resizing(page: i, handle: h, start: p, original: a)
            return true
        }
        if let h = hit(raw, page: i) { return pick(h, e, page: i, point: p) }
        if e.modifierFlags.contains(.command) {
            drag = .marquee(page: i, start: raw, current: raw)
            return true
        }
        clearSelection()
        return false
    }

    /// Selects a comment under the pointer (Shift/⌘ add or remove), opens it on double-click, starts a move.
    private func pick(_ h: Annotation, _ e: NSEvent, page i: Int, point p: CGPoint) -> Bool {
        if e.clickCount >= 2 { open(h); return true }
        if e.modifierFlags.contains(.shift) || e.modifierFlags.contains(.command) {
            if selection.contains(h.id) { select(selection.filter { $0 != h.id }) } else { select(selection + [h.id]) }
        } else if !selection.contains(h.id) { select([h.id]) }
        let movable = selected.filter { editable($0) && !$0.isLocked && $0.kind?.isTextMarkup == false && $0.page == i }
        if !movable.isEmpty {
            drag = .moving(page: i, start: p, originals: movable, duplicate: e.modifierFlags.contains(.option), moved: false)
        }
        return true
    }

    func pressure(_ e: NSEvent) -> Double {
        e.subtype == .tabletPoint || e.pressure > 0 && e.pressure < 1 ? Double(e.pressure) : 1
    }

    func mouseDragged(_ e: NSEvent) -> Bool {
        guard let pv = pdfView, let d = pv.document else { return false }
        func pt(_ page: Int) -> CGPoint? {
            guard let pg = d.page(at: page) else { return nil }
            return pv.convert(pv.convert(e.locationInWindow, from: nil), to: pg)
        }
        switch drag {
        case .none, .clicks: return false
        case .creating(let t, let page, let start, _):
            guard var q = pt(page) else { return true }
            q = snap(q, page: page)
            if e.modifierFlags.contains(.shift), [.line, .arrow, .doubleArrow, .distance].contains(t) { q = Snapping.angleStep(q, from: start) }
            drag = .creating(tool: t, page: page, start: start, current: q)
            showMeasureTip(t, [start, q])
        case .stroke(let t, let page, var pts, var pr):
            guard var q = pt(page) else { return true }
            if e.modifierFlags.contains(.shift), let first = pts.first { q = Snapping.angleStep(q, from: first); pts = [first]; pr = [pr.first ?? 1] }
            if let last = pts.last, hypot(q.x - last.x, q.y - last.y) < 0.6 * pagePerPoint { return true }
            pts.append(q); pr.append(pressure(e))
            drag = .stroke(tool: t, page: page, points: pts, pressure: pr)
        case .erasing(let page, var pts):
            guard let q = pt(page) else { return true }
            pts.append(q)
            drag = .erasing(page: page, points: pts)
        case .moving(let page, let start, let originals, let dup, _):
            guard var q = pt(page) else { return true }
            q = snap(q, page: page, moving: originals)
            var dx = q.x - start.x, dy = q.y - start.y
            if e.modifierFlags.contains(.shift) { if abs(dx) > abs(dy) { dy = 0 } else { dx = 0 } }
            previews = originals.map { var a = $0; a.move(dx: dx, dy: dy); return a }
            drag = .moving(page: page, start: start, originals: originals, duplicate: dup, moved: true)
            if !dup { applyVisibility() }
        case .resizing(let page, let h, let start, let a):
            guard var q = pt(page) else { return true }
            q = snap(q, page: page, moving: [a])
            previews = [resized(a, h, from: start, to: q, keepAspect: e.modifierFlags.contains(.shift), fromCentre: e.modifierFlags.contains(.option))]
            applyVisibility()
            if a.measure != nil { showMeasureTip(nil, previews[0].points, annotation: previews[0]) }
        case .marquee(let page, let start, _):
            guard let q = pt(page) else { return true }
            drag = .marquee(page: page, start: start, current: q)
        case .calibrate(let page, let start, _):
            guard var q = pt(page) else { return true }
            if e.modifierFlags.contains(.shift) { q = Snapping.angleStep(q, from: start) }
            drag = .calibrate(page: page, start: start, current: q)
        }
        refreshOverlays()
        return true
    }

    func mouseUp(_ e: NSEvent) -> Bool {
        switch drag {
        case .none, .clicks: return false
        case .creating(let t, let page, let start, let end):
            drag = .none
            create(t, page: page, start: start, end: end)
        case .stroke(let t, let page, let pts, let pr):
            drag = .none
            finishStroke(t, page: page, points: pts, pressure: pr)
        case .erasing(let page, let pts):
            drag = .none
            erase(page: page, along: pts)
        case .moving(_, _, let originals, let dup, let moved):
            drag = .none
            let moves = previews
            previews = []
            if moved, !moves.isEmpty {
                if dup {
                    let copies = moves.map { a -> Annotation in var b = a; b.id = Annotation.newID(); b.ref = nil; b.raw["Popup"] = nil; b.created = Date(); return b }
                    commit(L("Duplicate"), upserts: copies, select: copies.map(\.id))
                } else {
                    commit(originals.count == 1 ? L("Move Comment") : L("Move Comments"), upserts: moves)
                }
            } else { applyVisibility() }
        case .resizing(_, let h, _, _):
            drag = .none
            let r = previews
            previews = []
            if !r.isEmpty { commit(h == .rotate ? L("Rotate Comment") : L("Resize Comment"), upserts: r) } else { applyVisibility() }
        case .marquee(let page, let start, let end):
            drag = .none
            let box = CGRect(x: min(start.x, end.x), y: min(start.y, end.y), width: abs(end.x - start.x), height: abs(end.y - start.y))
            select(onPage(page).filter { $0.isComment && !$0.isReply && !$0.isStatusReply && box.intersects($0.rect) }.map(\.id))
        case .calibrate(let page, let start, let end):
            drag = .none
            calibrating = false
            finishCalibration(page: page, length: hypot(end.x - start.x, end.y - start.y))
        }
        viewer?.showTip("")
        refreshOverlays()
        return true
    }

    /// After PDFKit finished a text selection with a markup tool armed: mark the selected text.
    func didSelectText() {
        guard let t = tool, t.usesTextSelection, t != .textCorrection, let sel = pdfView?.currentSelection, !(sel.string ?? "").isEmpty else { return }
        markup(t, sel)
        pdfView?.clearSelection()
        toolUsed()
    }

    func mouseMoved(_ e: NSEvent) {
        updateTooltip(e)
        if case .clicks(let t, let page, let pts, _) = drag, let (_, i, p) = locate(e), i == page {
            drag = .clicks(tool: t, page: page, points: pts, hover: snap(p, page: i))
            showMeasureTip(t, pts + [p])
            refreshOverlays()
        }
    }

    /// After a comment is made: back to the normal tool unless Keep Selected is on (T-A8.2).
    /// The Count tool stays on for the whole series (Esc ends it); other tools follow "keep tool selected".
    func toolUsed() { if !settings.keepToolSelected, tool != .count { setTool(nil) } }

    // MARK: snapping (T-A8.64)

    func snap(_ p: CGPoint, page i: Int, moving: [Annotation] = []) -> CGPoint {
        let s = settings
        let th = s.snapThreshold * pagePerPoint
        var q = p
        if s.snapToGrid, s.showGrid, let g = Snapping.grid(p, spacing: s.gridSpacing, subdivisions: s.gridSubdivisions, offset: s.gridOffset, threshold: th) { q = g }
        var xs: [Double] = [], ys: [Double] = []
        if s.snapToGuides { xs += guides.xs; ys += guides.ys }
        if s.snapToObjects {
            let ids = Set(moving.map(\.id))
            let l = Snapping.lines(of: onPage(i).filter { $0.isComment && !ids.contains($0.id) }.map(\.rect))
            xs += l.xs; ys += l.ys
        }
        return xs.isEmpty && ys.isEmpty ? q : Snapping.axes(q, xs: xs, ys: ys, threshold: th)
    }

    // MARK: making comments

    func create(_ t: CommentTool, page: Int, start: CGPoint, end: CGPoint) {
        let r = CGRect(x: min(start.x, end.x), y: min(start.y, end.y), width: abs(end.x - start.x), height: abs(end.y - start.y))
        let clicked = r.width < 3 * pagePerPoint && r.height < 3 * pagePerPoint
        var a: Annotation
        switch t {
        case .note:
            a = make(.note, page: page, rect: CGRect(x: start.x - 10, y: start.y - 10, width: 20, height: 20), tool: t)
            a.popupOpen = settings.openPopupOnCreate
            commit(L("Add Note"), upserts: [a], select: [a.id])
            toolUsed()
            if settings.openPopupOnCreate, let made = annotation(a.id) { open(made) }
            return
        case .typewriter, .textBox, .callout:
            let w = clicked ? (t == .typewriter ? 120 : 160) : r.width, h = clicked ? (t == .typewriter ? 18 : 50) : r.height
            var box = CGRect(x: start.x, y: (clicked ? start.y : r.maxY) - h, width: w, height: h)
            if !clicked { box.origin.x = r.minX }
            a = make(.freeText, page: page, rect: box, tool: t)
            if t == .typewriter { a.intent = "FreeTextTypeWriter"; a.color = nil; a.borderColor = nil; a.raw["GPDFFit"] = .bool(true) }
            if t == .callout {
                // The arrow points where the user clicked; the box sits up and to the right.
                let tip = start
                let b = CGRect(x: tip.x + 40, y: tip.y + 30, width: clicked ? 160 : max(60, r.width), height: clicked ? 50 : max(24, r.height))
                a.frame = b
                a.intent = "FreeTextCallout"
                a.callout = [tip, CGPoint(x: b.minX - 14, y: b.midY), CGPoint(x: b.minX, y: b.midY)]
                a.startEnding = settings.style(.callout).startEnding
            }
            a.updateRect()
            toolUsed()
            beginTextEdit(a)
            return
        case .stamp:
            a = stampAnnotation(page: page, at: start, size: clicked ? nil : r.size)
        case .attachment:
            guard let url = AppModel.shared.gateway.chooseItems(folders: false, types: [.item], multiple: false)?.first,
                  let data = try? Data(contentsOf: url) else { return }
            a = make(.fileAttachment, page: page, rect: CGRect(x: start.x - 8, y: start.y - 10, width: 16, height: 20), tool: t)
            a.fileData = data; a.fileName = url.lastPathComponent; a.contents = url.lastPathComponent
        case .sound:
            guard let rec = SoundRecorder.ask() else { return }
            a = make(.sound, page: page, rect: CGRect(x: start.x - 10, y: start.y - 10, width: 20, height: 20), tool: t)
            a.fileData = rec.samples; a.raw["GPDFRate"] = .real(rec.rate)
        case .insertText:
            a = make(.caret, page: page, rect: CGRect(x: start.x - 5, y: start.y - 6, width: 10, height: 12), tool: t)
            guard let text = AppModel.shared.gateway.ask(L("Insert Text"), L("Type the text to insert here."), initial: "", okTitle: L("Add")) else { return }
            a.contents = text
        case .rectangle, .oval, .areaHighlight:
            guard !clicked else { return }
            a = make(t == .oval ? .circle : .square, page: page, rect: r, tool: t)
            if settings.copyEncircledText, t != .areaHighlight { a.contents = encircledText(page: page, in: r) }
        case .star, .triangle, .heart:
            guard !clicked else { return }
            a = make(.polygon, page: page, rect: r, tool: t)
            a.points = Shapes.points(t, in: r)
        case .line, .arrow, .doubleArrow, .distance:
            guard !clicked else { return }
            a = make(.line, page: page, rect: r, tool: t)
            a.points = [start, end]
            if t == .distance { makeMeasure(&a, tool: t) }
        case .count:
            let d = 10.0
            a = make(.circle, page: page, rect: CGRect(x: start.x - d / 2, y: start.y - d / 2, width: d, height: d), tool: t)
            makeMeasure(&a, tool: t)
        case .radius, .diameter:
            guard !clicked else { return }
            let side = max(r.width, r.height)
            a = make(.circle, page: page, rect: CGRect(x: r.minX, y: r.minY, width: side, height: side), tool: t)
            makeMeasure(&a, tool: t)
        case .redactArea, .redactText:
            if clicked { markClickForRedaction(page: page, at: start) } else { markForRedaction(page: page, rects: [r]) }
            return
        case .whiteout:
            if clicked { whiteoutClick(page: page, at: start) } else { whiteout(page: page, rects: [r]) }
            return
        default: return
        }
        a.updateRect()
        if t.isMeasure, !settings.measurementsAsComments { showTemporary(a); return }
        commit(L("Add Comment"), upserts: [a], select: settings.autoSelectNewComment ? [a.id] : selection)
        checkLookalike([a])
        toolUsed()
    }


    func stampAnnotation(page: Int, at p: CGPoint, size: CGSize?) -> Annotation {
        var a: Annotation
        switch stamp {
        case .standard(let id):
            let s = Stamps.all.first { $0.id == id } ?? Stamps.all[0]
            let sz = size ?? Stamps.defaultSize(s)
            a = make(.stamp, page: page, rect: CGRect(x: p.x - sz.width / 2, y: p.y - sz.height / 2, width: sz.width, height: sz.height), tool: .stamp)
            a.icon = Stamps.fileName(s.id); a.color = nil
            if s.dynamic { a.stampDetail = Stamps.detail(name: author, date: Date()) }
            a.contents = s.title
        case .custom(let id):
            let lib = AppModel.shared.stampLibrary
            let e = lib.entries.first { $0.id == id }
            let w = size?.width ?? min(220, e?.width ?? 160), h = size?.height ?? (e.map { w * $0.height / max(1, $0.width) } ?? 50)
            a = make(.stamp, page: page, rect: CGRect(x: p.x - w / 2, y: p.y - h / 2, width: w, height: h), tool: .stamp)
            let s = AppModel.shared.settings.settings
            a.stampPDF = e.flatMap { lib.placed($0, name: author, email: s.comments.identityEmail, organisation: s.comments.identityOrganisation,
                                                 counterFormat: s.comments.stampCounterFormat) }
            a.icon = e.map { "#" + $0.title.replacingOccurrences(of: " ", with: "") } ?? "Custom"
            a.contents = e?.title ?? ""
        case .hand(let id):
            // A hand signature goes on at its usual width (150 pt for a signature, 60 for initials) unless a box is dragged.
            let lib = AppModel.shared.handSignatures
            let e = lib.entries.first { $0.id == id }
            let base = e?.kind == .initials ? 60.0 : e?.kind == .stamp ? 120.0 : 150.0
            let w: Double = size.map { Double($0.width) } ?? base; let h: Double = size.map { Double($0.height) } ?? (e.map { w * $0.height / max(1, $0.width) } ?? 45)
            a = make(.stamp, page: page, rect: CGRect(x: p.x - w / 2, y: p.y - h / 2, width: w, height: h), tool: .stamp)
            a.stampPDF = e.flatMap { lib.data($0) }
            a.icon = e?.kind == .initials ? "#Initials" : e?.kind == .stamp ? "#CompanyStamp" : "#Signature"
            a.subject = e?.kind == .initials ? L("Initials") : e?.kind == .stamp ? L("Company Stamp") : L("Signature")
            // What screen readers say about it (T-A6.6).
            a.contents = author.isEmpty ? a.subject : String(format: e?.kind == .initials ? L("Initials of %@") : e?.kind == .stamp ? L("Stamp of %@") : L("Signature of %@"), author)
            // A one-time signature is forgotten once placed (T-A6.10).
            if let e, e.oneTime == true { try? lib.remove(e.id); DispatchQueue.main.async { [weak self] in self?.setTool(nil) } }
        }
        return a
    }

    func markup(_ t: CommentTool, _ sel: PDFSelection) {
        if t == .redactText { markSelectionForRedaction(sel); return }
        guard let d = pdfView?.document else { return }
        var made: [Annotation] = []
        for page in sel.pages {
            let i = d.index(for: page)
            let lines = sel.selectionsByLine().filter { $0.pages.contains(page) }
            let quads = lines.map { Annotation.quad($0.bounds(for: page)) }.filter { Annotation.quadBounds($0).width > 0.5 }
            guard !quads.isEmpty else { continue }
            let text = lines.compactMap(\.string).joined(separator: " ")
            switch t {
            case .highlight, .underline, .squiggly, .strikeOut:
                let kind: AnnotKind = t == .highlight ? .highlight : t == .underline ? .underline : t == .squiggly ? .squiggly : .strikeOut
                var a = make(kind, page: i, rect: .zero, tool: t)
                a.quads = quads
                if settings.copyMarkedText { a.contents = text }
                a.updateRect()
                made.append(a)
            case .insertText, .replaceText:
                guard let last = quads.last else { continue }
                let lb = Annotation.quadBounds(last)
                let prompt = t == .insertText ? L("Type the text to insert after the selection.") : L("Type the replacement text.")
                guard let text = AppModel.shared.gateway.ask(t.title, prompt, initial: "", okTitle: L("Add")) else { return }
                var caret = make(.caret, page: i, rect: CGRect(x: lb.maxX - lb.height * 0.3, y: lb.minY - lb.height * 0.25, width: lb.height * 0.6, height: lb.height * 0.6), tool: t)
                caret.contents = text
                caret.updateRect()
                made.append(caret)
                if t == .replaceText {
                    var strike = make(.strikeOut, page: i, rect: .zero, tool: t)
                    strike.quads = quads; strike.updateRect()
                    strike.inReplyTo = caret.id; strike.replyType = "Group"
                    made.append(strike)
                }
            default: break
            }
        }
        guard !made.isEmpty else { return }
        commit(t.title, upserts: made, select: settings.autoSelectNewComment ? [made[0].id] : selection)
        checkLookalike(made)
    }

    /// Text Correction (T-A8.15): with text selected, Delete strikes it out, typing or ⌘V replaces it.
    func textCorrectionKey(_ e: NSEvent) -> Bool {
        guard tool == .textCorrection, let sel = pdfView?.currentSelection, !(sel.string ?? "").isEmpty else { return false }
        let chars = e.charactersIgnoringModifiers ?? ""
        if e.keyCode == 51 || e.keyCode == 117 {
            markup(.strikeOut, sel); pdfView?.clearSelection(); toolUsed(); return true
        }
        var typed: String?
        if e.modifierFlags.contains(.command), chars == "v" { typed = NSPasteboard.general.string(forType: .string) ?? "" }
        else if !e.modifierFlags.contains(.command), let c = e.characters, !c.isEmpty, c.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) }) { typed = c }
        else if e.keyCode == 36 { typed = "" }
        guard let start = typed else { return false }
        guard let text = AppModel.shared.gateway.ask(L("Replace Text"), L("Type the replacement text."), initial: start, okTitle: L("Add")) else { return true }
        replaceSelection(sel, with: text)
        pdfView?.clearSelection(); toolUsed()
        return true
    }

    func replaceSelection(_ sel: PDFSelection, with text: String) {
        guard let d = pdfView?.document, let page = sel.pages.last else { return }
        let i = d.index(for: page)
        let lines = sel.selectionsByLine().filter { $0.pages.contains(page) }
        let quads = lines.map { Annotation.quad($0.bounds(for: page)) }
        guard let lb = quads.last.map(Annotation.quadBounds) else { return }
        var caret = make(.caret, page: i, rect: CGRect(x: lb.maxX - lb.height * 0.3, y: lb.minY - lb.height * 0.25, width: lb.height * 0.6, height: lb.height * 0.6), tool: .replaceText)
        caret.contents = text; caret.updateRect()
        var strike = make(.strikeOut, page: i, rect: .zero, tool: .replaceText)
        strike.quads = quads; strike.updateRect(); strike.inReplyTo = caret.id; strike.replyType = "Group"
        commit(L("Replace Text"), upserts: [caret, strike], select: [caret.id])
    }

    func finishStroke(_ t: CommentTool, page: Int, points: [CGPoint], pressure pr: [Double]) {
        guard !points.isEmpty else { return }
        if t == .sketch, let shape = Shapes.recognise(points) {
            var a: Annotation
            switch shape {
            case .rectangle(let r): a = make(.square, page: page, rect: r, tool: .rectangle)
            case .oval(let r): a = make(.circle, page: page, rect: r, tool: .oval)
            case .line(let p, let q): a = make(.line, page: page, rect: .zero, tool: .line); a.points = [p, q]
            }
            a.raw["GPDFRawStroke"] = .array(points.flatMap { [PDFObject.real($0.x), .real($0.y)] })
            a.updateRect()
            commit(L("Add Shape"), upserts: [a], select: [a.id])
            toolUsed()
            return
        }
        let useTool: CommentTool = t == .sketch ? .pen : t
        let variable = settings.style(useTool).pressure && pr.contains { $0 < 0.99 }
        // Strokes drawn within two seconds on the same page join the last drawing.
        if let last = lastInk, last.page == page, Date().timeIntervalSince(last.time) < 2, var a = annotation(last.id), a.kind == .ink, !a.isLocked {
            a.ink.append(points)
            if variable || !a.pressure.isEmpty { while a.pressure.count < a.ink.count - 1 { a.pressure.append([]) }; a.pressure.append(variable ? pr : []) }
            a.updateRect(); a.needsAppearance = true
            commit(L("Draw"), upserts: [a], select: settings.autoSelectNewComment ? [a.id] : selection)
            lastInk = (a.id, page, Date())
        } else {
            var a = make(.ink, page: page, rect: .zero, tool: useTool)
            a.ink = [points]
            if variable { a.pressure = [pr] }
            a.updateRect()
            commit(L("Draw"), upserts: [a], select: settings.autoSelectNewComment ? [a.id] : selection)
            lastInk = (a.id, page, Date())
        }
        if !settings.keepToolSelected { setTool(nil) }
    }

    /// Sketch alternative (T-A8.32): replace a recognised shape with the stroke as drawn.
    func useRawStroke(_ a: Annotation) {
        guard let raw = a.raw["GPDFRawStroke"]?.arrayValue?.compactMap(\.numberValue), raw.count >= 4 else { return }
        var ink = make(.ink, page: a.page, rect: .zero, tool: .pen)
        ink.ink = [stride(from: 0, to: raw.count - 1, by: 2).map { CGPoint(x: raw[$0], y: raw[$0 + 1]) }]
        ink.color = a.color; ink.borderWidth = a.borderWidth
        ink.updateRect()
        commit(L("Use Stroke as Drawn"), upserts: [ink], deletions: [a], select: [ink.id])
    }

    /// Eraser (T-A8.33): removes the parts of freehand drawings the eraser passes over.
    func erase(page: Int, along path: [CGPoint]) {
        let radius = max(1, settings.style(.eraser).width / 2)
        var changed: [Annotation] = [], removed: [Annotation] = []
        for a in onPage(page) where a.kind == .ink && !a.isLocked {
            var strokes: [[CGPoint]] = []
            var touched = false
            for s in a.ink {
                var cur: [CGPoint] = []
                for p in s {
                    if path.contains(where: { hypot($0.x - p.x, $0.y - p.y) <= radius + a.borderWidth / 2 }) {
                        touched = true
                        if cur.count > 1 { strokes.append(cur) }
                        cur = []
                    } else { cur.append(p) }
                }
                if cur.count > 1 { strokes.append(cur) }
            }
            guard touched else { continue }
            if strokes.isEmpty { removed.append(a) } else {
                var b = a; b.ink = strokes; b.pressure = []; b.updateRect(); b.needsAppearance = true; changed.append(b)
            }
        }
        if !changed.isEmpty || !removed.isEmpty { commit(L("Erase"), upserts: changed, deletions: removed) }
    }

    func finishClicks() {
        guard case .clicks(let t, let page, let pts, _) = drag else { return }
        drag = .none
        refreshOverlays()
        let need = (t == .polyline || t == .perimeter) ? 2 : 3
        guard pts.count >= need else { return }
        var a: Annotation
        if t == .radius || t == .diameter {
            guard let c = Takeoff.circle(pts[0], pts[1], pts[2]) else { NSSound.beep(); return }
            a = make(.circle, page: page, rect: CGRect(x: c.centre.x - c.radius, y: c.centre.y - c.radius, width: 2 * c.radius, height: 2 * c.radius), tool: t)
        } else {
            a = make([.polyline, .perimeter, .angle].contains(t) ? .polyLine : .polygon, page: page, rect: .zero, tool: t)
            a.points = pts
        }
        if t == .cloud { a.intent = "PolygonCloud" }
        if t.isMeasure { makeMeasure(&a, tool: t) }
        a.updateRect()
        if t.isMeasure, !settings.measurementsAsComments { showTemporary(a); return }
        if settings.copyEncircledText, a.kind == .polygon, a.measure == nil { a.contents = encircledText(page: page, in: a.rect) }
        commit(L("Add Comment"), upserts: [a], select: settings.autoSelectNewComment ? [a.id] : selection)
        viewer?.showTip("")
        toolUsed()
    }

    // MARK: resizing

    func resized(_ a: Annotation, _ h: Handle, from start: CGPoint, to q: CGPoint, keepAspect: Bool, fromCentre: Bool) -> Annotation {
        var b = a
        switch h {
        case .vertex(let i):
            guard i < b.points.count else { return a }
            var p = q
            if keepAspect, b.points.count == 2 { p = Snapping.angleStep(q, from: b.points[1 - i]) }
            b.points[i] = p
            if b.measure != nil { b.contents = measureText(b) }
        case .calloutTip:
            if !b.callout.isEmpty { b.callout[0] = q }
        case .calloutKnee:
            if b.callout.count >= 2 { b.callout[1] = q }
        case .rotate:
            let c = CGPoint(x: a.frame.midX, y: a.frame.midY)
            var ang = atan2(q.y - c.y, q.x - c.x) * 180 / .pi - 90
            if keepAspect { ang = (ang / 15).rounded() * 15 }
            b.rotation = (ang + 360).truncatingRemainder(dividingBy: 360)
            if abs(b.rotation) < 0.5 || abs(b.rotation - 360) < 0.5 { b.rotation = 0 }
        case .corner, .edge:
            // Work in the box's own (unrotated) space.
            let box = a.kind == .ink ? a.rect : a.frame
            let c = CGPoint(x: box.midX, y: box.midY)
            let rot = a.kind?.isBoxed == true ? a.rotation * .pi / 180 : 0
            let inv = CGAffineTransform(translationX: c.x, y: c.y).rotated(by: -rot).translatedBy(x: -c.x, y: -c.y)
            let lp = q.applying(inv)
            var minX = box.minX, minY = box.minY, maxX = box.maxX, maxY = box.maxY
            switch h {
            case .corner(0): minX = lp.x; minY = lp.y
            case .corner(1): maxX = lp.x; minY = lp.y
            case .corner(2): maxX = lp.x; maxY = lp.y
            case .corner(3): minX = lp.x; maxY = lp.y
            case .edge(0): minY = lp.y
            case .edge(1): maxX = lp.x
            case .edge(2): maxY = lp.y
            case .edge(3): minX = lp.x
            default: break
            }
            var r = CGRect(x: min(minX, maxX), y: min(minY, maxY), width: max(2, abs(maxX - minX)), height: max(2, abs(maxY - minY)))
            if keepAspect, case .corner = h, box.width > 0, box.height > 0 {
                let s = max(r.width / box.width, r.height / box.height)
                let w = box.width * s, hh = box.height * s
                let anchorX = (h == .corner(0) || h == .corner(3)) ? box.maxX : box.minX
                let anchorY = (h == .corner(0) || h == .corner(1)) ? box.maxY : box.minY
                r = CGRect(x: anchorX == box.maxX ? anchorX - w : anchorX, y: anchorY == box.maxY ? anchorY - hh : anchorY, width: w, height: hh)
            }
            if fromCentre { r = CGRect(x: c.x - r.width / 2 - (r.midX - c.x) * 0, y: c.y - r.height / 2, width: r.width, height: r.height) }
            if a.kind == .ink || a.kind == .polygon || a.kind == .polyLine || a.kind == .line {
                let sx = r.width / max(box.width, 0.01), sy = r.height / max(box.height, 0.01)
                let t = CGAffineTransform(translationX: r.minX, y: r.minY).scaledBy(x: sx, y: sy).translatedBy(x: -box.minX, y: -box.minY)
                b.ink = b.ink.map { $0.map { $0.applying(t) } }
                b.points = b.points.map { $0.applying(t) }
                b.borderWidth = a.borderWidth
            } else {
                // Keep the centre's drift so the opposite side stays put after rotation.
                let newC = CGPoint(x: r.midX, y: r.midY).applying(CGAffineTransform(translationX: c.x, y: c.y).rotated(by: rot).translatedBy(x: -c.x, y: -c.y))
                b.frame = CGRect(x: newC.x - r.width / 2, y: newC.y - r.height / 2, width: r.width, height: r.height)
                if b.kind == .freeText, b.callout.count >= 2 {
                    let knee = b.callout.count == 3 ? 1 : 0
                    b.callout[b.callout.count - 1] = CGPoint(x: b.frame.minX, y: b.frame.midY)
                    if knee == 1 { b.callout[1] = CGPoint(x: b.frame.minX - 14, y: b.frame.midY) }
                }
            }
        }
        b.updateRect()
        b.needsAppearance = true
        return b
    }

    // MARK: keyboard

    func keyDown(_ e: NSEvent) -> Bool {
        if textCorrectionKey(e) { return true }
        switch e.keyCode {
        case 53: // Esc
            if case .clicks = drag { drag = .none; refreshOverlays(); viewer?.showTip(""); return true }
            if calibrating { calibrating = false; cancelDrag(); return true }
            if tool != nil { setTool(nil); return true }
            if !selection.isEmpty { clearSelection(); return true }
            return false
        case 36, 76: // Return
            if case .clicks = drag { finishClicks(); return true }
            if let a = selected.first, selection.count == 1 { open(a); return true }
            return false
        case 51, 117: // Delete
            guard !selection.isEmpty else { return false }
            deleteSelected(); return true
        case 48: // Tab: next or previous comment
            let next = commentList.neighbour(of: selection.first, forward: !e.modifierFlags.contains(.shift), filter: list.filter)
            if let n = next { select([n.id], scrollTo: true); return true }
            return false
        case 123, 124, 125, 126:
            guard !selection.isEmpty else { return false }
            let m = e.modifierFlags
            let step = m.contains(.shift) && m.contains(.control) ? settings.nudgeMicro : m.contains(.shift) ? settings.nudgeSuper : settings.nudge
            let unit = Measurement.pointsPerUnit(settings.units)
            let d = step * (settings.units == "pt" ? 1 : unit)
            switch e.keyCode {
            case 123: nudge(dx: -d, dy: 0)
            case 124: nudge(dx: d, dy: 0)
            case 125: nudge(dx: 0, dy: -d)
            default: nudge(dx: 0, dy: d)
            }
            return true
        default: return false
        }
    }

    // MARK: open (double-click)

    func open(_ a: Annotation) {
        if a.kind == .freeText { beginTextEdit(a); return }
        if a.kind == .fileAttachment { saveAttachment(a); return }
        if a.kind == .sound { SoundRecorder.play(a, file: try? doc?.pdfFile()); return }
        NoteEditor.show(for: a, controller: self)
    }

    func saveAttachment(_ a: Annotation) {
        guard let f = try? doc?.pdfFile(), let fs = f.dict(a.raw["FS"]), let ef = f.dict(fs["EF"]), let s = ef["UF"] ?? ef["F"],
              let data = try? f.streamData(s) else { NSSound.beep(); return }
        guard let url = AppModel.shared.gateway.saveLocation(suggestedName: a.fileName ?? "attachment", types: [.item]) else { return }
        do { try data.write(to: url); AppModel.shared.gateway.afterSaving([url], open: false) }
        catch { AppModel.shared.gateway.alert(L("The file couldn’t be saved"), "\(error)", style: .warning) }
    }

    // MARK: measuring

    func startCalibration() {
        setTool(nil)
        calibrating = true
        viewer?.showTip(L("Drag along a distance you know, then type its real length."))
    }

    func finishCalibration(page: Int, length: Double) {
        guard length > 1 else { return }
        guard let answer = AppModel.shared.gateway.ask(L("Calibrate Scale"), String(format: L("The line is %@ on paper. How long is it really? Type a number and a unit, e.g. “12.5 ft”."),
                                                                                      Measurement.format(length / 72, scale: MeasureScale(unit: "in"))),
                                                       placeholder: "10 m", initial: "", okTitle: L("Set Scale")) else { return }
        let parts = answer.split(separator: " ")
        guard let v = parts.first.flatMap({ Double($0.replacingOccurrences(of: ",", with: ".")) }), v > 0 else { return }
        let unit = parts.count > 1 ? String(parts[1]) : settings.scale.unit
        let s = Measurement.calibrate(points: length, real: v, unit: unit, precision: settings.scale.precision)
        updateSettings { $0.scale = s; if !$0.savedScales.contains(s) { $0.savedScales.append(s) } }
    }
}

/// Shapes the shape tools and the sketch tool make.
enum Shapes {
    static func points(_ t: CommentTool, in r: CGRect) -> [CGPoint] {
        switch t {
        case .triangle: return [CGPoint(x: r.minX, y: r.minY), CGPoint(x: r.maxX, y: r.minY), CGPoint(x: r.midX, y: r.maxY)]
        case .star:
            return (0..<10).map { i in
                let rad = i % 2 == 0 ? 1.0 : 0.4
                let a = Double.pi / 2 + Double(i) * .pi / 5
                return CGPoint(x: r.midX + r.width / 2 * rad * cos(a), y: r.midY + r.height / 2 * rad * sin(a))
            }
        case .heart:
            return (0..<48).map { i in
                let t = Double(i) / 48 * 2 * .pi
                let x = 16 * pow(sin(t), 3), y = 13 * cos(t) - 5 * cos(2 * t) - 2 * cos(3 * t) - cos(4 * t)
                return CGPoint(x: r.midX + x / 34 * r.width, y: r.midY + (y + 3) / 32 * r.height)
            }
        default: return []
        }
    }

    enum Recognised { case rectangle(CGRect), oval(CGRect), line(CGPoint, CGPoint) }

    /// Turns a rough stroke into a clean shape when it is clearly one (T-A8.32); nil = keep it as drawn.
    static func recognise(_ pts: [CGPoint]) -> Recognised? {
        guard pts.count >= 4, let f = pts.first, let l = pts.last else { return nil }
        let box = Annotation.quadBounds(pts)
        let size = max(box.width, box.height)
        guard size > 12 else { return nil }
        // Straight line: every point close to the line from first to last.
        let len = hypot(l.x - f.x, l.y - f.y)
        if len > size * 0.8 {
            let dev = pts.map { Annotation.distance($0, f, l) }.max() ?? 0
            if dev < len * 0.06 { return .line(f, l) }
        }
        // Closed shapes: ends meet.
        guard hypot(l.x - f.x, l.y - f.y) < size * 0.25 else { return nil }
        let c = CGPoint(x: box.midX, y: box.midY)
        let ovalErr = pts.map { p -> Double in
            let dx = (p.x - c.x) / max(box.width / 2, 1), dy = (p.y - c.y) / max(box.height / 2, 1)
            return abs(hypot(dx, dy) - 1)
        }.reduce(0, +) / Double(pts.count)
        let rectErr = pts.map { p -> Double in
            min(abs(p.x - box.minX), abs(p.x - box.maxX), abs(p.y - box.minY), abs(p.y - box.maxY)) / size
        }.reduce(0, +) / Double(pts.count)
        if rectErr < 0.05, rectErr * 2 < ovalErr { return .rectangle(box) }
        if ovalErr < 0.12 { return .oval(box) }
        if rectErr < 0.07 { return .rectangle(box) }
        return nil
    }
}
