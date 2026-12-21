import Foundation

/// An RTP packet header (RFC 3550, section 5.1) plus its payload.
///
/// Only the fields a video client acts on are surfaced. The extension header and CSRC list
/// are parsed far enough to skip them correctly — getting that arithmetic wrong shifts the
/// payload by a few bytes, which does not throw but produces a stream the decoder rejects
/// one frame at a time.
public struct RTPPacket: Equatable, Sendable {
    public let payloadType: UInt8
    public let sequenceNumber: UInt16
    public let timestamp: UInt32
    /// For video, set on the last packet of an access unit.
    public let marker: Bool
    public let payload: Data

    public init?(_ data: Data) {
        guard data.count >= 12 else { return nil }
        let bytes = [UInt8](data)

        guard (bytes[0] >> 6) == 2 else { return nil }   // version must be 2
        let hasPadding = (bytes[0] & 0x20) != 0
        let hasExtension = (bytes[0] & 0x10) != 0
        let csrcCount = Int(bytes[0] & 0x0F)

        marker = (bytes[1] & 0x80) != 0
        payloadType = bytes[1] & 0x7F
        sequenceNumber = UInt16(bytes[2]) << 8 | UInt16(bytes[3])
        timestamp = UInt32(bytes[4]) << 24 | UInt32(bytes[5]) << 16
                  | UInt32(bytes[6]) << 8  | UInt32(bytes[7])

        var offset = 12 + csrcCount * 4
        guard bytes.count >= offset else { return nil }

        if hasExtension {
            // 4-byte extension header: 2 bytes profile, 2 bytes length in 32-bit words.
            guard bytes.count >= offset + 4 else { return nil }
            let words = Int(bytes[offset + 2]) << 8 | Int(bytes[offset + 3])
            offset += 4 + words * 4
            guard bytes.count >= offset else { return nil }
        }

        var end = bytes.count
        if hasPadding {
            // The final byte counts the padding, itself included.
            guard let padding = bytes.last, padding > 0, end - Int(padding) >= offset else {
                return nil
            }
            end -= Int(padding)
        }

        guard offset <= end else { return nil }
        payload = Data(bytes[offset..<end])
    }
}

/// Splits the `$`-framed interleaved stream that carries RTP over the RTSP TCP connection
/// (RFC 2326, section 10.12).
///
/// Interleaving is used rather than separate UDP sockets on purpose. UDP needs two ports per
/// track, falls foul of any firewall between the board and the camera, and loses packets
/// silently; one TCP connection either works or reports why. For a camera on the same LAN as
/// the display, the latency cost is irrelevant.
public enum RTSPInterleavedFrame {
    public static let magic: UInt8 = 0x24  // '$'

    public struct Frame: Equatable, Sendable {
        public let channel: UInt8
        public let payload: Data
    }

    /// Reads one frame from the front of `buffer`.
    ///
    /// Returns nil when the buffer does not hold a complete frame yet. The caller keeps the
    /// remainder: RTSP responses and media frames share this byte stream, so whoever reads
    /// it must be able to tell "not yet" from "not mine".
    public static func parse(_ buffer: Data) -> (frame: Frame, consumed: Int)? {
        guard buffer.count >= 4 else { return nil }
        let start = buffer.startIndex
        guard buffer[start] == magic else { return nil }

        let channel = buffer[start + 1]
        let length = Int(buffer[start + 2]) << 8 | Int(buffer[start + 3])
        guard buffer.count >= 4 + length else { return nil }

        let payload = buffer[(start + 4)..<(start + 4 + length)]
        return (Frame(channel: channel, payload: Data(payload)), 4 + length)
    }
}
