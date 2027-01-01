import AppKit
import PDFKit
import PDFToolboxCore

/// Measuring in one document window (M4 distance, perimeter and area; M15 volume, count, angle, radius, diameter,
/// viewports and takeoff properties). What every measuring tool does when it makes a comment, and the readout
/// shown over the page while drawing.
extension CommentController {
    /// The scaled areas stored on a page (read once per change of the file's bytes).
    func viewports(_ page: Int) -> [Viewport] {
        let version = doc?.dataVersion ?? -1
        if viewportCache.version != version { viewportCache = (version, [:]) }
        if let v = viewportCache.pages[page] { return v }
        let v = (try? doc?.pdfFile()).map { Viewports.read($0, page: page) } ?? []
        viewportCache.pages[page] = v
        return v
    }

    /// The scale a point on a page measures at: the viewport holding it, else the scale chosen in Measure settings.
    func scale(page: Int, at p: CGPoint) -> (scale: MeasureScale, viewport: Viewport?) {
        if let v = viewports(page).last(where: { $0.rect.contains(p) && $0.geo == nil }) { return (v.scale, v) }
        return (settings.scale, nil)
    }

    /// The text a measurement shows: the takeoff caption, or the M4 label for plain measurements.
    func measureText(_ a: Annotation) -> String {
        a.takeoff != nil ? Takeoff.caption(a, viewports: viewports(a.page)) : Measurement.label(a)
    }

    /// Turns a new shape into a measurement for the tool that drew it.
    func makeMeasure(_ a: inout Annotation, tool t: CommentTool) {
        switch a.kind {
        case .line?: a.intent = "LineDimension"; a.leaderLength = 0
        case .polyLine?: a.intent = t == .angle ? "PolyLineAngle" : "PolyLineDimension"
        case .polygon?: a.intent = "PolygonDimension"
        default: break
        }
        a.measure = scale(page: a.page, at: Takeoff.centre(a)).scale
        a.showCaption = a.kind == .line
        // The M4 tools keep their plain measure data unless a depth is set; the M15 tools always carry takeoff data.
        let plain: Set<CommentTool> = [.distance, .perimeter, .area]
        if let k = t.takeoffKind, !plain.contains(t) || settings.defaultDepth != nil {
            var p = preset(for: t)?.props ?? TakeoffProps(kind: k)
            p.kind = k
            if [.area, .volume, .perimeter, .polylength].contains(k) || t == .perimeter { p.depth = p.depth ?? settings.defaultDepth }
            if k == .volume, p.depth == nil { p.depth = 1 }
            if k == .count {
                let series = settings.countSeries.isEmpty ? "A" : settings.countSeries
                p.series = series
                p.label = series + String(nextCount(series))
                p.showCaption = true
            }
            a.takeoff = p
        }
        a.contents = measureText(a)
    }

    /// The number the next count mark of a series gets.
    func nextCount(_ series: String) -> Int {
        (all.filter { $0.takeoff?.kind == .count && $0.takeoff?.series == series }.count) + 1
    }

    /// The saved measuring tool chosen for a tool in the Measurements panel, if any.
    func preset(for t: CommentTool) -> TakeoffPreset? {
        guard let id = activePreset, let p = settings.takeoffPresets.first(where: { $0.id == id }), p.tool == t else { return nil }
        return p
    }

    /// The readout over the page while a measurement is drawn or changed: the value, ΔX and ΔY and the angle
    /// for lengths, the scale, and the map position inside a map viewport.
    func showMeasureTip(_ t: CommentTool?, _ pts: [CGPoint], annotation: Annotation? = nil) {
        guard let t = t ?? annotation.flatMap({ Self.tool(for: $0) }), t.isMeasure || calibrating, let page = currentDragPage ?? annotation?.page else { return }
        guard let a = annotation ?? draft(t, page: page, points: pts) else { return }
        let (s, vp) = scale(page: page, at: Takeoff.centre(a))
        var parts: [String] = []
        if let v = Takeoff.values(a, viewports: viewports(page)) {
            if t != .count {
                let digits = s.precision
                let main = v.unit == "ft-in" ? Measurement.format(v.value, scale: MeasureScale(unit: "ft-in", precision: digits))
                    : Measurement.number(v.value, digits: digits) + (v.unit == "°" ? "°" : " " + v.unit)
                parts.append(main)
            }
            if t == .distance, pts.count == 2 {
                let dx = (pts[1].x - pts[0].x) * s.factor, dy = (pts[1].y - pts[0].y) * s.factor
                let ang = atan2(pts[1].y - pts[0].y, pts[1].x - pts[0].x) * 180 / .pi
                parts.append(String(format: L("ΔX %@ ΔY %@ · %@°"), Measurement.number(abs(dx), digits: s.precision), Measurement.number(abs(dy), digits: s.precision),
                                    Measurement.number(ang, digits: 1)))
            }
        }
        if let last = pts.last, let g = viewports(page).last(where: { $0.geo != nil && $0.rect.contains(last) }), let geo = g.geo,
           let ll = geo.latLon(of: last, in: g.rect) {
            parts.append(Geodesy.dms(ll.lat, positive: "N", negative: "S") + " " + Geodesy.dms(ll.lon, positive: "E", negative: "W"))
        }
        parts.append(String(format: L("scale %@"), vp.map { v in
            let n = v.name.trimmingCharacters(in: .whitespaces)
            return n.isEmpty || n.caseInsensitiveCompare(L("Scale")) == .orderedSame ? v.scale.ratio : "\(v.scale.ratio) (\(n))"
        } ?? s.ratio))
        viewer?.showTip(parts.joined(separator: " · "))
    }

