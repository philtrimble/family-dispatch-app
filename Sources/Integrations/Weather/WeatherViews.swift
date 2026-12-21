import SwiftUI
import WeatherKit
import CoreLocation

// MARK: - Formatting helpers

/// Formats a temperature in the viewer's locale unit (°F/°C), rounded to a whole degree,
/// compact form e.g. "72°F".
private func tempText(_ measurement: Measurement<UnitTemperature>) -> String {
    measurement.formatted(
        .measurement(width: .narrow,
                     usage: .weather,
                     numberFormatStyle: .number.precision(.fractionLength(0)))
    )
}

// MARK: - Current conditions tile

/// Big current temperature + symbol + condition + feels-like, with a compact multi-day
/// forecast row underneath — the DAKboard weather column.
struct WeatherCurrentView: View {
    @ObservedObject var integration: WeatherIntegration
    @Environment(\.tileAppearance) private var appearance

    init(integration: WeatherIntegration?) {
        self.integration = integration ?? WeatherIntegration(settings: SettingsStore())
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let current = integration.current {
                HStack(alignment: .top, spacing: 12) {
                    Image(systemName: current.symbolName)
                        .symbolRenderingMode(.multicolor)
                        .font(.system(size: appearance.scaled(44)))
                    VStack(alignment: .leading, spacing: 0) {
                        Text(tempText(current.temperature))
                            .font(.system(size: appearance.scaled(52), weight: .semibold,
                                          design: appearance.fontDesign))
                            .monospacedDigit()
                            .minimumScaleFactor(0.4)
                            .lineLimit(1)
                        Text(current.condition.description)
                            .font(appearance.font(17, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.6)
                    }
                }
                Text("Feels like \(tempText(current.apparentTemperature))")
                    .font(appearance.font(15))
                    .foregroundStyle(.secondary)

                if !integration.daily.isEmpty {
                    Divider().overlay(Color.white.opacity(0.15))
                    ForecastRow(days: integration.daily)
                }
            } else {
                WeatherPlaceholder(status: integration.status)
            }

            // Sits directly under the content rather than being pushed down by a Spacer,
            // which opened a gap that grew with the tile's height.
            AppleWeatherAttribution(attribution: integration.attribution)
        }
        // Bottom-aligned, matching the clock. A weather tile is almost always shorter than
        // the space it is given, and left at the top that slack became an obvious band of
        // dead space under the attribution.
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
        .boardTile("Weather")
    }
}

// MARK: - Forecast-only tile

/// Multi-day hi/lo forecast, reusing the integration's already-fetched data.
struct WeatherForecastView: View {
    @Environment(\.tileAppearance) private var appearance
    @ObservedObject var integration: WeatherIntegration

    init(integration: WeatherIntegration?) {
        self.integration = integration ?? WeatherIntegration(settings: SettingsStore())
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if integration.daily.isEmpty {
                WeatherPlaceholder(status: integration.status)
            } else {
                ForecastRow(days: integration.daily)
            }
            AppleWeatherAttribution(attribution: integration.attribution)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
        .boardTile("Forecast")
    }
}

// MARK: - Shared pieces

/// A horizontal strip of upcoming days: weekday, symbol, hi/lo.
private struct ForecastRow: View {
    @Environment(\.tileAppearance) private var appearance
    let days: [DayWeather]

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            ForEach(Array(days.enumerated()), id: \.offset) { index, day in
                VStack(spacing: 4) {
                    Text(index == 0 ? "Today" : day.date.formatted(.dateTime.weekday(.abbreviated)))
                        .font(appearance.font(11, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Image(systemName: day.symbolName)
                        .symbolRenderingMode(.multicolor)
                        .font(.system(size: 18))
                        .frame(height: 22)
                    Text(tempText(day.highTemperature))
                        .font(appearance.font(12, weight: .semibold))
                        .monospacedDigit()
                        .lineLimit(1)
                    Text(tempText(day.lowTemperature))
                        .font(appearance.font(12))
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity)
                .minimumScaleFactor(0.6)
            }
        }
    }
}

/// Shown before the first successful fetch (or on error).
struct WeatherPlaceholder: View {
    @Environment(\.tileAppearance) private var appearance
    let status: IntegrationStatus

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            switch status {
            case .connecting, .notConfigured:
                HStack(spacing: 8) {
                    ProgressView()
                    Text("Loading weather…").foregroundStyle(.secondary)
                }
            case .error(let message):
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                    Text(message)
                        .font(appearance.font(16))
                        .foregroundStyle(.secondary)
                }
            case .connected:
                Text("No weather data").foregroundStyle(.secondary)
            }
        }
        .font(appearance.font(16))
    }
}

