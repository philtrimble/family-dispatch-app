import Foundation
import CoreLocation

/// Thin `CLLocationManager` wrapper that vends a one-shot current location via async/await
/// and reports authorization changes back to the owning integration.
///
/// Main-actor isolated, which the previous version only documented rather than declared —
/// leaving it non-isolated made every hand-off from the `@MainActor` `WeatherIntegration`
/// look like a cross-actor send. `CLLocationManager` delivers its callbacks on the run loop
/// the manager was created on, which is the main one here, so the delegate methods are
/// declared `nonisolated` to satisfy the protocol and re-enter via `assumeIsolated`. That
/// asserts the guarantee instead of hopping, so `continuation` is always resumed
/// synchronously from the callback that owns it.
@MainActor
final class WeatherLocationProvider: NSObject, CLLocationManagerDelegate {
    private let manager = CLLocationManager()
    private var continuation: CheckedContinuation<CLLocation, Error>?
    private var timeoutTask: Task<Void, Never>?

    /// How long to wait for a single fix before giving up on it.
    ///
    /// CoreLocation does not promise to answer at all. A Mac has no GPS, so it works out
    /// where it is from the Wi-Fi networks around it; one that is not associated with a
    /// network — a wall-mounted mini living on Ethernet — can have nothing to go on and
    /// simply never call back. The unbounded await this replaces left the weather tile
    /// reading "Loading weather…" indefinitely, surviving any number of restarts, because
    /// a request that never returns and a request that is merely slow look identical.
    static let fixTimeout: TimeInterval = 20

    /// Fired whenever the system authorization status changes (e.g. after the permission
    /// prompt). Delivered on the main actor.
    var onAuthorizationChange: (@MainActor (CLAuthorizationStatus) -> Void)?

    override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyKilometer
    }

    var authorizationStatus: CLAuthorizationStatus {
        manager.authorizationStatus
    }

    /// The last fix the system still remembers, which costs nothing to read.
    ///
    /// Good enough for a board bolted to a wall: it is not going anywhere, so a position
    /// from an hour ago is as correct as one from this second.
    var lastKnownLocation: CLLocation? {
        manager.location
    }

    func requestWhenInUseAuthorization() {
        manager.requestWhenInUseAuthorization()
    }

    /// Requests a single location fix, bounded by `timeout`.
    func requestLocation(timeout: TimeInterval = WeatherLocationProvider.fixTimeout) async throws -> CLLocation {
        // Never leak a request that is still outstanding.
        finish(.failure(CancellationError()))

        return try await withCheckedThrowingContinuation { cont in
            continuation = cont
            timeoutTask = Task { [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
                guard !Task.isCancelled else { return }
                self?.finish(.failure(WeatherLocationError.locationTimedOut))
            }
            manager.requestLocation()
        }
    }

    /// Resume the pending request exactly once, from whichever outcome reaches it first —
    /// a fix, a failure, or the timeout.
    ///
    /// Both halves matter: resuming a continuation twice is a crash, and never resuming it
    /// is the hang this type exists to prevent. Routing every path through here is what
    /// makes "exactly once" a property of the code rather than of each caller.
    private func finish(_ result: Result<CLLocation, Error>) {
        timeoutTask?.cancel()
        timeoutTask = nil
        guard let cont = continuation else { return }
        continuation = nil
        cont.resume(with: result)
    }

    // MARK: CLLocationManagerDelegate

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        MainActor.assumeIsolated {
            if let location = locations.last {
                finish(.success(location))
            } else {
                // An empty update used to `return` without resuming, stranding the caller
                // for ever. Rare, but it is the same indefinite hang by another route.
                finish(.failure(WeatherLocationError.locationUnavailable))
            }
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        MainActor.assumeIsolated {
            finish(.failure(error))
        }
    }

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        // Read the status out here: `CLLocationManager` is not Sendable, so capturing the
        // parameter itself in the main-actor closure would be a cross-actor send. The
        // `CLAuthorizationStatus` it vends is a plain Sendable enum.
        let status = manager.authorizationStatus
        // Now that main-actor isolation is asserted rather than assumed, this no longer
        // needs a `Task` hop to reach `onAuthorizationChange`.
        MainActor.assumeIsolated {
            onAuthorizationChange?(status)
        }
    }
}
