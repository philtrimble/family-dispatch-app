import Foundation

/// Which cameras get asked for a frame on a given tick, and which outstanding requests
/// have waited long enough to give up on.
///
/// Deliberately free of HomeKit, like `CameraGridMetrics`: the real integration cannot be
/// compiled into the test target (HomeKit ships only on the Catalyst slice), and this is
/// the part worth testing. The board fires every enabled camera on a timer, and HomeKit
/// gives no way to cancel a snapshot request and no reply other than a delegate callback
/// that may never come — so the only backpressure available is declining to ask again,
/// and the only recovery is a deadline.
public enum CameraSnapshotScheduling {
    /// Smallest deadline worth using, however fast the board refreshes.
    public static let minimumDeadline: TimeInterval = 15

    /// How long an unanswered request may stand before its camera is asked again.
    ///
    /// Scaled off the refresh period rather than fixed: a two-second board should not wait
    /// half a minute to retry, and a slow one should not give up while a sluggish camera
    /// is still working.
    public static func deadline(refreshSeconds: Double,
                                minimum: TimeInterval = minimumDeadline) -> TimeInterval {
        max(refreshSeconds * 3, minimum)
    }

    /// Outstanding requests that have passed `deadline` and should be released.
    ///
    /// Sorted so the caller's behavior is deterministic; dictionary order is not.
    public static func expired(inFlightSince: [String: Date],
                               now: Date,
                               deadline: TimeInterval) -> [String] {
        inFlightSince
            .filter { now.timeIntervalSince($0.value) > deadline }
            .keys
            .sorted()
    }

    /// The cameras to ask on this tick: every candidate not already awaiting a reply.
    public static func due(candidates: [String], inFlight: Set<String>) -> [String] {
        candidates.filter { !inFlight.contains($0) }.sorted()
    }
}

/// A camera a selection names: its identifier, and the name it had when it was chosen.
///
/// The name is what makes a selection survive. HomeKit accessory identifiers are not the
/// permanent keys they appear to be — a hub migration reissues them — and an id-only
/// selection silently resolves to nothing when that happens. The name is the stable thing
/// a person actually chose; the id is the fast path.
public struct CameraPin: Equatable, Sendable {
    public var id: String
    /// `nil` for a selection written before names were stored. Such a pin can still match
    /// by id, but cannot be healed if its id moves.
    public var name: String?

    public init(id: String, name: String? = nil) {
        self.id = id
        self.name = name
    }
}

/// A camera that currently exists, as the selection logic needs to see it.
public struct CameraRef: Equatable, Sendable {
    public var id: String
    public var name: String

    public init(id: String, name: String) {
        self.id = id
        self.name = name
    }
}

/// Matching a saved camera selection against the cameras that currently exist, including
/// the repair when identifiers have moved underneath it.
///
/// Pulled out of the view and the integration because the interesting case is not "which
/// cameras to draw" but "the saved list resolved to nothing" — which renders as an empty
/// rectangle and reads as broken hardware.
public enum CameraSelection {
    /// The outcome of matching pins against what exists.
    public struct Resolution: Equatable, Sendable {
        /// Camera ids to show, in the order they were pinned.
        public var ids: [String]
        /// The pin list brought up to date: healed ids, refreshed names, and any pin that
        /// matched nothing left untouched so a camera that is merely offline comes back
        /// rather than being forgotten.
        public var pins: [CameraPin]
        /// Whether `pins` differs from the input and is worth writing back.
        public var didHeal: Bool
    }

    // MARK: Storage

    /// Characters kept literal in a stored name. Everything else is percent-encoded, which
    /// is what keeps a camera called "Garage, side" or "A|B" from splitting the record.
    private static let nameAllowed: CharacterSet = {
        var set = CharacterSet.alphanumerics
        set.insert(charactersIn: " -_.")
        return set
    }()

    /// `id|name,id|name` — one entry per camera, name percent-encoded.
    ///
    /// Reading tolerates a bare `id` with no `|`, which is every selection written before
    /// this format existed. Those still match by id; they simply cannot be healed.
    public static func format(_ pins: [CameraPin]) -> String {
        pins.map { pin -> String in
            guard let name = pin.name,
                  let encoded = name.addingPercentEncoding(withAllowedCharacters: nameAllowed)
            else { return pin.id }
            return "\(pin.id)|\(encoded)"
        }
        .joined(separator: ",")
    }