/// REQUIRED by Apple's WeatherKit terms: the Apple Weather mark plus a link to the legal
/// attribution page. Falls back to a plain text link if the logo hasn't loaded yet.
private struct AppleWeatherAttribution: View {
    @Environment(\.tileAppearance) private var appearance
    let attribution: WeatherAttribution?
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        if let attribution {
            Link(destination: attribution.legalPageURL) {
                HStack(spacing: 4) {
                    AsyncImage(url: logoURL(for: attribution)) { image in
                        image.resizable().scaledToFit()
                    } placeholder: {
                        Text(attribution.serviceName)
                            .font(appearance.font(11))
                    }
                    .frame(height: 12)
                }
                .foregroundStyle(.secondary)
            }
        } else {
            // Attribution not yet loaded; still surface the required " Weather" wordmark.
            Text("\(Image(systemName: "apple.logo")) Weather")
                .font(appearance.font(11))
                .foregroundStyle(.secondary)
        }
    }

    private func logoURL(for attribution: WeatherAttribution) -> URL {
        colorScheme == .dark ? attribution.combinedMarkDarkURL : attribution.combinedMarkLightURL
    }
}

// MARK: - Severe weather alerts

/// `weather.alerts` — government severe-weather warnings for the board's location.
///
/// The tile reports "no alerts" rather than rendering nothing, because an empty tile on a
/// wall is ambiguous: it reads the same whether there is no warning or the feed is broken.
struct WeatherAlertsView: View {
    @Environment(\.tileAppearance) private var appearance
    @ObservedObject var integration: WeatherIntegration
    private let hidesWhenQuiet: Bool

    init(integration: WeatherIntegration?, config: WidgetConfig) {
        self.integration = integration ?? WeatherIntegration(settings: SettingsStore())
        self.hidesWhenQuiet = (config.int("hide_when_quiet") ?? 0) != 0
    }

    var body: some View {
        content
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .boardTile("Alerts")
            // Collapsing to nothing is opt-in: a tile that vanishes leaves a hole in the
            // layout, which is only what you want if it was deliberately placed to be
            // invisible most of the time.
            .opacity(hidesWhenQuiet && integration.alerts.isEmpty ? 0 : 1)
    }

    @ViewBuilder
    private var content: some View {
        if integration.alerts.isEmpty {
            HStack(spacing: 8) {
                Image(systemName: "checkmark.circle")
                    .foregroundStyle(.green)
                Text("No weather alerts")
                    .foregroundStyle(.secondary)
            }
            .font(appearance.font(14))
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(Array(integration.alerts.enumerated()), id: \.offset) { _, alert in
                        row(alert)
                    }
                }
            }
        }
    }

    private func row(_ alert: WeatherAlert) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(color(for: alert.severity))
                .font(appearance.font(16))
            VStack(alignment: .leading, spacing: 2) {
                Text(alert.summary)
                    .font(appearance.font(15, weight: .semibold))
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
                Text(alert.region ?? alert.source)
                    .font(appearance.font(12))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
    }

    private func color(for severity: WeatherSeverity) -> Color {
        switch severity {
        case .extreme, .severe: return .red
        case .moderate: return .orange
        case .minor: return .yellow
        case .unknown: return .secondary
        @unknown default: return .secondary
        }
    }
}

struct WeatherAlertsConfigView: View {
    @Binding var config: WidgetConfig

    var body: some View {
        Form {
            Section {
                Toggle("Hide the tile when there are no alerts", isOn: Binding(
                    get: { (config.int("hide_when_quiet") ?? 0) != 0 },
                    set: { config["hide_when_quiet"] = $0 ? "1" : "0" }
                ))
            } footer: {
                Text("Off, the tile says \"No weather alerts\" so you can tell quiet from broken. On, it disappears entirely until something is issued.")
            }
            TileAppearanceSection(config: $config)
        }
        .navigationTitle("Weather Alerts")
    }
}

// MARK: - Sunrise and sunset

/// `weather.sun` — today's sunrise and sunset.
struct WeatherSunView: View {
    @Environment(\.tileAppearance) private var appearance
    @ObservedObject var integration: WeatherIntegration

    init(integration: WeatherIntegration?) {
        self.integration = integration ?? WeatherIntegration(settings: SettingsStore())
    }

    var body: some View {
        Group {
            if let sun = integration.sun {
                HStack(spacing: 18) {
                    event("sunrise.fill", .orange, sun.sunrise)
                    event("sunset.fill", .pink, sun.sunset)
                }
            } else {
                WeatherPlaceholder(status: integration.status)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
        .boardTile("Sun")
    }

    @ViewBuilder
    private func event(_ symbol: String, _ tint: Color, _ date: Date?) -> some View {
        HStack(spacing: 8) {
            Image(systemName: symbol)
                .symbolRenderingMode(.multicolor)
                .foregroundStyle(tint)
                .font(.system(size: appearance.scaled(20)))
            // "—" rather than hiding the row: above the Arctic Circle there genuinely is no
            // sunrise on some days, and a missing row would look like a bug.
            Text(date.map { $0.formatted(.dateTime.hour().minute()) } ?? "—")
                .font(appearance.font(20, weight: .semibold))
                .monospacedDigit()
                .minimumScaleFactor(0.5)
                .lineLimit(1)
        }
    }
}
