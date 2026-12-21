import AVFoundation
import XCTest
@testable import DayBoard

/// End-to-end tests: the real client against a real socket.
///
/// The unit tests prove the parsers read the wire formats correctly. These prove the parts
/// fit together — the handshake sequence, interleaved framing, buffer management across
/// packet boundaries, and building a format description from parameter sets that came off an
/// encoder rather than out of a test vector.
final class RTSPLoopbackTests: XCTestCase {

    private func collect(server: RTSPLoopbackServer?,
                         credentials: RTSPStreamSession.Credentials? = nil,
                         until isDone: @escaping @Sendable ([RTSPStreamSession.Event]) -> Bool,
                         timeout: TimeInterval = 20) async throws -> [RTSPStreamSession.Event] {
        let url = try XCTUnwrap(URL(string: "rtsp://127.0.0.1:554/test"))
        let session = RTSPStreamSession(url: url, credentials: credentials) { _, _, _ in
            RTSPLoopbackTransport(server: server)
        }
        await session.start()
        defer { Task { await session.stop() } }

        // Raced against a timeout rather than checked inside the loop: the deadline has to
        // fire when *nothing* arrives, which is exactly the case a stalled stream produces
        // and the one an in-loop check can never see.
        let stream = await session.events
        let collector = Task { () -> [RTSPStreamSession.Event] in
            var events: [RTSPStreamSession.Event] = []
            for await event in stream {
                events.append(event)
                if isDone(events) { break }
            }
            return events
        }
        let timer = Task {
            try? await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
            collector.cancel()
            await session.stop()
        }
        let events = await collector.value
        timer.cancel()
        return events
    }

    private func dimensions(in events: [RTSPStreamSession.Event]) -> (Int32, Int32)? {
        for event in events {
            if case let .playing(width, height) = event { return (width, height) }
        }
        return nil
    }

    private func accessUnits(in events: [RTSPStreamSession.Event]) -> [Data] {
        events.compactMap {
            if case let .accessUnit(avcc, _, _) = $0 { return avcc }
            return nil
        }
    }

    /// The whole path: DESCRIBE, SETUP, PLAY, then frames that match what was served.
    func testPlaysAStreamAndReproducesTheOriginalNALs() async throws {
        let media = try await RTSPTestMedia.make(frames: 12)
        XCTAssertGreaterThan(media.accessUnits.count, 5, "fixture should hold several frames")

        let server = RTSPLoopbackServer(media: media)
        let events = try await collect(server: server) { collected in
            collected.compactMap {
                if case .accessUnit = $0 { return true } else { return nil }
            }.count >= 5
        }

        XCTAssertEqual(Array(server.methodsSeen.prefix(4)),
                       ["OPTIONS", "DESCRIBE", "SETUP", "PLAY"],
                       "the handshake must run in order")

        let size = try XCTUnwrap(dimensions(in: events), "never reached playing")
        XCTAssertEqual(size.0, 320)
        XCTAssertEqual(size.1, 180)

        let received = accessUnits(in: events)
        XCTAssertGreaterThanOrEqual(received.count, 5)

        // The decisive check: NALs that went in as AVCC come back out byte-identical, having
        // been through RTP packetization, FU-A fragmentation, interleaved framing, a TCP
        // socket that splits writes wherever it likes, and reassembly.
        let sent = media.accessUnits.map { RTSPLoopbackServer.nals(inAVCC: $0) }
        let gotFirst = RTSPLoopbackServer.nals(inAVCC: try XCTUnwrap(received.first))
        XCTAssertTrue(sent.contains { $0 == gotFirst },
                      "a received access unit should match one that was sent, NAL for NAL")
    }

    /// A real LIVE555 camera starts streaming the instant it processes PLAY, so the PLAY
    /// response arrives *behind* interleaved RTP. A client that only knows how to parse
    /// responses stops at the first `$` and waits forever for a reply already queued behind
    /// the video — which is exactly what the first real camera did, and what this harness
    /// could not reproduce until it was taught to misbehave the same way.
    func testPlaysWhenMediaArrivesBeforeThePlayResponse() async throws {
        let media = try await RTSPTestMedia.make(frames: 12)
        let server = RTSPLoopbackServer(media: media)
        server.sendsMediaBeforePlayResponse = true

        let events = try await collect(server: server) { collected in
            collected.compactMap {
                if case .accessUnit = $0 { return true } else { return nil }
            }.count >= 5
        }

        XCTAssertNotNil(dimensions(in: events), "never reached playing")
        XCTAssertGreaterThanOrEqual(accessUnits(in: events).count, 5)
        XCTAssertFalse(events.contains { if case .failed = $0 { return true } else { return false } },
                       "the handshake must not time out behind the media")
    }

    /// Cameras overwhelmingly demand credentials, so the 401-then-retry path is the normal
    /// path rather than an edge case.
    func testAuthenticatesWhenChallenged() async throws {
        let media = try await RTSPTestMedia.make(frames: 8)
        let server = RTSPLoopbackServer(media: media)
        server.requiredCredentials = (user: "kitchen", password: "hunter2")

        let events = try await collect(
            server: server,
            credentials: .init(username: "kitchen", password: "hunter2")) { collected in
                collected.contains { if case .playing = $0 { return true } else { return false } }
            }

        XCTAssertNotNil(dimensions(in: events), "should have authenticated and started playing")
    }

    /// Without credentials the tile must say so rather than retrying in silence forever.
    func testReportsAuthenticationFailure() async throws {
        let media = try await RTSPTestMedia.make(frames: 4)
        let server = RTSPLoopbackServer(media: media)
        server.requiredCredentials = (user: "kitchen", password: "hunter2")

        let events = try await collect(server: server, credentials: nil) { collected in
            collected.contains { if case .failed = $0 { return true } else { return false } }
        }

        let failure = events.compactMap { event -> String? in
            if case let .failed(message) = event { return message }
            return nil
        }.first
        XCTAssertEqual(failure, "The camera rejected the username or password.")
    }

    /// A camera that is not listening at all must produce a readable message, not a hang.
    func testReportsAnUnreachableCamera() async throws {
        // A nil server stands in for a camera that is powered off or off the network.
        let events = try await collect(server: nil, credentials: nil, until: { collected in
            collected.contains { if case .failed = $0 { return true } else { return false } }
        }, timeout: 15)
        XCTAssertTrue(events.contains { if case .failed = $0 { return true } else { return false } },
                      "expected a failure event, got \(events.count) events")
    }
}
