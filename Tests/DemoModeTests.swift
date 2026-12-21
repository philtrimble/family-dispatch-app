import XCTest
import SwiftUI
#if canImport(UIKit)
import UIKit
#endif
@testable import DayBoard

/// Tests for screenshot mode and the camera seam it needed.
///
/// Two of these exist because the bug happened: the day counter silently rendered "0 DAYS"
/// from a well-formed ISO-8601 date, and the demo calendar populated only the weeks of the
/// current month while the grid showed seven weeks spanning two. Neither threw, neither
/// logged, and both produce a screenshot that looks finished and is wrong -- which is the
/// worst failure mode for something whose whole purpose is to be photographed and published.
final class DemoModeTests: XCTestCase {

    // MARK: Layout fidelity

    func testDemoLayoutMatchesTheKitchenBoardGeometry() {
        let layout = DemoFixtures.layout
        XCTAssertEqual(layout.columns, 24)
        XCTAssertEqual(layout.rows, 24)

        // Spans and positions copied from the running board. If the real board is
        // rearranged these should follow it, or the listing stops showing the product.
        let expected: [(WidgetKind, Int, Int, Int, Int)] = [
            ("photos.slideshow",     0,  0, 24, 8),
            ("datetime.counter",     0,  0,  4, 2),
            ("homeassistant.entity", 20, 0,  4, 2),
            ("homeassistant.entity", 20, 2,  4, 2),
            ("datetime.clock",       0,  4, 10, 4),
            ("weather.current",      16, 4,  8, 4),
            ("applecalendar.month",  0,  8, 24, 9),
            ("homekit.cameraGrid",   0, 17, 24, 7),
        ]
        XCTAssertEqual(layout.tiles.count, expected.count)
        for (index, want) in expected.enumerated() {
            let tile = layout.tiles[index]
            XCTAssertEqual(tile.kind, want.0, "tile \(index) kind")
            XCTAssertEqual(tile.x, want.1, "tile \(index) x")
            XCTAssertEqual(tile.y, want.2, "tile \(index) y")
            XCTAssertEqual(tile.width, want.3, "tile \(index) width")
            XCTAssertEqual(tile.height, want.4, "tile \(index) height")
        }
    }

    func testDemoLayoutCoversTheBoardWithoutOverlappingFixedTiles() {
        var layout = DemoFixtures.layout
        let before = layout.tiles
        layout.resolveFixedOverlaps()
        // A no-op for a valid board. If this moves anything, the fixtures overlap.
        XCTAssertEqual(layout.tiles.map(\.y), before.map(\.y))
        XCTAssertEqual(layout.tiles.map(\.height), before.map(\.height))
    }

    // MARK: The counter bug

    func testCounterAnchorUsesTheFormatTheWidgetActuallyParses() throws {
        let anchor = DemoFixtures.counterAnchor
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        let parsed = try XCTUnwrap(formatter.date(from: anchor),
                                   "counter anchor must parse as yyyy-MM-dd; the widget "
                                   + "renders 0 days for anything else, without complaint")
        XCTAssertEqual(anchor.count, 10)
        XCTAssertFalse(anchor.contains("T"), "an ISO-8601 timestamp here silently reads as 0")
        XCTAssertLessThan(parsed, Date(), "the counter counts days elapsed, so a future "
                          + "anchor also reads 0")
    }

    // MARK: The empty-calendar bug

    func testDemoCalendarFillsEveryWeekTheMonthGridDisplays() {
        let calendar = Calendar.current
        let now = Date()
        let days = DemoFixtures.calendarDays(now: now, calendar: calendar)
        XCTAssertFalse(days.isEmpty)

        // The grid draws the weeks around today. Check the span the fixtures claim to
        // cover -- 20 days back through 28 forward -- has events spread across it rather
        // than bunched into one month.
        let today = calendar.startOfDay(for: now)
        func events(fromDayOffset lower: Int, to upper: Int) -> Int {
            days.filter { day in
                guard let offset = calendar.dateComponents([.day],
                                                           from: today,
                                                           to: calendar.startOfDay(for: day.date)).day
                else { return false }
                return offset >= lower && offset <= upper
            }.reduce(0) { $0 + $1.items.count }
        }
        XCTAssertGreaterThan(events(fromDayOffset: -20, to: -8), 0, "weeks before today are empty")
        XCTAssertGreaterThan(events(fromDayOffset: -7, to: 7), 0, "the week around today is empty")
        XCTAssertGreaterThan(events(fromDayOffset: 8, to: 27), 0, "weeks after today are empty")
    }

    func testDemoCalendarItemsAreWellFormed() {
        let days = DemoFixtures.calendarDays()
        for day in days {
            for item in day.items {
                XCTAssertFalse(item.title.isEmpty)
                XCTAssertLessThanOrEqual(item.start, item.end)
                XCTAssertNotNil(item.cgColor, "the month grid colors events by calendar")
                XCTAssertEqual(Calendar.current.startOfDay(for: item.day), item.day)
            }
        }
    }

    func testDemoCalendarUsesMoreThanOneCalendarSoTheGridIsNotMonochrome() {
        let titles = Set(DemoFixtures.calendarDays().flatMap { $0.items.map(\.calendarTitle) })
        XCTAssertGreaterThan(titles.count, 1)
    }

    // MARK: Home Assistant fixtures go through the real decoder

    func testHomeAssistantFixturesDecodeAsRealStates() throws {
        let data = try XCTUnwrap(DemoFixtures.homeAssistantStatesJSON.data(using: .utf8))
        let states = try JSONDecoder().decode([HAState].self, from: data)
        XCTAssertEqual(states.count, 2)
        let ids = states.map(\.entityId)
        XCTAssertTrue(ids.contains("sensor.garage_temperature"))
        XCTAssertTrue(ids.contains("binary_sensor.back_door"))
        // Every entity the demo layout names must exist, or the tile renders as unknown.
        let referenced = DemoFixtures.layout.tiles.compactMap { $0.config["entity_id"] }
        for entity in referenced {
            XCTAssertTrue(ids.contains(entity), "layout references \(entity) with no fixture")
        }
    }

    // MARK: The camera seam

    func testCameraNameCountFillsWholeRowsAtTheConfiguredColumnCount() throws {
        let tile = try XCTUnwrap(DemoFixtures.layout.tiles.first { $0.kind == "homekit.cameraGrid" })
        let columns = try XCTUnwrap(tile.config.int("columns"))
        XCTAssertEqual(DemoFixtures.cameraNames.count % columns, 0,
                       "the grid draws whole rows; a remainder leaves a short last row")
    }

    #if canImport(UIKit)
    func testCameraFrameMeasuresAStillsAspectRatio() throws {
        let size = CGSize(width: 1600, height: 900)
        let renderer = UIGraphicsImageRenderer(size: size)
        let image = renderer.image { context in
            UIColor.darkGray.setFill()
            context.fill(CGRect(origin: .zero, size: size))
        }
        let frame = CameraFrame.still(image)
        let ratio = try XCTUnwrap(frame.aspectRatio)
        XCTAssertEqual(ratio, 16.0 / 9.0, accuracy: 0.01)
    }

    func testCameraTileCarriesNoProfileForAStill() throws {
        let size = CGSize(width: 320, height: 180)
        let image = UIGraphicsImageRenderer(size: size).image { _ in }
        let tile = CameraTile(id: "demo.Patio", name: "Patio", frame: .still(image))
        XCTAssertNil(tile.profile, "a demo camera has no HomeKit profile to stream from")
        XCTAssertNil(tile.failure)
        XCTAssertFalse(tile.awaitingControl)
    }
    #endif
}
