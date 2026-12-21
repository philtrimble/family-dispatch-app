import Foundation

/// A single Home Assistant entity state as returned by both the REST `/api/states` endpoint
/// and the websocket `state_changed` events (`new_state`). Only `entity_id`, `state` and
/// `attributes` are decoded from the wire; the commonly-used attributes are surfaced as
/// computed properties so callers don't reach into the loosely-typed bag directly.
public struct HAState: Decodable, Equatable, Identifiable, Sendable {
    public let entityId: String
    public let state: String
    public let attributes: [String: JSONValue]

    public var id: String { entityId }

    enum CodingKeys: String, CodingKey {
        case entityId = "entity_id"
        case state
        case attributes
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        entityId = try c.decode(String.self, forKey: .entityId)
        state = try c.decode(String.self, forKey: .state)
        attributes = (try? c.decode([String: JSONValue].self, forKey: .attributes)) ?? [:]
    }

    public init(entityId: String, state: String, attributes: [String: JSONValue] = [:]) {
        self.entityId = entityId
        self.state = state
        self.attributes = attributes
    }

    // MARK: Well-known attributes

    public var friendlyName: String? { attributes["friendly_name"]?.stringValue }
    public var unitOfMeasurement: String? { attributes["unit_of_measurement"]?.stringValue }
    /// The HA-configured icon, e.g. "mdi:dog" or "mdi:thermometer".
    public var icon: String? { attributes["icon"]?.stringValue }
    /// The HA `device_class`, e.g. "temperature", "humidity", "motion".
    public var deviceClass: String? { attributes["device_class"]?.stringValue }

    /// True for HA's sentinel unavailable/unknown states.
    public var isUnavailable: Bool {
        state == "unavailable" || state == "unknown" || state.isEmpty
    }

    /// Best-effort display name: an explicit friendly name, otherwise a prettified entity id.
    public var displayName: String {
        friendlyName ?? HAState.prettify(entityId)
    }

    /// "sensor.dog_1_steps" -> "Dog 1 Steps".
    public static func prettify(_ entityId: String) -> String {
        let object = entityId.split(separator: ".").last.map(String.init) ?? entityId
        return object
            .split(separator: "_")
            .map { $0.prefix(1).uppercased() + $0.dropFirst() }
            .joined(separator: " ")
    }
}

/// Connection state of the websocket, mapped by the integration into `IntegrationStatus`.
public enum HAConnectionState: Equatable, Sendable {
    case idle
    case connecting
    case authenticated
    case failed(String)
}

/// Errors surfaced by `HAClient`.
public enum HAError: LocalizedError, Equatable {
    case notConfigured
    case badURL
    case unauthorized
    case authFailed
    case http(Int)

    public var errorDescription: String? {
        switch self {
        case .notConfigured: return "Home Assistant is not configured."
        case .badURL: return "The Home Assistant URL is invalid."
        case .unauthorized: return "Access token was rejected."
        case .authFailed: return "Websocket authentication failed."
        case .http(let code): return "Server returned HTTP \(code)."
        }
    }
}

// MARK: - Websocket wire messages

/// Envelope decoded from every inbound websocket frame. Fields are optional because the
/// HA protocol multiplexes several message types over the same socket.
struct HAIncoming: Decodable {
    let type: String
    let id: Int?
    let success: Bool?
    let event: HAEvent?
    let message: String?
}

struct HAEvent: Decodable {
    let eventType: String?
    let data: HAEventData?

    enum CodingKeys: String, CodingKey {
        case eventType = "event_type"
        case data
    }
}

struct HAEventData: Decodable {
    let entityId: String?
    let newState: HAState?

    enum CodingKeys: String, CodingKey {
        case entityId = "entity_id"
        case newState = "new_state"
    }
}

/// Shape of the `GET /api/` health-check response: `{"message":"API running."}`.
struct HAAPIStatus: Decodable {
    let message: String
}
