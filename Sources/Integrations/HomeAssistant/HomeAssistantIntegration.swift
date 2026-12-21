import SwiftUI
import Combine

/// Home Assistant integration. Follows the reference shape from `DateTimeIntegration`:
///   1. an `ObservableObject` owning state + a `start()` lifecycle,
///   2. a `descriptors` array mapping `WidgetKind`s to SwiftUI views,
///   3. a `makeSettingsView()` for configuration.
///
/// Non-secret config (the base URL) lives in `SettingsStore`; the long-lived access token
/// lives in the Keychain under service "homeassistant". Live entity data is owned by the
/// `HAClient`, which widget views observe directly so multiple tiles share one socket.
@MainActor
final class HomeAssistantIntegration: ObservableObject, Integration {
    let id = "homeassistant"
    let displayName = "Home Assistant"

    /// Shared client every `homeassistant.entity` tile binds to.
    let client = HAClient()

    private let settings: SettingsStore
    private var cancellable: AnyCancellable?

    static let keychainService = "homeassistant"
    static let baseURLKey = "base_url"

    init(settings: SettingsStore) {
        self.settings = settings
        // Re-publish the client's changes so anything observing the integration (e.g. the
        // settings status line) refreshes when the connection state flips.
        cancellable = client.objectWillChange
            .sink { [weak self] _ in self?.objectWillChange.send() }
    }

    // MARK: Configuration

    var baseURLString: String {
        settings.pref(id, Self.baseURLKey) ?? ""
    }

    var baseURL: URL? {
        let trimmed = baseURLString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return URL(string: trimmed)
    }

    var token: String? {
        KeychainStore.get(service: Self.keychainService)
    }

    /// Persist credentials and reconnect. Called from the settings view on save.
    func saveConfiguration(baseURLString: String, token: String) {
        let trimmedURL = baseURLString.trimmingCharacters(in: .whitespacesAndNewlines)
        settings.setPref(id, Self.baseURLKey, trimmedURL)

        let trimmedToken = token.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedToken.isEmpty {
            KeychainStore.delete(service: Self.keychainService)
        } else {
            KeychainStore.set(trimmedToken, service: Self.keychainService)
        }
        reload()
    }

    /// Push the current config into the client and (re)connect.
    func reload() {
        client.configure(baseURL: baseURL, token: token)
        client.restart()
    }

    // MARK: Integration

    var status: IntegrationStatus {
        guard baseURL != nil, let t = token, !t.isEmpty else { return .notConfigured }
        switch client.connection {
        case .idle, .connecting: return .connecting
        case .authenticated: return .connected
        case .failed(let message): return .error(message)
        }
    }

    func start() {
        // Returns before the socket: no base URL read, no token read from the Keychain,
        // nothing sent to anyone's Home Assistant. The fixtures go through the same
        // decoder the live socket feeds, so the tiles render from decoded state.
        if DemoMode.isActive {
            client.loadDemoStates(json: DemoFixtures.homeAssistantStatesJSON)
            return
        }
        client.configure(baseURL: baseURL, token: token)
        client.start()
    }

    var descriptors: [WidgetDescriptor] {
        [
            WidgetDescriptor(kind: "homeassistant.entity",
                             displayName: "Home Assistant Entity",
                             refreshPolicy: .push,
                             makeConfigView: { [weak self] config in
                AnyView(HAEntityConfigView(client: self?.client ?? HAClient(), config: config))
            }) { [weak self] config in
                AnyView(HAEntityView(client: self?.client ?? HAClient(), config: config))
            },
        ]
    }

    func makeSettingsView() -> AnyView {
        AnyView(HomeAssistantSettingsView(integration: self))
    }
}

// MARK: - Entity tile

/// How an entity tile presents its value. Persisted in the tile config under `display`.
enum HAEntityDisplay: String, CaseIterable, Identifiable {
    case number
    case gauge

    var id: String { rawValue }

    var label: String {
        switch self {
        case .number: return "Number"
        case .gauge: return "Gauge"
        }
    }

    /// Unknown or absent values fall back to `number`, so a tile saved by a newer build
    /// still renders on an older one rather than going blank.
    init(config: WidgetConfig) {
        self = HAEntityDisplay(rawValue: config.string("display")) ?? .number
    }
}

/// Renders one HA entity: an SF Symbol, the current value + unit, and a small caption label.
/// Styled after the DAKboard step-count tiles (a big value with a quiet label underneath).
/// Each tile binds to its own `entity_id` from the shared `states` dictionary.
private struct HAEntityView: View {
    @ObservedObject var client: HAClient
    let config: WidgetConfig
    @Environment(\.tileAppearance) private var appearance

    var body: some View {
        let entityId = config.string("entity_id")
        let state = client.states[entityId]
        let label = resolvedLabel(state: state, entityId: entityId)

        if HAEntityDisplay(config: config) == .gauge {
            HAGaugeView(fraction: gaugeFraction(state),
                        valueText: valueText(state),
                        unit: state?.isUnavailable == false ? state?.unitOfMeasurement : nil,
                        label: label,
                        image: TileImageStore.shared.image(named: config.string("image")),
                        tint: Color(hexString: config.string("gauge_color")) ?? .accentColor,
                        photoScale: config.double("gauge_photo_scale") ?? HAGaugeDefault.photoScale)
        } else {
            numberBody(state: state, label: label)
        }
    }

    /// Where the needle sits, as a share of the configured range.
    private func gaugeFraction(_ state: HAState?) -> Double {
        let value: Double? = {
            guard let state, !state.isUnavailable else { return nil }
            return Double(state.state)
        }()
        return HAGaugeView.fraction(value: value,
                                    min: config.double("gauge_min") ?? HAGaugeDefault.minimum,
                                    max: config.double("gauge_max") ?? HAGaugeDefault.maximum)
    }

    private func numberBody(state: HAState?, label: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Image(systemName: state.map(HAIconMapping.symbol(for:)) ?? "circle")
                .font(appearance.font(20))
                .foregroundStyle(.secondary)

            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(valueText(state))
                    .font(.system(size: appearance.scaled(44), weight: .bold,
                              design: appearance.fontDesign))
                    .monospacedDigit()
                    .minimumScaleFactor(0.4)
                    .lineLimit(1)
                    .foregroundStyle(.white)
                if let unit = state?.unitOfMeasurement, !unit.isEmpty, !(state?.isUnavailable ?? true) {
                    Text(unit)
                        .font(appearance.font(20, weight: .medium))
                        .foregroundStyle(.secondary)
                }
            }

            Text(label.uppercased())
                .font(appearance.font(11))
                .tracking(1.5)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .boardTile()
    }

    private func resolvedLabel(state: HAState?, entityId: String) -> String {
        // Explicit tile label wins; otherwise the friendly name, otherwise a prettified id.
        if let label = config["label"], !label.isEmpty { return label }
        if let name = state?.friendlyName, !name.isEmpty { return name }
        return HAState.prettify(entityId)
    }

    /// Present the raw state readably: dash for unavailable, capitalised on/off, numbers as-is.
    private func valueText(_ state: HAState?) -> String {
        guard let state else { return "—" }
        if state.isUnavailable { return "—" }
        switch state.state {
        case "on": return "On"
        case "off": return "Off"
        case "open": return "Open"
        case "closed": return "Closed"
        case "home": return "Home"
        case "not_home": return "Away"
        default: return state.state
        }
    }
}
