import SwiftUI

/// Scrollable agenda grouped by day — the DAKboard center column. Each event shows its start
/// time (or "all-day"), a colored bar keyed to its calendar, and the title. Today's header is
/// highlighted. Tuned to stay dense and legible on a wall display.
struct AppleCalendarAgendaView: View {
    @Environment(\.tileAppearance) private var appearance
    @ObservedObject var integration: AppleCalendarIntegration
    let config: WidgetConfig

    init(integration: AppleCalendarIntegration?, config: WidgetConfig) {
        self.integration = integration ?? AppleCalendarIntegration(settings: SettingsStore())
        self.config = config
    }

    private var titleScale: Double { CalendarEventTextScale.clamped(config.double("event_text_scale")) }

    private var palette: CalendarEventPalette {
        let tile = appearance.showsBackground
            ? (appearance.background ?? Color(white: 0.06))
            : .black
        return CalendarEventPalette(config: config, backdrop: tile)
    }

    var body: some View {
        content.boardTile("Calendar")
    }

    @ViewBuilder
    private var content: some View {
        switch integration.status {
        case .connected:
            if integration.upcomingDays.isEmpty {
                message("No upcoming events", system: "calendar")
            } else {
                agenda
            }
        case .notConfigured:
            message("Grant calendar access in Settings", system: "calendar.badge.exclamationmark")
        case .connecting:
            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
        case .error(let text):
            message(text, system: "calendar.badge.exclamationmark")
        }
    }

    private var agenda: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 14, pinnedViews: [.sectionHeaders]) {
                ForEach(integration.upcomingDays) { day in
                    Section {
                        ForEach(day.items) { item in
                            // The bar is the only thing carrying the calendar here, so a
                            // tint too dark to see against the tile loses that cue.
                            AgendaRow(item: item,
                                      color: palette.entryText(
                                          tint: integration.color(for: item.cgColor)),
                                      titleScale: titleScale)
                        }
                    } header: {
                        DayHeader(date: day.date)
                    }
                }
            }
            .padding(.trailing, 2)
        }
    }

    private func message(_ text: String, system: String) -> some View {
        VStack(spacing: 8) {
            Image(systemName: system).font(appearance.font(22))
            Text(text).font(appearance.font(16)).multilineTextAlignment(.center)
        }
        .foregroundStyle(.secondary)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// A highlighted day divider; "Today" gets the accent treatment.
private struct DayHeader: View {
    @Environment(\.tileAppearance) private var appearance
    let date: Date

    private var isToday: Bool { Calendar.current.isDateInToday(date) }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(weekday)
                .font(appearance.font(17, weight: .bold))
            Text(date, format: .dateTime.month(.abbreviated).day())
                .font(appearance.font(15, weight: .medium))
                .foregroundStyle(isToday ? Color.accentColor : .secondary)
            Spacer(minLength: 0)
        }
        .foregroundStyle(isToday ? Color.accentColor : .primary)
        .padding(.vertical, 4)
        .background(Color.black.opacity(0.35)) // keep readable while pinned over scrolling rows
    }

    private var weekday: String {
        if isToday { return "Today" }
        if Calendar.current.isDateInTomorrow(date) { return "Tomorrow" }
        return date.formatted(.dateTime.weekday(.wide))
    }
}

/// One event line: time column, calendar-colored bar, title.
private struct AgendaRow: View {
    @Environment(\.tileAppearance) private var appearance
    let item: AgendaItem
    let color: Color
    /// Multiplies the title only, leaving times and day headers at their own size — the
    /// shared text-size control scales all three together, which runs out of room long
    /// before the names are as big as a wall display wants them.
    let titleScale: Double

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Text(timeText)
                .font(appearance.font(15, weight: .medium))
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .lineLimit(1)
                // "ends 10:30 PM" is wider than a bare time; shrink rather than widen the
                // column, so every row's title still starts on the same vertical line.
                .minimumScaleFactor(0.6)
                .frame(width: 70, alignment: .leading)

            RoundedRectangle(cornerRadius: 2, style: .continuous)
                .fill(color)
                .frame(width: 4)
                .frame(maxHeight: .infinity)

            Text(item.title)
                .font(appearance.font(15 * titleScale))
                .lineLimit(2)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    /// What this entry's time column says, which depends on where in a multi-day run the
    /// entry sits. Repeating the original start time on every day of a run would claim an
    /// event starts again each morning; a day in the middle of a run is simply occupied.
    private var timeText: String {
        if item.isAllDay { return "all-day" }
        if item.continuesFromPreviousDay {
            return item.continuesIntoNextDay
                ? "all-day"
                : "ends \(item.end.formatted(.dateTime.hour().minute()))"
        }
        return item.start.formatted(.dateTime.hour().minute())
    }
}

/// The agenda tile's settings: which text grows, plus the shared appearance controls.
struct AppleCalendarAgendaConfigView: View {
    @Binding var config: WidgetConfig

    var body: some View {
        Form {
            Section {
                EventTextScaleRow(config: $config)
            } header: {
                Text("Events")
            } footer: {
                Text("Scales the event names only. Times and day headers keep their size, so names can be made large without the list losing its shape. Multi-day events appear under every day they cover.")
            }

            CalendarEventColorSection(config: $config)

            TileAppearanceSection(config: $config)
        }
        .navigationTitle("Calendar Agenda")
    }
}
