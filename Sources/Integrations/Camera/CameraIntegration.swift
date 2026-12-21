import Combine
import Foundation
import SwiftUI

/// One configured camera. The password is deliberately absent: it lives in the Keychain,
/// keyed by this camera's id, so `settings.json` stays free of credentials and can be copied
/// between Macs the way the rest of the layout is.
public struct CameraDefinition: Codable, Identifiable, Equatable, Sendable {
    public var id: String
    public var name: String
    public var urlString: String
    public var username: String

    public init(id: String = UUID().uuidString,
                name: String = "Camera",
                urlString: String = "",
                username: String = "") {
        self.id = id
        self.name = name
        self.urlString = urlString
        self.username = username
    }

    public var url: URL? {
        let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let url = URL(string: trimmed), url.host != nil else { return nil }
        return url
    }

    public var keychainService: String { "camera.\(id)" }

    public var credentials: RTSPStreamSession.Credentials? {
        let password = KeychainStore.get(service: keychainService) ?? ""
        guard !username.isEmpty, !password.isEmpty else { return nil }
        return RTSPStreamSession.Credentials(username: username, password: password)
    }
}

/// Live RTSP camera streams.
///
/// Separate from the HomeKit integration even though both show cameras: HomeKit cameras come
/// through HomeKit's own snapshot API and are discovered, while these are addresses typed in
/// by hand and decoded here. Sharing a tile kind between them would mean one settings sheet
/// trying to be two things.
@MainActor
final class CameraIntegration: ObservableObject, Integration {
    let id = "camera"
    let displayName = "IP Cameras"

    private static let camerasKey = "cameras"

    @Published private(set) var cameras: [CameraDefinition] = []

    private let settings: SettingsStore
    /// One controller per camera, shared by every tile showing it. Cameras commonly allow
    /// only two or three concurrent sessions, so a controller per *tile* would start failing
    /// as soon as the same camera appeared twice on the board.
    private var controllers: [String: CameraStreamController] = [:]

    init(settings: SettingsStore) {
        self.settings = settings
        cameras = Self.decode(settings.pref(id, Self.camerasKey))
        migrateEmbeddedCredentials()
    }

    /// Moves `rtsp://user:pass@host/path` credentials into the Keychain and rewrites the
    /// stored URL without them.
    ///
    /// Cameras hand out URLs with the credentials baked in, and that is what gets pasted.
    /// Left alone it would mean a password sitting in `settings.json` - a file this project
    /// deliberately keeps free of secrets precisely so it can be copied between Macs. Doing
    /// it on load rather than only on save also catches a URL edited into the file by hand.
    private func migrateEmbeddedCredentials() {
        var changed = false
        cameras = cameras.map { camera in
            guard let url = camera.url,
                  let embedded = RTSPStreamSession.embeddedCredentials(in: url) else {
                return camera
            }
            var updated = camera
            updated.username = embedded.username
            updated.urlString = RTSPStreamSession.strippingCredentials(from: url)
            KeychainStore.set(embedded.password, service: camera.keychainService)
            changed = true
            return updated
        }
        if changed { persist() }
    }

    // MARK: Integration

    var status: IntegrationStatus {
        guard !cameras.isEmpty else { return .notConfigured }
        return .connected
    }

    func start() {}

    var descriptors: [WidgetDescriptor] {
        [
            WidgetDescriptor(kind: "camera.stream",
                             displayName: "Camera (live)",
                             refreshPolicy: .push,
                             makeConfigView: { [weak self] config in
                AnyView(CameraTileConfigView(config: config, integration: self))
            }) { [weak self] config in
                AnyView(CameraTileView(integration: self, config: config))
            },
        ]
    }

    func makeSettingsView() -> AnyView {
        AnyView(CameraSettingsView(integration: self))
    }

    // MARK: Cameras

    func camera(id cameraID: String) -> CameraDefinition? {
        cameras.first { $0.id == cameraID }
    }

    func controller(for camera: CameraDefinition) -> CameraStreamController {
        if let existing = controllers[camera.id] { return existing }
        let controller = CameraStreamController(camera: camera)
        controllers[camera.id] = controller
        return controller
    }

    func add(_ camera: CameraDefinition) {
        cameras.append(camera)
        persist()
    }

    func update(_ camera: CameraDefinition, password: String?) {
        guard let index = cameras.firstIndex(where: { $0.id == camera.id }) else { return }
        cameras[index] = camera

        if let password {
            let trimmed = password.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                KeychainStore.delete(service: camera.keychainService)
            } else {
                KeychainStore.set(trimmed, service: camera.keychainService)
            }
        }

        // The connection carries the old address and credentials, so it has to be rebuilt.
        // Dropping the controller is enough: the next tile render makes a fresh one.
        controllers[camera.id]?.stop()
        controllers[camera.id] = nil
        persist()
    }

    func remove(_ camera: CameraDefinition) {
        controllers[camera.id]?.stop()
        controllers[camera.id] = nil
        KeychainStore.delete(service: camera.keychainService)
        cameras.removeAll { $0.id == camera.id }
        persist()
    }

    private func persist() {
        guard let data = try? JSONEncoder().encode(cameras),
              let text = String(data: data, encoding: .utf8) else { return }
        settings.setPref(id, Self.camerasKey, text)
    }

    private static func decode(_ raw: String?) -> [CameraDefinition] {
        guard let raw, let data = raw.data(using: .utf8) else { return [] }
        return (try? JSONDecoder().decode([CameraDefinition].self, from: data)) ?? []
    }
}
