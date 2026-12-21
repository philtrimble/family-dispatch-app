import Foundation
import Combine

/// Talks to a Home Assistant instance using only Foundation networking.
///
///  • REST (`URLSession`) seeds the initial entity states from `/api/states`.
///  • A `URLSessionWebSocketTask` connects to `/api/websocket`, performs the auth handshake,
///    subscribes to `state_changed` events and applies them to `states` as they arrive.
///  • The socket auto-reconnects with exponential backoff on any drop that is not an auth
///    rejection (a bad token is terminal — retrying would just fail the same way).
///
/// All state mutation happens on the main actor so SwiftUI views can observe `states` and
/// `connection` directly via `@ObservedObject`.
@MainActor
public final class HAClient: ObservableObject {
    /// Latest known state for every entity, keyed by `entity_id`.
    @Published public private(set) var states: [String: HAState] = [:]

    /// Load fixture states for screenshot mode without connecting to anything.
    ///
    /// Decodes the same shape the live socket delivers rather than building `HAState`
    /// values directly, so the demo exercises the real decoding path: if that decoding
    /// breaks, the demo board breaks too instead of quietly diverging from the real one.
    public func loadDemoStates(json: String) {
        guard let data = json.data(using: .utf8),
              let decoded = try? JSONDecoder().decode([HAState].self, from: data)
        else {
            connection = .failed("Demo states could not be decoded")
            return
        }
        states = Dictionary(uniqueKeysWithValues: decoded.map { ($0.entityId, $0) })
        connection = .authenticated
    }
    /// Current websocket connection/auth state.
    @Published public private(set) var connection: HAConnectionState = .idle

    private var baseURL: URL?
    private var token: String?

    private let session: URLSession
    private var socket: URLSessionWebSocketTask?
    private var runTask: Task<Void, Never>?
    private var messageID = 1
    private var reconnectAttempt = 0
    private var stopped = false

    /// How long incoming `state_changed` events are gathered before being applied in one go.
    public let coalesceInterval: TimeInterval
    private var pendingStates: [String: HAState] = [:]
    private var coalesceTask: Task<Void, Never>?

    public init(session: URLSession = .shared, coalesceInterval: TimeInterval = 0.25) {
        self.session = session
        self.coalesceInterval = coalesceInterval
    }

    /// True once both a base URL and a non-empty token are present.
    public var isConfigured: Bool {
        baseURL != nil && !(token ?? "").isEmpty
    }

    // MARK: Configuration / lifecycle

    /// Update the endpoint + credentials. Does not (re)connect on its own — call `start()`
    /// or `restart()` afterwards.
    public func configure(baseURL: URL?, token: String?) {
        self.baseURL = baseURL
        self.token = token
    }

    /// Begin the seed + connect + listen loop if configured. Idempotent.
    public func start() {
        guard isConfigured else {
            connection = .idle
            return
        }
        guard runTask == nil else { return }
        stopped = false
        reconnectAttempt = 0
        runTask = Task { [weak self] in
            await self?.runLoop()
        }
    }

    /// Tear down the socket and stop reconnecting.
    public func stop() {
        stopped = true
        // Buffered events belong to a connection that is going away; the reconnect re-seeds
        // from REST anyway, so applying them later would only publish stale values.
        cancelCoalescing()
        runTask?.cancel()
        runTask = nil
        socket?.cancel(with: .goingAway, reason: nil)
        socket = nil
        connection = .idle
    }

    /// Apply a new configuration and reconnect from scratch.
    public func restart() {
        stop()
        start()
    }

    // MARK: REST

    /// Health-check used by the settings "Test connection" button, without disturbing an
    /// active session. Returns the server's status message on success.
    public static func ping(baseURL: URL,
                            token: String,
                            session: URLSession = .shared) async throws -> String {
        var req = URLRequest(url: baseURL.appendingPathComponent("api"))
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.timeoutInterval = 15
        let (data, resp) = try await session.data(for: req)
        try validate(resp)
        if let status = try? JSONDecoder().decode(HAAPIStatus.self, from: data) {
            return status.message
        }
        return "API running."
    }

    /// Fetch every entity state (used to seed `states` before the socket is live).
    public func fetchAllStates() async throws -> [HAState] {
        let req = try makeRequest(path: "api/states")
        let (data, resp) = try await session.data(for: req)
        try Self.validate(resp)
        return try JSONDecoder().decode([HAState].self, from: data)
    }

    /// Fetch a single entity's state.
    public func fetchState(entityId: String) async throws -> HAState {
        let req = try makeRequest(path: "api/states/\(entityId)")
        let (data, resp) = try await session.data(for: req)
        try Self.validate(resp)
        return try JSONDecoder().decode(HAState.self, from: data)
    }

    private func makeRequest(path: String) throws -> URLRequest {
        guard let baseURL, let token, !token.isEmpty else { throw HAError.notConfigured }
        var req = URLRequest(url: baseURL.appendingPathComponent(path))
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.timeoutInterval = 20
        return req
    }

    private static func validate(_ resp: URLResponse) throws {
        guard let http = resp as? HTTPURLResponse else { return }
        switch http.statusCode {
        case 200...299: return
        case 401, 403: throw HAError.unauthorized
        default: throw HAError.http(http.statusCode)
        }
    }

