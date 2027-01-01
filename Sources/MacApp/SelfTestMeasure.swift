import AppKit
import PDFKit
import PDFToolboxCore

/// M15 self-tests: the new measuring tools drawn with synthesized mouse events, the scale found on the page,
/// viewports, map viewports, the Measurements panel and its takeoff actions. Files go only to the test folder;
/// dialogs answer through the recording gateway; settings changed here are put back at the end.
extension SelfTest {
    static func measureTests(_ dir: URL, _ gw: RecordingGateway) throws {
        let url = dir.appendingPathComponent("measure.pdf")
        try textPDF("FLOOR PLAN\nSCALE 1:100").write(to: url)
        let (doc, wc) = try makeController(url)
        doc.undoManager?.groupsByEvent = false
        let c = wc.comments
        let pv = wc.viewer.pdfView
        let saved = c.settings
        defer { c.updateSettings { $0 = saved } }
        c.updateSettings { $0.defaultDepth = nil; $0.countSeries = "A"; $0.takeoffColumns = []; $0.takeoffPresets = []; $0.autoSelectNewComment = true }

        func ev(_ type: NSEvent.EventType, _ p: CGPoint, clicks: Int = 1, mods: NSEvent.ModifierFlags = []) -> NSEvent {
            let page = pv.document!.page(at: 0)!
            let w = pv.convert(pv.convert(p, from: page), to: nil)
            return NSEvent.mouseEvent(with: type, location: w, modifierFlags: mods, timestamp: ProcessInfo.processInfo.systemUptime,
                                      windowNumber: wc.window?.windowNumber ?? 0, context: nil, eventNumber: 0, clickCount: clicks, pressure: 1)!
        }
        func click(_ p: CGPoint, clicks: Int = 1, mods: NSEvent.ModifierFlags = []) {
            _ = c.mouseDown(ev(.leftMouseDown, p, clicks: clicks, mods: mods)); _ = c.mouseUp(ev(.leftMouseUp, p, clicks: clicks, mods: mods))
        }
        func value(_ a: Annotation?) -> Double? { a.flatMap { Takeoff.values($0, viewports: c.viewports($0.page))?.value } }
        func near(_ a: Double?, _ b: Double, _ tol: Double = 0.01) -> Bool { a.map { abs($0 - b) <= tol * max(1, abs(b)) } ?? false }
        func newest(_ kind: TakeoffProps.Kind) -> Annotation? { c.all.last { ($0.takeoff ?? Takeoff.defaultProps($0))?.kind == kind } }
        func spin() { RunLoop.current.run(until: Date().addingTimeInterval(0.05)) }

        // The scale printed on the page is found and offered; "Use and Store in Page" sets it and writes a viewport.
        let found = c.scalesOnPage(0)
        check(found.first?.scale.ratio == "1:100", "the scale note on the page is found")
        gw.buttonAnswers = [1]
        c.offerScaleFromPage(0)
        check(c.settings.scale.ratio == "1:100" && c.viewports(0).contains { $0.name == L("Scale") }, "use the page's scale and store it in the page")
        c.storeScale(allPages: true)
        check(c.viewports(0).filter { $0.name == L("Scale") }.count == 1, "storing the scale again replaces it")
        let m1 = 0.0254 * 100   // one inch of paper at 1:100, in metres

        // Distance (72 pt = 1 in) at 1:100.
        c.create(.distance, page: 0, start: CGPoint(x: 100, y: 100), end: CGPoint(x: 172, y: 100))
        check(near(value(newest(.length)), m1), "a distance measures at the page's scale")

        // Volume by clicks: a square of 1 in, depth 1 m by default.
        c.setTool(.volume)
        for p in [CGPoint(x: 100, y: 600), CGPoint(x: 172, y: 600), CGPoint(x: 172, y: 672), CGPoint(x: 100, y: 672)] { click(p) }
        click(CGPoint(x: 100, y: 672), clicks: 2)
        let vol = newest(.volume)
        check(near(value(vol), m1 * m1) && vol?.takeoff?.depth == 1, "draw a volume (area × depth)")

        // Count: marks inside the square, numbered in their series.
        c.setTool(.count)
        click(CGPoint(x: 130, y: 630)); click(CGPoint(x: 140, y: 640))
        let counts = c.all.filter { $0.takeoff?.kind == .count }
        check(counts.map { $0.takeoff?.label ?? "" } == ["A1", "A2"], "count marks are numbered A1, A2")
        check(counts.first.map { CommentController.tool(for: $0) == .count } == true && c.tool == .count, "a count mark belongs to the count tool, which stays on")

        // Angle: three clicks finish by themselves.
        c.setTool(.angle)
        for p in [CGPoint(x: 300, y: 400), CGPoint(x: 400, y: 400), CGPoint(x: 400, y: 500)] { click(p) }
        check(near(value(newest(.angle)), 90), "an angle of three clicks measures 90°")

        // Radius by dragging a circle, diameter by Option-clicking three points on a circle.
        c.create(.radius, page: 0, start: CGPoint(x: 300, y: 200), end: CGPoint(x: 372, y: 272))
        check(near(value(newest(.radius)), m1 / 2), "drag a circle to measure its radius")
        check(newest(.radius).map { !$0.contents.isEmpty && $0.takeoff?.showCaption == true } == true, "a radius shows its value on the page")
        c.setTool(.diameter)
        let centre = CGPoint(x: 480, y: 600)
        for deg in [0.0, 120, 240] { click(CGPoint(x: centre.x + 36 * cos(deg * .pi / 180), y: centre.y + 36 * sin(deg * .pi / 180)), mods: .option) }
        check(near(value(newest(.diameter)), m1), "three points on the edge give the diameter")
        c.setTool(nil)

        // The Measurements panel lists every measurement.
        wc.showMeasurements(nil)
        let m = wc.measurementsModel
        check(DocumentPanel.shown.contains("measurements") && c.measurements === m, "the Measurements panel opens")
        check(m.rows.count == 7, "the panel lists the seven measurements")
        let countRow = m.rows.first { $0.label == "A1" }
        check(countRow?.value == "1" && countRow?.extra.contains("A") == true, "a count mark's row reads 1, with its series")
        check(m.rows.first { $0.kind == L("Angle") }.map { $0.value.hasSuffix("°") && !$0.value.contains(" °") } == true, "an angle reads in degrees")
        if let ang = newest(.angle) {
            check(!ang.contents.isEmpty && (try? AppearanceBuilder.build(ang)) != nil, "an angle shows its value on the page")
            // Picking a measurement on the page selects its row.
            c.select([ang.id])
            check(m.selectedID == ang.id, "picking a measurement on the page selects its row")
        }

        // Properties: depth, label, space.
        m.selectedID = vol?.id
        m.props.depth = 2; m.props.label = "Room A"; m.props.isSpace = true; m.subject = "Rooms"
        check(m.applyProps(), "change a measurement's properties")
        let room = c.annotation(vol?.id ?? "") ?? c.all.first { $0.takeoff?.label == "Room A" }
        check(near(value(room), m1 * m1 * 2) && room?.subject == "Rooms", "depth 2 doubles the volume")
        check(m.rows.filter { $0.space == "Room A" }.count == 2, "count marks inside the room list it as their space")
        doc.undoManager?.undo(); spin()
        check(c.all.first { $0.takeoff?.label == "Room A" } == nil, "undo the property change")
        doc.undoManager?.redo(); spin()
        m.reload()
        m.selectedID = c.all.first { $0.takeoff?.label == "Room A" }?.id

        // Multiply, offset, cut out.
        let before = c.all.count
        check(m.multiply(dx: 3, dy: 0, count: 2) == 2 && c.all.count == before + 2, "multiply makes copies at a real distance")
        m.selectedID = c.all.first { $0.takeoff?.label == "Room A" }?.id
        let roomArea = Takeoff.values(m.selected!, viewports: c.viewports(0))?.area ?? 0
        check(m.offset(by: 0.5), "make an offset shape")
        let off = c.all.last { $0.takeoff?.kind == .volume }
        check((off.flatMap { Takeoff.values($0, viewports: c.viewports(0))?.area } ?? 0) > roomArea, "an outward offset is bigger")
        c.setTool(.area)
        for p in [CGPoint(x: 110, y: 610), CGPoint(x: 128, y: 610), CGPoint(x: 128, y: 628)] { click(p) }
        click(CGPoint(x: 128, y: 628), clicks: 2)
        c.setTool(nil)
        let hole = c.all.last { ($0.takeoff ?? Takeoff.defaultProps($0))?.kind == .area }
        m.selectedID = c.all.first { $0.takeoff?.label == "Room A" }?.id
        check(m.cutOut(holes: [hole?.id ?? ""]) && c.annotation(hole?.id ?? "") == nil, "cut a hole out of an area")
        let cut = c.all.first { $0.takeoff?.label == "Room A" }
        check((cut.flatMap { Takeoff.values($0, viewports: c.viewports(0))?.area } ?? 1) < roomArea && cut?.takeoff?.cutouts.count == 1, "the hole's area is taken off")

        // Sketch to scale and own columns with a formula.
        check(m.sketchRectangle(width: 4, height: 3, page: 0), "sketch a rectangle to scale")
        let sketch = c.all.last { ($0.takeoff ?? Takeoff.defaultProps($0))?.kind == .area }
        check(near(sketch.flatMap { Takeoff.values($0, viewports: c.viewports(0))?.area }, 12), "a 4 × 3 sketch measures 12 square units")
        m.addColumn(TakeoffColumn(name: "Price", kind: .number))
        m.addColumn(TakeoffColumn(name: "Cost", kind: .formula, formula: "[Area] * [Price]"))
        m.selectedID = sketch?.id
        m.setColumn("Price", "10")
        check(m.formulaValue(m.settings.takeoffColumns[1]).filter(\.isNumber).hasPrefix("120"), "a formula column works out area × price")
        m.applyProps()

        // Totals, legend, CSV.
        m.reload()
        check(m.totals.contains { $0.kind == .count && $0.count == 2 }, "totals count the marks")
        check(m.insertLegend(page: 0) && c.all.contains { $0.kind == .freeText && $0.contents.hasPrefix(L("Legend")) }, "insert a legend of the totals")
        let csv = m.csv()
        check(csv.hasPrefix("Page,Space,Subject") && csv.contains("Room A") && csv.contains("Cost"), "the CSV has spaces and own columns")
        let csvURL = dir.appendingPathComponent("takeoff.csv")
        gw.saveAnswers = [csvURL]
        m.exportCSV()
        check((try? String(contentsOf: csvURL, encoding: .utf8))?.contains("Price") == true, "export the measurement list as CSV")

        // A viewport with its own scale wins inside its box.
        let detail = Measurement.scale(paper: 1, paperUnit: "in", real: 10, realUnit: "ft")
        check(m.addViewport(name: "Detail", scale: detail, rect: CGRect(x: 300, y: 50, width: 250, height: 120), page: 0), "add a viewport")
        c.create(.distance, page: 0, start: CGPoint(x: 320, y: 100), end: CGPoint(x: 392, y: 100))
        check(near(value(newest(.length)), 10), "a measurement inside the viewport uses its scale")
        if let v = c.viewports(0).first(where: { $0.name == "Detail" }) { check(m.removeViewport(v, page: 0) && !c.viewports(0).contains { $0.name == "Detail" }, "delete a viewport") }

        // A map viewport: positions and ground distances.
        let geo = GeoFrame(local: [CGPoint(x: 0, y: 0), CGPoint(x: 0, y: 1), CGPoint(x: 1, y: 1), CGPoint(x: 1, y: 0)],
                           latLon: [CGPoint(x: 51.50, y: -0.15), CGPoint(x: 51.51, y: -0.15), CGPoint(x: 51.51, y: -0.13), CGPoint(x: 51.50, y: -0.13)], system: "EPSG:4326")
        let mapBox = CGRect(x: 50, y: 700, width: 200, height: 100)
        doc.changeDocument("map") { f in try Viewports.write(f, page: 0, viewports: c.viewports(0) + [Viewport(name: "Map", rect: mapBox, scale: MeasureScale(), geo: geo)], producer: AppInfo.name) }
        c.create(.distance, page: 0, start: CGPoint(x: 50, y: 750), end: CGPoint(x: 250, y: 750))
        let ground = newest(.length).flatMap { Takeoff.mapValues($0, viewports: c.viewports(0)) }
        check(ground.map { $0.metres > 1300 && $0.metres < 1450 } == true, "a line across a map viewport measures its ground distance")
        m.reload()
        check(m.rows.contains { !$0.map.isEmpty }, "the list shows map distances")

        // Saved measuring tools.
        m.selectedID = c.all.first { $0.takeoff?.label == "Room A" }?.id
        m.savePreset(name: "Slab", set: "Concrete")
        let preset = m.settings.takeoffPresets.first
        check(preset?.tool == .volume && preset?.props.depth == 2 && preset?.set == "Concrete", "save a measurement as a measuring tool")
        if let p = preset {
            m.usePreset(p.id)
            check(c.tool == .volume && c.activePreset == p.id, "use a saved measuring tool")
            for q in [CGPoint(x: 400, y: 700), CGPoint(x: 472, y: 700), CGPoint(x: 472, y: 772)] { click(q) }
            click(CGPoint(x: 472, y: 772), clicks: 2)
            check(newest(.volume)?.takeoff?.depth == 2, "the saved tool's depth comes with it")
            c.setTool(nil)
            m.deletePreset(p.id)
            check(m.settings.takeoffPresets.isEmpty, "delete a saved measuring tool")
        }

        // Count from search results, renumbering a series after a deletion.
        let pageCounts = c.countMatches("plan")
        check(pageCounts == 1 && c.all.contains { $0.takeoff?.kind == .count && $0.takeoff?.label == "A3" }, "count every match of a word")
        if let first = c.all.first(where: { $0.takeoff?.label == "A1" }) { c.commit("delete", deletions: [first]) }
        check(c.renumber(series: "A") >= 1 && c.all.filter { $0.takeoff?.kind == .count }.compactMap { $0.takeoff?.label }.sorted() == ["A1", "A2"], "renumber a count series")

        // Captions with column values and segment lengths; on-screen-only measurements.
        if var sk = c.all.last(where: { ($0.takeoff ?? Takeoff.defaultProps($0))?.kind == .area }), var p = sk.takeoff {
            p.label = "<Price> each"; sk.takeoff = p
            check(c.measureText(sk).hasPrefix("10 each"), "a label shows column values in <brackets>")
        }
        c.updateSettings { $0.measurementsAsComments = false }
        let n1 = c.all.count
        c.create(.distance, page: 0, start: CGPoint(x: 100, y: 150), end: CGPoint(x: 172, y: 150))
        check(c.all.count == n1 && c.temporaryMeasure != nil && c.previews.count == 1, "with comments off a measurement shows on screen only")
        click(CGPoint(x: 50, y: 50))
        check(c.previews.isEmpty, "it goes at the next click")
        c.updateSettings { $0.measurementsAsComments = true }

        // Several selected measurements give a total, average, smallest and largest.
        let lengths = c.all.filter { ($0.takeoff ?? Takeoff.defaultProps($0))?.kind == .length && Takeoff.mapValues($0, viewports: c.viewports(0)) == nil }
        c.select(lengths.map(\.id))
        check(lengths.count >= 2 && m.selectionStats.reduce(0) { $0 + $1.count } == lengths.count, "selection statistics for several measurements")
        c.clearSelection()
        check(ScaleDetect.presets.count == 4, "four common scales are offered")

        // The menu items are there and enabled.
        func find(_ menu: NSMenu, _ title: String) -> NSMenu? {
            for i in menu.items { if i.title == title, let s = i.submenu { return s }; if let s = i.submenu, let f = find(s, title) { return f } }
            return nil
        }
        let measureMenu = find(MainMenu.build(target: AppDelegate()), L("Measure"))
        check(measureMenu?.items.contains { $0.action == #selector(DocumentWindowController.showMeasurements(_:)) } == true
              && measureMenu?.items.contains { $0.action == #selector(DocumentWindowController.findScaleOnPage(_:)) } == true, "Measure menu has the new commands")
        check(CommentTool.groups.first { $0.title == "Measure" }?.tools.count == 8, "eight measuring tools in the toolbar group")
        doc.close()
    }
}
