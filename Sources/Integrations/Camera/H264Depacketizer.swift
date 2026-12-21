import Foundation

/// Reassembles H.264 NAL units from RTP payloads (RFC 6184).
///
/// Three packetization modes occur on real cameras and all three have to work, because which
/// one a camera uses depends on its frame sizes and is not something the client can ask for:
///
///   * **Single NAL unit** — the payload *is* the NAL. Small frames, SPS, PPS.
///   * **STAP-A (type 24)** — several small NALs aggregated behind 2-byte lengths. Cameras
///     routinely send SPS+PPS+IDR this way, so a client that skips STAP-A never gets the
///     parameter sets and never decodes anything.
///   * **FU-A (type 28)** — one NAL split across packets. Every keyframe above ~1400 bytes,
///     which is to say every keyframe.
///
/// Output is AVCC: each NAL prefixed with its big-endian 32-bit length, which is the layout
/// `CMBlockBuffer` wants. Annex-B start codes are deliberately not produced — converting
/// back and forth is pure cost when nothing in this path wants them.
public final class H264Depacketizer {
    /// NAL types that carry picture data, used to decide when an access unit is complete.
    private static let sequenceParameterSet: UInt8 = 7
    private static let pictureParameterSet: UInt8 = 8

    public struct AccessUnit: Equatable, Sendable {
        /// Length-prefixed NAL units, ready for a `CMBlockBuffer`.
        public let avcc: Data
        public let timestamp: UInt32
        /// True when this access unit contains an IDR, i.e. decoding may start here.
        public let isKeyframe: Bool
    }

    /// Parameter sets seen so far. The decoder cannot be built without them, and cameras
    /// send them in band, periodically, rather than only at the start — so they are latched
    /// here and the newest wins.
    public private(set) var sps: Data?
    public private(set) var pps: Data?

    private var pending: [Data] = []
    private var pendingTimestamp: UInt32?
    private var pendingIsKeyframe = false
    private var fragment: Data?
    private var fragmentHeader: UInt8?
    /// Set when a fragment's first packet was missed, so its remainder is discarded rather
    /// than handed to the decoder as a NAL with no beginning.
    private var fragmentBroken = false
    private var lastSequenceNumber: UInt16?

    /// Ceiling on one access unit, after which it is abandoned.
    ///
    /// A camera that never sets the marker bit *and* never changes its timestamp would
    /// otherwise accumulate every NAL it ever sent into one picture that is never flushed -
    /// a slow leak that would take a display weeks to show and look like anything but a
    /// parsing bug. 8 MB is far above a real keyframe at any resolution a kitchen board
    /// would show.
    public static let defaultMaximumAccessUnitBytes = 8 * 1024 * 1024

    /// The ceiling in force for this instance. Injectable so tests can exercise the limit
    /// without pushing megabytes of packets through it.
    public let maximumAccessUnitBytes: Int
    private var pendingBytes = 0

    /// Bytes held in the FU-A reassembly buffer right now. Internal, for tests: abandoning a
    /// doomed NAL early and abandoning it at its closing packet yield the same access units,
    /// so the buffer in between is the only observable difference — and it is the whole point
    /// of the ceiling.
    var fragmentByteCount: Int { fragment?.count ?? 0 }

    public init(maximumAccessUnitBytes: Int = H264Depacketizer.defaultMaximumAccessUnitBytes) {
        self.maximumAccessUnitBytes = maximumAccessUnitBytes
    }

    /// Feeds one RTP packet in; returns any access unit it completed.
    public func handle(_ packet: RTPPacket) -> AccessUnit? {
        var completed: AccessUnit?

        // A timestamp change means the previous picture is finished. This is checked before
        // the marker bit because cameras are far more consistent about timestamps than about
        // setting the marker.
        if let pendingTimestamp, pendingTimestamp != packet.timestamp {
            if !pending.isEmpty { completed = flush() }
            // A NAL still being reassembled when the picture changes can never be completed:
            // the rest of its packets belonged to a frame that has already gone. This sits
            // outside the `pending` test above because a picture consisting of one fragmented
            // IDR — the usual shape of a keyframe — leaves `pending` empty until the fragment
            // closes, so the flush path alone would never see it.
            if fragment != nil { dropFragment() }
        }

        detectLoss(packet.sequenceNumber)
        lastSequenceNumber = packet.sequenceNumber
        pendingTimestamp = packet.timestamp

        guard let first = packet.payload.first else { return completed }
        let type = first & 0x1F

        switch type {
        case 1...23:
            append(packet.payload)
        case 24:
            appendSTAPA(packet.payload)
        case 28:
            appendFUA(packet.payload)
        default:
            // 25-27 (MTAP/STAP-B) are legal but effectively unused by cameras, and 29 (FU-B)
            // only appears in interleaved mode, which we never request. Dropping them is
            // better than guessing at a layout we cannot test.
            break
        }

        if packet.marker, completed == nil, !pending.isEmpty {
            completed = flush()
        }
        return completed
    }

