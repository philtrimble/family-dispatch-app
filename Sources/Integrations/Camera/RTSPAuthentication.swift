import CryptoKit
import Foundation

/// Basic and Digest authentication for RTSP (RFC 2617).
///
/// Nearly every IP camera demands one or the other, and which one is not knowable in
/// advance: the camera answers the first request with 401 and a challenge saying what it
/// wants. Digest is overwhelmingly the common case, and it is MD5 in practice — the
/// algorithm is weak, but it is what the devices implement, and the alternative is not
/// talking to the camera at all. Nothing here is used to protect anything of ours; it
/// answers the camera's challenge in the form the camera requires.
public struct RTSPAuthentication: Equatable, Sendable {
    public enum Scheme: Equatable, Sendable {
        case basic
        case digest(realm: String, nonce: String, opaque: String?, qop: String?)
    }

    public let scheme: Scheme

    /// Parses a `WWW-Authenticate` header value.
    ///
    /// Returns nil for a scheme we cannot answer, which the caller reports as an
    /// authentication failure rather than retrying forever.
    public init?(challenge: String) {
        let trimmed = challenge.trimmingCharacters(in: .whitespaces)
        let lower = trimmed.lowercased()

        if lower.hasPrefix("basic") {
            scheme = .basic
            return
        }
        guard lower.hasPrefix("digest") else { return nil }

        let parameters = Self.parameters(in: String(trimmed.dropFirst("digest".count)))
        guard let realm = parameters["realm"], let nonce = parameters["nonce"] else { return nil }
        scheme = .digest(realm: realm,
                         nonce: nonce,
                         opaque: parameters["opaque"],
                         qop: parameters["qop"])
    }

    /// The `Authorization` header value for one request.
    ///
    /// `uri` must be the exact request URI, and `method` the exact method: both are hashed
    /// into the response, so a header built for DESCRIBE cannot be reused for SETUP, and one
    /// built for the base URL cannot be reused for a track URL.
    public func authorization(username: String,
                              password: String,
                              method: String,
                              uri: String,
                              cnonce: String = UUID().uuidString.replacingOccurrences(of: "-", with: ""),
                              nonceCount: Int = 1) -> String {
        switch scheme {
        case .basic:
            let credentials = Data("\(username):\(password)".utf8).base64EncodedString()
            return "Basic \(credentials)"

        case let .digest(realm, nonce, opaque, qop):
            let ha1 = Self.md5("\(username):\(realm):\(password)")
            let ha2 = Self.md5("\(method):\(uri)")

            var fields = [
                "username=\"\(username)\"",
                "realm=\"\(realm)\"",
                "nonce=\"\(nonce)\"",
                "uri=\"\(uri)\"",
            ]
            let response: String
            // qop may arrive as a list ("auth,auth-int"); we implement auth only, and treat
            // anything else as absent rather than computing a response the server will
            // reject in a way that looks like a wrong password.
            let supportsAuthQop = qop?.split(separator: ",")
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .contains("auth") ?? false
            if supportsAuthQop {
                let nc = String(format: "%08x", nonceCount)
                response = Self.md5("\(ha1):\(nonce):\(nc):\(cnonce):auth:\(ha2)")
                fields.append("qop=auth")
                fields.append("nc=\(nc)")
                fields.append("cnonce=\"\(cnonce)\"")
            } else {
                response = Self.md5("\(ha1):\(nonce):\(ha2)")
            }
            fields.append("response=\"\(response)\"")
            if let opaque { fields.append("opaque=\"\(opaque)\"") }
            return "Digest " + fields.joined(separator: ", ")
        }
    }

    /// Splits `realm="x", nonce="y", stale=FALSE` into a dictionary.
    ///
    /// Hand-written rather than a regular expression because values may legitimately contain
    /// commas inside their quotes, which a naive split on "," gets wrong — and a mangled
    /// nonce fails authentication in a way that reads exactly like bad credentials.
    static func parameters(in text: String) -> [String: String] {
        var result: [String: String] = [:]
        var name = ""
        var value = ""
        var inValue = false
        var inQuotes = false

        func commit() {
            let key = name.trimmingCharacters(in: .whitespaces).lowercased()
            if !key.isEmpty {
                result[key] = value.trimmingCharacters(in: .whitespaces)
            }
            name = ""; value = ""; inValue = false
        }

        for character in text {
            if inQuotes {
                if character == "\"" { inQuotes = false } else { value.append(character) }
                continue
            }
            switch character {
            case "\"" where inValue:
                inQuotes = true
            case "=" where !inValue:
                inValue = true
            case ",":
                commit()
            default:
                if inValue { value.append(character) } else { name.append(character) }
            }
        }
        commit()
        return result
    }

    /// MD5 is required by the Digest scheme the cameras implement; it is not a security
    /// choice of ours. `Insecure` is exactly the right name for it.
    static func md5(_ text: String) -> String {
        Insecure.MD5.hash(data: Data(text.utf8))
            .map { String(format: "%02x", $0) }
            .joined()
    }
}
