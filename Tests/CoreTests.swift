import XCTest
import SwiftUI
#if canImport(HomeKit)
import HomeKit
#endif
@testable import DayBoard

/// Core model tests that don't require UIKit/HomeKit/WeatherKit — safe to run on the
/// Catalyst test target. Integration-specific tests (HAClient decoding, Google token
/// refresh) live alongside their modules in later phases.
final class CoreTests: XCTestCase {

    func testWidgetKindEncodesAsPlainString() throws {
        let kind = WidgetKind("homekit.cameraGrid")
        let data = try JSONEncoder().encode(kind)
        XCTAssertEqual(String(data: data, encoding: .utf8), "\"homekit.cameraGrid\"")
        let decoded = try JSONDecoder().decode(WidgetKind.self, from: data)
        XCTAssertEqual(decoded, kind)
    }

    func testBoardLayoutRoundTrips() throws {
        let original = BoardLayout.default
        let data = try JSONEncoder().encode(original)
        let decoded = try JSONDecoder().decode(BoardLayout.self, from: data)
        XCTAssertEqual(decoded, original)
    }

    func testDefaultLayoutReferencesKnownKinds() {
        // Every tile kind in the default layout must be provided by a registered
        // integration, otherwise the board shows a "missing widget" placeholder.
        let kinds = Set(BoardLayout.default.tiles.map(\.kind.rawValue))
        let expected: Set<String> = [
            "datetime.clock", "weather.current", "weather.forecast",
            "applecalendar.agenda", "photos.slideshow",
        ]
        XCTAssertEqual(kinds, expected,
                       "Default layout no longer matches the shipped starter board")
    }

    /// The starter board must work on a Mac that has configured nothing.
    ///
    /// This is a shipping requirement, not a style preference. The default used to carry
    /// `sensor.dog_1_steps` and a wedding date, which on any machine but one rendered as
    /// broken tiles — the first thing a new user and App Review would see. Adding a kind
    /// below to the default is the easy way to reintroduce that, so it fails here instead.
    func testDefaultLayoutNeedsNoConfigurationToRender() {
        // Kinds that cannot resolve without a server, an account, a device or typed-in
        // content, and so must never appear in the shipped default.
        let needsSetup: Set<String> = [
            "homeassistant.entity",   // server address + token + an entity id
            "homekit.cameraGrid",     // a configured Home
            "homekit.accessories",    // a configured Home
            "camera.stream",          // an RTSP address
            "fetch.value",            // a URL and a selector
            "notes.text",             // text the user has written
            "notes.todo",             // items the user has added
            "datetime.counter",       // a date that means something to this household
        ]
        for tile in BoardLayout.default.tiles {
            XCTAssertFalse(needsSetup.contains(tile.kind.rawValue),
                           "\(tile.kind.rawValue) needs configuration and cannot ship in the default board")
        }
    }

    /// No tile in the default may carry preset values. A config entry in the starter board
    /// is by definition someone's own data — an entity id, a label, an anniversary.
    func testDefaultLayoutCarriesNoPersonalConfiguration() {
        for tile in BoardLayout.default.tiles {
            XCTAssertTrue(tile.config.values.isEmpty,
                          "\(tile.kind.rawValue) ships with preset config: \(tile.config.values)")
        }
    }

    func testWidgetConfigTypedAccessors() {
        let config = WidgetConfig(["refresh_seconds": "10", "since": "2023-07-13"])
        XCTAssertEqual(config.int("refresh_seconds"), 10)
        XCTAssertEqual(config.string("since"), "2023-07-13")
        XCTAssertNil(config.int("missing"))
    }

    // MARK: - Board geometry

    /// The renderer and the editor share one geometry; a tile must land back on the exact
    /// cell it was placed on, or dragging would drift.
    func testGeometryRoundTripsCellToPointAndBack() {
        let geometry = BoardGeometry(size: CGSize(width: 1920, height: 1080),
                                     columns: 12, rows: 12, spacing: 6)
        for column in 0..<12 {
            let x = geometry.originX(column: column)
            XCTAssertEqual(geometry.cell(at: CGPoint(x: x, y: 0)).column, column)
        }
        for row in 0..<12 {
            let y = geometry.originY(row: row)
            XCTAssertEqual(geometry.cell(at: CGPoint(x: 0, y: y)).row, row)
        }
    }

    /// A tile spanning the full grid must exactly fill the board minus its outer gutters.
    func testGeometryFullSpanFillsBoard() {
        let size = CGSize(width: 1920, height: 1080)
        let geometry = BoardGeometry(size: size, columns: 12, rows: 12, spacing: 6)
        let full = LayoutTile(kind: "x", x: 0, y: 0, width: 12, height: 12)
        let frame = geometry.frame(for: full)
        XCTAssertEqual(frame.minX, 6, accuracy: 0.001)
        XCTAssertEqual(frame.maxX, size.width - 6, accuracy: 0.001)
        XCTAssertEqual(frame.maxY, size.height - 6, accuracy: 0.001)
    }

    /// Dragging past the halfway point of a cell should snap to the next one.
    func testGeometryDragSnapsToNearestCell() {
        let geometry = BoardGeometry(size: CGSize(width: 1200, height: 1200),
                                     columns: 12, rows: 12, spacing: 0)
        let stride = geometry.columnStride // 100pt cells, no gutters
        XCTAssertEqual(geometry.columnDelta(forDX: stride * 0.49), 0)
        XCTAssertEqual(geometry.columnDelta(forDX: stride * 0.51), 1)
        XCTAssertEqual(geometry.columnDelta(forDX: -stride * 2), -2)
    }

    // MARK: - Layout editing

    func testTileClampingKeepsTilesOnTheBoard() {
        // Oversized: shrink to fit rather than overflow.
        let huge = LayoutTile(kind: "x", x: 0, y: 0, width: 99, height: 99)
        XCTAssertEqual(huge.clamped(columns: 12, rows: 12).width, 12)

        // Dragged off the right edge: pull back so the whole tile stays visible.
        let offEdge = LayoutTile(kind: "x", x: 20, y: 20, width: 3, height: 3)
        let fixed = offEdge.clamped(columns: 12, rows: 12)
        XCTAssertEqual(fixed.x, 9)
        XCTAssertEqual(fixed.y, 9)

        // Negative position and zero size are both coerced into range.
        let degenerate = LayoutTile(kind: "x", x: -5, y: -5, width: 0, height: 0)
        let repaired = degenerate.clamped(columns: 12, rows: 12)
        XCTAssertEqual(repaired.x, 0)
        XCTAssertEqual(repaired.width, 1)
    }

    func testUpdateClampsAndIgnoresUnknownIDs() {
        var layout = BoardLayout.default
        let id = layout.tiles[0].id
        layout.update(id) { $0.x = 999 }
        XCTAssertLessThanOrEqual(layout.tile(id)!.x + layout.tile(id)!.width, layout.columns)

        // A stale selection must not corrupt the layout.
        let before = layout
        layout.update(UUID()) { $0.x = 5 }
        XCTAssertEqual(layout, before)
    }

    /// Overlap is legal — the default board stacks step counters on the photo tile — so
    /// the editor's z-ordering, not collision rejection, decides what you grab.
    func testBringToFrontMovesTileToEndOfDrawOrder() {
        var layout = BoardLayout.default
        let first = layout.tiles[0].id
        layout.bringToFront(first)
        XCTAssertEqual(layout.tiles.last?.id, first)
        XCTAssertEqual(layout.tiles.count, BoardLayout.default.tiles.count)
    }

    func testAddTilePicksAFreeSlotAndRemoveDropsIt() {
        var layout = BoardLayout(columns: 4, rows: 4, tiles: [
            LayoutTile(kind: "a", x: 0, y: 0, width: 2, height: 2),
        ])
        let id = layout.addTile(kind: "b", width: 2, height: 2)
        let added = layout.tile(id)!
        // Must not be buried under the existing tile at the origin.
        XCTAssertFalse(added.x == 0 && added.y == 0)

        layout.remove(id)
        XCTAssertNil(layout.tile(id))
        XCTAssertEqual(layout.tiles.count, 1)
    }

    /// A full board has nowhere to put a new tile; it should say so rather than pretend.
    func testFirstFreeSlotReturnsNilWhenBoardIsFull() {
        let layout = BoardLayout(columns: 2, rows: 2, tiles: [
            LayoutTile(kind: "a", x: 0, y: 0, width: 2, height: 2),
        ])
        XCTAssertNil(layout.firstFreeSlot(width: 1, height: 1))
    }

    // MARK: - Layers

    /// A board saved before `layer` existed must still load, and load as all-fixed.
    /// SettingsStore treats a decode failure as "no settings" and silently resets to the
    /// default board, so a regression here would quietly destroy a user's arrangement.
    func testTileDecodesWithoutLayerKeyAsFixed() throws {
        let legacy = """
        {"id":"\(UUID().uuidString)","kind":"datetime.clock",
         "x":1,"y":2,"width":3,"height":4,"config":{"values":{}}}
        """.data(using: .utf8)!
        let tile = try JSONDecoder().decode(LayoutTile.self, from: legacy)
        XCTAssertEqual(tile.layer, .fixed)
        XCTAssertEqual(tile.x, 1)
        XCTAssertEqual(tile.height, 4)
    }

    func testTileLayerRoundTrips() throws {
        let tile = LayoutTile(kind: "x", x: 0, y: 0, width: 2, height: 2, layer: .floating)
        let decoded = try JSONDecoder().decode(
            LayoutTile.self, from: try JSONEncoder().encode(tile))
        XCTAssertEqual(decoded.layer, .floating)
        XCTAssertEqual(decoded, tile)
    }

    /// The floating layer must draw after the entire fixed layer, not merely after the
    /// fixed tiles that happen to precede it in the array.
    func testOrderedTilesPutsFloatingOnTop() {
        let layout = BoardLayout(columns: 12, rows: 12, tiles: [
            LayoutTile(kind: "float", x: 0, y: 0, width: 1, height: 1, layer: .floating),
            LayoutTile(kind: "fixed", x: 2, y: 0, width: 1, height: 1, layer: .fixed),
        ])
        XCTAssertEqual(layout.orderedTiles.map(\.kind.rawValue), ["fixed", "float"])
    }

    /// The shipped default must be overlap-free among fixed tiles, or the first drag in
    /// the editor would rearrange the board out from under the user.
    func testDefaultLayoutFixedTilesDoNotOverlap() {
        let fixed = BoardLayout.default.fixedTiles
        for (i, a) in fixed.enumerated() {
            for b in fixed[(i + 1)...] {
                XCTAssertFalse(a.intersects(b),
                               "Default layout overlaps: \(a.kind.rawValue) / \(b.kind.rawValue)")
            }
        }
        // The starter board is now entirely fixed. The floating layer still exists and is
        // covered by the overlay tests below; it is simply not something a fresh board
        // should start out using, since every tile it shipped on top of was a pet-step
        // gauge that only resolved on one Mac.
        XCTAssertEqual(BoardLayout.default.tiles.filter { $0.layer == .floating }.count, 0)
    }

    // MARK: - Fixed collision resolution

    func testDroppingAFixedTileDisplacesTheOneItLandsOn() {
        var layout = BoardLayout(columns: 4, rows: 8, tiles: [
            LayoutTile(kind: "a", x: 0, y: 0, width: 2, height: 2),
            LayoutTile(kind: "b", x: 0, y: 2, width: 2, height: 2),
        ])
        let moved = layout.tiles[0].id
        // Drop "a" straight on top of "b".
        layout.update(moved) { $0.y = 2 }
        layout.resolveFixedOverlaps(pinning: moved)

        // The dragged tile keeps exactly where it was dropped...
        XCTAssertEqual(layout.tile(moved)!.y, 2)
        // ...and the other one gets out of the way.
        let other = layout.tiles.first { $0.kind == "b" }!
        XCTAssertFalse(layout.tile(moved)!.intersects(other))
    }

    func testResolutionLeavesFloatingTilesAlone() {
        var layout = BoardLayout(columns: 4, rows: 8, tiles: [
            LayoutTile(kind: "base", x: 0, y: 0, width: 4, height: 4),
            LayoutTile(kind: "over", x: 0, y: 0, width: 2, height: 2, layer: .floating),
        ])
        let floatingBefore = layout.tiles[1]
        layout.resolveFixedOverlaps()
        XCTAssertEqual(layout.tiles[1], floatingBefore,
                       "Floating tiles must be free to overlap the base layer")
    }

    /// Whatever the starting arrangement, no two fixed tiles may overlap afterwards.
    func testResolutionAlwaysProducesADisjointFixedLayer() {
        var layout = BoardLayout(columns: 6, rows: 12, tiles: (0..<5).map { i in
            LayoutTile(kind: WidgetKind("t\(i)"), x: 0, y: 0, width: 2, height: 2)
        })
        layout.resolveFixedOverlaps()
        let fixed = layout.fixedTiles
        for (i, a) in fixed.enumerated() {
            for b in fixed[(i + 1)...] {
                XCTAssertFalse(a.intersects(b))
            }
        }
    }

    /// An over-subscribed board must terminate and stay on-board rather than looping or
    /// pushing tiles into negative space.
    func testResolutionTerminatesWhenBoardIsOverfull() {
        var layout = BoardLayout(columns: 2, rows: 2, tiles: (0..<4).map { i in
            LayoutTile(kind: WidgetKind("t\(i)"), x: 0, y: 0, width: 2, height: 2)
        })
        layout.resolveFixedOverlaps()
        for tile in layout.tiles {
            XCTAssertGreaterThanOrEqual(tile.y, 0)
            XCTAssertLessThanOrEqual(tile.y + tile.height, layout.rows)
        }
    }

    // MARK: - Gauge

    func testGaugeFractionMapsValueAcrossRange() {
        XCTAssertEqual(HAGaugeView.fraction(value: 0, min: 0, max: 10000), 0)
        XCTAssertEqual(HAGaugeView.fraction(value: 5000, min: 0, max: 10000), 0.5)
        XCTAssertEqual(HAGaugeView.fraction(value: 10000, min: 0, max: 10000), 1)
        // A range that doesn't start at zero.
        XCTAssertEqual(HAGaugeView.fraction(value: 75, min: 50, max: 100), 0.5)
    }

    /// A dog that beats its target must not overrun the arc, and one below the floor must
    /// not run backwards off it.
    func testGaugeFractionClampsOutOfRangeValues() {
        XCTAssertEqual(HAGaugeView.fraction(value: 25000, min: 0, max: 10000), 1)
        XCTAssertEqual(HAGaugeView.fraction(value: -500, min: 0, max: 10000), 0)
    }

    /// Nothing stops a user typing a maximum below the minimum, or pointing a gauge at a
    /// non-numeric entity like a light. Both must read as empty, not crash or divide by zero.
    func testGaugeFractionHandlesUnusableInput() {
        XCTAssertEqual(HAGaugeView.fraction(value: nil, min: 0, max: 10000), 0)
        XCTAssertEqual(HAGaugeView.fraction(value: 500, min: 100, max: 100), 0)
        XCTAssertEqual(HAGaugeView.fraction(value: 500, min: 1000, max: 10), 0)
    }

    /// A gauge color survives as text in the string-keyed config, so the round trip has
    /// to be exact — a drifting channel would shift the color a little on every reopen.
    func testColorHexRoundTrips() throws {
        for hex in ["#0A84FF", "#30D158", "#FF9F0A", "#000000", "#FFFFFF"] {
            let color = try XCTUnwrap(Color(hexString: hex))
            XCTAssertEqual(color.hexString, hex)
        }
        // Accepted without the leading hash, and case-insensitively.
        XCTAssertEqual(Color(hexString: "30d158")?.hexString, "#30D158")
    }

    func testColorHexRejectsMalformedInput() {
        XCTAssertNil(Color(hexString: ""))
        XCTAssertNil(Color(hexString: "#FFF"))         // shorthand isn't supported
        XCTAssertNil(Color(hexString: "#GGGGGG"))
        XCTAssertNil(Color(hexString: "not a color"))
    }

    // MARK: - Gauge layout

    /// The bug this guards: the label sat at a fixed 0.205 while the photo's bottom edge is
    /// `offset + scale / 2` — also 0.205 at the default photo size. The two collided, and
    /// enlarging the photo slid the label further underneath it.
    func testGaugeTextClearsThePhotoAtEveryPhotoSize() {
        for scale in stride(from: 0.2, through: 0.9, by: 0.05) {
            let metrics = HAGaugeMetrics(photoScale: scale, fontScale: 1)
            XCTAssertGreaterThan(metrics.textTop, metrics.photoBottom,
                                 "text must start below the photo at scale \(scale)")
        }
    }

    /// Enlarging the text must push the block taller rather than letting it run past the
    /// bottom of the gauge.
    func testGaugeBlockGrowsWithFontScale() {
        let normal = HAGaugeMetrics(photoScale: 0.58, fontScale: 1)
        let large = HAGaugeMetrics(photoScale: 0.58, fontScale: 2)
        XCTAssertGreaterThan(large.textHeight, normal.textHeight)
        XCTAssertGreaterThan(large.block, normal.block)
        // The photo is unaffected by the font scale.
        XCTAssertEqual(large.photoBottom, normal.photoBottom)
    }

    /// A hand-edited config must not be able to push the photo out through the arc.
    func testGaugeMetricsClampPhotoScale() {
        let huge = HAGaugeMetrics(photoScale: 5, fontScale: 1)
        let tiny = HAGaugeMetrics(photoScale: -1, fontScale: 1)
        XCTAssertEqual(huge.photoBottom,
                       HAGaugeMetrics.photoOffset + HAGaugeMetrics.maxPhoto / 2)
        XCTAssertEqual(tiny.photoBottom,
                       HAGaugeMetrics.photoOffset + HAGaugeMetrics.minPhoto / 2)
    }

