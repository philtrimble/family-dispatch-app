import SwiftUI
import Combine

/// Reference integration. Shows the canonical shape every other integration follows:
///   1. an `ObservableObject` that owns state + a `start()` lifecycle,
///   2. a `descriptors` array mapping `WidgetKind`s to SwiftUI views,
///   3. a `makeSettingsView()` for its configuration.
///
/// Provides three widgets seen on the current DAKboard:
///   • `datetime.clock`   — big time + weekday/date
///   • `datetime.counter` — "Married for N days" style day counter
@MainActor
final class DateTimeIntegration: ObservableObject, Integration {
    let id = "datetime"
    let displayName = "Date & Time"
    @Published private(set) var now = Date()
    var status: IntegrationStatus { .connected } // always available, no config needed

    private let settings: SettingsStore
    private var timer: AnyCancellable?

    init(settings: SettingsStore) { self.settings = settings }

    func start() {
        // Tick once a second; the clock view reads `now`.
        timer = Timer.publish(every: 1, on: .main, in: .common)
            .autoconnect()
            .sink { [weak self] date in self?.now = date }
    }

    var descriptors: [WidgetDescriptor] {
        [
            WidgetDescriptor(kind: "datetime.clock", displayName: "Clock & Date",
                             refreshPolicy: .push,
                             makeConfigView: { config in
                AnyView(AppearanceOnlyConfigView(title: "Clock & Date", config: config))
            }) { [weak self] _ in
                AnyView(ClockView(integration: self))
            },
            WidgetDescriptor(kind: "datetime.counter", displayName: "Day Counter",
                             refreshPolicy: .push,
                             makeConfigView: { config in
                AnyView(DayCounterConfigView(config: config))
            }) { [weak self] config in
                AnyView(DayCounterView(integration: self, config: config))
            },
        ]
    }

    func makeSettingsView() -> AnyView {
        AnyView(
            Text("The clock and day-counter widgets are configured per tile (title & start date) in the layout.")
                .foregroundStyle(.secondary)
                .padding()
        )
    }
}

private struct ClockView: View {
    @ObservedObject var integration: DateTimeIntegration
    @Environment(\.tileAppearance) private var appearance
    init(integration: DateTimeIntegration?) {
        self.integration = integration ?? DateTimeIntegration(settings: SettingsStore())
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(integration.now, format: .dateTime.hour().minute())
                .font(.system(size: appearance.scaled(96), weight: .light,
                              design: appearance.fontDesign))
                .monospacedDigit()
                .minimumScaleFactor(0.3)
                .lineLimit(1)
            Text(integration.now, format: .dateTime.weekday(.wide).month(.wide).day())
                .font(appearance.font(22, weight: .medium))
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
        .padding(16)
    }
}

private struct DayCounterView: View {
    @ObservedObject var integration: DateTimeIntegration
    let config: WidgetConfig
    init(integration: DateTimeIntegration?, config: WidgetConfig) {
        self.integration = integration ?? DateTimeIntegration(settings: SettingsStore())
        self.config = config
    }
    @Environment(\.tileAppearance) private var appearance

    var body: some View {
        let title = config.string("title", default: "Days")
        let result = CounterDirection(config: config)
            .count(from: config.string("since"), now: integration.now)
        return VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.system(size: appearance.scaled(15)))
                .foregroundStyle(.secondary)
            Text("\(result.days)")
                .font(.system(size: appearance.scaled(44), weight: .bold,
                              design: appearance.fontDesign))
                .monospacedDigit()
                .minimumScaleFactor(0.4)
                .lineLimit(1)
            Text(result.caption)
                .font(.system(size: appearance.scaled(11)))
                .tracking(2)
                .foregroundStyle(.secondary)
        }
        .boardTile()
    }
}

/// Which way a day counter runs from its anchor date.
enum CounterDirection: String, CaseIterable, Identifiable {
    /// Pick from the date itself: a past anchor counts up, a future one counts down.
    case auto
    /// Days elapsed since the anchor ("Married for").
    case up
    /// Days remaining until the anchor ("Christmas in").
    case down

    var id: String { rawValue }

    var label: String {
        switch self {
        case .auto: return "Automatic"
        case .up: return "Count up"
        case .down: return "Count down"
        }
    }

    init(config: WidgetConfig) {
        self = CounterDirection(rawValue: config.string("direction")) ?? .auto
    }

    /// Days are always reported as a non-negative magnitude with a caption saying which
    /// way they run — a bare "-42" on a wall display reads as a bug, not a countdown.
    ///
    /// Both dates are reduced to their start-of-day before comparing, so the number ticks
    /// over at midnight rather than at whatever time of day the anchor was set.
    func count(from isoDate: String, now: Date) -> (days: Int, caption: String) {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        guard let anchor = formatter.date(from: isoDate) else { return (0, "DAYS") }

        let calendar = Calendar.current
        let start = calendar.startOfDay(for: anchor)
        let today = calendar.startOfDay(for: now)
        let elapsed = calendar.dateComponents([.day], from: start, to: today).day ?? 0

        let countingDown: Bool
        switch self {
        case .up: countingDown = false
        case .down: countingDown = true
        case .auto: countingDown = elapsed < 0
        }
        return countingDown ? (abs(min(elapsed, 0)), "DAYS TO GO") : (max(elapsed, 0), "DAYS")
    }
}

/// Per-tile configuration for `datetime.counter` — the "Married for / 1,113 days" tile.
///
/// The date goes through a `DatePicker` rather than a text field because `DayCounterView`
/// parses `since` strictly as `yyyy-MM-dd` and silently renders 0 days on anything it
/// can't parse. Round-tripping through the same format removes that failure entirely.
private struct DayCounterConfigView: View {
    @Binding var config: WidgetConfig

    private static let formatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    private var direction: CounterDirection { CounterDirection(config: config) }

    var body: some View {
        Form {
            Section {
                TextField("Title", text: Binding(
                    get: { config.string("title", default: "Days") },
                    set: { config["title"] = $0 }
                ), prompt: Text("e.g. \"Married for\""))

                DatePicker("Anchor date", selection: Binding(
                    get: { Self.formatter.date(from: config.string("since")) ?? Date() },
                    set: { config["since"] = Self.formatter.string(from: $0) }
                ), displayedComponents: .date)

                Picker("Direction", selection: Binding(
                    get: { direction },
                    set: { config["direction"] = $0.rawValue }
                )) {
                    ForEach(CounterDirection.allCases) { option in
                        Text(option.label).tag(option)
                    }
                }
            } header: {
                Text("Counter")
            } footer: {
                Text("Automatic counts up from a past date and down to a future one.")
            }

            TileAppearanceSection(config: $config)
        }
        .navigationTitle("Day Counter")
    }
}
