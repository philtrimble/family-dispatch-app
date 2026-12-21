import Foundation

/// RTSP request building and response parsing (RFC 2326).
///
/// RTSP is HTTP-shaped but is *not* HTTP, so `URLSession` cannot speak it: the methods are
/// different, responses carry a `CSeq` that must be matched, and the session is a long-lived
/// TCP conversation rather than a request/response exchange. It is simple enough to write
/// out, and doing so keeps the whole camera path dependency-free.
public enum RTSPMethod: String, Sendable {
    case options = "OPTIONS"
    case describe = "DESCRIBE"
    case setup = "SETUP"
    case play = "PLAY"
    case teardown = "TEARDOWN"
    case getParameter = "GET_PARAMETER"
}

/// One parsed RTSP response: status line, headers, and any body the headers declared.
public struct RTSPResponse: Equatable, Sendable {
    public let statusCode: Int
    public let reason: String
    /// Lower-cased header names: RTSP header names are case-insensitive and cameras are
    /// inconsistent about it (`CSeq`, `Cseq` and `CSEQ` all occur in the wild).
    public let headers: [String: String]
    public let body: Data

    public func header(_ name: String) -> String? { headers[name.lowercased()] }

    public var cseq: Int? { header("cseq").flatMap { Int($0.trimmingCharacters(in: .whitespaces)) } }

    /// The session id with any `;timeout=60` parameter stripped — that parameter belongs to
    /// the header, not to the id, and sending it back as part of the id makes some cameras
    /// reject every subsequent request.
    public var sessionID: String? {
        guard let raw = header("session") else { return nil }
        return raw.split(separator: ";").first.map {
            $0.trimmingCharacters(in: .whitespaces)
        }
    }

    /// How long the server will keep an idle session, in seconds, if it says.
    public var sessionTimeout: TimeInterval? {
        guard let raw = header("session") else { return nil }
        for part in raw.split(separator: ";") {
            let piece = part.trimmingCharacters(in: .whitespaces)
            if piece.lowercased().hasPrefix("timeout=") {
                return TimeInterval(piece.dropFirst("timeout=".count))
            }
        }
        return nil
    }

    /// The `WWW-Authenticate` challenge, if the server demanded credentials.
    public var authenticateChallenge: String? { header("www-authenticate") }
}

public enum RTSPParseError: Error, Equatable {
    case incomplete
    case malformedStatusLine
}

public enum RTSPMessage {
    /// Builds a request. Header order is not significant in RTSP, but `CSeq` is written
    /// first because it is the one every server echoes and the one worth seeing first in a
    /// packet log.
    public static func request(_ method: RTSPMethod,
                               uri: String,
                               cseq: Int,
                               headers: [(String, String)] = [],
                               body: String = "") -> Data {
        var text = "\(method.rawValue) \(uri) RTSP/1.0\r\n"
        text += "CSeq: \(cseq)\r\n"
        for (name, value) in headers {
            text += "\(name): \(value)\r\n"
        }
        if !body.isEmpty {
            text += "Content-Length: \(body.utf8.count)\r\n"
        }
        text += "\r\n"
        text += body
        return Data(text.utf8)
    }

    /// Parses one response from the front of `buffer`.
    ///
    /// Returns the response and how many bytes it consumed, so the caller can keep the
    /// remainder: an RTSP connection carrying interleaved RTP has responses and media
    /// packets arriving in the same byte stream, and a parser that consumed the whole
    /// buffer would eat the video.
    ///
    /// Throws `.incomplete` when the buffer does not yet hold a whole message, which is the
    /// normal case on a streaming socket rather than an error.
    public static func parseResponse(_ buffer: Data) throws -> (response: RTSPResponse, consumed: Int) {
        guard let headerEnd = range(of: Data("\r\n\r\n".utf8), in: buffer) else {
            throw RTSPParseError.incomplete
        }
        let headerData = buffer[buffer.startIndex..<headerEnd.lowerBound]
        guard let headerText = String(data: headerData, encoding: .utf8) else {
            throw RTSPParseError.malformedStatusLine
        }

        var lines = headerText.components(separatedBy: "\r\n")
        guard !lines.isEmpty else { throw RTSPParseError.malformedStatusLine }
        let statusLine = lines.removeFirst()

        // "RTSP/1.0 200 OK" — the reason phrase may contain spaces, or be absent entirely.
        let statusParts = statusLine.split(separator: " ", maxSplits: 2,
                                           omittingEmptySubsequences: false)
        guard statusParts.count >= 2,
              statusParts[0].uppercased().hasPrefix("RTSP/"),
              let code = Int(statusParts[1]) else {
            throw RTSPParseError.malformedStatusLine
        }
        let reason = statusParts.count > 2 ? String(statusParts[2]) : ""

        var headers: [String: String] = [:]
        for line in lines where !line.isEmpty {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let name = line[line.startIndex..<colon].trimmingCharacters(in: .whitespaces)
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            // Last one wins rather than first: a repeated header in a response is a server
            // bug either way, and the later value is the one a reader of the log would see.
            headers[name.lowercased()] = value
        }

        let bodyStart = headerEnd.upperBound
        let declaredLength = headers["content-length"].flatMap { Int($0) } ?? 0
        let available = buffer.endIndex - bodyStart
        guard available >= declaredLength else { throw RTSPParseError.incomplete }

        let body = buffer[bodyStart..<(bodyStart + declaredLength)]
        let consumed = (bodyStart + declaredLength) - buffer.startIndex
        return (RTSPResponse(statusCode: code,
                             reason: reason,
                             headers: headers,
                             body: Data(body)),
                consumed)
    }

    /// `Data.range(of:)` is available, but it is defined on `Data` and this is called with
    /// slices whose indices do not start at zero. Searching explicitly keeps the returned
    /// range in the slice's own index space, which is what the caller slices with.
    private static func range(of needle: Data, in haystack: Data) -> Range<Data.Index>? {
        guard !needle.isEmpty, haystack.count >= needle.count else { return nil }
        let last = haystack.endIndex - needle.count
        var index = haystack.startIndex
        while index <= last {
            if haystack[index..<(index + needle.count)].elementsEqual(needle) {
                return index..<(index + needle.count)
            }
            index += 1
        }
        return nil
    }
}
