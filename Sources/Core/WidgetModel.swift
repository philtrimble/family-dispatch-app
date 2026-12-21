import SwiftUI

/// How often a widget wants its data refreshed. Integrations that push their own
/// updates (e.g. a Home Assistant websocket) use `.push` and drive their views via
/// `ObservableObject` instead of a timer.
public enum RefreshPolicy: Equatable, Sendable {
    case never
    case onAppear
    case interval(TimeInterval)
    case push
}

/// Stable identity for a *kind* of widget (e.g. "datetime.clock", "homekit.cameraGrid").
/// Encoded as a plain string so layouts stay human-readable JSON.
public struct WidgetKind: Hashable, Codable, Sendable, RawRepresentable, ExpressibleByStringLiteral {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public init(_ value: String) { self.rawValue = value }
    public init(stringLiteral value: String) { self.rawValue = value }

    public init(from decoder: Decoder) throws {
        rawValue = try decoder.singleValueContainer().decode(String.self)
    }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(rawValue)
    }
}

/// Arbitrary per-tile configuration. Kept as a flat string map so the whole layout is
/// Codable and generic — an integration reads the keys it cares about (e.g. an album id,
/// an HA entity id). This is deliberately simple for the MVP.
public struct WidgetConfig: Codable, Equatable, Sendable {
    public var values: [String: String]
    public init(_ values: [String: String] = [:]) { self.values = values }
    public subscript(_ key: String) -> String? {
        get { values[key] }
        set { values[key] = newValue }
    }
    public func string(_ key: String, default def: String = "") -> String { values[key] ?? def }
    public func int(_ key: String) -> Int? { values[key].flatMap(Int.init) }
    public func double(_ key: String) -> Double? { values[key].flatMap(Double.init) }
}

/// A widget a provider can render. `makeView` captures whatever state it needs (usually
/// the owning integration, which is an `ObservableObject`) so the returned SwiftUI view
/// stays live.
public struct WidgetDescriptor: Identifiable {
    public let kind: WidgetKind
    public let displayName: String
    public let refreshPolicy: RefreshPolicy
    public let makeView: (WidgetConfig) -> AnyView
    /// Per-tile configuration UI, shown in the layout editor when a tile of this kind is
    /// selected. The same extension-point idea as `Integration.makeSettingsView()`, one
    /// level down: integration-wide credentials belong in settings, while *this* is the
    /// per-tile config (which entity, which album, how often to refresh). `nil` for kinds
    /// that have nothing to configure, which is how the editor knows to disable the button.
    ///
    /// Declared before `makeView` so `makeView` stays the trailing closure at every
    /// existing call site.
    public let makeConfigView: ((Binding<WidgetConfig>) -> AnyView)?

    public init(kind: WidgetKind,
                displayName: String,
                refreshPolicy: RefreshPolicy,
                makeConfigView: ((Binding<WidgetConfig>) -> AnyView)? = nil,
                makeView: @escaping (WidgetConfig) -> AnyView) {
        self.kind = kind
        self.displayName = displayName
        self.refreshPolicy = refreshPolicy
        self.makeConfigView = makeConfigView
        self.makeView = makeView
    }
    public var id: String { kind.rawValue }
}

/// Anything that vends widgets. Every `Integration` is a provider.
///
/// Main-actor isolated to match `Integration`: `descriptors` hands back closures that
/// build SwiftUI views over integration state, so it is only ever reached from the main
/// actor. Without this the isolation is inherited inconsistently and every conformance
/// warns about crossing into main-actor code (an error under the Swift 6 language mode).
@MainActor
public protocol WidgetProvider {
    var descriptors: [WidgetDescriptor] { get }
}

/// Connection / auth state for an integration, surfaced in Settings and as a small badge
/// on the board when something is wrong.
public enum IntegrationStatus: Equatable, Sendable {
    case notConfigured
    case connecting
    case connected
    case error(String)
}

/// The extension point of the whole app. A new service = a new type conforming to
/// `Integration`, registered in `AppComposition`. Nothing in Core needs to change.
///
/// Integrations are reference types and typically `ObservableObject` so their widget
/// views update as data arrives.
@MainActor
public protocol Integration: AnyObject, WidgetProvider {
    /// Stable identifier, e.g. "homeassistant".
    var id: String { get }
    var displayName: String { get }
    var status: IntegrationStatus { get }
    /// Begin any long-lived work (auth restore, websocket connect, timers).
    func start()
    /// Settings UI for this integration (auth fields, entity pickers, etc.).
    func makeSettingsView() -> AnyView
}

public extension Integration {
    func makeSettingsView() -> AnyView {
        AnyView(Text("No settings for \(displayName) yet.").foregroundStyle(.secondary))
    }
}