    /// The page of the drawing in progress.
    var currentDragPage: Int? {
        switch drag {
        case .creating(_, let p, _, _), .clicks(_, let p, _, _), .resizing(let p, _, _, _), .calibrate(let p, _, _): return p
        default: return nil
        }
    }

    /// The measurement a tool would make from these points (for the readout).
    func draft(_ t: CommentTool, page: Int, points pts: [CGPoint]) -> Annotation? {
        guard let first = pts.first else { return nil }
        var a: Annotation
        switch t {
        case .distance:
            guard pts.count >= 2 else { return nil }
            a = Annotation(kind: .line, page: page, rect: .zero); a.points = [first, pts[pts.count - 1]]
        case .perimeter, .angle:
            a = Annotation(kind: .polyLine, page: page, rect: .zero); a.points = pts
        case .area, .volume:
            a = Annotation(kind: .polygon, page: page, rect: .zero); a.points = pts
        case .radius, .diameter:
            a = Annotation(kind: .circle, page: page, rect: .zero)
            if pts.count >= 3, let c = Takeoff.circle(pts[0], pts[1], pts[2]) {
                a.rect = CGRect(x: c.centre.x - c.radius, y: c.centre.y - c.radius, width: 2 * c.radius, height: 2 * c.radius)
            } else if pts.count >= 2 {
                let side = max(abs(pts[1].x - first.x), abs(pts[1].y - first.y))
                a.rect = CGRect(x: min(first.x, pts[1].x), y: min(first.y, pts[1].y), width: side, height: side)
            } else { return nil }
        case .count: return nil
        default:
            a = Annotation(kind: .line, page: page, rect: .zero); a.points = pts
        }
        a.measure = scale(page: page, at: Takeoff.centre(a)).scale
        if let k = t.takeoffKind {
            var p = TakeoffProps(kind: k)
            if k == .volume || k == .area { p.depth = settings.defaultDepth ?? (k == .volume ? 1 : nil) }
            a.takeoff = p
        }
        return a
    }
}

extension CommentController {
    /// Scale notes printed on a page ("SCALE 1:100", 1/4" = 1'-0"), read from its text.
    func scalesOnPage(_ page: Int) -> [ScaleDetect.Found] {
        let text = pdfView?.document?.page(at: page)?.string ?? ""
        let unit = ["mm", "cm", "m", "km"].contains(settings.scale.unit) ? settings.scale.unit : "m"
        return ScaleDetect.find(in: text, metricUnit: unit, precision: settings.scale.precision)
    }

    /// Finds a scale note on the page and offers it: use it as the measuring scale, store it in the page, or not.
    func offerScaleFromPage(_ page: Int) {
        let gw = AppModel.shared.gateway
        let found = scalesOnPage(page)
        guard let f = found.first else {
            gw.alert(L("No scale found on this page"), L("The page’s text has no scale note such as “1:100” or 1/4\" = 1'-0\". Calibrate by measuring a known distance instead."),
                     buttons: [L("OK")], style: .informational, suppressionID: nil, window: wc?.window)
            return
        }
        let more = found.count > 1 ? " " + String(format: L("(%d more on this page.)"), found.count - 1) : ""
        let r = gw.alert(String(format: L("This page says the scale is %@"), f.scale.ratio),
                         String(format: L("Found in the page’s text: “%@”.%@ Use it for new measurements, or also store it in the page so other apps measure with it."), f.text, more),
                         buttons: [L("Use Scale"), L("Use and Store in Page"), L("Cancel")], style: .informational, suppressionID: nil, window: wc?.window)
        guard r == 0 || r == 1 else { return }
        updateSettings { $0.scale = f.scale; if !$0.savedScales.contains(f.scale) { $0.savedScales.append(f.scale) } }
        if r == 1 { storeScale(allPages: false, pages: [page]) }
        measurements?.reload()
    }