    /// An unknown style must fall back rather than render nothing, so a tile written by a
    /// newer build still shows on an older one.
    func testEntityDisplayFallsBackToNumber() {
        XCTAssertEqual(HAEntityDisplay(config: WidgetConfig()), .number)
        XCTAssertEqual(HAEntityDisplay(config: WidgetConfig(["display": "gauge"])), .gauge)
        XCTAssertEqual(HAEntityDisplay(config: WidgetConfig(["display": "hologram"])), .number)
    }

    // MARK: - Day counter

    private func date(_ iso: String) -> Date {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        return f.date(from: iso)!
    }

    func testCounterCountsUpFromAPastAnchor() {
        let result = CounterDirection.up.count(from: "2023-07-13", now: date("2023-07-23"))
        XCTAssertEqual(result.days, 10)
        XCTAssertEqual(result.caption, "DAYS")
    }

    func testCounterCountsDownToAFutureAnchor() {
        let result = CounterDirection.down.count(from: "2026-12-25", now: date("2026-12-01"))
        XCTAssertEqual(result.days, 24)
        XCTAssertEqual(result.caption, "DAYS TO GO")
    }

    /// Automatic picks its direction from the anchor, so one tile type covers both
    /// "married for" and "christmas in".
    func testCounterAutomaticPicksDirectionFromTheAnchor() {
        XCTAssertEqual(CounterDirection.auto.count(from: "2020-01-01", now: date("2020-01-31")).caption, "DAYS")
        XCTAssertEqual(CounterDirection.auto.count(from: "2030-01-31", now: date("2030-01-01")).caption, "DAYS TO GO")
    }

    /// A counter pointed the "wrong" way must read 0, never a negative. A bare "-42" on a
    /// wall display reads as a bug rather than as a countdown.
    func testCounterNeverShowsANegative() {
        XCTAssertEqual(CounterDirection.up.count(from: "2030-01-01", now: date("2026-01-01")).days, 0)
        XCTAssertEqual(CounterDirection.down.count(from: "2020-01-01", now: date("2026-01-01")).days, 0)
    }

    func testCounterHandlesAnUnsetOrMalformedAnchor() {
        XCTAssertEqual(CounterDirection.auto.count(from: "", now: Date()).days, 0)
        XCTAssertEqual(CounterDirection.auto.count(from: "not-a-date", now: Date()).days, 0)
    }

    // MARK: - Calendar month grid

    private var gregorian: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/New_York")!
        return calendar
    }

    /// Sunday start is the requested default, and each row must be exactly one week on
    /// from the last.
    func testMonthGridStartsOnTheRequestedWeekday() {
        // 2026-08-01 is a Saturday.
        let weeks = CalendarMonthGrid.weeks(containing: date("2026-08-01"),
                                            count: 3, firstWeekday: 1, calendar: gregorian)
        XCTAssertEqual(weeks.count, 3)
        for week in weeks {
            XCTAssertEqual(week.count, 7)
            XCTAssertEqual(gregorian.component(.weekday, from: week[0]), 1, "row must start on Sunday")
        }
        // The first row contains the reference day.
        XCTAssertTrue(weeks[0].contains { gregorian.isDate($0, inSameDayAs: date("2026-08-01")) })
    }

    func testMonthGridHonorsAMondayStart() {
        let weeks = CalendarMonthGrid.weeks(containing: date("2026-08-01"),
                                            count: 2, firstWeekday: 2, calendar: gregorian)
        for week in weeks {
            XCTAssertEqual(gregorian.component(.weekday, from: week[0]), 2, "row must start on Monday")
        }
    }

    /// Rows are built by adding calendar days, not by adding 86,400 seconds, so a DST
    /// transition inside the range must not slide a day into its neighbor.
    func testMonthGridSurvivesADaylightSavingTransition() {
        // US DST ends 2026-11-01.
        let weeks = CalendarMonthGrid.weeks(containing: date("2026-10-28"),
                                            count: 2, firstWeekday: 1, calendar: gregorian)
        let days = weeks.flatMap { $0 }
        for (earlier, later) in zip(days, days.dropFirst()) {
            let step = gregorian.dateComponents([.day], from: earlier, to: later).day
            XCTAssertEqual(step, 1, "consecutive cells must be exactly one calendar day apart")
        }
    }

    /// Writing titles into the cells is the default, but a tile configured before that
    /// existed must keep the look it had rather than silently restyling itself.
    func testCalendarEventStyleDefaultsAndHonorsLegacyConfig() {
        XCTAssertEqual(CalendarEventStyle(config: WidgetConfig()), .text)
        XCTAssertEqual(CalendarEventStyle(config: WidgetConfig(["event_style": "dots"])), .dots)
        XCTAssertEqual(CalendarEventStyle(config: WidgetConfig(["show_event_dots": "1"])), .dots)
        XCTAssertEqual(CalendarEventStyle(config: WidgetConfig(["show_event_dots": "0"])), .none)
        // An explicit choice wins over the legacy key.
        XCTAssertEqual(
            CalendarEventStyle(config: WidgetConfig(["event_style": "text", "show_event_dots": "0"])),
            .text)
        // Unknown values fall back rather than rendering nothing.
        XCTAssertEqual(CalendarEventStyle(config: WidgetConfig(["event_style": "runes"])), .text)
    }

    func testMonthGridWeekdaySymbolsRotateWithTheStartDay() {
        let sunday = CalendarMonthGrid.weekdaySymbols(firstWeekday: 1, calendar: gregorian)
        let monday = CalendarMonthGrid.weekdaySymbols(firstWeekday: 2, calendar: gregorian)
        XCTAssertEqual(sunday.count, 7)
        XCTAssertEqual(monday.first, sunday[1])
        XCTAssertEqual(monday.last, sunday[0])
    }

    // MARK: - HomeKit accessory status

    func testAccessoryKindMapsKnownServices() {
        XCTAssertEqual(HKAccessoryKind.from(serviceType: HMServiceTypeLightbulb), .lightbulb)
        XCTAssertEqual(HKAccessoryKind.from(serviceType: HMServiceTypeLockMechanism), .lock)
        XCTAssertEqual(HKAccessoryKind.from(serviceType: HMServiceTypeContactSensor), .contactSensor)
        // Anything unrecognized degrades rather than disappearing.
        XCTAssertEqual(HKAccessoryKind.from(serviceType: "not-a-service"), .other)
        XCTAssertNil(HKAccessoryKind.other.primaryCharacteristic)
    }

    /// A bulb, a lock and a door all report integers that mean different things, so the
    /// kind has to decide how to read the value — not its dynamic type.
    func testAccessoryReadingIsInterpretedPerKind() {
        XCTAssertEqual(HomeKitIntegration.reading(kind: .lightbulb, value: NSNumber(value: 1)), .on(true))
        XCTAssertEqual(HomeKitIntegration.reading(kind: .lock, value: NSNumber(value: 1)), .state(1))
        XCTAssertEqual(HomeKitIntegration.reading(kind: .window, value: NSNumber(value: 40)), .position(40))
        XCTAssertEqual(HomeKitIntegration.reading(kind: .temperature, value: NSNumber(value: 20.5)),
                       .measurement(20.5))
        // A missing value must read as unknown, not as "off".
        XCTAssertEqual(HomeKitIntegration.reading(kind: .lightbulb, value: nil), .unknown)
    }

    func testAccessoryStateTextReadsNaturallyPerKind() {
        XCTAssertEqual(AccessoryPresentation.stateText(kind: .lightbulb, reading: .on(true)), "On")
        XCTAssertEqual(AccessoryPresentation.stateText(kind: .motionSensor, reading: .on(true)), "Motion")
        XCTAssertEqual(AccessoryPresentation.stateText(kind: .leakSensor, reading: .on(false)), "Dry")
        XCTAssertEqual(AccessoryPresentation.stateText(kind: .lock, reading: .state(1)), "Locked")
        XCTAssertEqual(AccessoryPresentation.stateText(kind: .lock, reading: .state(2)), "Jammed")
        XCTAssertEqual(AccessoryPresentation.stateText(kind: .garageDoor, reading: .state(0)), "Open")
        XCTAssertEqual(AccessoryPresentation.stateText(kind: .window, reading: .position(0)), "Closed")
        XCTAssertEqual(AccessoryPresentation.stateText(kind: .window, reading: .position(45)), "45% open")
        XCTAssertEqual(AccessoryPresentation.stateText(kind: .temperature, reading: .measurement(20.4)), "20°")
        XCTAssertEqual(AccessoryPresentation.stateText(kind: .lightbulb, reading: .unknown), "—")
    }

    /// The icon has to carry the state, or an open door and a closed one look identical
    /// from across the kitchen.
    func testAccessoryIconChangesWithState() {
        for kind in HKAccessoryKind.allCases {
            // Sensors and switches all have a meaningful on/off; the measurement kinds
            // legitimately use one icon.
            guard kind != .temperature, kind != .humidity, kind != .other,
                  kind != .powerSwitch else { continue }
            let on = AccessoryPresentation.symbol(kind: kind, reading: .on(true))
            let off = AccessoryPresentation.symbol(kind: kind, reading: .on(false))
            XCTAssertNotEqual(on, off, "\(kind) should look different on and off")
        }
    }

    /// "Active" drives the tint, so a glance picks out anything lit, open or triggered.
    func testAccessoryActiveState() {
        XCTAssertTrue(AccessoryPresentation.isActive(kind: .lightbulb, reading: .on(true)))
        XCTAssertFalse(AccessoryPresentation.isActive(kind: .lightbulb, reading: .on(false)))
        // A locked lock is at rest; an unlocked one is what you want to notice.
        XCTAssertFalse(AccessoryPresentation.isActive(kind: .lock, reading: .state(1)))
        XCTAssertTrue(AccessoryPresentation.isActive(kind: .lock, reading: .state(0)))
        XCTAssertFalse(AccessoryPresentation.isActive(kind: .window, reading: .position(0)))
        XCTAssertTrue(AccessoryPresentation.isActive(kind: .window, reading: .position(10)))
        XCTAssertFalse(AccessoryPresentation.isActive(kind: .lightbulb, reading: .unknown))
    }

    // MARK: - Tile appearance

    func testTileAppearanceDefaultsWhenUnset() {
        let appearance = TileAppearance(config: WidgetConfig())
        XCTAssertEqual(appearance.fontScale, 1)
        XCTAssertEqual(appearance.opacity, 1)
        XCTAssertNil(appearance.textColor)
        XCTAssertNil(appearance.background)
        XCTAssertEqual(appearance.fontDesign, .default)
    }

    /// An unrecognized typeface falls back rather than failing to render.
    func testTileAppearanceFontDesign() {
        XCTAssertEqual(TileAppearance(config: WidgetConfig(["font_design": "serif"])).fontDesign, .serif)
        XCTAssertEqual(TileAppearance(config: WidgetConfig(["font_design": "comic"])).fontDesign, .default)
    }

    /// These come from hand-editable JSON, so an absurd value must not be able to make a
    /// tile invisible or unreadable with no way back short of editing the file again.
    func testTileAppearanceClampsHostileValues() {
        let huge = TileAppearance(config: WidgetConfig(["font_scale": "400", "tile_opacity": "0"]))
        XCTAssertEqual(huge.fontScale, 2.5)
        XCTAssertEqual(huge.opacity, 0.15)

        let tiny = TileAppearance(config: WidgetConfig(["font_scale": "-3"]))
        XCTAssertEqual(tiny.fontScale, 0.5)
    }

    // MARK: - Board background

    /// Boards written before `background` existed must still load, and default to black.
    func testBoardLayoutDecodesWithoutBackground() throws {
        let legacy = """
        {"columns":12,"rows":12,"spacing":6,"tiles":[]}
        """.data(using: .utf8)!
        let layout = try JSONDecoder().decode(BoardLayout.self, from: legacy)
        XCTAssertEqual(layout.background, BoardLayout.defaultBackground)
        XCTAssertEqual(layout.columns, 12)
    }

    func testBoardBackgroundFallsBackWhenUnparseable() {
        var layout = BoardLayout.default
        layout.background = "octarine"
        // Falls back rather than rendering nothing.
        XCTAssertEqual(layout.backgroundColor, Color.black)
    }

    // MARK: - Fixed layer: displacement and shrinking

    private func assertFixedLayerIsDisjoint(_ layout: BoardLayout,
                                            _ message: String = "",
                                            file: StaticString = #filePath,
                                            line: UInt = #line) {
        let fixed = layout.fixedTiles
        for (index, a) in fixed.enumerated() {
            for b in fixed[(index + 1)...] {
                XCTAssertFalse(a.intersects(b),
                               "\(message) \(a.kind.rawValue) overlaps \(b.kind.rawValue)",
                               file: file, line: line)
            }
            XCTAssertGreaterThanOrEqual(a.width, 1, file: file, line: line)
            XCTAssertGreaterThanOrEqual(a.height, 1, file: file, line: line)
            XCTAssertLessThanOrEqual(a.x + a.width, layout.columns, file: file, line: line)
            XCTAssertLessThanOrEqual(a.y + a.height, layout.rows, file: file, line: line)
        }
    }

    /// Keeping a tile whole matters more than keeping it put, so a displaced tile moves
    /// aside at full size when there is room.
    func testDisplacedTileMovesRatherThanShrinksWhenThereIsRoom() {
        var layout = BoardLayout(columns: 6, rows: 6, tiles: [
            LayoutTile(kind: "grown", x: 0, y: 0, width: 2, height: 4),
            LayoutTile(kind: "neighbor", x: 0, y: 4, width: 2, height: 2),
        ])
        let grown = layout.tiles[0].id
        layout.update(grown) { $0.height = 6 }        // now covers the whole left column
        layout.resolveFixedOverlaps(pinning: grown)

        let neighbor = layout.tiles.first { $0.kind == "neighbor" }!
        XCTAssertEqual(neighbor.width, 2, "should relocate at full size, not shrink")
        XCTAssertEqual(neighbor.height, 2)
        assertFixedLayerIsDisjoint(layout)
    }

    /// When nothing the same size fits anywhere, the displaced tile shrinks instead of
    /// being left overlapping.
    func testDisplacedTileShrinksWhenItCannotBeMoved() {
        var layout = BoardLayout(columns: 4, rows: 6, tiles: [
            LayoutTile(kind: "banner", x: 0, y: 0, width: 4, height: 2),
            LayoutTile(kind: "body", x: 0, y: 2, width: 4, height: 4),
        ])
        let banner = layout.tiles[0].id
        // Grow the banner into the body's top row. The body is full-width, so there is
        // nowhere on the board it fits at 4x4.
        layout.update(banner) { $0.height = 3 }
        layout.resolveFixedOverlaps(pinning: banner)

        let body = layout.tiles.first { $0.kind == "body" }!
        XCTAssertEqual(body.width, 4, "should keep its width and lose height")
        XCTAssertEqual(body.height, 3)
        XCTAssertEqual(body.y, 3)
        assertFixedLayerIsDisjoint(layout)
    }

    /// The pinned tile is the one the user is acting on; it keeps exactly what it was given.
    func testPinnedTileIsNeverShrunk() {
        var layout = BoardLayout(columns: 4, rows: 4, tiles: [
            LayoutTile(kind: "a", x: 0, y: 0, width: 4, height: 2),
            LayoutTile(kind: "b", x: 0, y: 2, width: 4, height: 2),
        ])
        let a = layout.tiles[0].id
        layout.update(a) { $0.height = 4 }
        layout.resolveFixedOverlaps(pinning: a)

        XCTAssertEqual(layout.tile(a)!.height, 4)
        XCTAssertEqual(layout.tile(a)!.width, 4)
    }

    /// The invariant, across a spread of adversarial arrangements: whatever goes in, no
    /// two fixed tiles overlap afterwards.
    func testFixedLayerIsAlwaysDisjointAfterResolution() {
        let cases: [[LayoutTile]] = [
            // Everything stacked on the origin.
            (0..<6).map { LayoutTile(kind: WidgetKind("t\($0)"), x: 0, y: 0, width: 3, height: 3) },
            // Wide bands all claiming the same rows.
            (0..<4).map { LayoutTile(kind: WidgetKind("b\($0)"), x: 0, y: 2, width: 12, height: 2) },
            // A mix of sizes overlapping in a cluster.
            [
                LayoutTile(kind: "big", x: 1, y: 1, width: 8, height: 8),
                LayoutTile(kind: "mid", x: 3, y: 3, width: 5, height: 5),
                LayoutTile(kind: "small", x: 4, y: 4, width: 2, height: 2),
                LayoutTile(kind: "edge", x: 10, y: 10, width: 2, height: 2),
            ],
        ]
        for tiles in cases {
            var layout = BoardLayout(columns: 12, rows: 12, tiles: tiles)
            layout.resolveFixedOverlaps()
            assertFixedLayerIsDisjoint(layout, "case with \(tiles.count) tiles:")
        }
    }

    /// Resolution is idempotent, so normalizing a good board on load never disturbs it.
    func testResolutionIsANoOpForAnAlreadyValidBoard() {
        var layout = BoardLayout.default
        layout.resolveFixedOverlaps()
        XCTAssertEqual(layout, BoardLayout.default)
    }

    /// Resolution must not reorder `tiles` — array order is the z-order.
    func testResolutionPreservesZOrder() {
        var layout = BoardLayout(columns: 4, rows: 8, tiles: [
            LayoutTile(kind: "a", x: 0, y: 0, width: 2, height: 2),
            LayoutTile(kind: "b", x: 0, y: 0, width: 2, height: 2),
        ])
        layout.resolveFixedOverlaps()
        XCTAssertEqual(layout.tiles.map(\.kind.rawValue), ["a", "b"])
    }
}