    // MARK: Connect / listen loop

    private func runLoop() async {
        while !stopped && !Task.isCancelled {
            do {
                connection = .connecting
                // Seed from REST first so tiles show data immediately, even before the
                // socket authenticates. A seed failure is non-fatal unless it's an auth error.
                if let seeded = try? await fetchAllStates() {
                    applySeed(seeded)
                }
                try await connectAndListen()
                // A clean return means the socket closed; fall through to reconnect.
            } catch let error as HAError where error == .unauthorized || error == .authFailed {
                // A bad token won't heal on retry — stop and surface the error.
                connection = .failed(error.localizedDescription)
                socket = nil
                return
            } catch {
                connection = .failed(error.localizedDescription)
            }

            socket = nil
            if stopped || Task.isCancelled { break }

            // Exponential backoff, capped at 30s.
            reconnectAttempt += 1
            let seconds = min(30.0, pow(2.0, Double(min(reconnectAttempt, 5))))
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
        }
    }

    private func connectAndListen() async throws {
        guard let wsURL = websocketURL() else { throw HAError.badURL }
        guard token != nil else { throw HAError.notConfigured }

        let task = session.webSocketTask(with: wsURL)
        socket = task
        task.resume()

        // Read until the socket errors out (drop / cancel), driving the handshake and events.
        while !Task.isCancelled {
            let message = try await task.receive()
            try await handle(message)
        }
    }

    private func handle(_ message: URLSessionWebSocketTask.Message) async throws {
        let data: Data
        switch message {
        case .string(let s): data = Data(s.utf8)
        case .data(let d): data = d
        @unknown default: return
        }

        guard let incoming = try? JSONDecoder().decode(HAIncoming.self, from: data) else {
            return // ignore frames we don't understand
        }

        switch incoming.type {
        case "auth_required":
            try await send(["type": "auth", "access_token": token ?? ""])

        case "auth_ok":
            reconnectAttempt = 0
            connection = .authenticated
            messageID += 1
            try await send([
                "id": messageID,
                "type": "subscribe_events",
                "event_type": "state_changed",
            ])

        case "auth_invalid":
            throw HAError.authFailed

        case "event":
            if incoming.event?.eventType == "state_changed",
               let newState = incoming.event?.data?.newState {
                enqueue(newState)
            }

        default:
            break // "result", "pong", etc. — nothing to do
        }
    }

    private func send(_ object: [String: Any]) async throws {
        guard let socket else { return }
        let data = try JSONSerialization.data(withJSONObject: object)
        let text = String(data: data, encoding: .utf8) ?? "{}"
        try await socket.send(.string(text))
    }

    // MARK: Event coalescing

    /// Buffers one event and makes sure a flush is scheduled.
    ///
    /// `states` is `@Published`, so every assignment tells SwiftUI that every view observing
    /// this client needs redrawing. Home Assistant has no way to subscribe to a subset of
    /// entities through `subscribe_events`, so the socket carries a `state_changed` for
    /// *everything* in the install — power meters, device trackers, sun elevation, each on
    /// its own schedule — while a board shows one or two of them. Applying each event as it
    /// lands turns that into a continuous stream of whole-board invalidations to display two
    /// numbers, which on the 2018 Mac mini behind the panel is CPU burnt for nothing.
    ///
    /// Batching bounds it to one invalidation per interval no matter how fast events arrive.
    /// Nothing is dropped: later events for the same entity simply overwrite earlier ones,
    /// which is what applying them in order would have done anyway.
    func enqueue(_ state: HAState) {
        pendingStates[state.entityId] = state
        guard coalesceTask == nil else { return }
        coalesceTask = Task { [weak self] in
            guard let interval = self?.coalesceInterval else { return }
            try? await Task.sleep(nanoseconds: UInt64(interval * 1_000_000_000))
            guard !Task.isCancelled else { return }
            self?.flushPendingStates()
        }
    }

    /// Applies everything buffered so far as a single assignment, i.e. a single publish.
    func flushPendingStates() {
        coalesceTask = nil
        guard !pendingStates.isEmpty else { return }
        var merged = states
        for (id, state) in pendingStates { merged[id] = state }
        pendingStates = [:]
        states = merged
    }

    private func cancelCoalescing() {
        coalesceTask?.cancel()
        coalesceTask = nil
        pendingStates = [:]
    }

    private func applySeed(_ list: [HAState]) {
        var merged = states
        for s in list { merged[s.entityId] = s }
        states = merged
    }

    // MARK: URL helpers

    /// Convert the REST base URL into the websocket endpoint: http→ws, https→wss, and append
    /// `/api/websocket` to whatever base path the user configured.
    func websocketURL() -> URL? {
        guard let baseURL,
              var comps = URLComponents(url: baseURL, resolvingAgainstBaseURL: false)
        else { return nil }

        switch comps.scheme?.lowercased() {
        case "https": comps.scheme = "wss"
        case "http": comps.scheme = "ws"
        case "wss", "ws": break
        default: comps.scheme = "ws"
        }

        var path = comps.path
        while path.hasSuffix("/") { path.removeLast() }
        comps.path = path + "/api/websocket"
        return comps.url
    }
}
