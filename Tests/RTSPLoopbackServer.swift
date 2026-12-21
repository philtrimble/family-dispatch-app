import AVFoundation
import CoreMedia
import Foundation
@testable import DayBoard

/// A byte-level RTSP server, driven through `RTSPTransport` rather than a socket.
///
/// What this proves and what it does not: the H.264 served here comes from Apple's encoder
/// and Apple's demuxer, and the client decodes it through Apple's display layer, so the
/// bitstream handling meets an independent implementation. The RTP *packetization* is ours
/// and shares assumptions with the depacketizer — which is why the depacketizer is also
/// tested against hand-written RFC 6184 vectors. Neither test alone would be honest; together
/// they cover both halves.
///
/// Not covered either way: `NWRTSPTransport` itself, which is a thin wrapper over Apple's
/// socket API, and any real camera's deviations from the RFCs.
final class RTSPLoopbackServer: @unchecked Sendable {
    struct Media {
        let accessUnits: [Data]
        let sps: Data
        let pps: Data
    }

    private let media: Media
    private let lock = NSLock()
    private var inbox = Data()
    private var outbox = Data()
    private var rtpSequence: UInt16 = 0
    private var rtpTimestamp: UInt32 = 0

    /// Set to demand authentication, exercising the 401-then-retry path.
    var requiredCredentials: (user: String, password: String)?
    /// Emit RTP *before* the PLAY response, which is what a real camera does: it starts
    /// streaming the instant it processes PLAY, so the response arrives behind the video.
    var sendsMediaBeforePlayResponse = false
    /// Counts handshake requests, so a test can assert the sequence actually happened.
    private(set) var methodsSeen: [String] = []

    init(media: Media) {
        self.media = media
    }

    // MARK: - Driven by the transport

    func receive(_ data: Data) {
        lock.withLock {
            inbox.append(data)
            while let range = inbox.range(of: Data("\r\n\r\n".utf8)) {
                let head = inbox[inbox.startIndex..<range.lowerBound]
                inbox.removeSubrange(inbox.startIndex..<range.upperBound)
                if let text = String(data: head, encoding: .utf8) {
                    respond(to: text)
                }
            }
        }
    }

    /// Hands back at most `limit` bytes, so messages are split across reads the way a real
    /// socket splits them — and more aggressively, which is the point.
    func drain(limit: Int) -> Data {
        lock.withLock {
            guard !outbox.isEmpty else { return Data() }
            let count = min(limit, outbox.count)
            let chunk = Data(outbox.prefix(count))
            outbox.removeFirst(count)
            return chunk
        }
    }

    var hasPendingOutput: Bool {
        lock.withLock { !outbox.isEmpty }
    }

    // MARK: - Protocol

    /// Caller holds the lock.
    private func respond(to request: String) {
        let lines = request.components(separatedBy: "\r\n")
        guard let requestLine = lines.first else { return }
        let method = requestLine.split(separator: " ").first.map(String.init) ?? ""
        methodsSeen.append(method)

        let cseq = lines.first { $0.lowercased().hasPrefix("cseq:") }?
            .split(separator: ":").last?.trimmingCharacters(in: .whitespaces) ?? "0"
        let authorized = requiredCredentials == nil
            || lines.contains { $0.lowercased().hasPrefix("authorization:") }

        guard authorized else {
            emit("""
                 RTSP/1.0 401 Unauthorized\r
                 CSeq: \(cseq)\r
                 WWW-Authenticate: Digest realm="loopback", nonce="abc123"\r
                 \r

                 """)
            return
        }

        switch method {
        case "OPTIONS":
            emit("RTSP/1.0 200 OK\r\nCSeq: \(cseq)\r\nPublic: DESCRIBE, SETUP, PLAY\r\n\r\n")

        case "DESCRIBE":
            let sdp = """
                v=0\r
                o=- 0 0 IN IP4 127.0.0.1\r
                s=Loopback\r
                m=video 0 RTP/AVP 96\r
                a=rtpmap:96 H264/90000\r
                a=control:trackID=0\r
                a=fmtp:96 packetization-mode=1; sprop-parameter-sets=\(media.sps.base64EncodedString()),\(media.pps.base64EncodedString())\r
                \r

                """
            emit("""
                 RTSP/1.0 200 OK\r
                 CSeq: \(cseq)\r
                 Content-Type: application/sdp\r
                 Content-Length: \(sdp.utf8.count)\r
                 \r
                 \(sdp)
                 """)

        case "SETUP":
            emit("""
                 RTSP/1.0 200 OK\r
                 CSeq: \(cseq)\r
                 Session: LOOPBACK1;timeout=60\r
                 Transport: RTP/AVP/TCP;unicast;interleaved=0-1\r
                 \r

                 """)

        case "PLAY":
            // Everything at once: a deterministic test beats a realistic one here, and the
            // client has to cope with media and the response sharing one buffer.
            if sendsMediaBeforePlayResponse {
                for unit in media.accessUnits { emitMedia(unit) }
                emit("RTSP/1.0 200 OK\r\nCSeq: \(cseq)\r\nSession: LOOPBACK1\r\n\r\n")
            } else {
                emit("RTSP/1.0 200 OK\r\nCSeq: \(cseq)\r\nSession: LOOPBACK1\r\n\r\n")
                for unit in media.accessUnits { emitMedia(unit) }
            }

        case "GET_PARAMETER":
            emit("RTSP/1.0 200 OK\r\nCSeq: \(cseq)\r\nSession: LOOPBACK1\r\n\r\n")

        case "TEARDOWN":
            emit("RTSP/1.0 200 OK\r\nCSeq: \(cseq)\r\n\r\n")

        default:
            emit("RTSP/1.0 501 Not Implemented\r\nCSeq: \(cseq)\r\n\r\n")
        }
    }

