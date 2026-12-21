import Foundation
import SwiftUI
import CoreGraphics

/// The invented household the store screenshots show.
///
/// Every name, event and reading here is made up. The point is not that it is plausible
/// but that it is *nobody's*: a store listing is public forever, and a screenshot of a
/// real board publishes a family's week.
enum DemoFixtures {

    // MARK: Layout

    /// The kitchen board's own geometry, tile for tile.
    ///
    /// Copied from the running board's `settings.json` rather than invented, because the
    /// listing should show the arrangement the app is actually used in: photographs across
    /// the top with the clock and weather floating on them, a month below, cameras along
    /// the bottom. Only the *content* is substituted. The grid, spans and layers are the
    /// real ones, so the screenshots are a picture of this app in use.
    static var layout: BoardLayout {
        let tiles: [LayoutTile] = [
            LayoutTile(kind: "photos.slideshow", x: 0, y: 0, width: 24, height: 8,
                       config: WidgetConfig([
                           "interval_seconds": "10",
                           "crossfade_seconds": "0.5",
                           "image_opacity": "0.55",
                           "shuffle": "1",
                           "recency_bias": "0.25",
                           "play_videos": "0",
                           "focus_on_faces": "1",
                       ]),
                       layer: .fixed),

            LayoutTile(kind: "datetime.counter", x: 0, y: 0, width: 4, height: 2,
                       config: WidgetConfig([
                           "title": "School year",
                           "since": Self.counterAnchor,
                           "font_scale": "1.60",
                           "tile_opacity": "0.70",
                       ]),
                       layer: .floating),

            LayoutTile(kind: "homeassistant.entity", x: 20, y: 0, width: 4, height: 2,
                       config: WidgetConfig([
                           "entity_id": "sensor.garage_temperature",
                           "label": "Garage",
                           "display": "gauge",
                           "gauge_min": "0",
                           "gauge_max": "100",
                           "gauge_color": "#4FA3D1",
                           "font_scale": "1.0",
                           "show_background": "1",
                       ]),
                       layer: .floating),

            LayoutTile(kind: "homeassistant.entity", x: 20, y: 2, width: 4, height: 2,
                       config: WidgetConfig([
                           "entity_id": "binary_sensor.back_door",
                           "label": "Back door",
                           "display": "text",
                           "font_scale": "1.0",
                           "show_background": "1",
                       ]),
                       layer: .floating),

            LayoutTile(kind: "datetime.clock", x: 0, y: 4, width: 10, height: 4,
                       config: WidgetConfig([
                           "font_scale": "1.25",
                           "font_design": "rounded",
                           "text_color": "#FFFFFF",
                       ]),
                       layer: .floating),

            LayoutTile(kind: "weather.current", x: 16, y: 4, width: 8, height: 4,
                       config: WidgetConfig([
                           "font_scale": "1.00",
                           "show_title": "0",
                           "show_background": "0",
                           "tile_opacity": "1.00",
                       ]),
                       layer: .floating),

            LayoutTile(kind: "applecalendar.month", x: 0, y: 8, width: 24, height: 9,
                       config: WidgetConfig([
                           "event_style": "text",
                           "events_per_day": "8",
                           "min_lines_per_day": "8",
                           "event_text_scale": "2.00",
                           "font_scale": "1.15",
                           "show_event_dots": "1",
                           "wrap_titles": "1",
                       ]),
                       layer: .fixed),

            LayoutTile(kind: "homekit.cameraGrid", x: 0, y: 17, width: 24, height: 7,
                       config: WidgetConfig([
                           "columns": "3",
                           "whole_rows": "1",
                           "refresh_seconds": "3",
                           "show_title": "0",
                           "show_background": "1",
                           "font_scale": "1.15",
                       ]),
                       layer: .fixed),
        ]
        return BoardLayout(columns: 24, rows: 24, spacing: 6, tiles: tiles)
    }

