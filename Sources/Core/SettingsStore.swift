import Foundation
import Combine

/// Non-secret app settings + the active board layout, persisted as JSON in Application
/// Support. Secrets live in `KeychainStore`, not here. Per-integration preferences are
/// stored under a namespaced key so integrations don't collide.
@MainActor
public final class SettingsStore: ObservableObject {
    @Published public var layout: BoardLayout
    @Published public var integrationPrefs: [String: [String: String]]

    private let fileURL: URL

    public init() {
        self.fileURL = AppDirectories.support.appendingPathComponent("settings.json")

        if let data = try? Data(contentsOf: fileURL),
           let decoded = try? JSONDecoder().decode(Persisted.self, from: data) {
            self.layout = decoded.layout
            self.integrationPrefs = decoded.integrationPrefs
        } else {
            self.layout = .default
            self.integrationPrefs = [:]
        }

        // Fixed tiles must never overlap. Resolving only on edit left any board that was
        // already overlapping — saved before the rule existed, or hand-edited — broken
        // until the user happened to move something. This is a no-op for a valid board,
        // so a good layout is never disturbed on launch.
        self.layout.resolveFixedOverlaps()
    }

    // MARK: Per-integration preferences

    public func pref(_ integrationID: String, _ key: String) -> String? {
        integrationPrefs[integrationID]?[key]
    }

    public func setPref(_ integrationID: String, _ key: String, _ value: String?) {
        var bag = integrationPrefs[integrationID] ?? [:]
        bag[key] = value
        integrationPrefs[integrationID] = bag
        save()
    }

    public func save() {
        let persisted = Persisted(layout: layout, integrationPrefs: integrationPrefs)
        guard let data = try? JSONEncoder().encode(persisted) else { return }
        try? data.write(to: fileURL, options: .atomic)
    }

    private struct Persisted: Codable {
        var layout: BoardLayout
        var integrationPrefs: [String: [String: String]]
    }
}