    private func emit(_ text: String) {
        outbox.append(Data(text.utf8))
    }

    private func emitMedia(_ accessUnit: Data) {
        let nals = Self.nals(inAVCC: accessUnit)
        for (index, nal) in nals.enumerated() {
            let isLastNAL = index == nals.count - 1
            for packet in packetize(nal, markLast: isLastNAL) {
                outbox.append(contentsOf: [0x24, 0x00,
                                           UInt8(packet.count >> 8),
                                           UInt8(packet.count & 0xFF)])
                outbox.append(packet)
            }
        }
        rtpTimestamp &+= 3000   // 30fps at 90kHz
    }

    /// Splits AVCC (4-byte length prefixed) into bare NAL units.
    static func nals(inAVCC data: Data) -> [Data] {
        var result: [Data] = []
        var index = data.startIndex
        while index + 4 <= data.endIndex {
            let length = Int(data[index]) << 24 | Int(data[index + 1]) << 16
                       | Int(data[index + 2]) << 8 | Int(data[index + 3])
            index += 4
            guard length > 0, index + length <= data.endIndex else { break }
            result.append(Data(data[index..<(index + length)]))
            index += length
        }
        return result
    }

    /// Single NAL packets below the MTU, FU-A above it — the choice a camera makes.
    private func packetize(_ nal: Data, markLast: Bool) -> [Data] {
        let maxPayload = 1200
        if nal.count <= maxPayload {
            return [rtpPacket(payload: nal, marker: markLast)]
        }

        guard let header = nal.first else { return [] }
        let nri = header & 0xE0
        let type = header & 0x1F
        var packets: [Data] = []
        var offset = nal.startIndex + 1
        var first = true

        while offset < nal.endIndex {
            let size = min(maxPayload - 2, nal.endIndex - offset)
            let isLast = offset + size >= nal.endIndex
            var fu = Data([nri | 28])
            fu.append((first ? 0x80 : 0) | (isLast ? 0x40 : 0) | type)
            fu.append(contentsOf: nal[offset..<(offset + size)])
            packets.append(rtpPacket(payload: fu, marker: markLast && isLast))
            offset += size
            first = false
        }
        return packets
    }

    private func rtpPacket(payload: Data, marker: Bool) -> Data {
        var packet = Data([0x80, marker ? 0xE0 : 0x60])
        packet.append(UInt8(rtpSequence >> 8))
        packet.append(UInt8(rtpSequence & 0xFF))
        rtpSequence &+= 1
        packet.append(UInt8((rtpTimestamp >> 24) & 0xFF))
        packet.append(UInt8((rtpTimestamp >> 16) & 0xFF))
        packet.append(UInt8((rtpTimestamp >> 8) & 0xFF))
        packet.append(UInt8(rtpTimestamp & 0xFF))
        packet.append(contentsOf: [0xDE, 0xAD, 0xBE, 0xEF])   // SSRC
        packet.append(payload)
        return packet
    }
}

/// Wires a `RTSPLoopbackServer` to the session as its transport.
final class RTSPLoopbackTransport: RTSPTransport, @unchecked Sendable {
    private let server: RTSPLoopbackServer?
    private let chunkSize: Int
    private let lock = NSLock()
    private var closed = false

    /// `server` nil simulates a camera that is not there at all.
    init(server: RTSPLoopbackServer?, chunkSize: Int = 700) {
        self.server = server
        self.chunkSize = chunkSize
    }

    func open() async throws {
        guard server != nil else {
            throw RTSPTransportError.failed("Connection refused")
        }
    }

    func write(_ data: Data) async throws {
        guard !isClosed, let server else { throw RTSPTransportError.closed }
        server.receive(data)
    }

    func read() async throws -> Data {
        guard let server else { throw RTSPTransportError.closed }
        // Poll: a test does not need the efficiency of a continuation, and polling cannot
        // deadlock if the server never answers — it just keeps returning nothing until the
        // caller's own timeout fires.
        for _ in 0..<2000 {
            if isClosed { throw RTSPTransportError.closed }
            let chunk = server.drain(limit: chunkSize)
            if !chunk.isEmpty { return chunk }
            try await Task.sleep(nanoseconds: 1_000_000)
        }
        throw RTSPTransportError.closed
    }

    func close() {
        lock.withLock { closed = true }
    }

    private var isClosed: Bool {
        lock.withLock { closed }
    }
}

// MARK: - Fixture generation