    /// Writes the measuring scale into pages as a whole-page viewport, so other apps measure with it too.
    func storeScale(allPages: Bool, pages given: [Int]? = nil) {
        guard let d = doc, let count = pdfView?.document?.pageCount else { return }
        let pages = given ?? (allPages ? Array(0..<count) : [viewer?.currentPageIndex ?? 0])
        let s = settings.scale
        let name = L("Scale")
        let others = pages.filter { p in viewports(p).contains { $0.name != name } }
        if !others.isEmpty {
            let r = AppModel.shared.gateway.alert(L("Some pages already have scaled areas"),
                                                  L("The stored scale covers the whole page; the areas already there stay and take priority inside their boxes."),
                                                  buttons: [L("Store Scale"), L("Cancel")], style: .informational, suppressionID: nil, window: wc?.window)
            guard r == 0 else { return }
        }
        let boxes = pages.map { (p: $0, box: pageSize($0), list: viewports($0).filter { $0.name != name }) }
        d.changeDocument(L("Store Scale")) { f in
            var data = Data()
            var file = f
            for b in boxes {
                // The whole-page area goes first so smaller areas drawn later still win inside their boxes.
                data = try Viewports.write(file, page: b.p, viewports: [Viewport(name: name, rect: b.box, scale: s)] + b.list, producer: AppInfo.name)
                file = try PDFFile(data: data)
                if file.needsPassword, let pw = d.password { file.authenticate(password: pw) }
            }
            return data
        }
        afterChange()
    }
}

extension CommentController {
    /// Shows a measurement on screen only (Make comments from measurements off): drawn over the page with its value
    /// in the readout, gone at the next click; nothing is written into the file.
    func showTemporary(_ a: Annotation) {
        previews = [a]
        temporaryMeasure = a
        viewer?.showTip(String(format: L("%@ · not kept (Settings › Commenting › Make comments from measurements is off)"), measureText(a)))
        refreshOverlays()
    }

    /// Places a count mark on every place a word or phrase appears (T-A8.241), one series per search.
    @discardableResult
    func countMatches(_ text: String, subject: String? = nil) -> Int {
        guard let d = pdfView?.document, !text.isEmpty else { return 0 }
        let series = settings.countSeries.isEmpty ? "A" : settings.countSeries
        var made: [Annotation] = []
        var n = nextCount(series)
        for sel in d.findString(text, withOptions: [.caseInsensitive]) {
            for page in sel.pages {
                let i = d.index(for: page)
                let b = sel.bounds(for: page)
                let size = 10.0
                var a = make(.circle, page: i, rect: CGRect(x: b.midX - size / 2, y: b.midY - size / 2, width: size, height: size), tool: .count)
                if let s = subject, !s.isEmpty { a.subject = s }
                a.measure = scale(page: i, at: CGPoint(x: b.midX, y: b.midY)).scale
                var p = TakeoffProps(kind: .count)
                p.series = series; p.label = series + String(n); n += 1
                a.takeoff = p
                a.contents = measureText(a)
                made.append(a)
            }
        }
        guard !made.isEmpty else { return 0 }
        commit(String(format: L("Count “%@”"), text), upserts: made, select: made.map(\.id))
        return made.count
    }

    /// Numbers a count series again from 1, in page and reading order (after marks were deleted, T-A8.232).
    @discardableResult
    func renumber(series: String) -> Int {
        let marks = all.filter { $0.takeoff?.kind == .count && $0.takeoff?.series == series }
            .sorted { ($0.page, -$0.rect.midY, $0.rect.midX) < ($1.page, -$1.rect.midY, $1.rect.midX) }
        var changed: [Annotation] = []
        for (k, m) in marks.enumerated() {
            var b = m
            guard var p = b.takeoff, p.label != series + String(k + 1) else { continue }
            p.label = series + String(k + 1); b.takeoff = p; b.contents = measureText(b); b.needsAppearance = true
            changed.append(b)
        }
        if !changed.isEmpty { commit(L("Renumber Count"), upserts: changed) }
        return changed.count
    }
}
