import Foundation

/// Reconciling a stored calendar choice against the calendars a Mac actually has.
///
/// `EKCalendar.calendarIdentifier` is local to the device that issued it. A `settings.json`
/// copied between Macs — which this project deliberately supports, since the file is kept
/// free of credentials precisely so it can be — therefore arrives carrying a selection of
/// identifiers that mean nothing on the new machine. Those identifiers match no calendar,
/// are silently filtered out, and the board shows a fraction of what was chosen.
///
/// The same thing happens without ever moving the file: re-adding an account rebuilds the
/// local calendar database and reissues every identifier, so a selection made before that
/// point points at nothing afterwards.
///
/// The failure is invisible in exactly the wrong way: the calendars that do resolve keep
/// working, so the board looks healthy while quietly omitting most of the events. It
/// surfaces as "an event I added isn't showing up", which is indistinguishable from a sync
/// problem until someone counts the identifiers.
///
/// Storing the calendar's *name* alongside its identifier is what makes the failure
/// recoverable: see `CalendarPin` and `resolve(pins:available:)`.
public enum CalendarSelection {
    /// Chosen identifiers that match no calendar on this Mac.
    public static func unresolved(selected: Set<String>?, available: Set<String>) -> [String] {
        guard let selected else { return [] }          // nil means "all", nothing to resolve
        return selected.subtracting(available).sorted()
    }

    /// The selection with the unresolvable identifiers dropped.
    ///
    /// Returns `nil` — "every calendar" — when pruning would leave nothing. An empty set is
    /// a meaningful choice elsewhere in this integration ("show nothing"), and silently
    /// turning a selection that was simply from another Mac into a deliberate blackout is
    /// the worse of the two readings.
    public static func pruned(selected: Set<String>?, available: Set<String>) -> Set<String>? {
        guard let selected else { return nil }
        let kept = selected.intersection(available)
        return kept.isEmpty ? nil : kept
    }

    /// Whether the stored choice looks like it came from a different Mac.
    ///
    /// Requires `available` to be non-empty: before calendar access is granted there are no
    /// local calendars to match against, and every identifier would look foreign.
    public static func looksForeign(selected: Set<String>?, available: Set<String>) -> Bool {
        guard !available.isEmpty, let selected, !selected.isEmpty else { return false }
        return !unresolved(selected: selected, available: available).isEmpty
    }

    // MARK: Storage

    /// `id|name|source` — one entry per calendar, name and source percent-encoded.
    ///
    /// Reading tolerates a bare `id` with no `|`, which is every selection written before
    /// this format existed. Those still match by id; they simply cannot be healed, because
    /// there is no name to match on once the identifier stops resolving.
    public static func format(_ pins: [CalendarPin]) -> String {
        pins.map { pin -> String in
            guard let name = pin.name, let encodedName = encode(name) else { return pin.id }
            guard let source = pin.source, let encodedSource = encode(source) else {
                return "\(pin.id)|\(encodedName)"
            }
            return "\(pin.id)|\(encodedName)|\(encodedSource)"
        }
        .joined(separator: ",")
    }

    public static func parse(_ raw: String) -> [CalendarPin] {
        raw.split(separator: ",").compactMap { field -> CalendarPin? in
            let entry = field.trimmingCharacters(in: .whitespaces)
            guard !entry.isEmpty else { return nil }
            let parts = entry.split(separator: "|", maxSplits: 2, omittingEmptySubsequences: false)
            let id = parts[0].trimmingCharacters(in: .whitespaces)
            guard !id.isEmpty else { return nil }
            return CalendarPin(id: id,
                               name: parts.count > 1 ? decode(parts[1]) : nil,
                               source: parts.count > 2 ? decode(parts[2]) : nil)
        }
    }

    /// Only characters that cannot be confused with this format's own punctuation survive
    /// unescaped, so a calendar named "Work | Home, etc." round-trips.
    private static let fieldAllowed: CharacterSet = {
        var set = CharacterSet.alphanumerics
        set.insert(charactersIn: " -_.")
        return set
    }()

    private static func encode(_ value: String) -> String? {
        value.addingPercentEncoding(withAllowedCharacters: fieldAllowed)
    }

    private static func decode(_ value: Substring) -> String? {
        let raw = String(value)
        let decoded = raw.removingPercentEncoding ?? raw
        return decoded.isEmpty ? nil : decoded
    }

    // MARK: Resolution