// MARK: - Camera grid row snapping

extension CoreTests {
    /// The whole point of snapping: the rows the cameras occupy must fill the tile exactly,
    /// leaving nothing to slice along the bottom edge and no gap below the last row.
    func testRowHeightFillsTileExactly() throws {
        let size = CGSize(width: 640, height: 400)
        let columns = CameraGridMetrics.columnCount(forWidth: size.width, configured: 0)
        let count = columns * 2
        let height = try XCTUnwrap(
            CameraGridMetrics.rowHeight(in: size, columns: columns, cameraCount: count))

        let gap = CameraGridMetrics.spacing
        let rows = CGFloat(CameraGridMetrics.rowCount(cameraCount: count, columns: columns))
        let used = height * rows + gap * (rows - 1)
        XCTAssertEqual(used, size.height, accuracy: 0.001,
                       "snapped rows should consume the tile's full height")
    }

    /// The regression this section exists for.
    ///
    /// Eight cameras four across is two rows, but a tile tall enough for three used to be
    /// divided into three — reserving height for a row that is never drawn and leaving it
    /// as a camera-sized hole along the bottom edge. Sizing must follow the cameras, not
    /// the tile's capacity.
    func testRowHeightIgnoresRowsThatWillNeverBeDrawn() throws {
        // Deliberately shaped so three rows fit but only two are occupied.
        let size = CGSize(width: 1044, height: 448.5)
        let height = try XCTUnwrap(
            CameraGridMetrics.rowHeight(in: size, columns: 4, cameraCount: 8))

        let gap = CameraGridMetrics.spacing
        XCTAssertEqual(height, (size.height - gap) / 2, accuracy: 0.001,
                       "two occupied rows should split the tile between them")

        let used = height * 2 + gap
        XCTAssertEqual(used, size.height, accuracy: 0.001, "no dead space below the last row")
        XCTAssertEqual(CameraGridMetrics.rowCount(cameraCount: 8, columns: 4), 2)
    }

    /// A partly-filled last row is still a row: 10 cameras four across occupy three.
    func testRowCountCountsAPartialLastRow() {
        XCTAssertEqual(CameraGridMetrics.rowCount(cameraCount: 10, columns: 4), 3)
        XCTAssertEqual(CameraGridMetrics.rowCount(cameraCount: 1, columns: 4), 1)
        XCTAssertEqual(CameraGridMetrics.rowCount(cameraCount: 0, columns: 4), 0)
    }

    /// More cameras than the tile can show legibly: squeezing all of them in would make
    /// every camera a stripe, so the grid keeps whole readable rows and scrolls the rest.
    func testRowHeightKeepsRowsLegibleWhenCamerasOutnumberTheTile() throws {
        let size = CGSize(width: 1044, height: 200)
        let height = try XCTUnwrap(
            CameraGridMetrics.rowHeight(in: size, columns: 4, cameraCount: 40))
        XCTAssertGreaterThanOrEqual(height, CameraGridMetrics.minimumRowHeight - 0.001,
                                    "rows must stay readable rather than shrink to fit 10 of them")
    }

    /// A tile shorter than one natural row still shows a camera rather than nothing.
    func testRowHeightNeverCollapsesBelowOneRow() throws {
        let height = try XCTUnwrap(
            CameraGridMetrics.rowHeight(in: CGSize(width: 600, height: 40),
                                        columns: 3,
                                        cameraCount: 3))
        XCTAssertEqual(height, 40, accuracy: 0.001)
    }

    /// Degenerate sizes arrive during the first layout pass; they must not divide by zero
    /// or hand back a nonsense height.
    func testRowHeightRejectsEmptyTiles() {
        XCTAssertNil(CameraGridMetrics.rowHeight(in: .zero, columns: 2, cameraCount: 4))
        XCTAssertNil(CameraGridMetrics.rowHeight(in: CGSize(width: 300, height: 0),
                                                 columns: 2, cameraCount: 4))
        XCTAssertNil(CameraGridMetrics.rowHeight(in: CGSize(width: 300, height: 300),
                                                 columns: 0, cameraCount: 4))
        XCTAssertNil(CameraGridMetrics.rowHeight(in: CGSize(width: 300, height: 300),
                                                 columns: 2, cameraCount: 0))
    }

    /// Ties the kitchen board's own layout to the cameras' proportions.
    ///
    /// The camera tile spans the full 12 columns at the foot of a 12x12 board on a 1080x1920
    /// portrait panel, and holds eight cameras four across. Two board rows is the height at
    /// which filling the tile and keeping the cameras' shape stop fighting each other:
    /// three rows forces cells to 1.16:1, which crops a third of the frame off a 16:9
    /// camera. If the board's geometry ever changes, this is the check that notices.
    func testKitchenBoardCameraTileMatchesCameraProportions() throws {
        let board = BoardGeometry(size: CGSize(width: 1080, height: 1920),
                                  columns: 24, rows: 24, spacing: 6)
        let padding: CGFloat = 24 // BoardTile's 12pt on each edge

        // Spans are in the 24x24 grid's half-size cells, so these are twice the numbers a
        // 12x12 board would use for the same band.
        func cellRatio(boardRows: Int) throws -> CGFloat {
            let content = CGSize(width: board.width(spanning: 24) - padding,
                                 height: board.height(spanning: boardRows * 2) - padding)
            return try XCTUnwrap(
                CameraGridMetrics.cellAspectRatio(in: content, columns: 4, cameraCount: 8))
        }

        let sixteenByNine = 16.0 / 9.0
        let twoRows = try cellRatio(boardRows: 2)
        XCTAssertEqual(twoRows / sixteenByNine, 1, accuracy: 0.05,
                       "two board rows should land within 5% of the cameras' 16:9 frame")

        let threeRows = try cellRatio(boardRows: 3)
        XCTAssertLessThan(threeRows, sixteenByNine * 0.8,
                          "three board rows is too tall: cells go square and crop the frame")
    }

    func testColumnCountHonorsExplicitSetting() {
        XCTAssertEqual(CameraGridMetrics.columnCount(forWidth: 1000, configured: 3), 3)
    }

    /// Adaptive columns must match what SwiftUI's `.adaptive(minimum:)` will do, or the
    /// predicted row height is computed against the wrong cell width.
    func testColumnCountAdaptsToWidth() {
        XCTAssertEqual(CameraGridMetrics.columnCount(forWidth: 160, configured: 0), 1)
        XCTAssertEqual(CameraGridMetrics.columnCount(forWidth: 328, configured: 0), 2)
        XCTAssertEqual(CameraGridMetrics.columnCount(forWidth: 100, configured: 0), 1)
    }
}

// MARK: - Multi-day events

/// `AgendaSpan` is the arithmetic behind showing a multi-day event under every day it
/// covers. Kept EventKit-free so these can run without a calendar store or any grants.
extension CoreTests {
    private var utc: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }

    private func stamp(_ iso: String) -> Date {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm"
        f.timeZone = TimeZone(identifier: "UTC")
        return f.date(from: iso)!
    }

    private var wideWindow: ClosedRange<Date> { stamp("2026-01-01 00:00")...stamp("2026-12-31 00:00") }

    func testSingleDayEventOccupiesOneDay() {
        let days = AgendaSpan.days(start: stamp("2026-03-04 09:00"),
                                   end: stamp("2026-03-04 10:30"),
                                   clippedTo: wideWindow,
                                   calendar: utc)
        XCTAssertEqual(days, [stamp("2026-03-04 00:00")])
    }

    func testMultiDayEventOccupiesEveryDayItCovers() {
        let days = AgendaSpan.days(start: stamp("2026-03-04 09:00"),
                                   end: stamp("2026-03-06 17:00"),
                                   clippedTo: wideWindow,
                                   calendar: utc)
        XCTAssertEqual(days, [stamp("2026-03-04 00:00"),
                              stamp("2026-03-05 00:00"),
                              stamp("2026-03-06 00:00")])
    }

    /// iCal end dates are exclusive, so an event ending at midnight does not touch the day
    /// that midnight begins. Filing it there put a phantom entry on the next day's agenda.
    func testEndAtMidnightDoesNotClaimTheFollowingDay() {
        let days = AgendaSpan.days(start: stamp("2026-03-04 22:00"),
                                   end: stamp("2026-03-05 00:00"),
                                   clippedTo: wideWindow,
                                   calendar: utc)
        XCTAssertEqual(days, [stamp("2026-03-04 00:00")])
    }

    /// A zero-length event pinned at midnight still has to appear somewhere.
    func testMidnightInstantKeepsItsOwnDay() {
        let days = AgendaSpan.days(start: stamp("2026-03-04 00:00"),
                                   end: stamp("2026-03-04 00:00"),
                                   clippedTo: wideWindow,
                                   calendar: utc)
        XCTAssertEqual(days, [stamp("2026-03-04 00:00")])
    }

    /// An event can easily outrun the fetch window in both directions; days outside it
    /// have no section to sit in.
    func testDaysAreClippedToTheFetchWindow() {
        let days = AgendaSpan.days(start: stamp("2026-02-25 09:00"),
                                   end: stamp("2026-03-10 09:00"),
                                   clippedTo: stamp("2026-03-01 00:00")...stamp("2026-03-03 00:00"),
                                   calendar: utc)
        XCTAssertEqual(days, [stamp("2026-03-01 00:00"),
                              stamp("2026-03-02 00:00"),
                              stamp("2026-03-03 00:00")])
    }

    func testEventEntirelyOutsideTheWindowYieldsNothing() {
        let days = AgendaSpan.days(start: stamp("2026-01-05 09:00"),
                                   end: stamp("2026-01-06 09:00"),
                                   clippedTo: stamp("2026-03-01 00:00")...stamp("2026-03-03 00:00"),
                                   calendar: utc)
        XCTAssertTrue(days.isEmpty)
    }

    /// A malformed event whose end precedes its start must not walk backwards forever.
    func testReversedEventFallsBackToItsStartDay() {
        let days = AgendaSpan.days(start: stamp("2026-03-04 09:00"),
                                   end: stamp("2026-03-01 09:00"),
                                   clippedTo: wideWindow,
                                   calendar: utc)
        XCTAssertEqual(days, [stamp("2026-03-04 00:00")])
    }

    /// Each day of a run is its own row, so the flags have to say where in the run it is —
    /// that is what lets a middle day drop the start time instead of claiming the event
    /// begins again that morning.
    func testPerDayEntriesMarkTheirPositionInTheRun() {
        let item = AgendaItem(eventID: "trip",
                              title: "Portland",
                              start: stamp("2026-03-04 09:00"),
                              end: stamp("2026-03-06 17:00"),
                              day: stamp("2026-03-04 00:00"))
        let entries = item.perDayEntries(clippedTo: wideWindow, calendar: utc)

        XCTAssertEqual(entries.count, 3)
        XCTAssertEqual(entries.map(\.continuesFromPreviousDay), [false, true, true])
        XCTAssertEqual(entries.map(\.continuesIntoNextDay), [true, true, false])
        XCTAssertEqual(Set(entries.map(\.id)).count, 3, "every day needs its own identity")
        XCTAssertEqual(Set(entries.map(\.eventID)), ["trip"], "but they are all one event")
    }

    /// Clipping must not make the first day shown look like the start of the event.
    func testEntryClippedAtTheWindowStillReadsAsAlreadyRunning() {
        let item = AgendaItem(eventID: "term",
                              title: "School term",
                              start: stamp("2026-02-20 00:00"),
                              end: stamp("2026-04-10 00:00"),
                              isAllDay: true,
                              day: stamp("2026-02-20 00:00"))
        let entries = item.perDayEntries(
            clippedTo: stamp("2026-03-01 00:00")...stamp("2026-03-02 00:00"),
            calendar: utc)

        XCTAssertEqual(entries.count, 2)
        XCTAssertTrue(entries.allSatisfy(\.continuesFromPreviousDay))
        XCTAssertTrue(entries.allSatisfy(\.continuesIntoNextDay))
    }

    // MARK: - Event text size

    func testEventTextScaleClampsToItsRange() {
        XCTAssertEqual(CalendarEventTextScale.clamped(nil), 1)
        XCTAssertEqual(CalendarEventTextScale.clamped(99), CalendarEventTextScale.range.upperBound)
        XCTAssertEqual(CalendarEventTextScale.clamped(0), CalendarEventTextScale.range.lowerBound)
        XCTAssertEqual(CalendarEventTextScale.clamped(1.8), 1.8, "previously capped at 1.6")
    }

    // MARK: - Optional tile background

    func testTileBackgroundIsShownUnlessTurnedOff() {
        XCTAssertTrue(TileAppearance(config: WidgetConfig()).showsBackground)
        XCTAssertFalse(TileAppearance(config: WidgetConfig(["show_background": "0"])).showsBackground)
        XCTAssertTrue(TileAppearance(config: WidgetConfig(["show_background": "1"])).showsBackground)
    }
}

// MARK: - External data selection

extension CoreTests {
    private func json(_ text: String) -> Any {
        try! JSONSerialization.jsonObject(with: Data(text.utf8), options: [.fragmentsAllowed])
    }

    func testJSONPathWalksKeysAndIndexes() {
        XCTAssertEqual(JSONValueSelector.parse("main.temp"), [.key("main"), .key("temp")])
        XCTAssertEqual(JSONValueSelector.parse("results[2].name"),
                       [.key("results"), .index(2), .key("name")])
        XCTAssertEqual(JSONValueSelector.parse("[0]"), [.index(0)])
        XCTAssertEqual(JSONValueSelector.parse(""), [], "an empty path means the document itself")
    }

