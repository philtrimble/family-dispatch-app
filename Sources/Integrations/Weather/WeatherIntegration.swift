import SwiftUI
import Combine
import CoreLocation
import WeatherKit

/// Weather integration backed by Apple WeatherKit + CoreLocation.
///
/// Mirrors the reference `DateTimeIntegration` shape:
///   1. an `ObservableObject` that owns state + a `start()` lifecycle,
///   2. a `descriptors` array mapping `WidgetKind`s to SwiftUI views,
///   3. a `makeSettingsView()` for its configuration.
///
/// Provides two widgets seen on the current DAKboard weather column:
///   • `weather.current`  — big current temperature, SF Symbol, condition, feels-like,
///                          and a compact multi-day hi/lo forecast row.
///   • `weather.forecast` — the multi-day hi/lo row on its own (reuses the same data).
///
/// Location works in two modes stored in prefs under `location_mode`:
///   • `"current"` (default) — CoreLocation `whenInUse`,
///   • `"manual"`            — fixed `lat`/`lon` prefs.
///
/// Apple's WeatherKit terms REQUIRE showing the Apple Weather attribution (logo + a link to
/// the legal page). That is rendered as a small footer in every weather tile.
@MainActor
final class WeatherIntegration: ObservableObject, Integration {
    let id = "weather"
    let displayName = "Weather"

    // MARK: Published state (drives the widget views)
    @Published private(set) var status: IntegrationStatus = .notConfigured
    @Published private(set) var current: CurrentWeather?
    @Published private(set) var daily: [DayWeather] = []
    @Published private(set) var attribution: WeatherAttribution?
    @Published private(set) var lastUpdated: Date?
    /// Severe-weather alerts for the current location. Apple only vends these where it has
    /// a government feed, so an empty list means "nothing to report" rather than "failed".
    @Published private(set) var alerts: [WeatherAlert] = []
    /// Today's sun events, for the sunrise/sunset tile.
    @Published private(set) var sun: SunEvents?

    // MARK: Settings-facing state (persisted to prefs)
    @Published var locationMode: LocationMode
    @Published var manualLatitude: String
    @Published var manualLongitude: String
    @Published private(set) var authorizationStatus: CLAuthorizationStatus

    private let settings: SettingsStore
    private let locationProvider = WeatherLocationProvider()
    private var timer: AnyCancellable?
    private var fetchTask: Task<Void, Never>?
    /// When location access was first asked for, so a prompt that is never answered can
    /// stop pretending the tile is still loading.
    private var permissionAskedAt: Date?
    /// Bounds the whole fetch, not just the parts we wrote.
    private var stallWatchdog: Task<Void, Never>?

    /// How many days of forecast to keep for the compact row.
    private let forecastDayCount = 6

    // MARK: Pref keys
    private enum PrefKey {
        static let locationMode = "location_mode"
        static let latitude = "lat"
        static let longitude = "lon"
    }

    enum LocationMode: String, CaseIterable, Identifiable {
        case current
        case manual
        var id: String { rawValue }
        var label: String {
            switch self {
            case .current: return "Current location"
            case .manual: return "Manual coordinates"
            }
        }
    }

    init(settings: SettingsStore) {
        self.settings = settings
        // Default: try current location, allow manual override.
        let modeRaw = settings.pref("weather", PrefKey.locationMode) ?? LocationMode.current.rawValue
        self.locationMode = LocationMode(rawValue: modeRaw) ?? .current
        self.manualLatitude = settings.pref("weather", PrefKey.latitude) ?? ""
        self.manualLongitude = settings.pref("weather", PrefKey.longitude) ?? ""
        self.authorizationStatus = locationProvider.authorizationStatus

        // Refetch whenever the user grants/revokes location access.
        locationProvider.onAuthorizationChange = { [weak self] status in
            guard let self else { return }
            self.authorizationStatus = status
            if status == .authorizedWhenInUse || status == .authorizedAlways {
                self.permissionAskedAt = nil
                self.refresh()
            }
        }
    }

    // MARK: Lifecycle

    func start() {
        // Deliberately NOT stubbed. WeatherKit authenticates as the app, not as a person,
        // so a public city centre reveals nothing -- and real weather keeps a screenshot
        // from showing a temperature that is obviously frozen. Pinned to manual so
        // CoreLocation is never asked where this Mac is.
        if DemoMode.isActive {
            locationMode = .manual
            manualLatitude = DemoFixtures.weatherLatitude
            manualLongitude = DemoFixtures.weatherLongitude
        }
        refresh() // refetch on start
        // 30-minute periodic refresh. WeatherKit data updates infrequently, so this is plenty.
        timer = Timer.publish(every: 1800, on: .main, in: .common)
            .autoconnect()
            .sink { [weak self] _ in self?.refresh() }
    }

    // MARK: Descriptors