    /// Match pins against the calendars that exist, by identifier first and then by name.
    ///
    /// Unlike cameras, calendar names are routinely duplicated — a Mac with three accounts
    /// has three "Holidays in United States", and an account's own calendar is named after
    /// the address that owns it. Healing therefore matches on name *and* account source,
    /// and falls back to name alone only when exactly one calendar carries that name. An
    /// ambiguous match heals nothing: silently pointing the board at the wrong account's
    /// calendar of the same name is worse than leaving the choice visibly unresolved.
    ///
    /// Name matching only considers calendars no pin has already claimed by identifier, so
    /// a pin whose identifier moved cannot steal a calendar another pin still points at.
    public static func resolve(pins: [CalendarPin], available: [CalendarRef]) -> Resolution {
        guard !pins.isEmpty else {
            return Resolution(ids: [], pins: pins, didHeal: false)
        }

        var byID: [String: CalendarRef] = [:]
        for ref in available where byID[ref.id] == nil { byID[ref.id] = ref }
        // Calendars spoken for by an exact id match, reserved before any name matching.
        var claimed = Set(pins.compactMap { byID[$0.id]?.id })

        var ids: [String] = []
        var healed: [CalendarPin] = []
        var didHeal = false

        for pin in pins {
            if let ref = byID[pin.id] {
                ids.append(ref.id)
                healed.append(CalendarPin(id: ref.id, name: ref.name, source: ref.source))
                // A renamed calendar still matches by id; refresh the stored name so the
                // next rebuild has an accurate one to fall back on.
                if pin.name != ref.name || pin.source != ref.source { didHeal = true }
                continue
            }

            if let wanted = pin.name,
               let ref = uniqueMatch(name: wanted,
                                     source: pin.source,
                                     available: available,
                                     claimed: claimed) {
                claimed.insert(ref.id)
                ids.append(ref.id)
                healed.append(CalendarPin(id: ref.id, name: ref.name, source: ref.source))
                didHeal = true
                continue
            }

            // Matched nothing. Keep it: an account signed out today should come back.
            healed.append(pin)
        }

        return Resolution(ids: ids, pins: healed, didHeal: didHeal)
    }

    /// The one unclaimed calendar with this name, preferring an account-source match.
    ///
    /// Returns `nil` when nothing matches *or* when several do, which is what keeps a
    /// duplicate name from healing to an arbitrary account.
    private static func uniqueMatch(name: String,
                                    source: String?,
                                    available: [CalendarRef],
                                    claimed: Set<String>) -> CalendarRef? {
        let candidates = available.filter {
            !claimed.contains($0.id) && $0.name.caseInsensitiveCompare(name) == .orderedSame
        }
        if let source {
            let sameSource = candidates.filter {
                $0.source.caseInsensitiveCompare(source) == .orderedSame
            }
            if sameSource.count == 1 { return sameSource[0] }
            // Several calendars of this name in the same account: nothing to go on.
            if sameSource.count > 1 { return nil }
            // None in that account — the account may have been renamed, so fall through
            // to name alone, which still has to be unambiguous to count.
        }
        return candidates.count == 1 ? candidates[0] : nil
    }

    /// Pins that still match no calendar once name matching has been tried.
    ///
    /// These are the genuinely lost choices — a calendar that was removed, or one whose
    /// identifier moved and whose name is now ambiguous or absent.
    public static func unresolvedPins(pins: [CalendarPin],
                                      available: [CalendarRef]) -> [CalendarPin] {
        let live = Set(available.map(\.id))
        return resolve(pins: pins, available: available).pins.filter { !live.contains($0.id) }
    }
}

/// A stored calendar choice: an identifier plus enough description to find the calendar
/// again after the identifier stops resolving.
public struct CalendarPin: Equatable, Sendable {
    public var id: String
    /// `nil` for a selection written before names were stored.
    public var name: String?
    /// The account the calendar belongs to, used to disambiguate repeated names.
    public var source: String?

    public init(id: String, name: String? = nil, source: String? = nil) {
        self.id = id
        self.name = name
        self.source = source
    }
}

/// A calendar that exists on this Mac, reduced to the fields matching needs.
public struct CalendarRef: Equatable, Sendable {
    public var id: String
    public var name: String
    public var source: String

    public init(id: String, name: String, source: String) {
        self.id = id
        self.name = name
        self.source = source
    }
}

extension CalendarSelection {
    public struct Resolution: Equatable, Sendable {
        /// Identifiers of the calendars to actually read, in pin order.
        public var ids: [String]
        /// The selection to store back, with healed identifiers and refreshed names.
        public var pins: [CalendarPin]
        /// Whether `pins` differs from what was passed in, and so is worth persisting.
        public var didHeal: Bool

        public init(ids: [String], pins: [CalendarPin], didHeal: Bool) {
            self.ids = ids
            self.pins = pins
            self.didHeal = didHeal
        }
    }
}