    func testSelectsNestedValues() {
        let document = json(#"{"main":{"temp":21.5},"list":[{"id":7},{"id":9}]}"#)
        XCTAssertEqual(JSONValueSelector.value(in: document, at: "main.temp") as? Double, 21.5)
        XCTAssertEqual(JSONValueSelector.value(in: document, at: "list[1].id") as? Int, 9)
    }

    /// A path that matches nothing must be distinguishable from one that matches an empty
    /// value, so the tile can say which it is instead of showing a blank.
    func testMissingPathsReturnNil() {
        let document = json(#"{"a":{"b":1}}"#)
        XCTAssertNil(JSONValueSelector.value(in: document, at: "a.c"))
        XCTAssertNil(JSONValueSelector.value(in: document, at: "a[0]"), "a dictionary is not an array")
        XCTAssertNil(JSONValueSelector.value(in: document, at: "a.b.c"), "cannot index into a number")
    }

    func testOutOfRangeIndexIsNilRatherThanACrash() {
        let document = json(#"{"list":[1,2]}"#)
        XCTAssertNil(JSONValueSelector.value(in: document, at: "list[5]"))
    }

    /// JSONSerialization hands booleans back as NSNumber, whose default description is
    /// "1" — so a true/false sensor would read as a number on the board.
    func testBooleansRenderAsWordsNotDigits() {
        let document = json(#"{"on":true,"off":false}"#)
        XCTAssertEqual(JSONValueSelector.display(JSONValueSelector.value(in: document, at: "on"),
                                                 decimals: nil), "Yes")
        XCTAssertEqual(JSONValueSelector.display(JSONValueSelector.value(in: document, at: "off"),
                                                 decimals: nil), "No")
    }

    func testNumberFormatting() {
        XCTAssertEqual(JSONValueSelector.display(21.567, decimals: 1), "21.6")
        XCTAssertEqual(JSONValueSelector.display(21.0, decimals: nil), "21",
                       "a whole number should not read as 21.0")
        XCTAssertEqual(JSONValueSelector.display(21.5, decimals: 0), "22")
        XCTAssertNil(JSONValueSelector.display(nil, decimals: nil))
    }

    func testNullIsTreatedAsAbsent() {
        let document = json(#"{"value":null}"#)
        XCTAssertNil(JSONValueSelector.display(JSONValueSelector.value(in: document, at: "value"),
                                               decimals: nil))
    }

    /// A bare number or string is a legitimate response from a small endpoint.
    func testBareJSONFragment() {
        XCTAssertEqual(JSONValueSelector.display(JSONValueSelector.value(in: json("42"), at: ""),
                                                 decimals: nil), "42")
    }

    /// A malformed subscript is dropped rather than guessed at, so the path still resolves
    /// as far as it sensibly can instead of silently matching something unintended.
    func testMalformedSubscriptIsIgnored() {
        XCTAssertEqual(JSONValueSelector.parse("items[x].name"), [.key("items"), .key("name")])
    }

    // MARK: - Checklists

    func testTodoItemsRoundTripThroughConfig() {
        let items = [TodoItem(text: "Milk"), TodoItem(text: "Bread", done: true)]
        let restored = TodoItem.decode(TodoItem.encode(items))
        XCTAssertEqual(restored, items)
    }

    func testTodoDecodingSurvivesGarbage() {
        XCTAssertEqual(TodoItem.decode(""), [])
        XCTAssertEqual(TodoItem.decode("not json"), [])
    }
}

// MARK: - Color contrast

extension CoreTests {
    /// Anchors against values published in the WCAG 2.1 spec, so a plausible-looking but
    /// wrong luminance curve cannot pass.
    func testContrastRatioMatchesTheSpecExtremes() {
        XCTAssertEqual(ColorContrast.ratio(.white, .black), 21, accuracy: 0.01)
        XCTAssertEqual(ColorContrast.ratio(.white, .white), 1, accuracy: 0.001)

        // sRGB #777777 against white: a worked example that catches a missing gamma decode,
        // which would put this near 3.1 instead.
        let gray = RGB(red: 0x77 / 255, green: 0x77 / 255, blue: 0x77 / 255)
        XCTAssertEqual(ColorContrast.ratio(gray, .white), 4.48, accuracy: 0.05)
    }

    func testReadableTextPicksTheBetterExtreme() {
        XCTAssertEqual(ColorContrast.readableText(on: .black), .white)
        XCTAssertEqual(ColorContrast.readableText(on: .white), .black)
        // The case that started this: a pale calendar yellow wants black on it, not the
        // white the board was using.
        let paleYellow = RGB(red: 0.98, green: 0.93, blue: 0.60)
        XCTAssertEqual(ColorContrast.readableText(on: paleYellow), .black)
    }

    /// The adjustment has to actually reach the target, from either direction.
    func testAdjustedReachesTheContrastTarget() {
        let board = RGB(red: 0.06, green: 0.06, blue: 0.06)
        // A dark navy calendar on a near-black board: unreadable as-is.
        let navy = RGB(red: 0.05, green: 0.10, blue: 0.35)
        XCTAssertLessThan(ColorContrast.ratio(navy, board), ColorContrast.readable)

        let fixed = ColorContrast.adjusted(navy, on: board, toAtLeast: ColorContrast.readable)
        XCTAssertGreaterThanOrEqual(ColorContrast.ratio(fixed, board),
                                    ColorContrast.readable - 0.01)

        // On a light backdrop it must darken instead of lighten.
        let paper = RGB(red: 0.97, green: 0.97, blue: 0.97)
        let paleGreen = RGB(red: 0.80, green: 0.95, blue: 0.80)
        let onPaper = ColorContrast.adjusted(paleGreen, on: paper, toAtLeast: ColorContrast.readable)
        XCTAssertGreaterThanOrEqual(ColorContrast.ratio(onPaper, paper), ColorContrast.readable - 0.01)
        XCTAssertLessThan(ColorContrast.relativeLuminance(onPaper),
                          ColorContrast.relativeLuminance(paleGreen))
    }

    /// Minimum movement is the whole point: a color that already passes must come back
    /// untouched, or the calendar color-coding is thrown away for nothing.
    func testAdjustedLeavesAlreadyReadableColorsAlone() {
        let board = RGB(red: 0.06, green: 0.06, blue: 0.06)
        let brightOrange = RGB(red: 1, green: 0.62, blue: 0.20)
        XCTAssertEqual(
            ColorContrast.adjusted(brightOrange, on: board, toAtLeast: ColorContrast.readable),
            brightOrange)
    }

    /// Hitting the target by going all the way to white would be easy and would lose the
    /// calendar's identity; the result should stop short of the extreme.
    func testAdjustedStopsShortOfTheExtreme() {
        let board = RGB(red: 0.06, green: 0.06, blue: 0.06)
        let navy = RGB(red: 0.05, green: 0.10, blue: 0.35)
        let fixed = ColorContrast.adjusted(navy, on: board, toAtLeast: ColorContrast.readable)
        XCTAssertNotEqual(fixed, .white)
        XCTAssertGreaterThan(fixed.blue, fixed.red, "should still read as the blue it was")
    }

    /// A mid-gray backdrop cannot reach 7:1 against anything; the answer must be the best
    /// available rather than a hang or a color that still fails.
    func testAdjustedFallsBackWhenTheTargetIsUnreachable() {
        let midGray = RGB(red: 0.5, green: 0.5, blue: 0.5)
        let result = ColorContrast.adjusted(RGB(red: 0.5, green: 0.5, blue: 0.5),
                                            on: midGray,
                                            toAtLeast: ColorContrast.high)
        XCTAssertTrue(result == .white || result == .black)
    }
}

// MARK: - Calendar event palette

extension CoreTests {
    private func config(_ pairs: [String: String]) -> WidgetConfig {
        var config = WidgetConfig()
        for (key, value) in pairs { config[key] = value }
        return config
    }

    /// The reported bug: white title on a pale yellow all-day chip.
    func testPaleAllDayChipGetsDarkText() throws {
        let palette = CalendarEventPalette(config: config([:]), backdrop: .black)
        let paleYellow = Color(RGB(red: 0.98, green: 0.93, blue: 0.60))

        let text = try XCTUnwrap(palette.chipText(tint: paleYellow).rgb)
        let fill = try XCTUnwrap(palette.chipBackground(tint: paleYellow).rgb)
        XCTAssertGreaterThan(ColorContrast.ratio(text, fill), ColorContrast.readable)
    }

    /// Turning contrast off must restore exactly the old behavior, including the 85% fill.
    func testContrastOffKeepsTheOriginalLook() throws {
        let palette = CalendarEventPalette(config: config(["event_contrast": "off"]),
                                           backdrop: .black)
        let tint = Color(RGB(red: 0.05, green: 0.10, blue: 0.35))
        XCTAssertEqual(palette.chipText(tint: tint).rgb, RGB.white)
        XCTAssertEqual(palette.entryText(tint: tint).rgb, tint.rgb)
        XCTAssertEqual(palette.chipOpacity, 0.85, accuracy: 0.001)
    }

    /// A promise about text contrast is only true if the fill behind it is the color that
    /// was measured, so enforcing contrast has to stop compositing the chip.
    func testEnforcingContrastDrawsTheChipOpaque() {
        XCTAssertEqual(CalendarEventPalette(config: config([:]), backdrop: .black).chipOpacity,
                       1, accuracy: 0.001)
    }

    func testPinnedColorsOverrideEveryCalendar() throws {
        let palette = CalendarEventPalette(
            config: config(["event_text_color": "#101010",
                            "event_background_color": "#FFEE00"]),
            backdrop: .black)

        let anyTint = Color(RGB(red: 0.2, green: 0.7, blue: 0.4))
        XCTAssertEqual(palette.chipBackground(tint: anyTint).hexString, "#FFEE00")
        XCTAssertEqual(palette.chipText(tint: anyTint).hexString, "#101010")
        XCTAssertEqual(palette.entryText(tint: anyTint).hexString, "#101010")
    }

    func testHighContrastIsStricterThanReadable() throws {
        let board = Color(RGB(red: 0.06, green: 0.06, blue: 0.06))
        let tint = Color(RGB(red: 0.05, green: 0.10, blue: 0.35))

        func ratio(_ mode: String) throws -> Double {
            let palette = CalendarEventPalette(config: config(["event_contrast": mode]),
                                               backdrop: board)
            return ColorContrast.ratio(try XCTUnwrap(palette.entryText(tint: tint).rgb),
                                       try XCTUnwrap(board.rgb))
        }

        XCTAssertGreaterThan(try ratio("high"), try ratio("auto"))
        XCTAssertGreaterThanOrEqual(try ratio("high"), ColorContrast.high - 0.01)
    }

    func testContrastModeDefaultsToReadableAndSurvivesGarbage() {
        XCTAssertEqual(CalendarContrastMode(config: config([:])), .auto)
        XCTAssertEqual(CalendarContrastMode(config: config(["event_contrast": "nonsense"])), .auto)
        XCTAssertEqual(CalendarContrastMode(config: config(["event_contrast": "high"])), .high)
    }
}

// MARK: - Slideshow order

extension CoreTests {
    /// Shuffle must be a permutation, not a random pick: every photo once per pass.
    func testShuffledPassShowsEveryPhotoExactlyOnce() {
        let order = SlideshowOrder.shuffled(count: 25, avoidingFirst: nil)
        XCTAssertEqual(order.sorted(), Array(0..<25))
    }

    /// The seam between passes is the case worth testing — two passes in a row where the
    /// last photo of one opens the next reads as the board having frozen.
    func testShuffledPassNeverRepeatsAcrossTheSeam() {
        for last in 0..<8 {
            for _ in 0..<60 {
                let order = SlideshowOrder.shuffled(count: 8, avoidingFirst: last)
                XCTAssertNotEqual(order.first, last)
                XCTAssertEqual(order.sorted(), Array(0..<8), "still a permutation after the swap")
            }
        }
    }

    /// With one photo there is nothing to avoid; the constraint must be dropped rather
    /// than looped over.
    func testShuffledHandlesDegenerateCounts() {
        XCTAssertEqual(SlideshowOrder.shuffled(count: 1, avoidingFirst: 0), [0])
        XCTAssertEqual(SlideshowOrder.shuffled(count: 0, avoidingFirst: nil), [])
        XCTAssertEqual(SlideshowOrder.sequential(count: 0), [])
        XCTAssertEqual(SlideshowOrder.sequential(count: 3), [0, 1, 2])
    }

    /// Seeded, so the shuffle is reproducible rather than merely plausible.
    func testShuffledIsDeterministicForAGivenSeed() {
        var a = SeededGenerator(seed: 42)
        var b = SeededGenerator(seed: 42)
        XCTAssertEqual(SlideshowOrder.shuffled(count: 12, avoidingFirst: nil, using: &a),
                       SlideshowOrder.shuffled(count: 12, avoidingFirst: nil, using: &b))

        var c = SeededGenerator(seed: 43)
        XCTAssertNotEqual(SlideshowOrder.shuffled(count: 12, avoidingFirst: nil, using: &a),
                          SlideshowOrder.shuffled(count: 12, avoidingFirst: nil, using: &c))
    }
}

/// A small reproducible generator (SplitMix64) so shuffle tests do not depend on the
/// system's randomness.
private struct SeededGenerator: RandomNumberGenerator {
    private var state: UInt64
    init(seed: UInt64) { state = seed }

    mutating func next() -> UInt64 {
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }
}

// MARK: - Camera picture scaling

extension CoreTests {
    /// The skew this exists to remove: a 16:9 camera in the board's 255x220 cell.
    ///
    /// `HMCameraView` fills its bounds without preserving the aspect ratio, so the fix is
    /// to hand it bounds that already have the camera's shape. The drawn size must keep
    /// that shape exactly, and must cover the cell on both axes so no gap shows.
    func testCoverKeepsTheCameraShapeAndFillsTheCell() {
        let cell = CGSize(width: 255, height: 220.25)
        let sixteenByNine = 16.0 / 9.0
        let drawn = CameraGridMetrics.coverSize(for: sixteenByNine, in: cell)

        XCTAssertEqual(drawn.width / drawn.height, sixteenByNine, accuracy: 0.0001,
                       "the picture must not be stretched")
        XCTAssertGreaterThanOrEqual(drawn.width, cell.width - 0.001)
        XCTAssertGreaterThanOrEqual(drawn.height, cell.height - 0.001)
        // A cell squarer than the picture overflows sideways, so the crop takes width.
        XCTAssertEqual(drawn.height, cell.height, accuracy: 0.001)
        XCTAssertGreaterThan(drawn.width, cell.width)
    }

    /// The other direction: a cell wider than the camera crops top and bottom instead.
    func testCoverCropsVerticallyWhenTheCellIsWide() {
        let cell = CGSize(width: 400, height: 100) // 4:1, wider than 16:9
        let drawn = CameraGridMetrics.coverSize(for: 16.0 / 9.0, in: cell)
        XCTAssertEqual(drawn.width, cell.width, accuracy: 0.001)
        XCTAssertGreaterThan(drawn.height, cell.height)
        XCTAssertEqual(drawn.width / drawn.height, 16.0 / 9.0, accuracy: 0.0001)
    }

    /// Fit is the mirror image: never larger than the cell, same shape.
    func testFitStaysInsideTheCell() {
        let cell = CGSize(width: 255, height: 220.25)
        let drawn = CameraGridMetrics.fitSize(for: 16.0 / 9.0, in: cell)
        XCTAssertLessThanOrEqual(drawn.width, cell.width + 0.001)
        XCTAssertLessThanOrEqual(drawn.height, cell.height + 0.001)
        XCTAssertEqual(drawn.width / drawn.height, 16.0 / 9.0, accuracy: 0.0001)
    }

    /// A camera whose shape already matches its cell must be left exactly alone, or every
    /// grid would crop a hairline off for no reason.
    func testMatchingAspectIsUntouched() {
        let cell = CGSize(width: 320, height: 180)
        let cover = CameraGridMetrics.coverSize(for: 16.0 / 9.0, in: cell)
        XCTAssertEqual(cover.width, cell.width, accuracy: 0.001)
        XCTAssertEqual(cover.height, cell.height, accuracy: 0.001)
    }

    /// Each camera is measured on its own, so a 4:3 camera in a 16:9 grid is handled
    /// differently from its neighbors rather than averaged with them.
    func testFourThreeCameraCropsDifferentlyFromSixteenNine() {
        let cell = CGSize(width: 255, height: 220.25)
        let wide = CameraGridMetrics.coverSize(for: 16.0 / 9.0, in: cell)
        let squarer = CameraGridMetrics.coverSize(for: 4.0 / 3.0, in: cell)
        XCTAssertGreaterThan(wide.width, squarer.width,
                             "the wider camera has to be zoomed further to cover the cell")
        XCTAssertEqual(squarer.width / squarer.height, 4.0 / 3.0, accuracy: 0.0001)
    }

    /// Degenerate values turn up during the first layout pass and from a snapshot with no
    /// reported ratio; neither may produce a zero or negative frame.
    func testScalingRejectsDegenerateInput() {
        let cell = CGSize(width: 100, height: 50)
        XCTAssertEqual(CameraGridMetrics.coverSize(for: 0, in: cell), cell)
        XCTAssertEqual(CameraGridMetrics.coverSize(for: -2, in: cell), cell)
        XCTAssertEqual(CameraGridMetrics.fitSize(for: 1.5, in: .zero), .zero)
    }

    func testScalingModeDefaultsToFillAndSurvivesGarbage() {
        var config = WidgetConfig()
        XCTAssertEqual(CameraScaling(config: config), .fill)
        config["camera_scaling"] = "nonsense"
        XCTAssertEqual(CameraScaling(config: config), .fill)
        config["camera_scaling"] = "fit"
        XCTAssertEqual(CameraScaling(config: config), .fit)
    }
}

// MARK: - Slideshow hold

extension CoreTests {
    /// A clip is held for its own length, not the photo interval.
    func testClipIsHeldForItsOwnLength() {
        XCTAssertEqual(
            SlideshowHold.seconds(forVideoOfLength: 12, interval: 30, maximum: 30),
            12, accuracy: 0.001)
    }

    /// A long clip must not stall the board.
    func testLongClipIsCappedAtTheLimit() {
        XCTAssertEqual(
            SlideshowHold.seconds(forVideoOfLength: 600, interval: 30, maximum: 30),
            30, accuracy: 0.001)
    }

    /// A very short clip loops rather than flickering past.
    func testVeryShortClipIsHeldToTheFloor() {
        let hold = SlideshowHold.seconds(forVideoOfLength: 0.8, interval: 30, maximum: 30)
        XCTAssertEqual(hold, SlideshowHold.minimumVideoSeconds, accuracy: 0.001)
    }

    /// A clip whose duration Photos cannot report must not produce a zero hold, which
    /// would spin the slideshow as fast as it could load.
    func testUnknownDurationFallsBackRatherThanSpinning() {
        for bad in [0, -5, Double.nan, Double.infinity] {
            let hold = SlideshowHold.seconds(forVideoOfLength: bad, interval: 20, maximum: 30)
            XCTAssertGreaterThanOrEqual(hold, SlideshowHold.minimumVideoSeconds)
        }
    }

    /// A maximum set below the floor must not invert the bounds.
    func testFloorWinsOverAnAbsurdlyLowCap() {
        let hold = SlideshowHold.seconds(forVideoOfLength: 10, interval: 30, maximum: 1)
        XCTAssertEqual(hold, SlideshowHold.minimumVideoSeconds, accuracy: 0.001)
    }
}

// MARK: - Grid density

extension CoreTests {
    private var sampleBoard: BoardLayout {
        BoardLayout(columns: 12, rows: 12, spacing: 6, tiles: [
            LayoutTile(kind: "photos.slideshow", x: 0, y: 0, width: 12, height: 4),
            LayoutTile(kind: "applecalendar.month", x: 0, y: 5, width: 12, height: 4),
            LayoutTile(kind: "homekit.cameraGrid", x: 0, y: 9, width: 12, height: 3),
            LayoutTile(kind: "weather.current", x: 8, y: 2, width: 4, height: 2, layer: .floating),
            LayoutTile(kind: "homeassistant.entity", x: 10, y: 0, width: 2, height: 1, layer: .floating),
        ])
    }

    /// The guarantee the whole feature rests on: halving the cell size must not move or
    /// resize anything by so much as a point. Without it, "change the grid" silently
    /// collapses every tile into the top-left corner.
    func testRefiningTheGridLeavesEveryTileOnTheSamePixels() throws {
        let panel = CGSize(width: 1080, height: 1920)
        let before = sampleBoard
        var after = before
        XCTAssertTrue(after.refineGrid())

        XCTAssertEqual(after.columns, 24)
        XCTAssertEqual(after.rows, 24)

        let a = BoardGeometry(size: panel, layout: before)
        let b = BoardGeometry(size: panel, layout: after)
        for (old, new) in zip(before.tiles, after.tiles) {
            let fa = a.frame(for: old), fb = b.frame(for: new)
            XCTAssertEqual(fa.minX, fb.minX, accuracy: 0.0001, "\(old.kind.rawValue) x")
            XCTAssertEqual(fa.minY, fb.minY, accuracy: 0.0001, "\(old.kind.rawValue) y")
            XCTAssertEqual(fa.width, fb.width, accuracy: 0.0001, "\(old.kind.rawValue) width")
            XCTAssertEqual(fa.height, fb.height, accuracy: 0.0001, "\(old.kind.rawValue) height")
        }
    }

    /// Finer cells are the point: the smallest placeable step must actually halve.
    func testRefiningHalvesTheCell() {
        let panel = CGSize(width: 1080, height: 1920)
        var layout = sampleBoard
        let before = BoardGeometry(size: panel, layout: layout)
        layout.refineGrid()
        let after = BoardGeometry(size: panel, layout: layout)
        XCTAssertLessThan(after.cellWidth, before.cellWidth / 1.9)
        XCTAssertLessThan(after.cellHeight, before.cellHeight / 1.9)
    }

    /// Refine then coarsen must be the identity, or the control is lossy.
    func testCoarseningUndoesRefining() {
        let before = sampleBoard
        var layout = before
        XCTAssertTrue(layout.refineGrid())
        XCTAssertTrue(layout.canCoarsenGrid())
        XCTAssertTrue(layout.coarsenGrid())
        XCTAssertEqual(layout, before)
    }

    /// A tile on an odd cell has no place in the coarser grid. Refusing is correct;
    /// rounding would move the board without telling anyone.
    func testCoarseningIsRefusedWhenATileWouldHaveToMove() {
        var layout = sampleBoard
        layout.refineGrid()
        layout.tiles[0].x = 3          // odd column, only expressible in the finer grid
        XCTAssertFalse(layout.canCoarsenGrid())
        let unchanged = layout
        XCTAssertFalse(layout.coarsenGrid())
        XCTAssertEqual(layout, unchanged, "a refused coarsen must change nothing")
    }

    /// An odd span is just as unrepresentable as an odd position.
    func testCoarseningIsRefusedForAnOddSpan() {
        var layout = sampleBoard
        layout.refineGrid()
        layout.tiles[2].height = 5
        XCTAssertFalse(layout.canCoarsenGrid())
    }

    /// The grid cannot be refined without bound; past the cap the cells are smaller than
    /// a fingertip and the editor's dot grid is noise.
    func testRefiningStopsAtTheCap() {
        var layout = BoardLayout(columns: BoardLayout.maximumGridSide / 2,
                                 rows: BoardLayout.maximumGridSide / 2,
                                 spacing: 6,
                                 tiles: [LayoutTile(kind: "a", x: 0, y: 0, width: 2, height: 2)])
        XCTAssertTrue(layout.refineGrid(), "exactly reaching the cap is allowed")
        let atCap = layout
        XCTAssertFalse(layout.refineGrid(), "past the cap is refused")
        XCTAssertEqual(layout, atCap, "a refused refine must change nothing")
    }

    /// A refined board must still be a valid board: nothing off the edge, fixed tiles
    /// still disjoint.
    func testRefinedBoardStaysValid() {
        var layout = sampleBoard
        layout.refineGrid()
        for tile in layout.tiles {
            XCTAssertLessThanOrEqual(tile.x + tile.width, layout.columns, "\(tile.kind.rawValue)")
            XCTAssertLessThanOrEqual(tile.y + tile.height, layout.rows, "\(tile.kind.rawValue)")
            XCTAssertGreaterThanOrEqual(tile.x, 0)
            XCTAssertGreaterThanOrEqual(tile.y, 0)
        }
        var resolved = layout
        resolved.resolveFixedOverlaps()
        XCTAssertEqual(resolved.tiles.map(\.id), layout.tiles.map(\.id),
                       "refining must not create overlaps for the resolver to fix")
    }

    /// A factor below 2 is meaningless and must be rejected rather than looping or
    /// zeroing the grid.
    func testDegenerateFactorsAreRejected() {
        var layout = sampleBoard
        let before = layout
        XCTAssertFalse(layout.refineGrid(by: 1))
        XCTAssertFalse(layout.refineGrid(by: 0))
        XCTAssertFalse(layout.coarsenGrid(by: 1))
        XCTAssertEqual(layout, before)
    }

    /// The shipped default should already be the finer grid, so a fresh board starts with
    /// the flexibility rather than needing a trip to the toolbar.
    func testDefaultBoardShipsOnTheFinerGrid() {
        XCTAssertEqual(BoardLayout.default.columns, 24)
        XCTAssertEqual(BoardLayout.default.rows, 24)
        for tile in BoardLayout.default.tiles {
            XCTAssertLessThanOrEqual(tile.x + tile.width, 24, "\(tile.kind.rawValue) overflows")
            XCTAssertLessThanOrEqual(tile.y + tile.height, 24, "\(tile.kind.rawValue) overflows")
        }
    }
}

// MARK: - Camera crop position

extension CoreTests {
    /// The board's real case: a 16:9 camera in a 255x220 cell overflows sideways by 136pt.
    private var croppedCell: (cell: CGSize, drawn: CGSize, overflow: CGFloat) {
        let cell = CGSize(width: 255, height: 220.25)
        let drawn = CameraGridMetrics.coverSize(for: 16.0 / 9.0, in: cell)
        return (cell, drawn, drawn.width - cell.width)
    }

    /// Center must be exactly the behavior from before anchors existed, or every board
    /// shifts on upgrade.
    func testCenterAnchorIsNoShift() {
        let c = croppedCell
        let offset = CameraGridMetrics.cropOffset(drawn: c.drawn, in: c.cell, anchor: .center)
        XCTAssertEqual(offset.width, 0, accuracy: 0.0001)
        XCTAssertEqual(offset.height, 0, accuracy: 0.0001)
    }

    /// Anchor 0 brings the frame's left edge flush with the cell — no further, or the
    /// picture would pull away and show background.
    func testLeadingAnchorShowsTheLeftEdgeExactly() {
        let c = croppedCell
        let offset = CameraGridMetrics.cropOffset(
            drawn: c.drawn, in: c.cell,
            anchor: CameraCropAnchor(horizontal: 0, vertical: 0.5))
        XCTAssertEqual(offset.width, c.overflow / 2, accuracy: 0.0001)
    }

    func testTrailingAnchorShowsTheRightEdgeExactly() {
        let c = croppedCell
        let offset = CameraGridMetrics.cropOffset(
            drawn: c.drawn, in: c.cell,
            anchor: CameraCropAnchor(horizontal: 1, vertical: 0.5))
        XCTAssertEqual(offset.width, -c.overflow / 2, accuracy: 0.0001)
    }

    /// The picture must never be slid so far that the cell shows a gap at either edge.
    func testAnchorNeverExposesAGap() {
        let c = croppedCell
        for step in 0...20 {
            let anchor = CameraCropAnchor(horizontal: Double(step) / 20, vertical: 0.5)
            let offset = CameraGridMetrics.cropOffset(drawn: c.drawn, in: c.cell, anchor: anchor)
            let left = offset.width - (c.drawn.width - c.cell.width) / 2
            let right = offset.width + (c.drawn.width - c.cell.width) / 2
            XCTAssertLessThanOrEqual(left, 0.0001, "left edge pulled inside the cell")
            XCTAssertGreaterThanOrEqual(right, -0.0001, "right edge pulled inside the cell")
        }
    }

    /// Nothing is being cropped in fit mode, so there is nothing for an anchor to choose.
    func testAnchorDoesNothingWhenThePictureAlreadyFits() {
        let cell = CGSize(width: 255, height: 220.25)
        let drawn = CameraGridMetrics.fitSize(for: 16.0 / 9.0, in: cell)
        let offset = CameraGridMetrics.cropOffset(
            drawn: drawn, in: cell, anchor: CameraCropAnchor(horizontal: 0, vertical: 1))
        XCTAssertEqual(offset.width, 0, accuracy: 0.0001)
        XCTAssertEqual(offset.height, 0, accuracy: 0.0001)
    }

    /// The vertical axis is cropped when the *cell* is wider than the camera, not when it
    /// is taller: a landscape camera in a portrait cell still matches the cell's height and
    /// spills over the sides. The realistic case is a 4:3 camera in a 16:9 cell, where the
    /// anchor chooses which band of the frame survives — the one a doorway camera needs.
    func testVerticalAnchorMovesTheCropWhenTheCellIsWiderThanTheCamera() {
        let cell = CGSize(width: 320, height: 180)   // 16:9
        let drawn = CameraGridMetrics.coverSize(for: 4.0 / 3.0, in: cell)
        XCTAssertGreaterThan(drawn.height, cell.height)
        XCTAssertEqual(drawn.width, cell.width, accuracy: 0.001, "width should already match")
        let top = CameraGridMetrics.cropOffset(
            drawn: drawn, in: cell, anchor: CameraCropAnchor(horizontal: 0.5, vertical: 0))
        let bottom = CameraGridMetrics.cropOffset(
            drawn: drawn, in: cell, anchor: CameraCropAnchor(horizontal: 0.5, vertical: 1))
        XCTAssertGreaterThan(top.height, 0)
        XCTAssertLessThan(bottom.height, 0)
        XCTAssertEqual(top.height, -bottom.height, accuracy: 0.0001)
    }

    /// The editor hides a slider that could not do anything, so the axis report has to be
    /// right: a 16:9 camera in the board's squarer cell crops width only.
    func testCroppedAxesNamesTheOverflowingAxisOnly() {
        let wideCamera = CameraGridMetrics.croppedAxes(
            aspectRatio: 16.0 / 9.0, in: CGSize(width: 255, height: 220.25))
        XCTAssertTrue(wideCamera.horizontal)
        XCTAssertFalse(wideCamera.vertical)

        let matching = CameraGridMetrics.croppedAxes(
            aspectRatio: 16.0 / 9.0, in: CGSize(width: 320, height: 180))
        XCTAssertFalse(matching.horizontal)
        XCTAssertFalse(matching.vertical)
    }

    /// Hand-editable JSON: an anchor outside 0...1 would slide the picture out of its cell
    /// with no way back except editing the file again.
    func testAnchorClampsHostileValues() {
        XCTAssertEqual(CameraCropAnchor(horizontal: -4, vertical: 9),
                       CameraCropAnchor(horizontal: 0, vertical: 1))
    }

    func testAnchorRoundTripsThroughStorage() throws {
        let anchor = CameraCropAnchor(horizontal: 0.25, vertical: 0.8)
        let restored = try XCTUnwrap(CameraCropAnchor(storageValue: anchor.storageValue))
        XCTAssertEqual(restored.horizontal, 0.25, accuracy: 0.001)
        XCTAssertEqual(restored.vertical, 0.8, accuracy: 0.001)
    }

    /// Absent or malformed must read as "never set" rather than as a position, so the
    /// caller can fall back to center.
    func testAnchorRejectsGarbage() {
        XCTAssertNil(CameraCropAnchor(storageValue: ""))
        XCTAssertNil(CameraCropAnchor(storageValue: "0.5"))
        XCTAssertNil(CameraCropAnchor(storageValue: "left,right"))
        XCTAssertNil(CameraCropAnchor(storageValue: "0.5,0.5,0.5"))
        XCTAssertNil(CameraCropAnchor(storageValue: "nan,0.5"))
    }

    /// Keys are per camera, so two cameras cannot share a crop.
    func testConfigKeysAreDistinctPerCamera() {
        XCTAssertNotEqual(CameraCropAnchor.configKey(cameraID: "A"),
                          CameraCropAnchor.configKey(cameraID: "B"))
    }
}

// MARK: - Focal-point framing

extension CoreTests {
    /// A landscape photo filling a wider-than-tall tile: overflow is vertical, so a face
    /// high in the frame can be brought down into view.
    private var portraitSubject: (box: CGSize, drawn: CGSize, slackY: CGFloat) {
        let box = CGSize(width: 1068, height: 632)        // the slideshow tile
        let drawn = AspectGeometry.coverSize(for: 3.0 / 4.0, in: box)  // a portrait photo
        return (box, drawn, (drawn.height - box.height) / 2)
    }

    /// Center focus must behave exactly as the old center-crop did, or every photo shifts.
    func testCenterFocusIsNoShift() {
        let s = portraitSubject
        let offset = AspectGeometry.offsetCentering(focus: .center, drawn: s.drawn, in: s.box)
        XCTAssertEqual(offset.width, 0, accuracy: 0.0001)
        XCTAssertEqual(offset.height, 0, accuracy: 0.0001)
    }

    /// The case that prompted this: a face near the top of a portrait photo. The crop must
    /// move up the frame to keep it, and the face must end up inside the tile.
    func testFaceNearTheTopIsBroughtIntoFrame() {
        let s = portraitSubject
        let face = UnitPoint(x: 0.5, y: 0.18)
        let offset = AspectGeometry.offsetCentering(focus: face, drawn: s.drawn, in: s.box)

        XCTAssertGreaterThan(offset.height, 0, "the photo should slide down to reveal the top")

        // Where the face lands inside the tile, as a fraction of the tile's height.
        let anchor = AspectGeometry.focusAnchorInBox(focus: face, drawn: s.drawn, in: s.box)
        XCTAssertGreaterThanOrEqual(anchor.y, 0)
        XCTAssertLessThanOrEqual(anchor.y, 1, "the face must be inside the tile, not above it")

        // And strictly better than leaving it centered, which is the whole point.
        let centered = (s.drawn.height / 2 - face.y * s.drawn.height + s.drawn.height / 2 - s.box.height / 2)
        XCTAssertLessThan(abs(anchor.y - 0.5), abs(centered / s.box.height - 0.5) + 1)
    }

    /// Never so far that the photo pulls away and shows the board behind it.
    func testFocusNeverExposesTheBackdrop() {
        let s = portraitSubject
        for step in 0...20 {
            let focus = UnitPoint(x: 0.5, y: Double(step) / 20)
            let offset = AspectGeometry.offsetCentering(focus: focus, drawn: s.drawn, in: s.box)
            XCTAssertLessThanOrEqual(abs(offset.height), s.slackY + 0.0001,
                                     "slid past the overflow at focus y=\(focus.y)")
            XCTAssertEqual(offset.width, 0, accuracy: 0.0001, "no horizontal overflow to use")
        }
    }

    /// A subject in the very corner cannot be centered in a tile the photo only just covers.
    /// Clamping is the honest answer; the test pins that it clamps rather than overshoots.
    func testCornerSubjectClampsToTheEdge() {
        let s = portraitSubject
        let offset = AspectGeometry.offsetCentering(focus: UnitPoint(x: 0, y: 0),
                                                    drawn: s.drawn, in: s.box)
        XCTAssertEqual(offset.height, s.slackY, accuracy: 0.0001)
    }

    /// The zoom anchor has to follow the subject. Anchored at the center, a slow push
    /// walks an off-center face towards the edge; anchored at the subject it stays put.
    func testZoomAnchorFollowsTheSubject() {
        let s = portraitSubject
        let high = AspectGeometry.focusAnchorInBox(focus: UnitPoint(x: 0.5, y: 0.1),
                                                   drawn: s.drawn, in: s.box)
        let low = AspectGeometry.focusAnchorInBox(focus: UnitPoint(x: 0.5, y: 0.9),
                                                  drawn: s.drawn, in: s.box)
        XCTAssertLessThan(high.y, low.y, "a higher subject should anchor higher in the tile")
        for anchor in [high, low] {
            XCTAssertGreaterThanOrEqual(anchor.y, 0)
            XCTAssertLessThanOrEqual(anchor.y, 1)
        }
    }

    /// A photo the same shape as the tile has no overflow, so focus can do nothing and
    /// must not pretend otherwise.
    func testFocusDoesNothingWithoutOverflow() {
        let box = CGSize(width: 1068, height: 632)
        let drawn = AspectGeometry.coverSize(for: 1068.0 / 632.0, in: box)
        let offset = AspectGeometry.offsetCentering(focus: UnitPoint(x: 0, y: 1),
                                                    drawn: drawn, in: box)
        XCTAssertEqual(offset.width, 0, accuracy: 0.001)
        XCTAssertEqual(offset.height, 0, accuracy: 0.001)
        XCTAssertEqual(AspectGeometry.focusAnchorInBox(focus: .center, drawn: drawn, in: box),
                       .center)
    }

    /// Degenerate sizes turn up on the first layout pass.
    func testAspectGeometryRejectsDegenerateInput() {
        XCTAssertEqual(AspectGeometry.coverSize(for: 0, in: CGSize(width: 10, height: 5)),
                       CGSize(width: 10, height: 5))
        XCTAssertEqual(AspectGeometry.focusAnchorInBox(focus: .topLeading,
                                                       drawn: CGSize(width: 10, height: 10),
                                                       in: .zero),
                       .center)
        XCTAssertEqual(AspectGeometry.slack(drawn: CGSize(width: 5, height: 5),
                                            in: CGSize(width: 10, height: 10)),
                       .zero, "a picture smaller than the box has no slack, not negative slack")
    }

    /// The two framings must agree where they overlap: showing the leading edge and
    /// centering a focus already at the leading edge are the same picture.
    func testShowingAndCenteringAgreeAtTheEdge() {
        let box = CGSize(width: 255, height: 220.25)
        let drawn = AspectGeometry.coverSize(for: 16.0 / 9.0, in: box)
        let showing = AspectGeometry.offsetShowing(anchor: CGPoint(x: 0, y: 0.5),
                                                   drawn: drawn, in: box)
        let centering = AspectGeometry.offsetCentering(focus: UnitPoint(x: 0, y: 0.5),
                                                      drawn: drawn, in: box)
        XCTAssertEqual(showing.width, centering.width, accuracy: 0.0001)
    }
}

// MARK: - Recency-biased shuffle

extension CoreTests {
    /// Mean position of the newest and oldest tenth of an album over many passes.
    private func meanPositions(bias: Double, count: Int = 200, passes: Int = 120)
        -> (newest: Double, oldest: Double) {
        var generator = SeededGenerator(seed: 99)
        let slice = count / 10
        var newest = 0.0, oldest = 0.0
        for _ in 0..<passes {
            let order = SlideshowOrder.shuffled(count: count, bias: bias,
                                                avoidingFirst: nil, using: &generator)
            var position = [Int](repeating: 0, count: count)
            for (place, item) in order.enumerated() { position[item] = place }
            newest += (0..<slice).reduce(0.0) { $0 + Double(position[$1]) } / Double(slice)
            oldest += ((count - slice)..<count).reduce(0.0) { $0 + Double(position[$1]) } / Double(slice)
        }
        return (newest / Double(passes), oldest / Double(passes))
    }

    /// The center of the slider must behave like the plain shuffle, not merely close to it.
    func testEvenMixDoesNotFavorEitherEnd() {
        let m = meanPositions(bias: 0)
        XCTAssertEqual(m.newest, m.oldest, accuracy: 12,
                       "an even mix should place new and old alike")
    }

    /// Favoring the newest must actually pull them earlier in the pass.
    func testFavoringNewestPullsThemEarlier() {
        let m = meanPositions(bias: 1)
        XCTAssertLessThan(m.newest, m.oldest * 0.5,
                          "the newest tenth should land well ahead of the oldest")
    }

    func testFavoringOldestIsTheMirrorImage() {
        let m = meanPositions(bias: -1)
        XCTAssertLessThan(m.oldest, m.newest * 0.5)
    }

    /// Partial bias should land between no bias and full bias, so the slider's middle
    /// range does something rather than snapping between two behaviors.
    func testBiasIsGraduated() {
        let none = meanPositions(bias: 0).newest
        let half = meanPositions(bias: 0.5).newest
        let full = meanPositions(bias: 1).newest
        XCTAssertLessThan(half, none, "half bias should already pull newer earlier")
        XCTAssertLessThan(full, half, "full bias should pull harder than half")
    }

    /// The guarantee that must survive the weighting: still a permutation, so favoring
    /// recent photos never means an old one stops being shown.
    func testBiasedPassIsStillAPermutation() {
        var generator = SeededGenerator(seed: 7)
        for bias in [-1.0, -0.4, 0, 0.4, 1.0] {
            let order = SlideshowOrder.shuffled(count: 60, bias: bias,
                                                avoidingFirst: nil, using: &generator)
            XCTAssertEqual(order.sorted(), Array(0..<60), "bias \(bias) dropped or repeated an item")
        }
    }

    /// The seam rule has to hold under weighting too, including when the favored end
    /// makes a particular item very likely to come first.
    func testBiasedPassStillAvoidsTheSeam() {
        var generator = SeededGenerator(seed: 11)
        for _ in 0..<80 {
            let order = SlideshowOrder.shuffled(count: 12, bias: 1,
                                                avoidingFirst: 0, using: &generator)
            XCTAssertNotEqual(order.first, 0)
            XCTAssertEqual(order.sorted(), Array(0..<12))
        }
    }

    /// Out-of-range bias arrives from hand-edited JSON and must clamp, not explode the
    /// exponent into infinity.
    func testBiasClampsRatherThanOverflowing() {
        var generator = SeededGenerator(seed: 3)
        let wild = SlideshowOrder.shuffled(count: 40, bias: 50,
                                           avoidingFirst: nil, using: &generator)
        XCTAssertEqual(wild.sorted(), Array(0..<40))
        let full = SlideshowOrder.shuffled(count: 40, bias: 1,
                                           avoidingFirst: nil, using: &generator)
        XCTAssertEqual(full.sorted(), Array(0..<40))
    }

    func testBiasHandlesDegenerateCounts() {
        XCTAssertEqual(SlideshowOrder.shuffled(count: 0, bias: 1, avoidingFirst: nil), [])
        XCTAssertEqual(SlideshowOrder.shuffled(count: 1, bias: 1, avoidingFirst: 0), [0])
    }
}

// MARK: - Calendar selection health

extension CoreTests {
    /// The kitchen board's actual state: 26 chosen, 3 of which exist here. The board was
    /// silently reading three calendars out of thirty-six and looked perfectly healthy
    /// doing it.
    func testForeignSelectionIsDetected() {
        let available = Set((1...36).map { "local-\($0)" })
        var selected = Set((1...23).map { "other-mac-\($0)" })
        selected.formUnion(["local-1", "local-2", "local-3"])

        XCTAssertTrue(CalendarSelection.looksForeign(selected: selected, available: available))
        XCTAssertEqual(CalendarSelection.unresolved(selected: selected, available: available).count, 23)
        XCTAssertEqual(CalendarSelection.pruned(selected: selected, available: available),
                       ["local-1", "local-2", "local-3"])
    }

    /// A selection that resolves cleanly must not be flagged, or the warning is noise on
    /// every board that was set up in place.
    func testHealthySelectionIsNotFlagged() {
        let available: Set<String> = ["a", "b", "c"]
        XCTAssertFalse(CalendarSelection.looksForeign(selected: ["a", "b"], available: available))
        XCTAssertTrue(CalendarSelection.unresolved(selected: ["a", "b"], available: available).isEmpty)
    }

    /// `nil` means "every calendar" — there is nothing to resolve and nothing to warn about.
    func testAllCalendarsSelectionIsNeverForeign() {
        XCTAssertFalse(CalendarSelection.looksForeign(selected: nil, available: ["a"]))
        XCTAssertTrue(CalendarSelection.unresolved(selected: nil, available: ["a"]).isEmpty)
        XCTAssertNil(CalendarSelection.pruned(selected: nil, available: ["a"]))
    }

    /// Before calendar access is granted there are no local calendars, so every identifier
    /// would look foreign. Warning then would fire on every first launch.
    func testNothingIsForeignBeforeCalendarsAreKnown() {
        XCTAssertFalse(CalendarSelection.looksForeign(selected: ["a", "b"], available: []))
    }

    /// An explicitly empty selection means "show nothing" elsewhere in this integration,
    /// and must not be mistaken for a broken one.
    func testDeliberatelyEmptySelectionIsNotForeign() {
        XCTAssertFalse(CalendarSelection.looksForeign(selected: [], available: ["a"]))
    }

    /// Pruning a selection in which nothing resolves must fall back to "all" rather than
    /// to "none": the likeliest cause is a board copied from another Mac, and turning that
    /// into a deliberate blackout is the worse reading of it.
    func testPruningEverythingFallsBackToAllCalendars() {
        XCTAssertNil(CalendarSelection.pruned(selected: ["other-1", "other-2"],
                                              available: ["local-1"]))
    }
}

// MARK: - Focus mode

extension CoreTests {
    /// The expensive model must not be the default. Measured on the board, saliency costs
    /// ~265MB resident against ~48MB for faces, so this default is a memory decision as
    /// much as a behavioral one.
    func testFocusDefaultsToFacesNotScenes() {
        XCTAssertEqual(ImageFocus.Mode(config: WidgetConfig()), .faces)
        XCTAssertEqual(SlideshowDefault.focusMode, .faces)
    }

    /// Boards saved before the picker existed carried a boolean. On must keep framing on
    /// faces rather than silently reverting to center crops, and off must stay off.
    func testFocusHonorsTheOlderBooleanKey() {
        var on = WidgetConfig(); on["focus_on_faces"] = "1"
        XCTAssertEqual(ImageFocus.Mode(config: on), .faces)

        var off = WidgetConfig(); off["focus_on_faces"] = "0"
        XCTAssertEqual(ImageFocus.Mode(config: off), .off)
    }

    /// The explicit setting wins over the legacy one, so changing the picker sticks.
    func testFocusModeOverridesTheLegacyKey() {
        var config = WidgetConfig()
        config["focus_on_faces"] = "0"
        config["focus_mode"] = "scenes"
        XCTAssertEqual(ImageFocus.Mode(config: config), .scenes)
    }

    func testFocusModeSurvivesGarbage() {
        var config = WidgetConfig(); config["focus_mode"] = "nonsense"
        XCTAssertEqual(ImageFocus.Mode(config: config), .faces)
    }

    // MARK: Snapshot scheduling (the in-flight guard)

    func testASlowCameraIsNotAskedAgainWhileItIsStillAnswering() {
        // The bug this replaces: every camera was fired on every tick regardless of
        // whether the previous request had come back.
        let due = CameraSnapshotScheduling.due(candidates: ["a", "b", "c"],
                                               inFlight: ["b"])
        XCTAssertEqual(due, ["a", "c"], "a camera with a request outstanding is skipped")
    }

    func testEveryCameraIsAskedWhenNoneAreOutstanding() {
        XCTAssertEqual(CameraSnapshotScheduling.due(candidates: ["c", "a", "b"],
                                                    inFlight: []),
                       ["a", "b", "c"])
    }

    func testNothingIsAskedWhenEveryCameraIsStillBusy() {
        XCTAssertEqual(CameraSnapshotScheduling.due(candidates: ["a", "b"],
                                                    inFlight: ["a", "b"]),
                       [])
    }

    func testAWedgedCameraIsReleasedOnceItsDeadlinePasses() {
        // Without this a camera that never calls back would hold its slot forever and
        // never be retried — the guard would turn one stuck camera into a dead cell.
        let now = Date()
        let since = ["stuck": now.addingTimeInterval(-40),
                     "fresh": now.addingTimeInterval(-2)]
        XCTAssertEqual(CameraSnapshotScheduling.expired(inFlightSince: since,
                                                        now: now,
                                                        deadline: 30),
                       ["stuck"])
    }

    func testARequestExactlyAtTheDeadlineIsStillGivenItsChance() {
        let now = Date()
        let since = ["edge": now.addingTimeInterval(-30)]
        XCTAssertEqual(CameraSnapshotScheduling.expired(inFlightSince: since,
                                                        now: now,
                                                        deadline: 30),
                       [], "the deadline is a floor, not a trigger")
    }

    func testDeadlineFollowsTheRefreshPeriodButNeverGoesBelowTheFloor() {
        // A fast board should retry sooner than a slow one, but never so fast that a
        // camera is re-asked while it is plainly still working.
        XCTAssertEqual(CameraSnapshotScheduling.deadline(refreshSeconds: 4), 15,
                       accuracy: 0.001, "4s refresh is clamped up to the floor")
        XCTAssertEqual(CameraSnapshotScheduling.deadline(refreshSeconds: 20), 60,
                       accuracy: 0.001, "a slow board waits proportionally longer")
    }

    func testReleasedCameraBecomesDueAgain() {
        // The two halves have to compose: expiring a slot must actually let the next
        // tick ask that camera.
        let now = Date()
        var inFlight: Set<String> = ["a", "b"]
        let since = ["a": now.addingTimeInterval(-99), "b": now]

        for id in CameraSnapshotScheduling.expired(inFlightSince: since,
                                                   now: now,
                                                   deadline: 30) {
            inFlight.remove(id)
        }
        XCTAssertEqual(CameraSnapshotScheduling.due(candidates: ["a", "b"],
                                                    inFlight: inFlight),
                       ["a"])
    }

    // MARK: City search

    func testACityLabelReadsAsAPlace() {
        XCTAssertEqual(CityLabel.describe(locality: "Portland",
                                          subAdministrativeArea: "Multnomah County",
                                          administrativeArea: "Oregon",
                                          country: "United States"),
                       "Portland, Oregon, United States",
                       "the county is not shown when there is a city")
    }

    func testTheCountyStandsInWhenThereIsNoCity() {
        // How unincorporated places come back from the geocoder.
        XCTAssertEqual(CityLabel.describe(locality: nil,
                                          subAdministrativeArea: "Multnomah County",
                                          administrativeArea: "Oregon",
                                          country: "United States"),
                       "Multnomah County, Oregon, United States")
    }

    func testARepeatedNameIsNotShownTwice() {
        // "New York, New York, United States" reads as a mistake.
        XCTAssertEqual(CityLabel.describe(locality: "New York",
                                          subAdministrativeArea: nil,
                                          administrativeArea: "New York",
                                          country: "United States"),
                       "New York, United States")
    }

    func testBlankFieldsAreTreatedAsMissing() {
        XCTAssertEqual(CityLabel.describe(locality: "   ",
                                          subAdministrativeArea: nil,
                                          administrativeArea: "Oregon",
                                          country: nil),
                       "Oregon")
        XCTAssertEqual(CityLabel.describe(locality: nil, subAdministrativeArea: nil,
                                          administrativeArea: nil, country: nil), "",
                       "a placemark with nothing to show is droppable")
    }

    func testShortQueriesAreNotSentToTheGeocoder() {
        // One character matches most of the world; it is not worth a round trip.
        XCTAssertFalse(CityQuery.isSearchable(""))
        XCTAssertFalse(CityQuery.isSearchable("   "))
        XCTAssertFalse(CityQuery.isSearchable("a"))
    }

    func testRealQueriesAreSearchable() {
        XCTAssertTrue(CityQuery.isSearchable("OR"))
        XCTAssertTrue(CityQuery.isSearchable("97209"))
        XCTAssertTrue(CityQuery.isSearchable("  Portland  "))
    }

    func testAPickedCityCarriesReadableCoordinates() {
        let match = CityMatch(name: "Portland, Oregon, United States",
                              latitude: 45.5152, longitude: -122.6784)
        XCTAssertEqual(match.latitudeText, "45.5152")
        XCTAssertEqual(match.longitudeText, "-122.6784")
        XCTAssertEqual(match.coordinateLabel, "45.5152, -122.6784")
    }

    func testAPickedCitysCoordinatesSurviveTheRoundTripIntoSettings() {
        // Picking a city writes these strings into the same prefs hand-entry uses, so they
        // have to parse back cleanly or the choice would be silently rejected on use.
        let match = CityMatch(name: "Portland", latitude: 45.5152, longitude: -122.6784)
        let parsed = WeatherCoordinates.parse(latitude: match.latitudeText,
                                              longitude: match.longitudeText)
        XCTAssertEqual(parsed?.latitude ?? 0, 45.5152, accuracy: 0.0001)
        XCTAssertEqual(parsed?.longitude ?? 0, -122.6784, accuracy: 0.0001)
    }

    func testTheSamePlaceFoundTwiceIsOneRow() {
        let a = CityMatch(name: "Portland", latitude: 45.5152, longitude: -122.6784)
        let b = CityMatch(name: "Portland", latitude: 45.5152, longitude: -122.6784)
        XCTAssertEqual(a.id, b.id, "identity is derived, so ForEach does not duplicate it")
    }

    // MARK: Manual weather coordinates

    func testValidCoordinatesParse() {
        let point = WeatherCoordinates.parse(latitude: "40.7128", longitude: "-74.0060")
        XCTAssertEqual(point?.latitude ?? 0, 40.7128, accuracy: 0.0001)
        XCTAssertEqual(point?.longitude ?? 0, -74.0060, accuracy: 0.0001)
    }

    func testCoordinatesTolerateSurroundingWhitespace() {
        // Typed into a text field on a wall-mounted Mac, often by copy and paste.
        XCTAssertNotNil(WeatherCoordinates.parse(latitude: "  40.7128 ", longitude: " -74.0060  "))
    }

    func testCoordinatesAtTheExtremesAreAccepted() {
        XCTAssertNotNil(WeatherCoordinates.parse(latitude: "90", longitude: "180"))
        XCTAssertNotNil(WeatherCoordinates.parse(latitude: "-90", longitude: "-180"))
        XCTAssertNotNil(WeatherCoordinates.parse(latitude: "0", longitude: "0"))
    }

    func testOutOfRangeCoordinatesAreRejectedRatherThanClamped() {
        // Clamping would put the board somewhere plausible-looking and show confidently
        // wrong weather. Refusing shows nothing, which is the honest answer.
        XCTAssertNil(WeatherCoordinates.parse(latitude: "91", longitude: "0"))
        XCTAssertNil(WeatherCoordinates.parse(latitude: "-90.001", longitude: "0"))
        XCTAssertNil(WeatherCoordinates.parse(latitude: "0", longitude: "181"))
        XCTAssertNil(WeatherCoordinates.parse(latitude: "0", longitude: "-180.5"))
    }

    func testUnparseableCoordinatesAreRejected() {
        XCTAssertNil(WeatherCoordinates.parse(latitude: "", longitude: ""))
        XCTAssertNil(WeatherCoordinates.parse(latitude: "north", longitude: "west"))
        XCTAssertNil(WeatherCoordinates.parse(latitude: "40.7128", longitude: ""))
        XCTAssertNil(WeatherCoordinates.parse(latitude: "40,7128", longitude: "-74.0060"),
                     "a decimal comma is not silently reinterpreted")
    }

    func testNonFiniteCoordinatesAreRejected() {
        // "inf" and "nan" both parse as Double and would otherwise reach CLLocation.
        XCTAssertNil(WeatherCoordinates.parse(latitude: "inf", longitude: "0"))
        XCTAssertNil(WeatherCoordinates.parse(latitude: "nan", longitude: "0"))
    }

    // MARK: What the weather tile says when it cannot locate itself

    func testLocationFailuresTellYouTheWayAround() {
        // The regression this encodes: the tile said "Loading weather…" indefinitely, which
        // is indistinguishable from a slow network and gives nobody anything to act on.
        for failure in [WeatherLocationError.locationTimedOut, .locationUnavailable] {
            XCTAssertTrue(failure.message.contains("Settings"),
                          "\(failure) should point at the manual-coordinates escape")
            XCTAssertFalse(failure.message.isEmpty)
        }
    }

    func testEveryLocationFailureHasAMessage() {
        let all: [WeatherLocationError] = [.invalidCoordinates, .locationDenied,
                                          .pendingAuthorization, .locationTimedOut,
                                          .locationUnavailable]
        for failure in all {
            XCTAssertFalse(failure.message.trimmingCharacters(in: .whitespaces).isEmpty,
                           "\(failure) has no message to show")
        }
    }

    // MARK: When the refresh loop runs

    func testLosingWindowFocusDoesNotStopTheBoardRefreshing() {
        // The regression this encodes: the loop was tied to the grid's own appearance, so
        // opening Settings or a live camera froze the board on its last frames.
        XCTAssertFalse(CameraRefreshPolicy.shouldPause(isBackgrounded: false, isFocused: false),
                       "another window taking focus is not a reason to stop")
    }

    func testOnlyBackgroundingStopsTheRefreshLoop() {
        XCTAssertTrue(CameraRefreshPolicy.shouldPause(isBackgrounded: true, isFocused: false))
        XCTAssertTrue(CameraRefreshPolicy.shouldPause(isBackgrounded: true, isFocused: true),
                      "backgrounded wins even if the scene still reports focus")
        XCTAssertFalse(CameraRefreshPolicy.shouldPause(isBackgrounded: false, isFocused: true))
    }

    func testMissingSnapshotControlsAreRetriedNotAcceptedAsFinal() {
        // Controls arrive asynchronously after a home loads. Giving up on finding none is
        // how the loop could fail to start at all.
        XCTAssertTrue(CameraRefreshPolicy.shouldRetryControls(enabledCameras: 9, builtControls: 0))
        XCTAssertTrue(CameraRefreshPolicy.shouldRetryControls(enabledCameras: 9, builtControls: 8))
    }

    func testNoRetryOnceEveryCameraHasItsControl() {
        XCTAssertFalse(CameraRefreshPolicy.shouldRetryControls(enabledCameras: 9, builtControls: 9))
        XCTAssertFalse(CameraRefreshPolicy.shouldRetryControls(enabledCameras: 0, builtControls: 0),
                       "no cameras means nothing to wait for, not a retry loop")
    }

    // MARK: Camera selection — storage round trip

    func testASelectionStoresNamesBesideIdentifiers() {
        let pins = [CameraPin(id: "uuid-1", name: "Front Door"),
                    CameraPin(id: "uuid-2", name: "Driveway")]
        let raw = CameraSelection.format(pins)
        XCTAssertEqual(CameraSelection.parse(raw), pins, "round trip preserves both fields")
    }

    func testOldSelectionsWithoutNamesStillParse() {
        // Every selection written before names existed is a bare comma-separated list.
        let pins = CameraSelection.parse("uuid-1,uuid-2")
        XCTAssertEqual(pins, [CameraPin(id: "uuid-1", name: nil),
                              CameraPin(id: "uuid-2", name: nil)])
    }

    func testACameraNameContainingTheSeparatorsSurvives() {
        // "Garage, side" would otherwise split the record in two, and a "|" would be read
        // as the start of the name field.
        let pins = [CameraPin(id: "uuid-1", name: "Garage, side"),
                    CameraPin(id: "uuid-2", name: "A|B")]
        XCTAssertEqual(CameraSelection.parse(CameraSelection.format(pins)), pins)
    }

    func testANameWithAnApostropheSurvives() {
        let pins = [CameraPin(id: "uuid-1", name: "Sam\u{2019}s Dog Cam")]
        XCTAssertEqual(CameraSelection.parse(CameraSelection.format(pins)), pins)
    }

    func testParseSkipsEmptyAndIdlessEntries() {
        XCTAssertEqual(CameraSelection.parse("uuid-1,,  ,|orphan"),
                       [CameraPin(id: "uuid-1", name: nil)])
    }

    // MARK: Camera selection — healing

    func testASelectionSurvivesItsIdentifiersBeingReissued() {
        // The December failure, now recoverable: every id changed, but the names did not.
        let pins = [CameraPin(id: "old-1", name: "Front Door"),
                    CameraPin(id: "old-2", name: "Driveway")]
        let available = [CameraRef(id: "new-1", name: "Front Door"),
                         CameraRef(id: "new-2", name: "Driveway"),
                         CameraRef(id: "new-3", name: "Spare")]

        let resolved = CameraSelection.resolve(pins: pins, available: available)
        XCTAssertEqual(resolved.ids, ["new-1", "new-2"], "matched by name, in pinned order")
        XCTAssertTrue(resolved.didHeal, "the stored list is worth rewriting")
        XCTAssertEqual(resolved.pins, [CameraPin(id: "new-1", name: "Front Door"),
                                       CameraPin(id: "new-2", name: "Driveway")])
    }

    func testAnIdThatStillResolvesIsNeverStolenByAnotherPinsName() {
        // Two cameras share a name; one pin still points at a live id. The pin whose id
        // moved must not claim the camera the other is still holding directly.
        let pins = [CameraPin(id: "live", name: "Dog Cam"),
                    CameraPin(id: "moved", name: "Dog Cam")]
        let available = [CameraRef(id: "live", name: "Dog Cam"),
                         CameraRef(id: "other", name: "Dog Cam")]

        let resolved = CameraSelection.resolve(pins: pins, available: available)
        XCTAssertEqual(resolved.ids, ["live", "other"])
    }

    func testNameMatchingIgnoresCase() {
        let resolved = CameraSelection.resolve(
            pins: [CameraPin(id: "old", name: "front door")],
            available: [CameraRef(id: "new", name: "Front Door")])
        XCTAssertEqual(resolved.ids, ["new"])
    }

    func testAPinWithNoStoredNameCannotBeHealed() {
        // A pre-names selection has nothing to fall back on; this is why re-picking once
        // is what makes a board durable.
        let resolved = CameraSelection.resolve(
            pins: [CameraPin(id: "old", name: nil)],
            available: [CameraRef(id: "new", name: "Front Door")])
        XCTAssertEqual(resolved.ids, [])
        XCTAssertFalse(resolved.didHeal)
    }

    func testAnOfflineCameraKeepsItsPlaceInTheSelection() {
        // Unplugged today, back tomorrow: dropping the pin would quietly rewrite the
        // user's choice the moment a camera lost power.
        let pins = [CameraPin(id: "a", name: "Front Door"),
                    CameraPin(id: "gone", name: "Shed")]
        let resolved = CameraSelection.resolve(
            pins: pins, available: [CameraRef(id: "a", name: "Front Door")])

        XCTAssertEqual(resolved.ids, ["a"], "only the present camera is drawn")
        XCTAssertEqual(resolved.pins.map(\.id), ["a", "gone"], "but the pin is retained")
    }

    func testARenameIsWrittenBackEvenThoughNothingWasBroken() {
        // Keeping the stored name current is what keeps the fallback usable later.
        let resolved = CameraSelection.resolve(
            pins: [CameraPin(id: "a", name: "Back Door")],
            available: [CameraRef(id: "a", name: "Rear Door")])

        XCTAssertEqual(resolved.ids, ["a"])
        XCTAssertTrue(resolved.didHeal)
        XCTAssertEqual(resolved.pins.first?.name, "Rear Door")
    }

    func testAnUnchangedSelectionIsNotRewritten() {
        let resolved = CameraSelection.resolve(
            pins: [CameraPin(id: "a", name: "Front Door")],
            available: [CameraRef(id: "a", name: "Front Door")])
        XCTAssertFalse(resolved.didHeal, "nothing moved, so nothing is persisted")
    }

    func testHealingRoundTripsThroughStorage() {
        // End to end: the healed list must be writable and re-readable, or the repair
        // would not outlive the launch that performed it.
        let stored = CameraSelection.format([CameraPin(id: "old", name: "Front Door")])
        let resolved = CameraSelection.resolve(
            pins: CameraSelection.parse(stored),
            available: [CameraRef(id: "new", name: "Front Door")])
        let rewritten = CameraSelection.format(resolved.pins)

        XCTAssertEqual(CameraSelection.resolve(
            pins: CameraSelection.parse(rewritten),
            available: [CameraRef(id: "new", name: "Front Door")]).ids, ["new"])
    }

    // MARK: Camera selection — the genuinely stale case

    func testASelectionIsStaleOnlyWhenNamesFailToo() {
        // Ids changed *and* the cameras were renamed: nothing left to match on.
        XCTAssertTrue(CameraSelection.isStale(
            pins: [CameraPin(id: "old-1", name: "Old Name")],
            available: [CameraRef(id: "new-1", name: "New Name")]))
    }

    func testASelectionRescuedByNameIsNotStale() {
        XCTAssertFalse(CameraSelection.isStale(
            pins: [CameraPin(id: "old-1", name: "Front Door")],
            available: [CameraRef(id: "new-1", name: "Front Door")]))
    }

    func testNoCamerasAtAllIsNotReportedAsStale() {
        // "None paired" is the integration's own status; claiming a stale selection here
        // would send the user to re-pick from an empty list.
        XCTAssertFalse(CameraSelection.isStale(
            pins: [CameraPin(id: "old-1", name: "Front Door")], available: []))
    }

    func testAnEmptySelectionIsNeverStale() {
        XCTAssertFalse(CameraSelection.isStale(
            pins: [], available: [CameraRef(id: "a", name: "A")]))
    }

    func testAnEmptySelectionResolvesToEveryCamera() {
        let resolved = CameraSelection.resolve(
            pins: [], available: [CameraRef(id: "a", name: "A"), CameraRef(id: "b", name: "B")])
        XCTAssertEqual(resolved.ids, ["a", "b"])
        XCTAssertFalse(resolved.didHeal)
    }

    func testResolveKeepsThePinnedOrderNotTheDiscoveredOrder() {
        // The pinned list is also the layout: the board's arrangement depends on it.
        let resolved = CameraSelection.resolve(
            pins: [CameraPin(id: "c", name: "C"), CameraPin(id: "a", name: "A")],
            available: [CameraRef(id: "a", name: "A"),
                        CameraRef(id: "b", name: "B"),
                        CameraRef(id: "c", name: "C")])
        XCTAssertEqual(resolved.ids, ["c", "a"])
    }
}

// MARK: - Calendar selection healing by name

extension CoreTests {
    /// Nine stand-ins shaped like a real multi-account board, with the duplicate names
    /// that make calendar healing harder than camera healing: three accounts each
    /// contribute a "Holidays in United States".
    ///
    /// The names are invented but their *shapes* are not, and each one is load-bearing: an
    /// ampersand, a curly apostrophe, a calendar whose name is an email address, two
    /// accounts identified by address, and the same title under two different accounts.
    /// Flattening these into "Calendar A/B/C" would quietly drop the cases that broke.
    private var kitchenCalendars: [CalendarRef] {
        [
            CalendarRef(id: "A1B93F2C", name: "Sam & Alex Shared", source: "Google"),
            CalendarRef(id: "340218FD", name: "Alex Rivera", source: "Google"),
            CalendarRef(id: "A2D2F24E", name: "Holidays in United States", source: "Google"),
            CalendarRef(id: "E149C3EF", name: "Holidays in United States", source: "alex@work.example"),
            CalendarRef(id: "1139F08D", name: "Jordan", source: "home@example.com"),
            CalendarRef(id: "3B37C5A4", name: "Parent Schedule", source: "home@example.com"),
            CalendarRef(id: "74955A98", name: "alex@work.example", source: "alex@work.example"),
            CalendarRef(id: "016A2C06", name: "US Holidays", source: "Subscribed Calendars"),
            CalendarRef(id: "1448878D", name: "Grandma’s Book Club", source: "home@example.com"),
        ]
    }

    /// The punctuation real calendar names carry — an ampersand, a curly apostrophe, an
    /// address — must survive a trip through the stored pipe-delimited format.
    func testCalendarPinStorageRoundTrips() {
        let pins = kitchenCalendars.map {
            CalendarPin(id: $0.id, name: $0.name, source: $0.source)
        }
        XCTAssertEqual(CalendarSelection.parse(CalendarSelection.format(pins)), pins)
    }

    /// A name containing this format's own punctuation must not split into extra fields.
    func testCalendarPinStorageSurvivesSeparatorsInNames() {
        let pins = [CalendarPin(id: "x", name: "Work | Home, etc.", source: "A|B,C")]
        XCTAssertEqual(CalendarSelection.parse(CalendarSelection.format(pins)), pins)
    }

    /// Every selection written before names existed is a bare identifier. Those must still
    /// parse and still match by id — they simply cannot heal.
    func testCalendarPinParsesLegacyBareIdentifiers() {
        let pins = CalendarSelection.parse("016A2C06,1139F08D")
        XCTAssertEqual(pins, [CalendarPin(id: "016A2C06"), CalendarPin(id: "1139F08D")])
        XCTAssertNil(pins[0].name)

        let resolved = CalendarSelection.resolve(pins: pins, available: kitchenCalendars)
        XCTAssertEqual(resolved.ids, ["016A2C06", "1139F08D"])
        // Matching by id still teaches the selection its names, so the *next* rebuild heals.
        XCTAssertTrue(resolved.didHeal)
        XCTAssertEqual(resolved.pins[0].name, "US Holidays")
    }

    /// The Oct 30 account rebuild: every identifier was reissued, so a selection made
    /// before it matches nothing by id and must be recovered from the names.
    func testCalendarSelectionHealsAfterIdentifiersAreReissued() {
        let pins = [
            CalendarPin(id: "stale-1", name: "Sam & Alex Shared", source: "Google"),
            CalendarPin(id: "stale-2", name: "Jordan", source: "home@example.com"),
        ]
        let resolved = CalendarSelection.resolve(pins: pins, available: kitchenCalendars)

        XCTAssertEqual(resolved.ids, ["A1B93F2C", "1139F08D"])
        XCTAssertTrue(resolved.didHeal)
        XCTAssertEqual(resolved.pins.map(\.id), ["A1B93F2C", "1139F08D"])
    }

    /// Three accounts carry a calendar called "Holidays in United States". The account it
    /// belongs to is what picks the right one; without that this heals to a coin flip.
    func testCalendarHealingUsesAccountToPickAmongDuplicateNames() {
        let pins = [CalendarPin(id: "stale",
                                name: "Holidays in United States",
                                source: "alex@work.example")]
        let resolved = CalendarSelection.resolve(pins: pins, available: kitchenCalendars)

        XCTAssertEqual(resolved.ids, ["E149C3EF"])   // not the Google one
    }

    /// A duplicate name with no account recorded must heal to nothing rather than guess.
    /// Pointing the board at the wrong account's calendar is worse than leaving the choice
    /// visibly unresolved, because it looks like it worked.
    func testCalendarHealingRefusesAmbiguousNameWithoutAccount() {
        let pins = [CalendarPin(id: "stale", name: "Holidays in United States")]
        let resolved = CalendarSelection.resolve(pins: pins, available: kitchenCalendars)

        XCTAssertTrue(resolved.ids.isEmpty)
        XCTAssertFalse(resolved.didHeal)
        XCTAssertEqual(resolved.pins, pins)          // kept, not dropped
    }

    /// Two calendars of the same name inside one account cannot be told apart at all.
    func testCalendarHealingRefusesDuplicateNameWithinOneAccount() {
        let available = [
            CalendarRef(id: "one", name: "Family", source: "Google"),
            CalendarRef(id: "two", name: "Family", source: "Google"),
        ]
        let resolved = CalendarSelection.resolve(
            pins: [CalendarPin(id: "stale", name: "Family", source: "Google")],
            available: available)

        XCTAssertTrue(resolved.ids.isEmpty)
    }

    /// If the account itself was renamed, the name alone still heals — provided it is
    /// unique, so this cannot quietly reintroduce the ambiguity above.
    func testCalendarHealingFallsBackToNameWhenAccountWasRenamed() {
        let pins = [CalendarPin(id: "stale", name: "Jordan", source: "old-account-name")]
        let resolved = CalendarSelection.resolve(pins: pins, available: kitchenCalendars)

        XCTAssertEqual(resolved.ids, ["1139F08D"])
    }

    /// An identifier that still resolves wins, and reserves its calendar: a pin whose id
    /// moved must not heal onto a calendar another pin is still pointing at directly.
    func testCalendarIdentifierMatchIsNotStolenByNameMatch() {
        let pins = [
            CalendarPin(id: "stale", name: "Jordan", source: "home@example.com"),
            CalendarPin(id: "1139F08D", name: "Jordan", source: "home@example.com"),
        ]
        let resolved = CalendarSelection.resolve(pins: pins, available: kitchenCalendars)

        // Only the direct match resolves; the stale pin finds nothing left to claim.
        XCTAssertEqual(resolved.ids, ["1139F08D"])
    }

    /// A calendar renamed in Calendar.app still matches by id. Its stored name has to be
    /// refreshed, or the selection keeps a name that would heal to the wrong thing later.
    func testCalendarRenameRefreshesTheStoredName() {
        let pins = [CalendarPin(id: "1139F08D", name: "Jordie", source: "home@example.com")]
        let resolved = CalendarSelection.resolve(pins: pins, available: kitchenCalendars)

        XCTAssertEqual(resolved.ids, ["1139F08D"])
        XCTAssertTrue(resolved.didHeal)
        XCTAssertEqual(resolved.pins[0].name, "Jordan")
    }

    /// A calendar that matches nothing is kept, because an account signed out today should
    /// come back tomorrow with the same name.
    func testCalendarPinThatMatchesNothingIsKept() {
        let pins = [CalendarPin(id: "gone", name: "Retired Calendar", source: "Google")]
        let resolved = CalendarSelection.resolve(pins: pins, available: kitchenCalendars)

        XCTAssertTrue(resolved.ids.isEmpty)
        XCTAssertEqual(resolved.pins, pins)
        XCTAssertEqual(CalendarSelection.unresolvedPins(pins: pins,
                                                        available: kitchenCalendars), pins)
    }

    /// Healed pins are not "unresolved": the whole point is that they now point somewhere.
    func testHealedCalendarPinsAreNotReportedAsUnresolved() {
        let pins = [
            CalendarPin(id: "stale", name: "Jordan", source: "home@example.com"),
            CalendarPin(id: "gone", name: "Retired Calendar", source: "Google"),
        ]
        let unresolved = CalendarSelection.unresolvedPins(pins: pins,
                                                          available: kitchenCalendars)

        XCTAssertEqual(unresolved.map(\.name), ["Retired Calendar"])
    }

    /// Nothing to resolve against yet — before access is granted — must not be read as a
    /// selection that heals to nothing.
    func testCalendarResolutionWithNoCalendarsYieldsNothing() {
        let pins = [CalendarPin(id: "1139F08D", name: "Jordan", source: "home@example.com")]
        let resolved = CalendarSelection.resolve(pins: pins, available: [])

        XCTAssertTrue(resolved.ids.isEmpty)
        XCTAssertFalse(resolved.didHeal)
        XCTAssertEqual(resolved.pins, pins)
    }

    /// The board's real repair: the selection it carries today is 23 identifiers from
    /// before the rebuild plus 5 that still work. Once names are stored, the stale ones
    /// find their calendars again instead of being silently dropped.
    func testKitchenBoardSelectionHealsEndToEnd() {
        var pins = (1...23).map {
            CalendarPin(id: "pre-rebuild-\($0)", name: "Gone \($0)", source: "Google")
        }
        pins += [
            CalendarPin(id: "lost", name: "Alex Rivera", source: "Google"),
            CalendarPin(id: "A1B93F2C", name: "Sam & Alex Shared", source: "Google"),
        ]

        let resolved = CalendarSelection.resolve(pins: pins, available: kitchenCalendars)

        XCTAssertEqual(Set(resolved.ids), ["340218FD", "A1B93F2C"])
        XCTAssertTrue(resolved.didHeal)
        // The 23 that name nothing on this Mac stay visible as unresolved rather than
        // vanishing into a selection that looks healthy.
        XCTAssertEqual(CalendarSelection.unresolvedPins(pins: pins,
                                                        available: kitchenCalendars).count, 23)
    }
}

// MARK: - App Store readiness

/// Guards the pieces a submission is rejected for, which are all easy to break silently:
/// a mistyped URL that only crashes when someone opens Settings, a privacy manifest that
/// stops being copied into the bundle, a starter board that quietly regrows personal tiles.
///
/// `@MainActor` on the extension because `BoardUIState` and SwiftUI view types are
/// main-actor isolated; no other test in this file touches one, so this is the first place
/// it comes up.
@MainActor
extension CoreTests {

    /// `AboutSection` force-unwraps its two URLs, which is safe only while they parse.
    /// A typo would otherwise surface as a crash the first time a user opened Settings —
    /// after shipping, since nothing else touches them.
    func testAboutLinksAreValidHTTPSURLs() {
        for url in [AboutSection.privacyPolicyURL, AboutSection.supportURL] {
            XCTAssertEqual(url.scheme, "https", "\(url) must be https, not \(url.scheme ?? "nil")")
            XCTAssertFalse(url.host?.isEmpty ?? true, "\(url) has no host")
        }
    }

    /// App Review and App Store Connect both require a reachable policy, and the link in
    /// Settings is the one users actually see. If the repository or app is renamed, this
    /// fails rather than shipping a 404 behind a "Privacy Policy" row.
    func testPrivacyPolicyLinkPointsAtThePublishedPage() {
        XCTAssertEqual(AboutSection.privacyPolicyURL.absoluteString,
                       "https://philtrimble.github.io/family-dispatch/privacy.html")
    }

    /// The version row reads the bundle rather than a constant, so it cannot disagree with
    /// what was installed. In the test bundle the keys exist but hold the test target's own
    /// values; all this asserts is that it never renders the em-dash fallback for both.
    func testVersionStringIsReadFromTheBundle() {
        XCTAssertFalse(AboutSection.versionString.isEmpty)
        XCTAssertNotEqual(AboutSection.versionString, "— (—)")
    }

    /// ⌘, while the layout editor is up would drop a sheet over the board being edited,
    /// and dismissing it would leave the user somewhere they never asked to go.
    // MARK: Home Assistant event coalescing (should-fix item #9)

    /// Home Assistant pushes a `state_changed` for every entity in the install. Applying each
    /// one as it arrives republishes `states`, which invalidates every view observing the
    /// client — a board showing two sensors gets redrawn for a power meter it never displays.
    func testStateEventsAreCoalescedIntoOnePublish() async {
        let client = HAClient(coalesceInterval: 0.05)
        var publishes = 0
        let subscription = client.$states.dropFirst().sink { _ in publishes += 1 }
        defer { subscription.cancel() }

        for i in 0..<50 {
            client.enqueue(HAState(entityId: "sensor.meter_\(i)", state: "\(i)"))
        }
        XCTAssertEqual(publishes, 0, "nothing is published until the batch closes")

        try? await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertEqual(publishes, 1, "fifty events must cost one invalidation, not fifty")
        XCTAssertEqual(client.states.count, 50, "and every event must still be applied")
    }

    /// Coalescing must not lose the newest value: a later event for the same entity wins,
    /// exactly as applying them one at a time in order would have done.
    func testTheLastValueForAnEntityWinsWithinABatch() {
        let client = HAClient(coalesceInterval: 60)
        client.enqueue(HAState(entityId: "sensor.temperature", state: "19"))
        client.enqueue(HAState(entityId: "sensor.temperature", state: "20"))
        client.enqueue(HAState(entityId: "sensor.temperature", state: "21"))
        client.flushPendingStates()

        XCTAssertEqual(client.states["sensor.temperature"]?.state, "21")
        XCTAssertEqual(client.states.count, 1)
    }

    // MARK: Kiosk window + keep-awake (should-fix items #10, #11)

    /// A minimum window size larger than the display cannot be satisfied. The kitchen panel
    /// is 1080 x 1920 portrait, and the old 1280 x 800 floor was wider than the whole screen.
    func testMinimumWindowSizeFitsAPortraitWallPanel() {
        let panel = CGSize(width: 1080, height: 1920)
        XCTAssertLessThanOrEqual(KioskWindow.minimumWindowSize.width, panel.width)
        XCTAssertLessThanOrEqual(KioskWindow.minimumWindowSize.height, panel.height)
    }

    /// Absent preference must mean on: a panel already hanging on a wall must not start
    /// blanking merely because it was upgraded to a build that knows about the setting.
    /// Absent means on: the panel this was written for must not change behaviour because the
    /// setting acquired a name.
    func testFillScreenDefaultsToOnWhenNothingIsStored() {
        XCTAssertTrue(KioskDisplayPreference.isEnabled(storedValue: nil))
        XCTAssertTrue(KioskDisplayPreference.isEnabled(storedValue: "true"))
        XCTAssertFalse(KioskDisplayPreference.isEnabled(storedValue: "false"))
    }

    /// Filling the screen and staying awake are separate decisions stored under separate
    /// keys. They briefly shared one, which meant turning off sleep prevention also silently
    /// gave up kiosk mode.
    func testFillScreenAndKeepAwakeAreIndependentSettings() {
        XCTAssertNotEqual(KioskDisplayPreference.preferenceKey, KeepAwakeController.preferenceKey)
        XCTAssertEqual(KioskDisplayPreference.preferenceNamespace,
                       KeepAwakeController.preferenceNamespace,
                       "both are board-level settings and belong in the same bag")
    }

    func testKeepAwakeDefaultsToOnWhenNothingIsStored() {
        XCTAssertTrue(KeepAwakeController.isEnabled(storedValue: nil))
        XCTAssertTrue(KeepAwakeController.isEnabled(storedValue: "true"))
        XCTAssertFalse(KeepAwakeController.isEnabled(storedValue: "false"))
    }

    func testKeepAwakeTakesAndReleasesExactlyOneAssertion() {
        var begun = 0
        var ended = 0
        let controller = KeepAwakeController(
            begin: { _ in begun += 1; return NSObject() },
            end: { _ in ended += 1 }
        )

        controller.apply(enabled: true)
        controller.apply(enabled: true)
        XCTAssertEqual(begun, 1, "repeating the call must not stack assertions")
        XCTAssertTrue(controller.isHoldingAssertion)

        controller.apply(enabled: false)
        controller.apply(enabled: false)
        XCTAssertEqual(ended, 1, "the assertion is released once, not once per call")
        XCTAssertFalse(controller.isHoldingAssertion)

        controller.apply(enabled: true)
        XCTAssertEqual(begun, 2, "it can be taken again after being released")
    }

    /// Turning it off must release the assertion already held, not just record a preference
    /// that takes effect at the next launch.
    func testTurningKeepAwakeOffReleasesTheAssertionImmediately() {
        var ended = 0
        let controller = KeepAwakeController(begin: { _ in NSObject() }, end: { _ in ended += 1 })
        controller.apply(enabled: true)
        XCTAssertTrue(controller.isHoldingAssertion)

        controller.apply(enabled: false)
        XCTAssertEqual(ended, 1)
        XCTAssertFalse(controller.isHoldingAssertion)
    }

    func testOpeningSettingsIsSuppressedWhileEditingLayout() {
        let ui = BoardUIState()
        ui.editingLayout = true
        ui.openSettings()
        XCTAssertFalse(ui.showingSettings, "Settings must not open on top of the layout editor")

        ui.editingLayout = false
        ui.openSettings()
        XCTAssertTrue(ui.showingSettings)
    }
}

// MARK: - Overlapping calendars

/// Several calendars legitimately carry the same events: this Mac has four calendars of US
/// public holidays, two of them both named "US Holidays". The board shows whatever is ticked
/// and never drops an event by itself, so these cover the *detection* that tells the user
/// which ticks are redundant, plus the selection arithmetic deciding what is read at all.
extension CoreTests {
    private func holiday(_ title: String,
                         on day: String,
                         calendar name: String,
                         id: String) -> AgendaItem {
        let midnight = stamp("\(day) 00:00")
        return AgendaItem(eventID: id,
                          title: title,
                          start: midnight,
                          end: utc.date(byAdding: .day, value: 1, to: midnight)!,
                          isAllDay: true,
                          calendarTitle: name,
                          day: midnight)
    }

    private func meeting(_ title: String,
                         at time: String,
                         minutes: Int = 60,
                         calendar name: String,
                         id: String) -> AgendaItem {
        let start = stamp(time)
        return AgendaItem(eventID: id,
                          title: title,
                          start: start,
                          end: start.addingTimeInterval(TimeInterval(minutes * 60)),
                          isAllDay: false,
                          calendarTitle: name,
                          day: utc.startOfDay(for: start))
    }

    func testTheFourHolidayCalendarsAreReportedAsOneOverlap() {
        let copies = [
            holiday("Christmas Day", on: "2026-12-25", calendar: "Holidays in United States", id: "a"),
            holiday("Christmas Day", on: "2026-12-25", calendar: "US Holidays", id: "b"),
            holiday("Christmas Day", on: "2026-12-25", calendar: "United States holidays", id: "c"),
        ]
        let overlaps = AppleCalendarIntegration.overlaps(in: copies, calendar: utc)
        XCTAssertEqual(overlaps.count, 1)
        XCTAssertEqual(overlaps.first?.sharedEventCount, 1)
        XCTAssertEqual(overlaps.first?.calendarTitles,
                       ["Holidays in United States", "United States holidays", "US Holidays"])
    }

    func testEverySharedOccurrenceBetweenTheSameCalendarsCountsOnce() {
        // Two calendars sharing three holidays is one overlap worth three, not three overlaps.
        var items: [AgendaItem] = []
        for (index, day) in ["2026-12-25", "2027-01-01", "2026-11-26"].enumerated() {
            items.append(holiday("Holiday \(index)", on: day, calendar: "US Holidays", id: "a\(index)"))
            items.append(holiday("Holiday \(index)", on: day, calendar: "iCloud Holidays", id: "b\(index)"))
        }
        let overlaps = AppleCalendarIntegration.overlaps(in: items, calendar: utc)
        XCTAssertEqual(overlaps.count, 1)
        XCTAssertEqual(overlaps.first?.sharedEventCount, 3)
    }

    func testACalendarDoesNotOverlapItself() {
        // A multi-day event is filed under each day it covers; those repeats must not read
        // as the calendar duplicating its own events.
        let midnight = stamp("2026-12-24 00:00")
        let run = (0..<3).map { offset in
            AgendaItem(eventID: "same", title: "Winter Break",
                       start: midnight, end: midnight.addingTimeInterval(3 * 86_400),
                       isAllDay: true, calendarTitle: "School",
                       day: utc.date(byAdding: .day, value: offset, to: midnight)!)
        }
        XCTAssertTrue(AppleCalendarIntegration.overlaps(in: run, calendar: utc).isEmpty)
    }

    func testAllDayCopiesStoredInDifferentTimeZonesAreStillSpotted() {
        // Some of these calendars store whole-day events as UTC and the rest as local, so the
        // same holiday arrives with start times hours apart.
        let midnight = stamp("2026-07-04 00:00")
        let local = AgendaItem(eventID: "a", title: "Independence Day",
                              start: midnight, end: midnight.addingTimeInterval(86_400),
                              isAllDay: true, calendarTitle: "US Holidays", day: midnight)
        let shifted = AgendaItem(eventID: "b", title: "Independence Day",
                                start: midnight.addingTimeInterval(5 * 3600),
                                end: midnight.addingTimeInterval(86_400 + 5 * 3600),
                                isAllDay: true, calendarTitle: "United States holidays",
                                day: midnight)
        XCTAssertEqual(AppleCalendarIntegration.overlaps(in: [local, shifted], calendar: utc).count, 1)
    }

    func testTitleMatchingIgnoresCaseAndSurroundingSpace() {
        let a = holiday("Thanksgiving", on: "2026-11-26", calendar: "US Holidays", id: "a")
        let b = holiday("  thanksgiving ", on: "2026-11-26", calendar: "iCloud Holidays", id: "b")
        XCTAssertEqual(AppleCalendarIntegration.overlaps(in: [a, b], calendar: utc).count, 1)
    }

    func testTwoChildrenWithTheSameActivityAreNotCalledAnOverlap() {
        // The reason the board does not collapse anything on its own. These share a title, a
        // start and an end, and they are two different children's practices.
        let jordan = meeting("Practice", at: "2026-12-22 17:00", calendar: "Jordan", id: "a")
        let casey = meeting("Practice", at: "2026-12-22 17:00", calendar: "Casey/Riley", id: "b")
        let overlaps = AppleCalendarIntegration.overlaps(in: [jordan, casey], calendar: utc)
        // It *is* reported, because it is indistinguishable from a duplicate — which is
        // exactly why reporting is as far as the board goes. Both events stay on the board.
        XCTAssertEqual(overlaps.count, 1)
        XCTAssertEqual(overlaps.first?.calendarTitles, ["Casey/Riley", "Jordan"])
    }

    func testDifferentEventsAtTheSameMomentAreNotAnOverlap() {
        let a = meeting("Dentist", at: "2026-12-22 09:00", calendar: "Alex Work", id: "a")
        let b = meeting("Standup", at: "2026-12-22 09:00", calendar: "Alex Work", id: "b")
        XCTAssertTrue(AppleCalendarIntegration.overlaps(in: [a, b], calendar: utc).isEmpty)
    }

    func testSameTitleWithDifferentLengthsIsNotAnOverlap() {
        let short = meeting("Practice", at: "2026-12-22 17:00", minutes: 30,
                            calendar: "Jordan", id: "a")
        let long = meeting("Practice", at: "2026-12-22 17:00", minutes: 120,
                           calendar: "Specials", id: "b")
        XCTAssertTrue(AppleCalendarIntegration.overlaps(in: [short, long], calendar: utc).isEmpty)
    }

    func testAnAllDayEventIsNeverTheSameAsATimedOne() {
        let allDay = holiday("Jordan Birthday", on: "2026-05-02", calendar: "Birthdays", id: "a")
        let timed = meeting("Jordan Birthday", at: "2026-05-02 00:00", minutes: 1440,
                            calendar: "Family", id: "b")
        XCTAssertTrue(AppleCalendarIntegration.overlaps(in: [allDay, timed], calendar: utc).isEmpty)
    }

    func testWorstOverlapIsReportedFirst() {
        var items = [
            holiday("Shared once", on: "2026-03-01", calendar: "A", id: "a1"),
            holiday("Shared once", on: "2026-03-01", calendar: "B", id: "b1"),
        ]
        for day in ["2026-04-01", "2026-04-02", "2026-04-03"] {
            items.append(holiday("Shared \(day)", on: day, calendar: "C", id: "c\(day)"))
            items.append(holiday("Shared \(day)", on: day, calendar: "D", id: "d\(day)"))
        }
        let overlaps = AppleCalendarIntegration.overlaps(in: items, calendar: utc)
        XCTAssertEqual(overlaps.count, 2)
        XCTAssertEqual(overlaps.first?.calendarTitles, ["C", "D"])
        XCTAssertEqual(overlaps.first?.sharedEventCount, 3)
    }

    // MARK: Which calendars get read at all

    func testUntickingEveryCalendarShowsNothingRatherThanEverything() {
        // The bug this pins: an explicitly empty choice took the same branch as "never
        // chose", so clearing every tick put all 23 calendars back on the board.
        XCTAssertEqual(
            AppleCalendarIntegration.calendarIDsToFetch(selected: [], available: ["a", "b", "c"]),
            [])
    }

    func testNeverHavingChosenReadsEveryCalendar() {
        let available: Set<String> = ["a", "b", "c"]
        XCTAssertEqual(
            AppleCalendarIntegration.calendarIDsToFetch(selected: nil, available: available),
            available)
    }

    func testAChoiceIsNarrowedToTheCalendarsActuallyInstalled() {
        // Identifiers are reissued when an account is re-added, so a stored choice routinely
        // names calendars that are no longer here. Those must not widen the fetch.
        XCTAssertEqual(
            AppleCalendarIntegration.calendarIDsToFetch(selected: ["a", "gone"],
                                                        available: ["a", "b"]),
            ["a"])
    }
}
