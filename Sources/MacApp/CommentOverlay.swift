import AppKit
import PDFKit
import PDFToolboxCore

/// What the commenting layer draws over a page: grid, guides, the selection with its handles, comments being moved
/// (drawn from their real look), shapes being drawn, and thin outlines (View > Thin Lines).
extension CommentController {
    func drawOverlay(for page: PDFPage, in ctx: CGContext, transform t: CGAffineTransform, viewBounds: CGRect) {
        guard let d = page.document else { return }
        let i = d.index(for: page)
        let s = settings
        let scale = hypot(t.a, t.b)   // view points per page point
        ctx.saveGState()
        defer { ctx.restoreGState() }

        if s.showGrid { drawGrid(page, ctx, t, s) }
        if !guides.xs.isEmpty || !guides.ys.isEmpty {
            let b = page.bounds(for: .mediaBox)
            ctx.setStrokeColor(NSColor.systemTeal.cgColor); ctx.setLineWidth(1); ctx.setLineDash(phase: 0, lengths: [])
            for x in guides.xs { ctx.move(to: CGPoint(x: x, y: b.minY).applying(t)); ctx.addLine(to: CGPoint(x: x, y: b.maxY).applying(t)) }
            for y in guides.ys { ctx.move(to: CGPoint(x: b.minX, y: y).applying(t)); ctx.addLine(to: CGPoint(x: b.maxX, y: y).applying(t)) }
            ctx.strokePath()
        }

        // Thin Lines view (T-A8.67): shapes and drawings as one-pixel outlines (their own look is hidden).
        if s.thinLines {
            ctx.setLineWidth(1); ctx.setLineDash(phase: 0, lengths: [])
            for a in onPage(i) where commentsShown && [.square, .circle, .line, .polygon, .polyLine, .ink].contains(a.kind) && !a.isHidden {
                ctx.setStrokeColor((a.color ?? a.interior ?? .red).cg)
                ctx.addPath(outline(a, t)); ctx.strokePath()
            }
        }

        // Comments being moved or resized, drawn from their own appearance.
        for a in previews where a.page == i { drawAppearance(a, ctx, t) }

        // Selection.
        let sel = (previews.isEmpty ? selected : previews.filter { selection.contains($0.id) || isDuplicating })
        for a in sel where a.page == i {
            ctx.setStrokeColor(NSColor.controlAccentColor.cgColor); ctx.setLineWidth(1)
            ctx.setLineDash(phase: 0, lengths: [3, 2])
            if let k = a.kind, k.isTextMarkup {
                for q in a.quads { ctx.stroke(Annotation.quadBounds(q).applying(t).insetBy(dx: -1, dy: -1)) }
            } else if let k = a.kind, k.hasPoints {
                ctx.addPath(outline(a, t)); ctx.strokePath()
            } else {
                let box = a.kind == .ink ? a.rect : a.frame
                let corners = Annotation.corners(box, rotation: a.kind?.isBoxed == true ? a.rotation : 0).map { $0.applying(t) }
                ctx.addLines(between: corners); ctx.closePath(); ctx.strokePath()
            }
            ctx.setLineDash(phase: 0, lengths: [])
            let hs = handles(a)
            if let rot = hs.first(where: { $0.0 == .rotate }) {
                let top = hs.first { $0.0 == .edge(2) }!.1
                ctx.move(to: top.applying(t)); ctx.addLine(to: rot.1.applying(t)); ctx.strokePath()
            }
            for (h, p) in hs {
                let v = p.applying(t)
                let r = CGRect(x: v.x - 4, y: v.y - 4, width: 8, height: 8)
                ctx.setFillColor(h == .rotate ? NSColor.systemGreen.cgColor : NSColor.white.cgColor)
                ctx.setStrokeColor(NSColor.controlAccentColor.cgColor)
                if h == .rotate || h == .calloutTip || h == .calloutKnee { ctx.fillEllipse(in: r); ctx.strokeEllipse(in: r) }
                else { ctx.fill(r); ctx.stroke(r) }
            }
            if a.isLocked {
                let v = CGPoint(x: a.rect.maxX, y: a.rect.maxY).applying(t)
                let lock = NSAttributedString(string: "🔒", attributes: [.font: NSFont.systemFont(ofSize: 10)])
                lock.draw(at: NSPoint(x: v.x + 2, y: v.y - 2))
            }
        }

        // Shapes being drawn.
        ctx.setStrokeColor(NSColor.controlAccentColor.cgColor); ctx.setLineWidth(1)
        switch drag {
        case .creating(let tool, let page, let a, let b) where page == i:
            let st = s.style(tool)
            ctx.setStrokeColor((st.color ?? st.borderColor ?? .blue).cg)
            ctx.setLineWidth(max(1, st.width * scale))
            ctx.setLineDash(phase: 0, lengths: [4, 3])
            let r = CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(b.x - a.x), height: abs(b.y - a.y))
            switch tool {
            case .oval: ctx.addEllipse(in: r.applying(t))
            case .radius, .diameter:
                let side = max(r.width, r.height)
                ctx.addEllipse(in: CGRect(x: r.minX, y: r.minY, width: side, height: side).applying(t))
            case .line, .arrow, .doubleArrow, .distance: ctx.move(to: a.applying(t)); ctx.addLine(to: b.applying(t))
            case .star, .triangle, .heart: ctx.addLines(between: Shapes.points(tool, in: r).map { $0.applying(t) }); ctx.closePath()
            default: ctx.addRect(r.applying(t))
            }
            ctx.strokePath()
        case .stroke(let tool, let page, let pts, _) where page == i:
            let st = s.style(tool == .sketch ? .pen : tool)
            ctx.setStrokeColor((st.color ?? .blue).cg.copy(alpha: tool == .freehandHighlight ? 0.5 : 1) ?? NSColor.blue.cgColor)
            ctx.setLineWidth(max(1, st.width * scale)); ctx.setLineCap(.round); ctx.setLineJoin(.round)
            ctx.addLines(between: pts.map { $0.applying(t) }); ctx.strokePath()
        case .erasing(let page, let pts) where page == i:
            let r = s.style(.eraser).width / 2 * scale
            ctx.setFillColor(NSColor.systemPink.withAlphaComponent(0.25).cgColor)
            for p in pts.suffix(30) { let v = p.applying(t); ctx.fillEllipse(in: CGRect(x: v.x - r, y: v.y - r, width: 2 * r, height: 2 * r)) }
        case .clicks(let tool, let page, let pts, let hover) where page == i:
            let st = s.style(tool)
            ctx.setStrokeColor((st.color ?? .red).cg); ctx.setLineWidth(max(1, st.width * scale)); ctx.setLineDash(phase: 0, lengths: [4, 3])
            var all = pts; if let h = hover { all.append(h) }
            ctx.addLines(between: all.map { $0.applying(t) })
            if [.polygon, .cloud, .area, .volume].contains(tool), all.count > 2 { ctx.closePath() }
            ctx.strokePath()
            if tool == .radius || tool == .diameter, all.count >= 3, let c = Takeoff.circle(all[0], all[1], all[2]) {
                ctx.addEllipse(in: CGRect(x: c.centre.x - c.radius, y: c.centre.y - c.radius, width: 2 * c.radius, height: 2 * c.radius).applying(t)); ctx.strokePath()
            }
            ctx.setFillColor(NSColor.white.cgColor)
            for p in pts { let v = p.applying(t); ctx.fillEllipse(in: CGRect(x: v.x - 3, y: v.y - 3, width: 6, height: 6)); ctx.strokeEllipse(in: CGRect(x: v.x - 3, y: v.y - 3, width: 6, height: 6)) }
        case .marquee(let page, let a, let b) where page == i:
            let r = CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(b.x - a.x), height: abs(b.y - a.y)).applying(t)
            ctx.setFillColor(NSColor.controlAccentColor.withAlphaComponent(0.1).cgColor); ctx.fill(r)
            ctx.setLineDash(phase: 0, lengths: [3, 2]); ctx.stroke(r)
        case .calibrate(let page, let a, let b) where page == i:
            ctx.setStrokeColor(NSColor.systemOrange.cgColor); ctx.setLineWidth(2)
            ctx.move(to: a.applying(t)); ctx.addLine(to: b.applying(t)); ctx.strokePath()
        default: break
        }
        drawLiveSize(page: i, ctx, t)
    }

    /// The size of a measurement being drawn, in the measuring unit, next to the pointer (T-A8.302).
    func drawLiveSize(page i: Int, _ ctx: CGContext, _ t: CGAffineTransform) {
        var live: (CommentTool, [CGPoint])?
        switch drag {
        case .creating(let tool, let p, let a, let b) where p == i && tool.isMeasure: live = (tool, [a, b])
        case .clicks(let tool, let p, let pts, let hover) where p == i && tool.isMeasure: live = (tool, pts + (hover.map { [$0] } ?? []))
        default: break
        }
        guard let (tool, pts) = live, let last = pts.last, let a = draft(tool, page: i, points: pts) else { return }
        let text = Takeoff.caption(a, viewports: viewports(i))
        guard !text.isEmpty else { return }
        let attr = NSAttributedString(string: text, attributes: [.font: NSFont.systemFont(ofSize: 11, weight: .medium), .foregroundColor: NSColor.white])
        let line = CTLineCreateWithAttributedString(attr)
        let w = CTLineGetTypographicBounds(line, nil, nil, nil)
        let v = last.applying(t)
        let flipped = t.d < 0
        let box = CGRect(x: v.x + 10, y: flipped ? v.y - 26 : v.y + 10, width: w + 10, height: 16)
        ctx.saveGState()
        ctx.setLineDash(phase: 0, lengths: [])
        ctx.setFillColor(NSColor.black.withAlphaComponent(0.72).cgColor)
        ctx.addPath(CGPath(roundedRect: box, cornerWidth: 4, cornerHeight: 4, transform: nil)); ctx.fillPath()
        ctx.textMatrix = CGAffineTransform(scaleX: 1, y: flipped ? -1 : 1)
        ctx.textPosition = CGPoint(x: box.minX + 5, y: flipped ? box.maxY - 4 : box.minY + 4)
        CTLineDraw(line, ctx)
        ctx.restoreGState()
    }

    var isDuplicating: Bool { if case .moving(_, _, _, true, _) = drag { return true }; return false }

    func drawGrid(_ page: PDFPage, _ ctx: CGContext, _ t: CGAffineTransform, _ s: CommentSettings) {
        let b = page.bounds(for: .mediaBox)
        let step = s.gridSpacing / Double(max(1, s.gridSubdivisions))
        guard step > 0, b.width / step < 2000 else { return }
        ctx.setLineDash(phase: 0, lengths: [])
        var k = 0
        var x = b.minX + s.gridOffset.x.truncatingRemainder(dividingBy: s.gridSpacing)
        while x <= b.maxX {
            ctx.setStrokeColor(s.gridColour.cg.copy(alpha: k % max(1, s.gridSubdivisions) == 0 ? 0.55 : 0.2)!)
            ctx.setLineWidth(k % max(1, s.gridSubdivisions) == 0 ? 0.8 : 0.4)
            ctx.move(to: CGPoint(x: x, y: b.minY).applying(t)); ctx.addLine(to: CGPoint(x: x, y: b.maxY).applying(t)); ctx.strokePath()
            x += step; k += 1
        }
        k = 0
        var y = b.minY + s.gridOffset.y.truncatingRemainder(dividingBy: s.gridSpacing)
        while y <= b.maxY {
            ctx.setStrokeColor(s.gridColour.cg.copy(alpha: k % max(1, s.gridSubdivisions) == 0 ? 0.55 : 0.2)!)
            ctx.setLineWidth(k % max(1, s.gridSubdivisions) == 0 ? 0.8 : 0.4)
            ctx.move(to: CGPoint(x: b.minX, y: y).applying(t)); ctx.addLine(to: CGPoint(x: b.maxX, y: y).applying(t)); ctx.strokePath()
            y += step; k += 1
        }
    }

    /// A comment's outline in view space (selection, thin lines).
    func outline(_ a: Annotation, _ t: CGAffineTransform) -> CGPath {
        let p = CGMutablePath()
        switch a.kind {
        case .line?, .polyLine?: p.addLines(between: a.points.map { $0.applying(t) })
        case .polygon?: p.addLines(between: a.points.map { $0.applying(t) }); p.closeSubpath()
        case .ink?: for s in a.ink { p.addLines(between: s.map { $0.applying(t) }) }
        case .circle?: p.addEllipse(in: a.frame, transform: t)
        default: p.addLines(between: Annotation.corners(a.frame, rotation: a.rotation).map { $0.applying(t) }); p.closeSubpath()
        }
        return p
    }

    /// Draws a comment from the appearance our writer would give it (live preview while moving or resizing).
    func drawAppearance(_ a: Annotation, _ ctx: CGContext, _ t: CGAffineTransform) {
        guard let r = AppearanceBuilder.build(a), let prov = CGDataProvider(data: r.pdf as CFData),
              let doc = CGPDFDocument(prov), let page = doc.page(at: 1) else { return }
        ctx.saveGState()
        ctx.concatenate(t)
        ctx.concatenate(r.matrix)
        ctx.clip(to: r.bbox)
        ctx.drawPDFPage(page)
        ctx.restoreGState()
    }

    // MARK: context menu (T-A8.51)

    func menu(for e: NSEvent) -> NSMenu? {
        guard let (_, i, p) = locate(e), let a = hit(p, page: i) else { return nil }
        if !selection.contains(a.id) { select([a.id]) }
        let m = NSMenu()
        func add(_ title: String, _ action: Selector, _ obj: Any? = nil, enabled: Bool = true) -> NSMenuItem {
            let it = m.addItem(withTitle: title, action: enabled ? action : nil, keyEquivalent: "")
            it.target = self; it.representedObject = obj
            return it
        }
        _ = add(a.kind == .freeText ? L("Edit Text") : L("Open Note"), #selector(menuOpen(_:)), a.id)
        _ = add(L("Reply…"), #selector(menuReply(_:)), a.id)
        let status = NSMenuItem(title: L("Set Status"), action: nil, keyEquivalent: "")
        let sm = NSMenu()
        for st in CommentList.reviewStates {
            let it = sm.addItem(withTitle: L(st), action: #selector(menuStatus(_:)), keyEquivalent: ""); it.target = self; it.representedObject = st
            it.state = commentList.status(a) == st ? .on : .off
        }
        status.submenu = sm; m.addItem(status)
        let check = add(L("Mark with Checkmark"), #selector(menuCheck(_:)), a.id)
        check.state = commentList.isChecked(a) ? .on : .off
        m.addItem(.separator())
        _ = add(L("Cut"), #selector(menuCut(_:)))
        _ = add(L("Copy"), #selector(menuCopy(_:)))
        _ = add(L("Duplicate"), #selector(menuDuplicate(_:)))
        _ = add(L("Delete"), #selector(menuDelete(_:)))
        m.addItem(.separator())
        let arrangeItem = NSMenuItem(title: L("Arrange"), action: nil, keyEquivalent: ""); let am = NSMenu()
        for (title, o) in [(L("Bring to Front"), CommentOrder.Move.front), (L("Bring Forward"), .forward), (L("Send Backward"), .backward), (L("Send to Back"), .back)] {
            let it = am.addItem(withTitle: title, action: #selector(menuArrange(_:)), keyEquivalent: ""); it.target = self; it.representedObject = o
        }
        arrangeItem.submenu = am; m.addItem(arrangeItem)
        if selection.count > 1 {
            let alignItem = NSMenuItem(title: L("Align"), action: nil, keyEquivalent: ""); let al = NSMenu()
            for x in Arrange.Align.allCases {
                let it = al.addItem(withTitle: L(x.rawValue.capitalized), action: #selector(menuAlign(_:)), keyEquivalent: ""); it.target = self; it.representedObject = x.rawValue
            }
            al.addItem(.separator())
            let dh = al.addItem(withTitle: L("Distribute Horizontally"), action: #selector(menuDistribute(_:)), keyEquivalent: ""); dh.target = self; dh.tag = 1
            let dv = al.addItem(withTitle: L("Distribute Vertically"), action: #selector(menuDistribute(_:)), keyEquivalent: ""); dv.target = self; dv.tag = 0
            alignItem.submenu = al; m.addItem(alignItem)
        }
        let rot = NSMenuItem(title: L("Rotate and Flip"), action: nil, keyEquivalent: ""); let rm = NSMenu()
        for (title, tag) in [(L("Rotate 90° Left"), 90), (L("Rotate 90° Right"), -90), (L("Rotate 180°"), 180), (L("Flip Horizontal"), 1), (L("Flip Vertical"), 2)] {
            let it = rm.addItem(withTitle: title, action: #selector(menuRotate(_:)), keyEquivalent: ""); it.target = self; it.tag = tag
        }
        rot.submenu = rm; m.addItem(rot)
        let lock = add(a.isLocked ? L("Unlock") : L("Lock"), #selector(menuLock(_:)), a.id)
        lock.state = a.isLocked ? .on : .off
        if a.kind == .freeText { _ = add(L("Fit Box to Text"), #selector(menuFit(_:))) }
        if a.raw["GPDFRawStroke"] != nil { _ = add(L("Use Stroke as Drawn"), #selector(menuRawStroke(_:)), a.id) }
        if a.kind == .fileAttachment { _ = add(L("Save Attached File…"), #selector(menuSaveAttachment(_:)), a.id) }
        extraMenuItems(a, at: p, page: i, into: m)
        m.addItem(.separator())
        _ = add(L("Copy Style"), #selector(menuCopyStyle(_:)))
        _ = add(L("Apply Copied Style"), #selector(menuApplyStyle(_:)), enabled: copiedStyle != nil)
        _ = add(L("Make Current Properties Default"), #selector(menuMakeDefault(_:)))
        m.addItem(.separator())
        _ = add(L("Flatten"), #selector(menuFlatten(_:)))
        _ = add(L("Properties…"), #selector(menuProperties(_:)))
        return m
    }

    @objc func menuOpen(_ i: NSMenuItem) { if let id = i.representedObject as? String, let a = annotation(id) { open(a) } }
    @objc func menuReply(_ i: NSMenuItem) {
        guard let id = i.representedObject as? String, let a = annotation(id) else { return }
        NoteEditor.show(for: a, controller: self, focusReply: true)
    }
    @objc func menuStatus(_ i: NSMenuItem) { if let s = i.representedObject as? String { setStatus(s) } }
    @objc func menuCheck(_ i: NSMenuItem) { if let id = i.representedObject as? String, let a = annotation(id) { toggleChecked(a) } }
    @objc func menuCut(_ i: NSMenuItem) { cutSelected() }
    @objc func menuCopy(_ i: NSMenuItem) { copySelected() }
    @objc func menuDuplicate(_ i: NSMenuItem) { duplicateSelected() }
    @objc func menuDelete(_ i: NSMenuItem) { deleteSelected() }
    @objc func menuArrange(_ i: NSMenuItem) { if let o = i.representedObject as? CommentOrder.Move { arrange(o) } }
    @objc func menuAlign(_ i: NSMenuItem) {
        if let r = i.representedObject as? String, let a = Arrange.Align(rawValue: r) { align(a, to: .selection) }
    }
    @objc func menuDistribute(_ i: NSMenuItem) { distribute(horizontally: i.tag == 1) }
    @objc func menuRotate(_ i: NSMenuItem) {
        switch i.tag { case 1: flip(horizontally: true); case 2: flip(horizontally: false); default: rotate(by: Double(i.tag)) }
    }
    @objc func menuLock(_ i: NSMenuItem) { if let id = i.representedObject as? String, let a = annotation(id) { setLocked(!a.isLocked) } }
    @objc func menuFit(_ i: NSMenuItem) { fitToText() }
    @objc func menuRawStroke(_ i: NSMenuItem) { if let id = i.representedObject as? String, let a = annotation(id) { useRawStroke(a) } }
    @objc func menuSaveAttachment(_ i: NSMenuItem) { if let id = i.representedObject as? String, let a = annotation(id) { saveAttachment(a) } }
    @objc func menuCopyStyle(_ i: NSMenuItem) { copyStyle() }
    @objc func menuApplyStyle(_ i: NSMenuItem) { applyCopiedStyle() }
    @objc func menuMakeDefault(_ i: NSMenuItem) { makeDefault() }
    @objc func menuFlatten(_ i: NSMenuItem) { flattenSelected() }
    @objc func menuProperties(_ i: NSMenuItem) { InspectorPanel.show(self) }

    // MARK: cursor

    var cursor: NSCursor? {
        if calibrating { return .crosshair }
        guard let t = tool else { return nil }
        return t.usesTextSelection ? .iBeam : .crosshair
    }
}
