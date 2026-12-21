import Foundation

/// Picks one value out of a decoded JSON document using a dotted path.
///
/// `main.temp`, `results[0].name`, `[2].id` — the subset of JSONPath that people actually
/// type. Deliberately not a full JSONPath implementation: filters and wildcards would need
/// a real expression parser, and every one of them would be a way to write a path that
/// silently matches nothing on a wall display nobody is watching.
public enum JSONValueSelector {
    public enum Step: Equatable, Sendable {
        case key(String)
        case index(Int)
    }

    /// Splits a path into steps. An empty path means "the document itself", which is the
    /// right answer for an endpoint that returns a bare number or string.
    public static func parse(_ path: String) -> [Step] {
        var steps: [Step] = []
        var current = ""

        func flushKey() {
            if !current.isEmpty {
                steps.append(.key(current))
                current = ""
            }
        }

        var index = path.startIndex
        while index < path.endIndex {
            let character = path[index]
            switch character {
            case ".":
                flushKey()
            case "[":
                flushKey()
                var digits = ""
                var cursor = path.index(after: index)
                while cursor < path.endIndex, path[cursor] != "]" {
                    digits.append(path[cursor])
                    cursor = path.index(after: cursor)
                }
                // A malformed subscript is dropped rather than guessed at: "items[x]" has no
                // sensible interpretation, and inventing one hides the typo.
                if let number = Int(digits.trimmingCharacters(in: .whitespaces)) {
                    steps.append(.index(number))
                }
                index = cursor < path.endIndex ? cursor : path.index(before: path.endIndex)
            default:
                current.append(character)
            }
            index = path.index(after: index)
        }
        flushKey()
        return steps
    }

    /// Walks `json` along `path`. Returns nil when any step does not match, which the tile
    /// shows as a "not found" rather than as a blank.
    public static func value(in json: Any, at path: String) -> Any? {
        var node: Any? = json
        for step in parse(path) {
            switch step {
            case let .key(name):
                guard let dictionary = node as? [String: Any] else { return nil }
                node = dictionary[name]
            case let .index(position):
                guard let array = node as? [Any], array.indices.contains(position) else {
                    return nil
                }
                node = array[position]
            }
            if node == nil { return nil }
        }
        return node
    }

    /// Renders a selected value as the short string a tile shows.
    ///
    /// Numbers are the interesting case: `JSONSerialization` hands back `NSNumber`, and the
    /// default description of a whole number read from JSON is "23" but of a bool is "1" —
    /// so booleans are special-cased before anything else, or a true/false sensor reads as
    /// a number on the board.
    public static func display(_ value: Any?, decimals: Int?) -> String? {
        guard let value, !(value is NSNull) else { return nil }

        if let number = value as? NSNumber {
            if CFGetTypeID(number) == CFBooleanGetTypeID() {
                return number.boolValue ? "Yes" : "No"
            }
            if let decimals {
                return String(format: "%.\(decimals)f", number.doubleValue)
            }
            // Drop a trailing ".0" so an integer-valued double reads as an integer.
            let double = number.doubleValue
            if double == double.rounded(), abs(double) < 1e15 {
                return String(Int64(double))
            }
            return String(double)
        }
        if let text = value as? String { return text }
        if let array = value as? [Any] { return "\(array.count) items" }
        if value is [String: Any] { return nil }
        return String(describing: value)
    }
}
