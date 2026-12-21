import Foundation

/// A permissive JSON value used to decode Home Assistant entity `attributes`, whose values
/// can be any of String / Int / Double / Bool / null / nested array / nested object. Home
/// Assistant is loosely typed here (a `friendly_name` is a string, `brightness` an int,
/// `temperature` a double, `is_on`-style flags a bool), so we keep the raw shape and expose
/// convenience accessors instead of forcing a single Swift type.
public enum JSONValue: Codable, Equatable, Sendable {
    case string(String)
    case int(Int)
    case double(Double)
    case bool(Bool)
    case null
    case array([JSONValue])
    case object([String: JSONValue])

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
            return
        }
        // Order matters: Bool must be attempted before Int/Double because Foundation bridges
        // JSON booleans through NSNumber and would otherwise decode `true` as `1`.
        if let b = try? container.decode(Bool.self) {
            self = .bool(b)
        } else if let i = try? container.decode(Int.self) {
            self = .int(i)
        } else if let d = try? container.decode(Double.self) {
            self = .double(d)
        } else if let s = try? container.decode(String.self) {
            self = .string(s)
        } else if let arr = try? container.decode([JSONValue].self) {
            self = .array(arr)
        } else if let obj = try? container.decode([String: JSONValue].self) {
            self = .object(obj)
        } else {
            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "Unsupported JSON value")
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .string(let s): try container.encode(s)
        case .int(let i): try container.encode(i)
        case .double(let d): try container.encode(d)
        case .bool(let b): try container.encode(b)
        case .null: try container.encodeNil()
        case .array(let a): try container.encode(a)
        case .object(let o): try container.encode(o)
        }
    }

    // MARK: Convenience accessors

    /// The value as a `String` when it is (or can be cheaply represented as) text.
    public var stringValue: String? {
        switch self {
        case .string(let s): return s
        case .int(let i): return String(i)
        case .double(let d): return String(d)
        case .bool(let b): return b ? "true" : "false"
        case .null, .array, .object: return nil
        }
    }

    public var doubleValue: Double? {
        switch self {
        case .double(let d): return d
        case .int(let i): return Double(i)
        case .string(let s): return Double(s)
        case .bool(let b): return b ? 1 : 0
        default: return nil
        }
    }

    /// A human-readable rendering used when surfacing an attribute directly in the UI.
    public var displayString: String {
        switch self {
        case .string(let s): return s
        case .int(let i): return String(i)
        case .double(let d):
            // Drop a trailing ".0" so 72.0 reads as "72".
            return d == d.rounded() ? String(Int(d)) : String(d)
        case .bool(let b): return b ? "On" : "Off"
        case .null: return ""
        case .array(let a): return a.map(\.displayString).joined(separator: ", ")
        case .object: return ""
        }
    }
}
