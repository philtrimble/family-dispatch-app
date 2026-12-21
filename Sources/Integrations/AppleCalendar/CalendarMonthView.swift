import SwiftUI

/// `applecalendar.month` — a Sun–Sat grid of day squares.
///
/// Fills whatever shape the tile is given with as many week rows as fit, then fades the
/// last one out at the bottom so it reads as "continues past here" rather than as a grid
/// that happens to stop. Starting at the current week (not the 1st) keeps the useful part
/// — the next few weeks — in view at any tile height.
struct CalendarMonthView: View {
    @ObservedObject var integration: AppleCalendarIntegration
    let config: WidgetConfig

    @Environment(\.tileAppearance) private var appearance

    init(integration: AppleCalendarIntegration?, config: WidgetConfig) {
        self.integration = integration ?? AppleCalendarIntegration(settings: SettingsStore())
        self.config = config
    }

    /// 1 = Sunday. Matches `Calendar.firstWeekday`.
    private var firstWeekday: Int { config.int("first_weekday") ?? 1 }

    private var eventStyle: CalendarEventStyle { CalendarEventStyle(config: config) }
    private var showsTimes: Bool { (config.int("show_times") ?? 1) != 0 }

    /// What an event is drawn on, which is what its color has to stand out against: the
    /// tile's fill where it has one, the board behind it where it does not, plus the faint
    /// wash the day cell lays over that.
    private var dayCellBackdrop: Color {
        let tile = appearance.showsBackground
            ? (appearance.background ?? Color(white: 0.06))
            : .black
        guard let base = tile.rgb else { return tile }
        return Color(base.blended(with: .white, amount: 0.05))
    }

    private var palette: CalendarEventPalette {
        CalendarEventPalette(config: config, backdrop: dayCellBackdrop)
    }

    /// The *minimum* room a day cell reserves, in lines of event text. A cell is never
    /// capped at this — it grows to hold everything on that day — so this only sets how
    /// tall an empty week is.
    ///
    /// Honors the two older keys, which were a maximum back when cells were clipped, so
    /// an existing tile keeps a comparable density rather than snapping to a new default.
    private var minimumLines: Int {
        let stored = config.int("min_lines_per_day")
            ?? config.int("lines_per_day")
            ?? config.int("events_per_day")
            ?? 2
        return min(max(stored, 0), 10)
    }

    // MARK: Density
    //
    // Now that a week grows to fit its busiest day, these are the levers that buy the
    // vertical room back. They are calendar-specific — the shared appearance controls
    // scale *everything* on the tile, whereas shrinking only the event text (or dropping
    // its wrapping) is usually what is wanted here.

    /// Multiplies the event text size only, leaving day numbers and headings alone.
    private var eventTextScale: Double {
        CalendarEventTextScale.clamped(config.double("event_text_scale"))
    }

    private var eventFontSize: CGFloat {
        appearance.scaled(9 * eventTextScale)
    }

    private var wrapsTitles: Bool { (config.int("wrap_titles") ?? 1) != 0 }

    /// `nil` means no cap: with wrapping on, a title wraps as far as it needs and the row
    /// grows to hold it. A cap here would truncate exactly the long titles wrapping exists
    /// to show — the two settings would be arguing with each other.
    private var eventLineLimit: Int? {
        wrapsTitles ? nil : 1
    }

    private var showsSeparators: Bool { (config.int("show_separators") ?? 1) != 0 }
    private var showsWeekdayHeader: Bool { (config.int("show_weekday_header") ?? 1) != 0 }

    private var calendar: Calendar {
        var calendar = Calendar.current
        calendar.firstWeekday = firstWeekday
        return calendar
    }

    /// Weeks rendered before the grid runs out of data, matching the integration's fetch
    /// window (a week back plus 35 days ahead). Rendering beyond it would draw empty cells
    /// that look like "nothing on", which is a lie — they are days we never asked about.
    private static let weeksAvailable = 6