    /// Drops any half-assembled state. Called on reconnect so a stream never resumes by
    /// gluing the tail of an old frame onto the head of a new one.
    public func reset() {
        pending = []
        pendingBytes = 0
        pendingTimestamp = nil
        pendingIsKeyframe = false
        fragment = nil
        fragmentHeader = nil
        fragmentBroken = false
        lastSequenceNumber = nil
    }

    private func detectLoss(_ sequenceNumber: UInt16) {
        guard let last = lastSequenceNumber else { return }
        // &+ so the comparison stays correct across the 16-bit wrap, which happens every
        // ~65k packets — about every 20 minutes on a busy stream, so it is not a rare path.
        if sequenceNumber != last &+ 1 {
            // A gap mid-fragment means the NAL cannot be completed. Keeping it would hand
            // the decoder a truncated slice, which produces a frame of garbage rather than
            // a dropped frame.
            if fragment != nil { fragmentBroken = true }
        }
    }

    /// Abandons the NAL being reassembled and marks the slot broken, so the rest of its
    /// packets are recognised as orphans and dropped. The next packet with the start bit set
    /// begins cleanly.
    private func dropFragment() {
        fragment = nil
        fragmentHeader = nil
        fragmentBroken = true
    }

    private func append(_ nal: Data) {
        guard let first = nal.first else { return }
        let type = first & 0x1F
        switch type {
        case Self.sequenceParameterSet: sps = nal
        case Self.pictureParameterSet: pps = nal
        case 5: pendingIsKeyframe = true
        default: break
        }
        // Parameter sets are latched above and also passed through: VideoToolbox takes them
        // via the format description, and repeating them inside the sample buffer is
        // harmless, while dropping them would lose an in-band update.
        guard pendingBytes + nal.count <= maximumAccessUnitBytes else {
            // Abandon the picture rather than the stream: the next timestamp change starts
            // a clean one, and the camera repeats its parameter sets at every keyframe.
            pending = []
            pendingBytes = 0
            pendingIsKeyframe = false
            return
        }
        pending.append(nal)
        pendingBytes += nal.count
    }

    private func appendSTAPA(_ payload: Data) {
        var index = payload.startIndex + 1      // skip the STAP-A header byte
        while index + 2 <= payload.endIndex {
            let size = Int(payload[index]) << 8 | Int(payload[index + 1])
            index += 2
            guard size > 0, index + size <= payload.endIndex else { return }
            append(Data(payload[index..<(index + size)]))
            index += size
        }
    }

    private func appendFUA(_ payload: Data) {
        guard payload.count >= 2 else { return }
        let indicator = payload[payload.startIndex]
        let header = payload[payload.startIndex + 1]
        let start = (header & 0x80) != 0
        let end = (header & 0x40) != 0
        let nalType = header & 0x1F
        let body = payload[(payload.startIndex + 2)...]

        if start {
            // Rebuild the original NAL header: F and NRI from the indicator, type from the
            // FU header. Taking the type from the indicator instead yields 28 — a NAL type
            // that means nothing to a decoder.
            fragmentHeader = (indicator & 0xE0) | nalType
            fragment = Data([fragmentHeader!]) + body
            fragmentBroken = false
            return
        }

        guard let current = fragment else {
            // Joined mid-fragment, or its start was lost. Nothing useful can be built.
            fragmentBroken = true
            return
        }

        if fragmentBroken {
            // `detectLoss` saw a gap inside this NAL, so it can never be handed to the
            // decoder. Keeping the bytes only costs memory until the closing packet arrives
            // — and on a camera that never sends one, costs it forever.
            dropFragment()
        } else if current.count + body.count > maximumAccessUnitBytes {
            // A camera that sets the start bit and never the end bit would otherwise grow
            // this buffer without limit. The ceiling is the one an access unit already gets:
            // a single NAL cannot legitimately exceed a whole picture.
            dropFragment()
        } else {
            fragment?.append(contentsOf: body)
        }

        if end {
            defer { fragment = nil; fragmentHeader = nil; fragmentBroken = false }
            guard !fragmentBroken, let completed = fragment else { return }
            append(completed)
        }
    }

    private func flush() -> AccessUnit? {
        defer {
            pending = []
            pendingBytes = 0
            pendingIsKeyframe = false
            // Same reasoning as the timestamp check in `handle`, for the marker-bit route.
            if fragment != nil { dropFragment() }
        }
        guard !pending.isEmpty, let timestamp = pendingTimestamp else { return nil }

        var avcc = Data()
        for nal in pending {
            var length = UInt32(nal.count).bigEndian
            withUnsafeBytes(of: &length) { avcc.append(contentsOf: $0) }
            avcc.append(nal)
        }
        return AccessUnit(avcc: avcc, timestamp: timestamp, isKeyframe: pendingIsKeyframe)
    }
}
