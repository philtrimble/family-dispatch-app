import SwiftUI

/// Composition root: owns the shared `SettingsStore` + `WidgetRegistry` and wires every
/// integration together. Adding a new service is a one-line `registry.register(...)` here
/// plus the integration module itself — nothing else in the app changes.
@MainActor
public final class AppComposition: ObservableObject {
    public static let shared = AppComposition()

    public let settings: SettingsStore
    public let registry: WidgetRegistry
    /// Shared so the launch path and the Settings toggle drive the same assertion.
    public let keepAwake = KeepAwakeController()

    private init() {
        let settings = SettingsStore()
        let registry = WidgetRegistry()
        self.settings = settings
        self.registry = registry

        // --- Integrations (the platform's extension points) ---
        // DateTime is the reference implementation; the rest follow the same shape.
        registry.register(DateTimeIntegration(settings: settings))
        registry.register(PhotosIntegration(settings: settings))
        registry.register(WeatherIntegration(settings: settings))
        registry.register(AppleCalendarIntegration(settings: settings))
        registry.register(HomeAssistantIntegration(settings: settings))
        registry.register(HomeKitIntegration(settings: settings))
        registry.register(CameraIntegration(settings: settings))
        registry.register(NotesIntegration(settings: settings))
        registry.register(FetchIntegration(settings: settings))
    }
}