    var descriptors: [WidgetDescriptor] {
        [
            WidgetDescriptor(kind: "weather.current", displayName: "Weather",
                             refreshPolicy: .interval(1800),
                             makeConfigView: { config in
                AnyView(AppearanceOnlyConfigView(title: "Weather", config: config))
            }) { [weak self] _ in
                AnyView(WeatherCurrentView(integration: self))
            },
            WidgetDescriptor(kind: "weather.forecast", displayName: "Weather Forecast",
                             refreshPolicy: .interval(1800),
                             makeConfigView: { config in
                AnyView(AppearanceOnlyConfigView(title: "Weather Forecast", config: config))
            }) { [weak self] _ in
                AnyView(WeatherForecastView(integration: self))
            },
            WidgetDescriptor(kind: "weather.alerts", displayName: "Weather Alerts",
                             refreshPolicy: .interval(1800),
                             makeConfigView: { config in
                AnyView(WeatherAlertsConfigView(config: config))
            }) { [weak self] config in
                AnyView(WeatherAlertsView(integration: self, config: config))
            },
            WidgetDescriptor(kind: "weather.sun", displayName: "Sunrise & Sunset",
                             refreshPolicy: .interval(1800),
                             makeConfigView: { config in
                AnyView(AppearanceOnlyConfigView(title: "Sunrise & Sunset", config: config))
            }) { [weak self] _ in
                AnyView(WeatherSunView(integration: self))
            },
        ]
    }

    // MARK: Settings

    func makeSettingsView() -> AnyView {
        AnyView(WeatherSettingsView(integration: self))
    }

    // MARK: Actions (called from settings)

    func setLocationMode(_ mode: LocationMode) {
        locationMode = mode
        settings.setPref(id, PrefKey.locationMode, mode.rawValue)
        refresh()
    }

    func applyManualCoordinates(latitude: String, longitude: String) {
        manualLatitude = latitude
        manualLongitude = longitude
        settings.setPref(id, PrefKey.latitude, latitude)
        settings.setPref(id, PrefKey.longitude, longitude)
        refresh()
    }

    /// Point the board at a city found by search.
    ///
    /// Switches to manual coordinates as a side effect: having picked a place by name, the
    /// person has said where the board is, and leaving it on current-location would quietly
    /// ignore that.
    func applyCity(_ match: CityMatch) {
        locationMode = .manual
        settings.setPref(id, PrefKey.locationMode, LocationMode.manual.rawValue)
        applyManualCoordinates(latitude: match.latitudeText, longitude: match.longitudeText)
    }

    /// Prompt for whenInUse location access. The result arrives via `onAuthorizationChange`,
    /// which triggers a refresh once granted.
    func requestLocationPermission() {
        locationProvider.requestWhenInUseAuthorization()
    }

    // MARK: Fetching

    func refresh() {
        fetchTask?.cancel()
        fetchTask = Task { [weak self] in await self?.performFetch() }
    }

    /// An outer limit on one fetch attempt.
    ///
    /// The location request is bounded now, but `WeatherService` is Apple's and carries no
    /// timeout of its own, so the attempt as a whole still needs a floor under it. A tile
    /// that says what went wrong is worth more than one that spins forever.
    private static let fetchStallLimit: TimeInterval = 60

    private func performFetch() async {
        status = .connecting
        startStallWatchdog()
        // Runs when the attempt finally returns, however it returns, so the watchdog only
        // ever outlives an await that is genuinely stuck.
        defer {
            stallWatchdog?.cancel()
            stallWatchdog = nil
        }
        do {
            let location = try await resolveLocation()
            let weather = try await WeatherService.shared.weather(for: location)
            guard !Task.isCancelled else { return }

            current = weather.currentWeather
            daily = Array(weather.dailyForecast.prefix(forecastDayCount))
            alerts = weather.weatherAlerts ?? []
            sun = weather.dailyForecast.first?.sun

            // Attribution is required by Apple's terms; fetch once and cache.
            if attribution == nil {
                attribution = try? await WeatherService.shared.attribution
            }

            lastUpdated = Date()
            status = .connected
        } catch is CancellationError {
            // A newer fetch superseded this one; leave state as-is.
        } catch WeatherLocationError.pendingAuthorization {
            // A prompt that is never answered used to leave the tile saying "Loading
            // weather..." forever, which is indistinguishable from a slow network and gives
            // nobody anything to act on. After a grace period, say what to do instead.
            let askedAt = permissionAskedAt ?? Date()
            permissionAskedAt = askedAt

            if Date().timeIntervalSince(askedAt) > Self.permissionGrace {
                status = .error("""
                                Waiting for location permission. Allow it in System Settings \u{203A} \
                                Privacy & Security \u{203A} Location Services, or set coordinates by hand \
                                in Settings \u{203A} Weather.
                                """)
            } else {
                status = .connecting
                // Retry sooner than the half-hour refresh, so granting permission takes
                // effect while the person is still standing at the Mac.
                scheduleRetry(after: 5)
            }
        } catch {
            status = .error(Self.message(for: error))
        }
    }