enum RTSPTestMedia {
    /// Encodes a short clip and demuxes it back into access units.
    ///
    /// Generated rather than committed as a fixture: a binary blob in the repository would
    /// have to be trusted on sight, whereas this is reproducible and its provenance —
    /// Apple's encoder, Apple's demuxer — is visible in the code.
    static func make(frames: Int = 12, width: Int = 320, height: Int = 180) async throws -> RTSPLoopbackServer.Media {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("rtsp-fixture-\(UUID().uuidString).mp4")
        defer { try? FileManager.default.removeItem(at: url) }

        try await encode(to: url, frames: frames, width: width, height: height)
        return try await demux(url)
    }

    private static func encode(to url: URL, frames: Int, width: Int, height: Int) async throws {
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
            AVVideoCompressionPropertiesKey: [
                // Every frame a keyframe, so the fixture decodes from any point and a flaky
                // test can never be blamed on GOP structure.
                AVVideoMaxKeyFrameIntervalKey: 1,
                AVVideoProfileLevelKey: AVVideoProfileLevelH264BaselineAutoLevel,
            ],
        ])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: input,
            sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: width,
                kCVPixelBufferHeightKey as String: height,
            ])
        writer.add(input)
        writer.startWriting()
        writer.startSession(atSourceTime: .zero)

        for frame in 0..<frames {
            // Bounded, and the writer's status is checked: a failed writer never becomes
            // ready again, so an unbounded wait spins a core until the test times out with
            // nothing to say about why.
            var waited = 0
            while !input.isReadyForMoreMediaData {
                guard writer.status == .writing else {
                    throw writer.error ?? NSError(domain: "RTSPTestMedia", code: 5)
                }
                guard waited < 1000 else {
                    throw NSError(domain: "RTSPTestMedia", code: 6, userInfo: [
                        NSLocalizedDescriptionKey: "writer never became ready",
                    ])
                }
                waited += 1
                try await Task.sleep(nanoseconds: 2_000_000)
            }

            var pixelBuffer: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, adaptor.pixelBufferPool!, &pixelBuffer)
            guard let buffer = pixelBuffer else { continue }

            // Noise that changes every frame, so the encoder cannot collapse the clip into
            // tiny frames and leave the FU-A fragmentation path untested.
            CVPixelBufferLockBaseAddress(buffer, [])
            if let base = CVPixelBufferGetBaseAddress(buffer) {
                let bytes = base.assumingMemoryBound(to: UInt8.self)
                let count = CVPixelBufferGetBytesPerRow(buffer) * height
                var seed = UInt32(frame &+ 1) &* 2_654_435_761
                for index in 0..<count {
                    seed = seed &* 1_664_525 &+ 1_013_904_223
                    bytes[index] = UInt8((seed >> 16) & 0xFF)
                }
            }
            CVPixelBufferUnlockBaseAddress(buffer, [])

            adaptor.append(buffer, withPresentationTime: CMTime(value: CMTimeValue(frame),
                                                                timescale: 30))
        }
        input.markAsFinished()
        await writer.finishWriting()
        guard writer.status == .completed else {
            throw writer.error ?? NSError(domain: "RTSPTestMedia", code: 7)
        }
    }

    private static func demux(_ url: URL) async throws -> RTSPLoopbackServer.Media {
        let asset = AVURLAsset(url: url)
        let tracks = try await asset.loadTracks(withMediaType: .video)
        guard let track = tracks.first else { throw NSError(domain: "RTSPTestMedia", code: 2) }

        let descriptions = try await track.load(.formatDescriptions)
        guard let description = descriptions.first else {
            throw NSError(domain: "RTSPTestMedia", code: 3)
        }
        let sps = try parameterSet(from: description, at: 0)
        let pps = try parameterSet(from: description, at: 1)

        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
        reader.add(output)
        reader.startReading()

        var units: [Data] = []
        while let sample = output.copyNextSampleBuffer() {
            guard let block = CMSampleBufferGetDataBuffer(sample) else { continue }
            var length = 0
            var pointer: UnsafeMutablePointer<Int8>?
            guard CMBlockBufferGetDataPointer(block, atOffset: 0, lengthAtOffsetOut: nil,
                                              totalLengthOut: &length,
                                              dataPointerOut: &pointer) == kCMBlockBufferNoErr,
                  let pointer else { continue }
            units.append(Data(bytes: pointer, count: length))
        }
        return RTSPLoopbackServer.Media(accessUnits: units, sps: sps, pps: pps)
    }

    private static func parameterSet(from description: CMFormatDescription,
                                     at index: Int) throws -> Data {
        var pointer: UnsafePointer<UInt8>?
        var size = 0
        let status = CMVideoFormatDescriptionGetH264ParameterSetAtIndex(
            description, parameterSetIndex: index,
            parameterSetPointerOut: &pointer, parameterSetSizeOut: &size,
            parameterSetCountOut: nil, nalUnitHeaderLengthOut: nil)
        guard status == noErr, let pointer else { throw NSError(domain: "RTSPTestMedia", code: 4) }
        return Data(bytes: pointer, count: size)
    }
}