    var body: some View {
        GeometryReader { geo in
            let headerHeight = appearance.scaled(14)
            let gridHeight = max(minimumRowHeight,
                                 geo.size.height - (showsWeekdayHeader ? headerHeight + 6 : 0))
            let weeks = CalendarMonthGrid.weeks(containing: Date(),
                                                count: Self.weeksAvailable,
                                                firstWeekday: firstWeekday,
                                                calendar: calendar)
            let fade = min(46, gridHeight * 0.22)

            VStack(spacing: 4) {
                if showsWeekdayHeader {
                    header.frame(height: headerHeight)
                }

                VStack(spacing: 2) {
                    ForEach(Array(weeks.enumerated()), id: \.offset) { _, week in
                        HStack(alignment: .top, spacing: 2) {
                            ForEach(week, id: \.timeIntervalSince1970) { day in
                                daySquare(day)
                            }
                        }
                        // An `HStack` is as tall as its tallest cell, so a week grows to
                        // fit its busiest day and every event in that week stays visible.
                        .frame(minHeight: minimumRowHeight)
                    }
                }
                // Take the natural, uncompressed height. Without this the enclosing frame
                // proposes `gridHeight`, and the stack squeezes its rows to fit — which is
                // precisely the truncation this is meant to avoid.
                .fixedSize(horizontal: false, vertical: true)
                .frame(height: gridHeight, alignment: .top)
                .clipped()
                // Whatever doesn't fit fades out rather than ending on a hard edge. A busy
                // fortnight showing only two weeks is the intended trade.
                .mask(
                    LinearGradient(stops: [
                        .init(color: .black, location: 0),
                        .init(color: .black, location: max(0, 1 - fade / gridHeight)),
                        .init(color: .clear, location: 1),
                    ], startPoint: .top, endPoint: .bottom)
                )
            }
        }
        .boardTile()
    }

    private var header: some View {
        HStack(spacing: 2) {
            ForEach(Array(CalendarMonthGrid.weekdaySymbols(firstWeekday: firstWeekday,
                                                           calendar: calendar).enumerated()),
                    id: \.offset) { _, symbol in
                Text(symbol.uppercased())
                    .font(.system(size: appearance.scaled(10), weight: .semibold))
                    .tracking(0.6)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
            }
        }
    }

    // MARK: Metrics

    private var dayNumberHeight: CGFloat { appearance.scaled(16) }
    private var eventLineHeight: CGFloat { eventFontSize * 1.45 }

    /// Floor for a week with little or nothing in it, so quiet weeks still read as rows
    /// rather than collapsing to a strip of day numbers. Busy weeks grow past this on
    /// their own.
    private var minimumRowHeight: CGFloat {
        let events = eventStyle == .text ? CGFloat(minimumLines) * eventLineHeight : 6
        return max(28, dayNumberHeight + events + 8)
    }

    // MARK: Day cell

    private func daySquare(_ day: Date) -> some View {
        let isToday = calendar.isDateInToday(day)
        let inCurrentMonth = calendar.isDate(day, equalTo: Date(), toGranularity: .month)
        let items = events(on: day)

        return VStack(alignment: .leading, spacing: 1) {
            dayNumber(day, isToday: isToday, inCurrentMonth: inCurrentMonth)

            switch eventStyle {
            case .text:
                eventLines(items)
            case .dots:
                dots(items)
            case .none:
                EmptyView()
            }

            Spacer(minLength: 0)
        }
        .padding(.horizontal, 3)
        .padding(.vertical, 2)
        // Width fills, height does not: the cell must report its natural height so the
        // week can size itself to the busiest day in it.
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .background {
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(isToday ? Color.accentColor.opacity(0.22) : Color.white.opacity(0.05))
        }
        .overlay {
            if isToday {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .strokeBorder(Color.accentColor, lineWidth: 1.5)
            }
        }
    }

    /// The 1st of a month carries its abbreviation, as a calendar written by hand would —
    /// otherwise a grid spanning two months gives no clue where the boundary is.
    private func dayNumber(_ day: Date, isToday: Bool, inCurrentMonth: Bool) -> some View {
        let number = calendar.component(.day, from: day)
        let text = number == 1
            ? "\(calendar.shortMonthSymbols[calendar.component(.month, from: day) - 1]) 1"
            : "\(number)"

        return Text(text)
            .font(.system(size: appearance.scaled(12),
                          weight: isToday ? .bold : .semibold,
                          design: appearance.fontDesign))
            .monospacedDigit()
            // Days outside this month stay visible but recede, so the boundary is legible
            // without dropping them from the grid.
            .foregroundStyle(isToday ? Color.accentColor : (inCurrentMonth ? .primary : .secondary))
            .opacity(inCurrentMonth || isToday ? 1 : 0.5)
            .frame(height: dayNumberHeight, alignment: .leading)
    }