    /// The counter anchor, as `yyyy-MM-dd` and in the past.
    ///
    /// Both of those are load-bearing. The widget counts days *elapsed*, so a future date
    /// reads 0; and it parses this key strictly as `yyyy-MM-dd`, rendering 0 for anything
    /// else -- an ISO-8601 timestamp here showed a confident "0 DAYS" with no error, which
    /// is exactly the kind of wrong a screenshot carries to the store unnoticed.
    ///
    /// Anchored to the start of the school year, recomputed so it is always in the past.
    static var counterAnchor: String {
        let calendar = Calendar.current
        let now = Date()
        let year = calendar.component(.year, from: now)
        // Before September, last September; from September on, this one.
        let schoolYear = calendar.component(.month, from: now) < 9 ? year - 1 : year
        let anchor = calendar.date(from: DateComponents(year: schoolYear, month: 9, day: 2))
            ?? now
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: anchor)
    }

    // MARK: Weather

    /// Chicago's city centre. A public coordinate for a large city: it places the board
    /// nowhere in particular, which is the point.
    static let weatherLatitude = "41.8781"
    static let weatherLongitude = "-87.6298"

    // MARK: Home Assistant

    /// Two readings, shaped exactly as Home Assistant sends them, so the real decoding path
    /// runs and the tiles render from decoded state rather than from a special case.
    static let homeAssistantStatesJSON = """
    [
      { "entity_id": "sensor.garage_temperature",
        "state": "58",
        "attributes": { "unit_of_measurement": "\\u00b0F", "friendly_name": "Garage" } },
      { "entity_id": "binary_sensor.back_door",
        "state": "Closed",
        "attributes": { "friendly_name": "Back door" } }
    ]
    """

    // MARK: Cameras

    /// Names only. The pictures come from the stock stills in the container, paired by
    /// position, so the grid draws whatever is actually on disk.
    /// Six, because the board pins its grid to three columns and draws whole rows only:
    /// four cameras would leave a row of one. Ordered to match the stills on disk by name.
    static let cameraNames = ["Back Yard", "Driveway", "Front Door", "Patio", "Side Gate", "Street"]

    // MARK: Calendar

    /// A month of an invented family's events.
    ///
    /// Written as offsets within a 7-week window that begins 20 days before today, which is
    /// roughly the span a month grid shows around the current date. Whenever the screenshot
    /// is taken, the visible weeks are populated.
    static func calendarDays(now: Date = Date(),
                             calendar: Calendar = .current) -> [AgendaDay] {
        // Anchored to today, not to the first of the month. The month grid shows the weeks
        // around today, which near a month boundary means it is mostly showing the *next*
        // month -- day-of-month offsets then leave two thirds of the visible grid empty,
        // and a screenshot taken on the 21st shows a calendar that looks unused.
        let anchor = calendar.startOfDay(for: now)
        let startOfMonth = calendar.date(byAdding: .day, value: -20, to: anchor) ?? anchor

        // (day of month, title, hour, minutes, duration minutes, all-day, calendar)
        // Offsets within the window, covering all seven visible weeks. Season-neutral on
        // purpose: the window moves with today, so anything tied to a time of year ("spring
        // break") would eventually appear in the wrong month in a screenshot taken later.
        let entries: [(Int, String, Int, Int, Int, Bool, DemoCalendar)] = [
            (2,  "Swim lessons",           16, 15,  45, false, .kids),
            (3,  "Recycling out",          19, 30,  30, false, .home),
            (4,  "Book club",              19,  0,  90, false, .home),
            (6,  "Soccer practice",        10,  0,  90, false, .kids),
            (8,  "Grocery pickup",         17,  0,  30, false, .home),
            (9,  "Swim lessons",           16, 15,  45, false, .kids),
            (10, "Dentist — Nora",          9,  0,  60, false, .kids),
            (11, "Game night",             19, 30,  90, false, .home),
            (13, "Library visit",          10,  0,  90, false, .kids),
            (14, "Vet — Biscuit",          11, 30,  45, false, .home),
            (16, "Swim lessons",           16, 15,  45, false, .kids),
            (17, "Recycling out",          19, 30,  30, false, .home),
            (18, "Parent-teacher evening", 18, 30,  60, false, .kids),
            (20, "Soccer vs. Westfield",   10,  0,  90, false, .kids),
            (21, "Trail cleanup",           9,  0, 180, false, .home),
            (23, "Swim lessons",           16, 15,  45, false, .kids),
            (24, "Field trip — aquarium",   0,  0,   0, true,  .kids),
            (25, "Furnace service",        13,  0,  60, false, .home),
            (26, "Pizza night",            18,  0,  60, false, .home),
            (27, "Picture day",             0,  0,   0, true,  .kids),
            (28, "Neighborhood potluck",   18,  0, 120, false, .home),
            (30, "Swim lessons",           16, 15,  45, false, .kids),
            (31, "Recycling out",          19, 30,  30, false, .home),
            (32, "Piano recital",          15,  0,  90, false, .kids),
            (34, "Car inspection",          8, 30,  45, false, .home),
            (35, "Birthday — Theo",         0,  0,   0, true,  .home),
            (37, "Swim lessons",           16, 15,  45, false, .kids),
            (38, "Early dismissal",        12, 30,  30, false, .kids),
            (39, "Book club",              19,  0,  90, false, .home),
            (41, "Soccer vs. Ridgeway",    10,  0,  90, false, .kids),
            (42, "Farmers market",          9,  0, 120, false, .home),
            (44, "Swim lessons",           16, 15,  45, false, .kids),
            (45, "Recycling out",          19, 30,  30, false, .home),
            (46, "Spring concert",         19,  0,  90, false, .kids),
            (48, "Game night",             19, 30,  90, false, .home),
        ]

        var byDay: [Date: [AgendaItem]] = [:]
        for (index, entry) in entries.enumerated() {
            let (dayOfMonth, title, hour, minute, minutes, isAllDay, source) = entry
            guard let day = calendar.date(byAdding: .day, value: dayOfMonth - 1, to: startOfMonth)
            else { continue }
            let midnight = calendar.startOfDay(for: day)
            let start = isAllDay
                ? midnight
                : (calendar.date(bySettingHour: hour, minute: minute, second: 0, of: midnight)
                    ?? midnight)
            let end = isAllDay
                ? (calendar.date(byAdding: .day, value: 1, to: midnight) ?? midnight)
                : start.addingTimeInterval(TimeInterval(minutes * 60))

            byDay[midnight, default: []].append(
                AgendaItem(eventID: "demo-\(index)",
                           title: title,
                           start: start,
                           end: end,
                           isAllDay: isAllDay,
                           calendarTitle: source.title,
                           cgColor: source.cgColor,
                           day: midnight,
                           continuesFromPreviousDay: false,
                           continuesIntoNextDay: false))
        }

        return byDay
            .map { AgendaDay(date: $0.key, items: $0.value.sorted { $0.start < $1.start }) }
            .sorted { $0.date < $1.date }
    }

    /// The two invented calendars the events are filed under, so the month grid shows more
    /// than one color exactly as a shared family board does.
    enum DemoCalendar {
        case home, kids

        var title: String {
            switch self {
            case .home: return "Household"
            case .kids: return "Kids"
            }
        }

        var cgColor: CGColor {
            switch self {
            case .home: return CGColor(red: 0.20, green: 0.58, blue: 0.85, alpha: 1)
            case .kids: return CGColor(red: 0.86, green: 0.40, blue: 0.24, alpha: 1)
            }
        }
    }
}
