import CoreMedia
import Foundation

/// One live RTSP connection: handshake, media receive loop, keepalive and reconnect.
///
/// Written as a single sequential `async` loop inside an actor rather than a set of
/// callbacks. A byte stream has to be processed strictly in order, and spawning a `Task`
/// per socket callback does not guarantee that — the tasks may run on the actor in any
/// order, which corrupts a half-parsed message in a way that would show up as rare,
/// unreproducible decode failures. An `await` in a loop cannot reorder itself.
///
/// Transport is RTP interleaved over the RTSP TCP connection, never UDP. UDP needs a pair of
/// ports per track, is dropped by any firewall in between, and loses packets silently; one
/// TCP connection either works or says why it did not. For a camera on the same LAN as the
/// display, the latency difference does not matter.
public actor RTSPStreamSession {
    public enum Event: Sendable {
        case connecting
        case playing(width: Int32, height: Int32)
        /// A decodable picture, ready for the display layer.
        case accessUnit(avcc: Data, presentationTime: CMTime, isKeyframe: Bool)
        case formatDescription(CMFormatDescription)
        /// Human-readable, meant for the tile — not a log line.
        case failed(String)
    }

    public struct Credentials: Sendable {
        public let username: String
        public let password: String
        public init(username: String, password: String) {
            self.username = username
            self.password = password
        }
    }

    private let url: URL
    private let credentials: Credentials?
    private let continuation: AsyncStream<Event>.Continuation
    public let events: AsyncStream<Event>

    private let makeTransport: @Sendable (String, UInt16, Bool) -> RTSPTransport
    private var transport: RTSPTransport?
    private var task: Task<Void, Never>?
    private var cseq = 0
    private var sessionID: String?
    private var authentication: RTSPAuthentication?
    private var nonceCount = 0
    private var buffer = Data()
    private let depacketizer = H264Depacketizer()
    private var formatDescription: CMFormatDescription?
    private var clockRate: Double = 90_000
    private var baseTimestamp: UInt32?

    /// How long to wait for the handshake before giving up and starting over. A camera that
    /// has been power-cycled will accept the TCP connection and then never answer DESCRIBE,
    /// which without this would hang the tile forever rather than retrying.
    private static let handshakeTimeout: TimeInterval = 15
    /// Backoff between reconnects, capped. A camera off the network must not be hammered,
    /// but the board should pick it up promptly when it returns.
    private static let backoff: [TimeInterval] = [1, 2, 5, 10, 20, 30]

    public init(url: URL,
                credentials: Credentials?,
                makeTransport: @escaping @Sendable (String, UInt16, Bool) -> RTSPTransport
                    = { host, port, tls in NWRTSPTransport(host: host, port: port, useTLS: tls) }) {
        self.url = url
        self.credentials = credentials
        self.makeTransport = makeTransport
        var capturedContinuation: AsyncStream<Event>.Continuation!
        events = AsyncStream { capturedContinuation = $0 }
        continuation = capturedContinuation
    }

    public func start() {
        guard task == nil else { return }
        task = Task { [weak self] in
            await self?.runForever()
        }
    }

    public func stop() {
        task?.cancel()
        task = nil
        teardown()
        continuation.finish()
    }

    // MARK: - The loop

    private func runForever() async {
        var attempt = 0
        while !Task.isCancelled {
            continuation.yield(.connecting)
            do {
                try await runOnce()
                attempt = 0            // a clean end (server teardown) retries promptly
            } catch is CancellationError {
                return
            } catch {
                continuation.yield(.failed(Self.describe(error)))
                attempt += 1
            }
            teardown()
            guard !Task.isCancelled else { return }

            let delay = Self.backoff[min(attempt, Self.backoff.count - 1)]
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
        }
    }

    /// One connection's whole life: handshake, then play until something ends it.
    private func runOnce() async throws {
        try await connect()
        depacketizer.reset()
        baseTimestamp = nil
        extendedTimestamp = 0
        lastRawTimestamp = nil
        sessionID = nil
        buffer = Data()

        let requestURI = Self.strippingCredentials(from: url)

        // OPTIONS first. Some cameras need it to wake a session; others answer 501. Either
        // is fine, so the result is deliberately not checked — only a transport failure
        // matters here, and that throws.
        _ = try? await perform(.options, uri: requestURI)

        let describe = try await perform(.describe, uri: requestURI,
                                         headers: [("Accept", "application/sdp")])
        guard let sdpText = String(data: describe.body, encoding: .utf8) else {
            throw StreamError.noVideoTrack
        }
        let sdp = SDPDescription.parse(sdpText)
        guard let video = sdp.video else { throw StreamError.noVideoTrack }

        // An absent rtpmap means the payload type is a static one; 96+ with no rtpmap is
        // malformed, but treating a missing value as H.264 is the useful guess and costs a
        // clear decode failure rather than a refusal to try.
        let encoding = video.encoding ?? "H264"
        guard encoding == "H264" else { throw StreamError.unsupportedCodec(encoding) }
        clockRate = Double(video.clockRate ?? 90_000)

        seedParameterSets(video.parameterSets)

        // RFC 2326 says relative control URLs resolve against Content-Base when the server
        // sends one, and only against the request URI otherwise. LIVE555 - which is what a
        // great many cameras and camera apps embed - always sends it, and its value has a
        // trailing slash that the request URI does not, so ignoring it produces track URLs
        // one path segment short.
        let describeBase = describe.header("content-base")?
            .trimmingCharacters(in: .whitespaces)
            .nonEmpty
            ?? requestURI
        let base = SDPDescription.resolve(control: sdp.sessionControl, against: describeBase)
        let trackURI = SDPDescription.resolve(control: video.control, against: base)

        let setup = try await perform(.setup, uri: trackURI, headers: [
            // Channel 0 carries RTP, channel 1 RTCP, which is the near-universal convention
            // and the one every camera tested against ONVIF uses.
            ("Transport", "RTP/AVP/TCP;unicast;interleaved=0-1"),
        ])
        sessionID = setup.sessionID
        let keepaliveInterval = max(10, (setup.sessionTimeout ?? 60) / 2)

        _ = try await perform(.play, uri: base, headers: [("Range", "npt=0.000-")])

        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask { try await self.receiveLoop() }
            group.addTask { try await self.keepaliveLoop(every: keepaliveInterval, uri: base) }
            // Whichever finishes first ends the session; the other is cancelled with it.
            defer { group.cancelAll() }
            try await group.next()
        }
    }

    // MARK: - Handshake plumbing

    /// Sends a request and waits for the response with the matching CSeq, retrying once with
    /// credentials if the camera answers 401.
    ///
    /// Only usable before the media loop starts. Afterwards responses and RTP share the
    /// socket, and a reader that waited here would swallow video.
    private func perform(_ method: RTSPMethod,
                         uri: String,
                         headers: [(String, String)] = []) async throws -> RTSPResponse {
        let response = try await send(method, uri: uri, headers: headers)
        guard response.statusCode == 401 else {
            guard (200..<300).contains(response.statusCode) else {
                throw StreamError.unexpectedStatus(response.statusCode, response.reason)
            }
            return response
        }

        guard let credentials,
              let challenge = response.authenticateChallenge,
              let auth = RTSPAuthentication(challenge: challenge) else {
            throw StreamError.notAuthorized
        }
        authentication = auth

        let retry = try await send(method, uri: uri, headers: headers)
        guard (200..<300).contains(retry.statusCode) else {
            if retry.statusCode == 401 { throw StreamError.notAuthorized }
            throw StreamError.unexpectedStatus(retry.statusCode, retry.reason)
        }
        return retry
    }

    private func send(_ method: RTSPMethod,
                      uri: String,
                      headers: [(String, String)]) async throws -> RTSPResponse {
        cseq += 1
        let expected = cseq
        try await write(requestData(method, uri: uri, cseq: expected, headers: headers))

        let deadline = Date().addingTimeInterval(Self.handshakeTimeout)
        while true {
            if let response = consumeBuffer(awaiting: expected) { return response }
            guard Date() < deadline else { throw StreamError.timedOut }
            buffer.append(try await readChunk())
        }
    }

    private func requestData(_ method: RTSPMethod,
                             uri: String,
                             cseq: Int,
                             headers: [(String, String)]) -> Data {
        var all = headers
        all.append(("User-Agent", "DayBoard"))
        if let sessionID { all.append(("Session", sessionID)) }
        if let authentication, let credentials {
            nonceCount += 1
            all.append(("Authorization", authentication.authorization(
                username: credentials.username,
                password: credentials.password,
                method: method.rawValue,
                uri: uri,
                nonceCount: nonceCount)))
        }
        return RTSPMessage.request(method, uri: uri, cseq: cseq, headers: all)
    }

    // MARK: - Media

    /// Ceiling on unparsed bytes. A device answering on port 554 that is not an RTSP
    /// camera - or one that has wedged mid-frame - sends bytes that never complete a
    /// message, and without this the buffer grows until the app is killed. Reconnecting is
    /// both the correct response and the one that recovers by itself.
    private static let maximumBufferBytes = 4 * 1024 * 1024

    private func receiveLoop() async throws {
        while !Task.isCancelled {
            consumeBuffer()
            guard buffer.count <= Self.maximumBufferBytes else {
                throw StreamError.connectionFailed("The camera sent data this tile could not parse.")
            }
            buffer.append(try await readChunk())
        }
    }

    /// Consumes every complete item at the front of the buffer: interleaved media frames,
    /// which are decoded, and RTSP responses. Returns the response whose CSeq is `expected`,
    /// if one turns up.
    ///
    /// Responses and media share one byte stream, and a real camera starts sending RTP the
    /// instant it processes PLAY - so the PLAY response routinely arrives *behind* media
    /// frames. A reader that only knew how to parse responses would stop at the first `$`
    /// and wait for a reply that is already queued behind the video. Handling both here
    /// also means the frames that arrive during the handshake are decoded rather than
    /// thrown away, so the picture starts at the first keyframe instead of the second.
    @discardableResult
    private func consumeBuffer(awaiting expected: Int? = nil) -> RTSPResponse? {
        while !buffer.isEmpty {
            if buffer[buffer.startIndex] == RTSPInterleavedFrame.magic {
                guard let (frame, consumed) = RTSPInterleavedFrame.parse(buffer) else { return nil }
                buffer.removeFirst(consumed)
                // Channel 1 is RTCP, which this client does not act on.
                if frame.channel == 0 { handleRTP(frame.payload) }
                continue
            }
            // Not a media frame, so it should be a response. An incomplete one means waiting
            // for more bytes, not discarding what has arrived.
            guard let (response, consumed) = try? RTSPMessage.parseResponse(buffer) else {
                return nil
            }
            buffer.removeFirst(consumed)
            // A reply to an earlier request - a keepalive, or a retried OPTIONS - is stepped
            // over rather than mistaken for the one being waited on.
            if let expected, response.cseq == nil || response.cseq == expected {
                return response
            }
        }
        return nil
    }

    private func handleRTP(_ data: Data) {
        guard let packet = RTPPacket(data) else { return }
        guard let unit = depacketizer.handle(packet) else { return }

        if formatDescription == nil,
           let sps = depacketizer.sps, let pps = depacketizer.pps {
            publishFormatDescription(sps: sps, pps: pps)
        }
        // Without parameter sets the access unit cannot be decoded. Dropping it is correct:
        // the camera repeats SPS/PPS at every keyframe, so this resolves itself in seconds.
        guard formatDescription != nil else { return }

        continuation.yield(.accessUnit(avcc: unit.avcc,
                                       presentationTime: presentationTime(for: unit.timestamp),
                                       isKeyframe: unit.isKeyframe))
    }

    private func seedParameterSets(_ sets: [Data]) {
        var sps: Data?
        var pps: Data?
        for set in sets {
            guard let first = set.first else { continue }
            switch first & 0x1F {
            case 7: sps = set
            case 8: pps = set
            default: break
            }
        }
        if let sps, let pps { publishFormatDescription(sps: sps, pps: pps) }
    }

    private func publishFormatDescription(sps: Data, pps: Data) {
        switch H264SampleBuffer.formatDescription(sps: sps, pps: pps) {
        case let .success(description):
            formatDescription = description
            let size = CMVideoFormatDescriptionGetDimensions(description)
            continuation.yield(.formatDescription(description))
            continuation.yield(.playing(width: size.width, height: size.height))
        case .failure:
            // Leave it nil: the next keyframe carries parameter sets again, and a camera
            // sending sets VideoToolbox rejects is better reported as "no picture yet" than
            // as a hard failure that stops the tile retrying.
            break
        }
    }

    /// RTP timestamps are 32-bit and wrap roughly every 13 hours at 90 kHz. A wall display
    /// runs for months, so the counter is extended to 64 bits rather than allowed to jump
    /// backwards — which would make the display layer discard everything after the wrap.
    private var extendedTimestamp: UInt64 = 0
    private var lastRawTimestamp: UInt32?

    private func presentationTime(for raw: UInt32) -> CMTime {
        if let last = lastRawTimestamp {
            let delta = raw &- last
            // A backwards step smaller than half the range is reordering, not a wrap.
            extendedTimestamp &+= UInt64(delta)
        }
        lastRawTimestamp = raw
        if baseTimestamp == nil { baseTimestamp = raw; extendedTimestamp = 0 }
        return CMTime(value: CMTimeValue(extendedTimestamp), timescale: CMTimeScale(clockRate))
    }

    private func keepaliveLoop(every interval: TimeInterval, uri: String) async throws {
        while !Task.isCancelled {
            try await Task.sleep(nanoseconds: UInt64(interval * 1_000_000_000))
            guard !Task.isCancelled else { return }
            cseq += 1
            // Fire and forget: the reply arrives in the media stream and is stepped over
            // there. GET_PARAMETER is the polite keepalive; cameras that answer 501 still
            // reset their idle timer on seeing it, which is the whole point.
            try await write(requestData(.getParameter, uri: uri, cseq: cseq, headers: []))
        }
    }

    // MARK: - Transport

    private func connect() async throws {
        guard let host = url.host else {
            throw StreamError.connectionFailed("That URL has no host.")
        }
        let transport = makeTransport(host,
                                      UInt16(url.port ?? 554),
                                      url.scheme?.lowercased() == "rtsps")
        self.transport = transport
        do {
            try await transport.open()
        } catch let error as RTSPTransportError {
            throw Self.lift(error)
        }
    }

    private func write(_ data: Data) async throws {
        guard let transport else { throw StreamError.closed }
        do {
            try await transport.write(data)
        } catch let error as RTSPTransportError {
            throw Self.lift(error)
        }
    }

    private func readChunk() async throws -> Data {
        guard let transport else { throw StreamError.closed }
        do {
            return try await transport.read()
        } catch let error as RTSPTransportError {
            throw Self.lift(error)
        }
    }

    private static func lift(_ error: RTSPTransportError) -> StreamError {
        switch error {
        case .closed: return .closed
        case let .failed(message): return .connectionFailed(message)
        }
    }

    private func teardown() {
        if let transport, let sessionID {
            // Best effort: a camera that is not told goodbye holds the session open until
            // its own timeout, and some only allow one or two at a time.
            let bye = RTSPMessage.request(.teardown,
                                          uri: Self.strippingCredentials(from: url),
                                          cseq: cseq + 1,
                                          headers: [("Session", sessionID)])
            Task { try? await transport.write(bye); transport.close() }
        } else {
            transport?.close()
        }
        transport = nil
        sessionID = nil
        formatDescription = nil
    }

    /// The URI to put in the request line.
    ///
    /// Credentials are stripped because some cameras reject a request line containing them,
    /// and because it would otherwise write the password into any log that records the URI.
    ///
    /// The fragment is stripped because a fragment is a client-side notion that is never
    /// sent on the wire. Camera apps nonetheless hand out URLs carrying one - a real example
    /// being `.../ch4#video=mjpeg`, where the hint is not even accurate about the codec -
    /// and sending it produces a 404 on a path that is otherwise perfectly correct.
    static func strippingCredentials(from url: URL) -> String {
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return url.absoluteString
        }
        components.user = nil
        components.password = nil
        components.fragment = nil
        return components.string ?? url.absoluteString
    }

    /// Credentials carried in the URL, for the common `rtsp://user:pass@host/path` form.
    public static func embeddedCredentials(in url: URL) -> Credentials? {
        guard let user = url.user, let password = url.password, !user.isEmpty else { return nil }
        return Credentials(username: user, password: password)
    }

    // MARK: - Errors

    enum StreamError: Error {
        case connectionFailed(String)
        case unexpectedStatus(Int, String)
        case notAuthorized
        case noVideoTrack
        case unsupportedCodec(String)
        case timedOut
        case closed
    }

    static func describe(_ error: Error) -> String {
        switch error {
        case StreamError.notAuthorized:
            return "The camera rejected the username or password."
        case StreamError.noVideoTrack:
            return "That stream has no video track."
        case let StreamError.unsupportedCodec(codec):
            return "This tile plays H.264; the camera offered \(codec)."
        case let StreamError.unexpectedStatus(code, reason):
            return "The camera answered \(code) \(reason)."
        case StreamError.timedOut:
            return "The camera accepted the connection but never replied."
        case StreamError.closed:
            return "The camera closed the connection."
        case let StreamError.connectionFailed(message):
            return message
        default:
            return (error as NSError).localizedDescription
        }
    }
}
