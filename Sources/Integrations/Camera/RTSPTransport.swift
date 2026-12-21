import Foundation
import Network

/// The byte pipe an RTSP session talks over.
///
/// Abstracted so the session's logic — handshake sequencing, interleaved framing, buffering
/// across packet boundaries — can be tested without a socket. That is not a theoretical
/// nicety: the app sandbox has `network.client` but not `network.server`, so a test cannot
/// listen on a port, and widening the shipped app's entitlements to let a test bind one
/// would be paying for test convenience with the board's attack surface on a home network.
public protocol RTSPTransport: AnyObject, Sendable {
    func open() async throws
    func write(_ data: Data) async throws
    /// Returns whatever has arrived; may return fewer bytes than a whole message, and may
    /// return an empty `Data` when the peer sent nothing of substance.
    func read() async throws -> Data
    func close()
}

/// The real one: a TCP (or TLS) connection via Network.framework.
public final class NWRTSPTransport: RTSPTransport, @unchecked Sendable {
    private let host: String
    private let port: UInt16
    private let useTLS: Bool
    private let lock = NSLock()
    private var connection: NWConnection?

    public init(host: String, port: UInt16, useTLS: Bool) {
        self.host = host
        self.port = port
        self.useTLS = useTLS
    }

    public func open() async throws {
        let parameters: NWParameters = useTLS ? .tls : .tcp
        // Nagle batches small writes, delaying each RTSP request by up to 40ms for no
        // benefit: these are request/response exchanges, not a bulk transfer.
        if let tcp = parameters.defaultProtocolStack.transportProtocol as? NWProtocolTCP.Options {
            tcp.noDelay = true
            tcp.connectionTimeout = 10
        }

        let connection = NWConnection(host: NWEndpoint.Host(host),
                                      port: NWEndpoint.Port(rawValue: port) ?? 554,
                                      using: parameters)
        store(connection)

        try await withCheckedThrowingContinuation { (resume: CheckedContinuation<Void, Error>) in
            // A connection can report .ready and later .failed. Resuming a checked
            // continuation twice traps the process, which on a kitchen display means the
            // app vanishing rather than a stream reconnecting.
            let settled = Settled()
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    if settled.claim() { resume.resume() }
                case let .failed(error):
                    if settled.claim() {
                        resume.resume(throwing: RTSPTransportError.failed(error.localizedDescription))
                    }
                case .cancelled:
                    if settled.claim() { resume.resume(throwing: RTSPTransportError.closed) }
                default:
                    break
                }
            }
            connection.start(queue: .global(qos: .userInitiated))
        }
    }

    public func write(_ data: Data) async throws {
        guard let connection = currentConnection else { throw RTSPTransportError.closed }
        try await withCheckedThrowingContinuation { (resume: CheckedContinuation<Void, Error>) in
            connection.send(content: data, completion: .contentProcessed { error in
                if let error {
                    resume.resume(throwing: RTSPTransportError.failed(error.localizedDescription))
                } else {
                    resume.resume()
                }
            })
        }
    }

    public func read() async throws -> Data {
        guard let connection = currentConnection else { throw RTSPTransportError.closed }
        return try await withCheckedThrowingContinuation { resume in
            connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) {
                data, _, isComplete, error in
                if let error {
                    resume.resume(throwing: RTSPTransportError.failed(error.localizedDescription))
                } else if let data, !data.isEmpty {
                    resume.resume(returning: data)
                } else if isComplete {
                    resume.resume(throwing: RTSPTransportError.closed)
                } else {
                    resume.resume(returning: Data())
                }
            }
        }
    }

    public func close() {
        let connection = lock.withLock {
            let existing = self.connection
            self.connection = nil
            return existing
        }
        connection?.cancel()
    }

    // Synchronous accessors: `NSLock.lock()` is unavailable from an async context because
    // holding it across a suspension would block the cooperative thread pool. Confining the
    // locking to non-async helpers keeps that impossible by construction.
    private func store(_ connection: NWConnection) {
        lock.withLock { self.connection = connection }
    }

    private var currentConnection: NWConnection? {
        lock.withLock { connection }
    }

    /// One-shot latch for a continuation several callbacks can reach.
    private final class Settled: @unchecked Sendable {
        private let lock = NSLock()
        private var done = false
        func claim() -> Bool {
            lock.lock(); defer { lock.unlock() }
            if done { return false }
            done = true
            return true
        }
    }
}

public enum RTSPTransportError: Error, Equatable {
    case failed(String)
    case closed
}