    /// Every event for the day, written into the cell the way they would be on a paper
    /// wall calendar. Nothing is dropped or clipped here — the cell takes whatever height
    /// its contents need, and the week grows to match its busiest day.
    private func eventLines(_ items: [AgendaItem]) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                // A hairline between entries, so two events on the same day don't read as
                // one run-on line. Deliberately faint and half a point tall: it has to
                // separate without competing with the text or costing a line of height.
                if index > 0, showsSeparators {
                    Rectangle()
                        .fill(Color.primary.opacity(0.15))
                        .frame(height: 0.5)
                        .padding(.vertical, 0.5)
                }
                eventLine(item)
            }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }

    @ViewBuilder
    private func eventLine(_ item: AgendaItem) -> some View {
        let tint = color(for: item)
        let palette = self.palette
        if item.isAllDay {
            // All-day events read as a filled bar spanning the cell, which is how they
            // appear on the board being replaced — and it distinguishes them from timed
            // entries without needing a label to say so.
            Text(item.title)
                .font(.system(size: eventFontSize, weight: .medium))
                .lineLimit(eventLineLimit)
                .multilineTextAlignment(.leading)
                // A title that wraps must not push its neighbors around, so lines stay on
                // the same rhythm as the row-height budget.
                .lineSpacing(0)
                .fixedSize(horizontal: false, vertical: true)
                .foregroundStyle(palette.chipText(tint: tint))
                .padding(.horizontal, 3)
                .padding(.vertical, 1)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(palette.chipBackground(tint: tint).opacity(palette.chipOpacity),
                            in: RoundedRectangle(cornerRadius: 3))
        } else {
            // No start time on a day the event merely runs through: it started earlier,
            // and repeating the time reads as a second event beginning that morning.
            (Text(showsTimes && !item.continuesFromPreviousDay
                  ? "\(Self.timeText(item.start)) " : "")
                .font(.system(size: eventFontSize, weight: .semibold))
             + Text(item.title)
                .font(.system(size: eventFontSize)))
                .foregroundStyle(palette.entryText(tint: tint))
                .lineLimit(eventLineLimit)
                .multilineTextAlignment(.leading)
                .lineSpacing(0)
                // Without this the text stays on one line and truncates: a `Text` in a
                // fixed-height stack takes its ideal single-line height unless told that
                // its vertical size is allowed to grow.
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func dots(_ items: [AgendaItem]) -> some View {
        let palette = self.palette
        return HStack(spacing: 2) {
            ForEach(Array(items.prefix(4).enumerated()), id: \.offset) { _, item in
                Circle()
                    // A dot is the only thing carrying the event, so a calendar color too
                    // dark to see against the tile loses the event entirely.
                    .fill(palette.entryText(tint: color(for: item)))
                    .frame(width: 4, height: 4)
            }
        }
        .frame(height: 6, alignment: .leading)
    }

    /// "9:00am" — lowercase and unpadded, matching how the times read on the board this
    /// replaces, and shorter than the locale's default in a narrow cell.
    private static func timeText(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "h:mma"
        formatter.amSymbol = "am"
        formatter.pmSymbol = "pm"
        return formatter.string(from: date)
    }

    /// Events are only loaded from today forward (`horizonDays`), so earlier days in the
    /// current week legitimately show none.
    private func events(on day: Date) -> [AgendaItem] {
        let target = calendar.startOfDay(for: day)
        return integration.days.first { calendar.startOfDay(for: $0.date) == target }?.items ?? []
    }

    private func color(for item: AgendaItem) -> Color {
        integration.color(for: item.cgColor)
    }
}

/// How a day cell shows what is on that day.
enum CalendarEventStyle: String, CaseIterable, Identifiable {
    /// Event titles written into the cell, like a paper wall calendar. The default.
    case text
    /// A colored dot per event — for tiles too small to read titles in.
    case dots
    /// Day numbers only.
    case none

    var id: String { rawValue }

    var label: String {
        switch self {
        case .text: return "Event titles"
        case .dots: return "Dots"
        case .none: return "Nothing"
        }
    }

    init(config: WidgetConfig) {
        // Boards written before this existed carried `show_event_dots`; honor it so an
        // existing tile keeps the look it had rather than silently changing style.
        if let raw = config["event_style"], let style = CalendarEventStyle(rawValue: raw) {
            self = style
        } else if let legacy = config.int("show_event_dots") {
            self = legacy == 0 ? .none : .dots
        } else {
            self = .text
        }
    }
}

/// Per-tile configuration for `applecalendar.month`.
///
/// Which calendars feed it stays integration-wide in Settings, alongside the access
/// prompt — this is only about how the grid is drawn.
struct CalendarMonthConfigView: View {
    @Binding var config: WidgetConfig

    /// Mirrors `CalendarMonthView.minimumLines`, including the fallbacks to the older
    /// keys, so the stepper shows what the tile is actually using.
    private var storedMinimumLines: Int {
        let stored = config.int("min_lines_per_day")
            ?? config.int("lines_per_day")
            ?? config.int("events_per_day")
            ?? 2
        return min(max(stored, 0), 10)
    }

    var body: some View {
        Form {
            Section {
                Picker("Week starts on", selection: Binding(
                    get: { config.int("first_weekday") ?? 1 },
                    set: { config["first_weekday"] = String($0) }
                )) {
                    Text("Sunday").tag(1)
                    Text("Monday").tag(2)
                }

                Picker("Show", selection: Binding(
                    get: { CalendarEventStyle(config: config) },
                    set: { config["event_style"] = $0.rawValue }
                )) {
                    ForEach(CalendarEventStyle.allCases) { style in
                        Text(style.label).tag(style)
                    }
                }
            } header: {
                Text("Grid")
            } footer: {
                Text("The grid starts at the current week and fills the tile with as many weeks as fit, fading out at the bottom.")
            }

            if CalendarEventStyle(config: config) == .text {
                Section {
                    Stepper(value: Binding(
                        get: { storedMinimumLines },
                        set: { config["min_lines_per_day"] = String($0) }
                    ), in: 0...10) {
                        LabeledContent("Minimum lines per day", value: "\(storedMinimumLines)")
                    }

                    Toggle("Show start times", isOn: Binding(
                        get: { (config.int("show_times") ?? 1) != 0 },
                        set: { config["show_times"] = $0 ? "1" : "0" }
                    ))
                } header: {
                    Text("Events")
                } footer: {
                    Text("Every event on a day is shown in full — a week grows as tall as its busiest day, so a packed week may leave room for only one or two weeks before the fade. This setting only sets how tall a quiet week is.")
                }

                densitySection
                CalendarEventColorSection(config: $config)
            }

            TileAppearanceSection(config: $config)
        }
        .navigationTitle("Calendar Month")
    }

    /// The levers that trade detail for visible weeks. Grouped together because that is
    /// the decision being made — every control here buys or spends vertical room.
    private var densitySection: some View {
        Section {
            EventTextScaleRow(config: $config)

            Toggle("Wrap long titles", isOn: Binding(
                get: { (config.int("wrap_titles") ?? 1) != 0 },
                set: { config["wrap_titles"] = $0 ? "1" : "0" }
            ))

            Toggle("Separator between entries", isOn: Binding(
                get: { (config.int("show_separators") ?? 1) != 0 },
                set: { config["show_separators"] = $0 ? "1" : "0" }
            ))

            Toggle("Weekday header", isOn: Binding(
                get: { (config.int("show_weekday_header") ?? 1) != 0 },
                set: { config["show_weekday_header"] = $0 ? "1" : "0" }
            ))
        } header: {
            Text("Density")
        } footer: {
            Text("Each of these trades detail for visible weeks. Event text size affects only the entries, leaving day numbers readable. With wrapping on a title is shown in full, however many lines it takes; turning it off truncates each entry to one line, which saves the most room.")
        }
    }

}
