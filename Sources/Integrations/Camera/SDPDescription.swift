import Foundation

/// The parts of an SDP session description (RFC 4566) an RTSP video client needs.
///
/// Only the video track matters here, and only four things about it: where to SETUP, which
/// RTP payload type carries it, and the SPS/PPS the decoder needs before it can make sense
/// of a single frame. Cameras emit a great deal else — audio tracks, ONVIF metadata tracks,
/// vendor attributes — which is skipped rather than rejected.
public struct SDPMedia: Equatable, Sendable {
    public enum Kind: String, Sendable { case video, audio, application }

    public let kind: Kind
    public let payloadType: Int
    /// e.g. "H264", "H265", "JPEG". Upper-cased, because cameras disagree on case.
    public let encoding: String?
    public let clockRate: Int?
    /// The `a=control:` value: either a full URL or a suffix to append to the base.
    public let control: String?
    /// `sprop-parameter-sets`, already base64-decoded into individual NAL units.
    public let parameterSets: [Data]
}

public struct SDPDescription: Equatable, Sendable {
    public let media: [SDPMedia]
    /// Session-level `a=control:`, used as the base when a track's control is relative.
    public let sessionControl: String?

    public var video: SDPMedia? { media.first { $0.kind == .video } }

    /// Resolves a track's control value against the request URL.
    ///
    /// Three shapes occur in practice and all three are common enough that guessing wrong
    /// breaks a whole class of camera: an absolute `rtsp://` URL, `*` meaning "the request
    /// URL itself", and a relative suffix like `trackID=0`. The slash handling matters —
    /// joining "rtsp://host/live" with "trackID=0" must not produce "rtsp://host/livetrackID=0".
    public static func resolve(control: String?, against base: String) -> String {
        guard let control, !control.isEmpty, control != "*" else { return base }
        if control.lowercased().hasPrefix("rtsp://") || control.lowercased().hasPrefix("rtsps://") {
            return control
        }
        if base.hasSuffix("/") { return base + control }
        return base + "/" + control
    }

    public static func parse(_ text: String) -> SDPDescription {
        var sessionControl: String?
        var media: [SDPMedia] = []

        // Per-track state, flushed when the next m= line or the end of the document arrives.
        var kind: SDPMedia.Kind?
        var payloadType: Int?
        var encoding: String?
        var clockRate: Int?
        var control: String?
        var parameterSets: [Data] = []
        var sawMedia = false

        func flush() {
            guard let kind, let payloadType else { return }
            media.append(SDPMedia(kind: kind,
                                  payloadType: payloadType,
                                  encoding: encoding,
                                  clockRate: clockRate,
                                  control: control,
                                  parameterSets: parameterSets))
        }

        // SDP is defined with CRLF line endings but plenty of cameras send bare LF.
        let lines = text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        for raw in lines {
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard line.count > 2, line.dropFirst().first == "=" else { continue }
            let kindChar = line.first!
            let value = String(line.dropFirst(2))

            switch kindChar {
            case "m":
                if sawMedia { flush() }
                sawMedia = true
                kind = nil; payloadType = nil; encoding = nil
                clockRate = nil; control = nil; parameterSets = []

                // "m=video 0 RTP/AVP 96"
                let parts = value.split(separator: " ")
                guard parts.count >= 4 else { continue }
                kind = SDPMedia.Kind(rawValue: String(parts[0]).lowercased())
                payloadType = Int(parts[3])

            case "a":
                if value.lowercased().hasPrefix("control:") {
                    control = String(value.dropFirst("control:".count))
                        .trimmingCharacters(in: .whitespaces)
                    if !sawMedia { sessionControl = control; control = nil }
                } else if value.lowercased().hasPrefix("rtpmap:") {
                    // "a=rtpmap:96 H264/90000"
                    let body = value.dropFirst("rtpmap:".count)
                    let parts = body.split(separator: " ")
                    guard parts.count >= 2 else { continue }
                    let codec = parts[1].split(separator: "/")
                    encoding = codec.first.map { String($0).uppercased() }
                    if codec.count > 1 { clockRate = Int(codec[1]) }
                } else if value.lowercased().hasPrefix("fmtp:") {
                    parameterSets = Self.parameterSets(fromFmtp: String(value.dropFirst("fmtp:".count)))
                }

            default:
                continue
            }
        }
        if sawMedia { flush() }

        return SDPDescription(media: media, sessionControl: sessionControl)
    }

    /// Pulls `sprop-parameter-sets=<base64>,<base64>` out of an fmtp line.
    ///
    /// The comma separates the parameter sets from each other, while the semicolon separates
    /// fmtp parameters — getting those two the wrong way round yields SPS data with a PPS
    /// glued to its tail, which VideoToolbox rejects with a format error that says nothing
    /// about why.
    static func parameterSets(fromFmtp fmtp: String) -> [Data] {
        for parameter in fmtp.split(separator: ";") {
            let piece = parameter.trimmingCharacters(in: .whitespaces)
            guard piece.lowercased().hasPrefix("sprop-parameter-sets=") else { continue }
            let value = piece.dropFirst("sprop-parameter-sets=".count)
            return value.split(separator: ",").compactMap {
                Data(base64Encoded: String($0).trimmingCharacters(in: .whitespaces))
            }
        }
        return []
    }
}

extension String {
    /// nil for an empty string, so `?? fallback` reads as "use the fallback when absent".
    var nonEmpty: String? { isEmpty ? nil : self }
}
