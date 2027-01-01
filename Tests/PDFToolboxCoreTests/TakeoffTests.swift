import XCTest
import PDFKit
@testable import PDFToolboxCore

/// M15: measurement values beyond M4 (slope, depth, volume, wall area, rise and drop, cutouts, curves, angle, radius,
/// diameter, units), totals, spaces, made shapes, viewports with X/Y and map scales, geodesy, formulas and the CSV.
final class TakeoffTests: XCTestCase {
    /// 1 point = 1 ft, so numbers are easy to check.
    let ft = MeasureScale(ratio: "1 pt = 1 ft", factor: 1, unit: "ft", precision: 2)

    func shape(_ kind: AnnotKind, _ pts: [CGPoint], _ p: TakeoffProps? = nil, subject: String = "") -> Annotation {
        var a = Annotation(kind: kind, page: 0, rect: CGRect(x: 0, y: 0, width: 100, height: 100))
        a.points = pts; a.measure = ft; a.subject = subject
        if let p { a.takeoff = p }
        return a
    }
    let square = [CGPoint(x: 0, y: 0), CGPoint(x: 10, y: 0), CGPoint(x: 10, y: 10), CGPoint(x: 0, y: 10)]

    func testPropsRoundTripThroughTheComment() {
        var p = TakeoffProps(kind: .volume); p.depth = 2; p.label = "Slab"; p.columns = ["Material": "Concrete"]; p.curves = [1: CGPoint(x: 3, y: 4)]
        let a = shape(.polygon, square, p)
        XCTAssertEqual(a.takeoff, p)
        XCTAssertNotNil(a.raw["GPDFTakeoff"])
        XCTAssertEqual(try JSONDecoder().decode(TakeoffProps.self, from: Data(#"{"kind":"area"}"#.utf8)).showCaption, true, "older or partial data decodes")
    }

    func testLengthsSlopeRiseAndUnits() throws {
        let line = shape(.line, [CGPoint(x: 0, y: 0), CGPoint(x: 3, y: 4)])
        XCTAssertEqual(Takeoff.values(line)?.value ?? 0, 5, accuracy: 1e-9, "M4 measurements still read as lengths")
        var p = TakeoffProps(kind: .length); p.slopeUnit = .pitch; p.slope = 12        // 45°
        XCTAssertEqual(Takeoff.values(shape(.line, [CGPoint(x: 0, y: 0), CGPoint(x: 10, y: 0)], p))?.value ?? 0, 10 * 2.0.squareRoot(), accuracy: 1e-9)
        p.slopeUnit = .grade; p.slope = 100
        XCTAssertEqual(Takeoff.values(shape(.line, [CGPoint(x: 0, y: 0), CGPoint(x: 10, y: 0)], p))?.value ?? 0, 10 * 2.0.squareRoot(), accuracy: 1e-9)
        var poly = TakeoffProps(kind: .polylength); poly.riseDrop = -3; poly.lengthUnit = "in"
        let v = try XCTUnwrap(Takeoff.values(shape(.polyLine, [CGPoint(x: 0, y: 0), CGPoint(x: 4, y: 0), CGPoint(x: 4, y: 3)], poly)))
        XCTAssertEqual(v.value, (7 + 3) * 12, accuracy: 1e-9, "rise or drop adds its size; result in inches")
        XCTAssertEqual(v.segments.map { ($0 * 1000).rounded() / 1000 }, [48, 36])
    }

    func testAreasVolumesCutoutsAndCurves() throws {
        var p = TakeoffProps(kind: .area); p.depth = 3; p.cutouts = [[CGPoint(x: 1, y: 1), CGPoint(x: 3, y: 1), CGPoint(x: 3, y: 3), CGPoint(x: 1, y: 3)]]
        let v = try XCTUnwrap(Takeoff.values(shape(.polygon, square, p)))
        XCTAssertEqual(v.value, 96, accuracy: 1e-9, "a cutout is taken off the area")
        XCTAssertEqual(v.volume ?? 0, 288, accuracy: 1e-9); XCTAssertEqual(v.wallArea ?? 0, 120, accuracy: 1e-9); XCTAssertEqual(v.length ?? 0, 40, accuracy: 1e-9)
        p.kind = .volume; p.volumeUnit = "cu yd"
        XCTAssertEqual(Takeoff.values(shape(.polygon, square, p))?.value ?? 0, 288 / 27, accuracy: 1e-9)
        var q = TakeoffProps(kind: .area); q.areaUnit = "sq m"
        XCTAssertEqual(Takeoff.values(shape(.polygon, square, q))?.value ?? 0, 100 * 0.09290304, accuracy: 1e-9)
        // A curved side bulging out adds area (a quadratic curve adds 2/3 of its triangle).
        var c = TakeoffProps(kind: .area); c.curves = [0: CGPoint(x: 5, y: -6)]
        XCTAssertEqual(Takeoff.values(shape(.polygon, square, c))?.value ?? 0, 100 + 2.0 / 3 * 30, accuracy: 0.05)
    }

    func testAngleRadiusDiameterAndCount() throws {
        var p = TakeoffProps(kind: .angle)
        XCTAssertEqual(Takeoff.values(shape(.polyLine, [CGPoint(x: 10, y: 0), CGPoint(x: 0, y: 0), CGPoint(x: 0, y: 10)], p))?.value ?? 0, 90, accuracy: 1e-9)
        p.kind = .radius
        let r = try XCTUnwrap(Takeoff.values(shape(.polyLine, [CGPoint(x: 5, y: 0), CGPoint(x: 0, y: 5), CGPoint(x: -5, y: 0)], p)))
        XCTAssertEqual(r.value, 5, accuracy: 1e-9, "three points on a circle give its radius")
        XCTAssertEqual(r.area ?? 0, .pi * 25, accuracy: 1e-9)
        p.kind = .diameter
        XCTAssertEqual(Takeoff.values(shape(.line, [CGPoint(x: 0, y: 0), CGPoint(x: 8, y: 0)], p))?.value ?? 0, 8, accuracy: 1e-9, "a diameter is drawn across")
        XCTAssertNil(Takeoff.circle(CGPoint(x: 0, y: 0), CGPoint(x: 1, y: 1), CGPoint(x: 2, y: 2)))
        let counts = (0..<3).map { _ in shape(.circle, [], TakeoffProps(kind: .count), subject: "Outlets") }
        XCTAssertEqual(Takeoff.totals(counts).first?.value, 3)
    }

    func testTotalsSpacesAndCaption() {
        var a = TakeoffProps(kind: .area); a.label = "Room"
        let list = [shape(.polygon, square, a, subject: "Floor"), shape(.polygon, square.map { CGPoint(x: $0.x + 20, y: $0.y) }, a, subject: "Floor"),
                    shape(.line, [CGPoint(x: 0, y: 0), CGPoint(x: 0, y: 5)], subject: "Wall")]
        let t = Takeoff.totals(list)
        XCTAssertEqual(t.count, 2); XCTAssertEqual(t[0].value, 200, accuracy: 1e-9); XCTAssertEqual(t[0].count, 2); XCTAssertEqual(t[1].subject, "Wall")
        let floor = Takeoff.Space(id: "s1", name: "Floor 1", page: 0, points: [CGPoint(x: -5, y: -5), CGPoint(x: 50, y: -5), CGPoint(x: 50, y: 50), CGPoint(x: -5, y: 50)])
        let room = Takeoff.Space(id: "s2", name: "Room 1", page: 0, points: [CGPoint(x: -1, y: -1), CGPoint(x: 12, y: -1), CGPoint(x: 12, y: 12), CGPoint(x: -1, y: 12)])
        XCTAssertEqual(Takeoff.spacePath(of: list[0], in: [room, floor]), "Floor 1 > Room 1")
        XCTAssertEqual(Takeoff.spacePath(of: list[1], in: [room, floor]), "Floor 1")
        XCTAssertEqual(Takeoff.caption(list[0], locale: Locale(identifier: "en_US")), "Room 100.00 sq ft")
    }

    func testMadeShapes() {
        let r = Takeoff.rectangle(origin: .zero, width: 4, height: 2, degrees: 90, scale: ft)
        XCTAssertEqual(r[1].x, 0, accuracy: 1e-9); XCTAssertEqual(r[1].y, 4, accuracy: 1e-9)
        let copies = Takeoff.multiply(square, dx: 20, dy: 0, count: 5, scale: ft, within: CGRect(x: 0, y: 0, width: 75, height: 75))
        XCTAssertEqual(copies.count, 3, "only as many copies as fit on the page")
        let out = Takeoff.offset(square, by: 1, scale: ft)
        XCTAssertEqual(Measurement.area(out), 144, accuracy: 1e-6, "an offset of 1 ft around a 10 ft square")
        XCTAssertEqual(Measurement.area(Takeoff.offset(square, by: -1, scale: ft)), 64, accuracy: 1e-6)
        let path = Takeoff.path(origin: .zero, segments: [(3, 0), (4, 90)], scale: ft)
        XCTAssertEqual(path.last!.x, 3, accuracy: 1e-9); XCTAssertEqual(path.last!.y, 4, accuracy: 1e-9)
    }

    func testViewportsWithXYAndMapScalesRoundTrip() throws {
        let file = try PDFFile(data: OpenCheckTests.samplePDF(pages: 2))
        let detail = Viewport(name: "Detail A", rect: CGRect(x: 50, y: 50, width: 200, height: 100),
                              scale: MeasureScale(ratio: "1 in = 2 ft", factor: 2.0 / 72, unit: "ft", precision: 1), yFactor: 4.0 / 72)
        let map = Viewport(name: "Site", rect: CGRect(x: 300, y: 300, width: 200, height: 200), scale: MeasureScale(),
                           geo: GeoFrame(local: [CGPoint(x: 0, y: 0), CGPoint(x: 0, y: 1), CGPoint(x: 1, y: 1), CGPoint(x: 1, y: 0)],
                                         latLon: [CGPoint(x: 51.0, y: -1.0), CGPoint(x: 51.01, y: -1.0), CGPoint(x: 51.01, y: -0.99), CGPoint(x: 51.0, y: -0.99)],
                                         system: "EPSG:4326"))
        let data = try Viewports.write(file, page: 1, viewports: [detail, map], producer: "test")
        let back = Viewports.read(try PDFFile(data: data), page: 1)
        XCTAssertEqual(back.count, 2)
        XCTAssertEqual(back[0].name, "Detail A"); XCTAssertEqual(back[0].scale.factor, 2.0 / 72, accuracy: 1e-9); XCTAssertEqual(back[0].yFactor ?? 0, 4.0 / 72, accuracy: 1e-9)
        XCTAssertEqual(back[1].geo?.system, "EPSG:4326")
        XCTAssertNotNil(PDFDocument(data: data), "PDFKit still opens the file")
        XCTAssertTrue(Viewports.read(try PDFFile(data: data), page: 0).isEmpty)
        // Separate X and Y scales: 72 pt across = 2 ft, 72 pt up = 4 ft.
        var a = Annotation(kind: .line, page: 1, rect: .zero); a.points = [CGPoint(x: 60, y: 60), CGPoint(x: 60, y: 132)]; a.measure = MeasureScale()
        XCTAssertEqual(Takeoff.values(a, viewports: back)?.value ?? 0, 4, accuracy: 1e-6, "inside the viewport its Y scale counts")
        // The map: the centre of the viewport is half-way in latitude and longitude.
        let c = try XCTUnwrap(back[1].geo?.latLon(of: CGPoint(x: 400, y: 400), in: back[1].rect))
        XCTAssertEqual(c.lat, 51.005, accuracy: 1e-9); XCTAssertEqual(c.lon, -0.995, accuracy: 1e-9)
    }

    func testGeodesy() {
        // Vincenty's own test line (Flinders Peak to Buninyong): 54 972.271 m.
        func dms(_ d: Double, _ m: Double, _ s: Double) -> Double { d < 0 ? d - m / 60 - s / 3600 : d + m / 60 + s / 3600 }
        let d = Geodesy.distance((dms(-37, 57, 3.72030), dms(144, 25, 29.52440)), (dms(-37, 39, 10.15610), dms(143, 55, 35.38390)))
        XCTAssertEqual(d, 54_972.271, accuracy: 0.01)
        XCTAssertEqual(Geodesy.distance((0, 0), (0, 0)), 0)
        // A 0.01° square at the equator is about 1.11 km on a side.
        let a = Geodesy.area([(0, 0), (0.01, 0), (0.01, 0.01), (0, 0.01)])
        XCTAssertEqual(a / 1e6, 1.2364, accuracy: 0.005)
        XCTAssertEqual(Geodesy.dms(51.5074, positive: "N", negative: "S"), "51° 30′ 26.6″ N")
    }

    func testFormulasAndColumns() throws {
        XCTAssertEqual(try TakeoffFormula.evaluate("[Area] * 2 + round(10/3, 2)", values: ["Area": 5]), 13.33, accuracy: 1e-9)
        XCTAssertEqual(try TakeoffFormula.evaluate("max(Length, 3) ^ 2 - -1", values: ["length": 2]), 10)
        XCTAssertThrowsError(try TakeoffFormula.evaluate("[Nope] + 1", values: [:])) { XCTAssertEqual($0 as? TakeoffFormula.Problem, .unknownColumn("Nope")) }
        XCTAssertThrowsError(try TakeoffFormula.evaluate("1 / 0", values: [:]))
        XCTAssertThrowsError(try TakeoffFormula.evaluate("(1 + 2", values: [:]))
        XCTAssertEqual(TakeoffFormula.names(in: "[Unit Cost] * Area"), ["Unit Cost", "Area"])

        let cols = [TakeoffColumn(name: "Material", kind: .choice, choices: [.init(name: "Tile", value: 12.5), .init(name: "Carpet", value: 8)]),
                    TakeoffColumn(name: "Cost", kind: .formula, formula: "[Area] * [Material]")]
        var p = TakeoffProps(kind: .area); p.columns = ["Material": "Tile"]; p.label = "Kitchen"
        let a = shape(.polygon, square, p, subject: "Floor")
        XCTAssertEqual(Takeoff.numbers(a, columns: cols)["Cost"], 1250)
        let csv = Takeoff.csv([a], columns: cols)
        XCTAssertTrue(csv.hasPrefix("Page,Space,Subject,Label,Kind,Measurement,Unit,Length,Area,Volume,Wall Area,Depth,Slope,Author,Material,Cost\n"))
        XCTAssertTrue(csv.contains("1,,Floor,Kitchen,Area,100.0000,sq ft,40.0000,100.0000") && csv.contains("Tile,1250.0000"), csv)
    }
}

final class ScaleDetectTests: XCTestCase {
    func testFindsScaleNotes() {
        let found = ScaleDetect.find(in: "FLOOR PLAN   SCALE 1:100   Meeting at 10:30, 1:30 pm. Detail A 1/4\" = 1'-0\". Site 1 cm = 2 m")
        XCTAssertEqual(found.map(\.scale.ratio).first, "1:100")
        // 1:100: one paper point is 100 points real = 100 × 0.0254 / 72 m.
        XCTAssertEqual(found[0].scale.factor, 100 * 0.0254 / 72, accuracy: 1e-12)
        XCTAssertEqual(found[0].scale.unit, "m")
        XCTAssertFalse(found.contains { $0.scale.ratio == "1:30" }, "times aren't scales")
        let arch = found.first { $0.scale.unit == "ft" }
        XCTAssertNotNil(arch)
        // 1/4" = 1 ft: 18 points of paper = 1 ft.
        XCTAssertEqual(arch!.scale.factor * 18, 1, accuracy: 1e-9)
        let plain = found.last!
        XCTAssertEqual(plain.scale.unit, "m")
        XCTAssertEqual(plain.scale.factor * (72 / 2.54), 2, accuracy: 1e-9)
        XCTAssertEqual(found.count, 3)
    }

    func testEngineeringAndMixedNotes() {
        let f = ScaleDetect.find(in: "1\" = 20'  and 1 1/2\" = 1'-0\"")
        XCTAssertEqual(f.count, 2)
        XCTAssertEqual(f[0].scale.factor * 72, 20, accuracy: 1e-9)
        XCTAssertEqual(f[1].scale.factor * 108, 1, accuracy: 1e-9)
        XCTAssertTrue(ScaleDetect.find(in: "Version 1:2.3 ready at 1:45").isEmpty)
    }

    func testPresetsAndTypedScales() {
        XCTAssertEqual(ScaleDetect.presets.count, 4)
        XCTAssertEqual(ScaleDetect.presets[1].factor * 18, 1, accuracy: 1e-9)   // 1/4" = 1 ft
        XCTAssertEqual(ScaleDetect.typed("1:37")?.ratio, "1:37")                 // any ratio when typed
        XCTAssertNil(ScaleDetect.typed("hello"))
    }
}

final class TakeoffCaptionTests: XCTestCase {
    func testCaptionColumnsAndSegments() {
        var a = Annotation(kind: .polyLine, page: 0, rect: .zero)
        a.points = [CGPoint(x: 0, y: 0), CGPoint(x: 72, y: 0), CGPoint(x: 72, y: 144)]
        a.measure = MeasureScale(ratio: "1 in = 1 m", factor: 1.0 / 72.0, unit: "m", precision: 1)
        var p = TakeoffProps(kind: .polylength)
        p.label = "<Material> pipe"; p.columns = ["Material": "Copper"]; p.showSegments = true
        a.takeoff = p
        let c = Takeoff.caption(a, locale: Locale(identifier: "en_GB"))
        XCTAssertEqual(c, "Copper pipe 3.0 m (1.0 + 2.0)")
    }
}

final class TakeoffStatsTests: XCTestCase {
    func testSelectionStats() {
        func line(_ len: Double) -> Annotation {
            var a = Annotation(kind: .line, page: 0, rect: .zero)
            a.points = [CGPoint(x: 0, y: 0), CGPoint(x: len * 72, y: 0)]
            a.measure = MeasureScale(ratio: "1 in = 1 m", factor: 1.0 / 72.0, unit: "m", precision: 2)
            return a
        }
        let s = Takeoff.stats([line(1), line(2), line(6)])
        XCTAssertEqual(s.count, 1)
        XCTAssertEqual(s[0].total, 9, accuracy: 1e-9)
        XCTAssertEqual(s[0].average, 3, accuracy: 1e-9)
        XCTAssertEqual(s[0].minimum, 1, accuracy: 1e-9)
        XCTAssertEqual(s[0].maximum, 6, accuracy: 1e-9)
    }
}