    public static func parse(_ raw: String) -> [CameraPin] {
        raw.split(separator: ",").compactMap { field -> CameraPin? in
            let entry = field.trimmingCharacters(in: .whitespaces)
            guard !entry.isEmpty else { return nil }
            guard let bar = entry.firstIndex(of: "|") else { return CameraPin(id: entry) }
            let id = String(entry[entry.startIndex..<bar]).trimmingCharacters(in: .whitespaces)
            guard !id.isEmpty else { return nil }
            let encoded = String(entry[entry.index(after: bar)...])
            let name = encoded.removingPercentEncoding ?? encoded
            return CameraPin(id: id, name: name.isEmpty ? nil : name)
        }
    }

    // MARK: Resolution

    /// Match pins against what exists, by id first and then by name.
    ///
    /// Name matching only considers cameras no pin has already claimed by id, so a pin
    /// whose id moved cannot steal a camera another pin still points at directly. Two pins
    /// sharing a name resolve in pin order, first served.
    public static func resolve(pins: [CameraPin], available: [CameraRef]) -> Resolution {
        guard !pins.isEmpty else {
            return Resolution(ids: available.map(\.id), pins: pins, didHeal: false)
        }

        var byID: [String: CameraRef] = [:]
        for ref in available where byID[ref.id] == nil { byID[ref.id] = ref }

        // Cameras spoken for by an exact id match, reserved before any name matching so
        // the direct match always wins.
        var claimed = Set(pins.compactMap { byID[$0.id]?.id })

        var ids: [String] = []
        var healed: [CameraPin] = []
        var didHeal = false

        for pin in pins {
            if let ref = byID[pin.id] {
                ids.append(ref.id)
                healed.append(CameraPin(id: ref.id, name: ref.name))
                // A rename is worth storing even though nothing was broken: it keeps the
                // fallback usable the next time identifiers move.
                if pin.name != ref.name { didHeal = true }
                continue
            }

            if let wanted = pin.name,
               let ref = available.first(where: {
                   !claimed.contains($0.id)
                       && $0.name.caseInsensitiveCompare(wanted) == .orderedSame
               }) {
                claimed.insert(ref.id)
                ids.append(ref.id)
                healed.append(CameraPin(id: ref.id, name: ref.name))
                didHeal = true
                continue
            }

            // Matched nothing. Keep it: a camera that is unplugged today should return
            // to its place rather than quietly dropping out of the selection.
            healed.append(pin)
        }

        return Resolution(ids: ids, pins: healed, didHeal: didHeal)
    }

    /// The selection names cameras, cameras exist, and not one of them could be matched —
    /// by id or by name.
    ///
    /// Note the `!available.isEmpty` term: with no cameras at all the right message is
    /// "none paired", which the integration's own status already covers. This state is
    /// specifically "cameras are here, but not the ones this was told to show".
    public static func isStale(pins: [CameraPin], available: [CameraRef]) -> Bool {
        !pins.isEmpty
            && !available.isEmpty
            && resolve(pins: pins, available: available).ids.isEmpty
    }
}

/// When the snapshot loop should be running.
///
/// Stated as plain functions because this rule previously lived implicitly in SwiftUI
/// lifecycle callbacks, where it was both invisible and wrong: the board stopped
/// refreshing whenever anything covered the grid, and nothing guaranteed it started again.
public enum CameraRefreshPolicy {
    /// Whether the loop should stop.
    ///
    /// Only being sent to the background counts. On a Mac the scene goes *inactive*
    /// whenever another window takes focus -- opening Settings, clicking a different app --
    /// and a wall display that stopped refreshing every time it lost focus would be useless.
    public static func shouldPause(isBackgrounded: Bool, isFocused: Bool) -> Bool {
        _ = isFocused // deliberately ignored; see above
        return isBackgrounded
    }

    /// Whether to keep asking HomeKit for snapshot controls it has not handed over yet.
    ///
    /// Having fewer controls than enabled cameras is a state to retry out of, not one to
    /// settle in: the controls appear asynchronously after a home loads, and a loop that
    /// gave up on finding none would never start at all.
    public static func shouldRetryControls(enabledCameras: Int, builtControls: Int) -> Bool {
        enabledCameras > builtControls
    }
}