    /// How long to wait for a permission prompt to be answered before saying so.
    private static let permissionGrace: TimeInterval = 45

    /// Fails the tile out of `.connecting` if an attempt simply never comes back.
    private func startStallWatchdog() {
        stallWatchdog?.cancel()
        stallWatchdog = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(Self.fetchStallLimit * 1_000_000_000))
            guard let self, !Task.isCancelled else { return }
            // Anything other than `.connecting` means the attempt resolved after all.
            guard case .connecting = self.status else { return }
            self.status = .error(
                "Weather timed out. Set coordinates by hand in Settings \u{203A} Weather.")
        }
    }

    /// A one-shot retry that does not disturb the periodic timer.
    private func scheduleRetry(after seconds: TimeInterval) {
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            guard let self, !Task.isCancelled else { return }
            if case .connected = self.status { return }
            self.refresh()
        }
    }

    private func resolveLocation() async throws -> CLLocation {
        switch locationMode {
        case .manual:
            guard let point = WeatherCoordinates.parse(latitude: manualLatitude,
                                                       longitude: manualLongitude) else {
                throw WeatherLocationError.invalidCoordinates
            }
            return CLLocation(latitude: point.latitude, longitude: point.longitude)

        case .current:
            switch locationProvider.authorizationStatus {
            case .notDetermined:
                locationProvider.requestWhenInUseAuthorization()
                throw WeatherLocationError.pendingAuthorization
            case .denied, .restricted:
                throw WeatherLocationError.locationDenied
            default:
                do {
                    return try await locationProvider.requestLocation()
                } catch {
                    // A board bolted to a wall does not need a fresh fix. If the system
                    // still remembers where this Mac is, that answer is as good as a new
                    // one and far better than an empty tile. Deliberately swallows the
                    // error in that case: a position is what the caller asked for.
                    if let remembered = locationProvider.lastKnownLocation {
                        return remembered
                    }
                    throw error
                }
            }
        }
    }

    private static func message(for error: Error) -> String {
        if let weatherError = error as? WeatherLocationError {
            return weatherError.message
        }
        // WeatherKit surfaces entitlement/auth problems as CLError/NSError; keep it short.
        let ns = error as NSError
        if ns.domain == kCLErrorDomain {
            return "Location unavailable"
        }
        return ns.localizedDescription
    }
}

/// Location-resolution failures that happen *before* WeatherKit is ever called, mapped to
/// a short, human-readable `IntegrationStatus.error` message.
///
/// Deliberately not named `WeatherError` — WeatherKit ships a public type by that name, and
/// declaring our own would shadow it module-wide, so `catch WeatherError` in this target
/// would silently never match a real WeatherKit failure. Errors thrown by WeatherKit itself
/// fall through to the `NSError` branch of `message(for:)`.
enum WeatherLocationError: Error {
    case invalidCoordinates
    case locationDenied
    case pendingAuthorization
    /// CoreLocation accepted the request and never answered it.
    case locationTimedOut
    /// CoreLocation answered, with nothing in it.
    case locationUnavailable

    var message: String {
        switch self {
        case .invalidCoordinates: return "Enter a valid latitude and longitude"
        case .locationDenied:     return "Location access denied — enable it in Settings or use manual coordinates"
        case .pendingAuthorization: return "Waiting for location permission…"
        case .locationTimedOut, .locationUnavailable:
            // Both end the same way for someone reading the board: this Mac cannot work out
            // where it is. Say the way around it rather than the mechanism. A Mac has no
            // GPS and positions itself from the Wi-Fi networks around it, which a
            // wall-mounted machine on Ethernet may never see.
            return "Couldn't determine this Mac's location. "
                 + "Set coordinates by hand in Settings \u{203A} Weather."
        }
    }
}

/// Manual latitude/longitude parsing, kept out of the integration so the rules are stated
/// once and can be tested without CoreLocation, a network, or a Mac that knows where it is.
enum WeatherCoordinates {
    /// Parses a typed-in coordinate pair, rejecting anything outside the valid ranges.
    ///
    /// Returns `nil` rather than clamping: a mistyped coordinate quietly moved to the
    /// nearest pole would show confidently wrong weather, which is worse than showing none.
    static func parse(latitude: String, longitude: String) -> (latitude: Double, longitude: Double)? {
        guard let lat = Double(latitude.trimmingCharacters(in: .whitespaces)),
              let lon = Double(longitude.trimmingCharacters(in: .whitespaces)),
              lat.isFinite, lon.isFinite,
              (-90...90).contains(lat),
              (-180...180).contains(lon) else { return nil }
        return (lat, lon)
    }
}
