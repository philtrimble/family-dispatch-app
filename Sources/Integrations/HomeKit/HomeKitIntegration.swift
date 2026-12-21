import SwiftUI
import Combine
#if canImport(HomeKit)
import HomeKit
#endif

// MARK: - HomeKit-backed implementation
//
// HomeKit's framework only ships on the Mac Catalyst build (and iOS), never on the
// AppKit/native-macOS slice. Everything that touches `HomeKit` therefore lives behind
// `#if canImport(HomeKit)` so this file still parses (and the app still links) on a
// platform where HomeKit is unavailable. The `#else` branch supplies a public surface
// identical to the real one, plus a graceful "unavailable" fallback view.
//
// Design notes:
//   • Pairing happens in Apple's Home app on iPhone — this integration only *consumes*
//     already-paired cameras (`HMAccessory.cameraProfiles`).
//   • HomeKit live streams require a microphone and fail on many Macs, so we DEFAULT to
//     periodic snapshots (`HMCameraSnapshotControl.takeSnapshot()` on a timer). A live
//     view is offered as an opt-in tap action only.

#if canImport(HomeKit)

/// A camera discovered on the local HomeKit network. Holds a reference to the
/// `HMCameraProfile` so we can reach its snapshot/stream controls.
struct CameraModel: Identifiable, Equatable {
    let id: String                 // HMAccessory.uniqueIdentifier.uuidString (stable)
    let name: String
    let profile: HMCameraProfile

    static func == (lhs: CameraModel, rhs: CameraModel) -> Bool {
        lhs.id == rhs.id && lhs.name == rhs.name
    }
}

@MainActor
final class HomeKitIntegration: NSObject, ObservableObject, Integration {
    let id = "homekit"
    let displayName = "HomeKit"

    /// All cameras discovered across every home (unfiltered by selection).
    @Published private(set) var cameras: [CameraModel] = []
    /// Stock stills for screenshot mode, paired with `DemoFixtures.cameraNames` by
    /// position. Empty in every normal launch.
    @Published private(set) var demoFrames: [UIImage] = []
    /// Latest snapshot *source* per camera id. HomeKit does not vend raw image bytes
    /// publicly (see note on `cameraSnapshotControl(_:didTake:error:)`), so we keep the
    /// `HMCameraSnapshot` — an `HMCameraSource` — and render it through `HMCameraView`.
    @Published private(set) var snapshots: [String: HMCameraSnapshot] = [:]
    @Published private(set) var status: IntegrationStatus = .connecting

    /// Every readable service across every home, flattened for the accessory-status tile.
    @Published private(set) var accessories: [AccessoryStatus] = []

    /// The characteristic behind each `AccessoryStatus`, so a delegate callback can be
    /// attributed back to its row without re-walking the home graph.
    private var watched: [String: HMCharacteristic] = [:]

    private let settings: SettingsStore

    private var homeManager: HMHomeManager?
    /// One snapshot control per *enabled* camera, keyed by camera id.
    private var snapshotControls: [String: HMCameraSnapshotControl] = [:]
    /// Reverse lookup so the snapshot delegate can attribute a result to a camera id.
    private var controlOwners: [ObjectIdentifier: String] = [:]
    private var timer: AnyCancellable?

    /// Why a camera currently has no picture, keyed by camera id.
    ///
    /// HomeKit reports snapshot failures once, through a delegate callback, and then
    /// forgets them. Discarding them left a camera that never loads indistinguishable
    /// from one that is merely slow — a spinner forever, with nothing anywhere saying
    /// why. Keeping the reason is what makes that case diagnosable from the board.
    @Published private(set) var snapshotFailures: [String: String] = [:]

    /// Enabled cameras whose `snapshotControl` was nil when the controls were last built.
    @Published private(set) var camerasAwaitingControl: Set<String> = []

    /// Cameras with a `takeSnapshot()` outstanding. HomeKit offers no way to cancel one
    /// and no completion other than the delegate, so the only backpressure available is
    /// to decline to ask again.
    private var inFlight: Set<String> = []
    /// When each outstanding request was issued, so one that never calls back is released
    /// instead of parking its camera permanently.
    private var inFlightSince: [String: Date] = [:]

    /// Re-checks cameras whose snapshot control had not appeared yet.
    private var controlRetry: AnyCancellable?

    private var refreshSeconds: Double = 10

    /// One grid cell as last laid out, so the crop editor can preview the shape it is
    /// actually cropping to.
    ///
    /// A measurement rather than a setting: the cell's shape falls out of the tile's
    /// geometry at render time and is not stored anywhere. Deliberately not persisted —
    /// a stale value from another screen size would make the editor lie.
    @Published private(set) var gridCellSize: CGSize?

    /// Called from outside the layout pass; writing a `@Published` during one is the
    /// "Modifying state during view update" warning.
    func recordGridCell(size: CGSize) {
        guard size.width > 1, size.height > 1, gridCellSize != size else { return }
        gridCellSize = size
    }
    private var homesLoaded = false
    private var started = false

    init(settings: SettingsStore) {
        self.settings = settings
        super.init()
    }

    // MARK: Lifecycle

    func start() {
        guard !started else { return }
        started = true
        // Returns before `HMHomeManager` is created, which is what triggers the HomeKit
        // authorization prompt and reads someone's home. The grid draws from `cameraTiles`,
        // so in demo mode it draws stock stills under invented camera names.
        if DemoMode.isActive {
            demoFrames = DemoMode.images(in: "cameras")
            status = demoFrames.isEmpty
                ? .error("No demo camera stills in \(DemoMode.assetsDirectory.path)")
                : .connected
            return
        }
        status = .connecting
        // Creating the manager triggers the authorization prompt (first launch) and,
        // once ready, `homeManagerDidUpdateHomes(_:)` / `homeManager(_:didUpdate:)`.
        let manager = HMHomeManager()
        manager.delegate = self
        homeManager = manager
        evaluateStatus()
    }

    /// The cameras as the grid draws them, independent of where the picture comes from.
    ///
    /// One list for both modes so the grid has a single data path: in a normal launch this
    /// is the enabled HomeKit cameras with their latest snapshot, and in screenshot mode it
    /// is invented names paired with stock stills. Nothing downstream knows the difference,
    /// which is what makes the demo board a picture of the real widget.
    var cameraTiles: [CameraTile] {
        if DemoMode.isActive {
            return zip(DemoFixtures.cameraNames, demoFrames).map { name, image in
                CameraTile(id: "demo.\(name)", name: name, frame: .still(image))
            }
        }
        return enabledCameras.map { camera in
            CameraTile(id: camera.id,
                       name: camera.name,
                       frame: snapshots[camera.id].map(CameraFrame.homeKit),
                       failure: snapshotFailures[camera.id],
                       awaitingControl: camerasAwaitingControl.contains(camera.id),
                       profile: camera.profile)
        }
    }

    /// Stop the snapshot timer because the app has left the screen entirely. Cameras and
    /// snapshots stay cached, so coming back is instant.
    ///
    /// Called when the scene enters the background -- never from a view's `onDisappear`,
    /// which also fires when a sheet merely covers the grid and used to freeze the board.
    func pause() {
        timer?.cancel()
        timer = nil
        controlRetry?.cancel()
        controlRetry = nil
        // Any reply that lands while paused is still accepted, but the slots must not stay
        // held: on resume the grid asks again immediately, and a camera still marked
        // in-flight would sit out until its deadline expired.
        inFlight.removeAll()
        inFlightSince.removeAll()
    }

    // MARK: Selection

    /// The stored selection, or `nil` when nothing is pinned and every camera shows.
    private func selectionPins() -> [CameraPin]? {
        guard let raw = settings.pref(id, "camera_ids") else { return nil }
        let pins = CameraSelection.parse(raw)
        return pins.isEmpty ? nil : pins
    }

    /// What currently exists, in the shape the selection logic needs.
    private var cameraRefs: [CameraRef] {
        cameras.map { CameraRef(id: $0.id, name: $0.name) }
    }

    /// Cameras that should be shown on the board, honoring the selection pref.
    ///
    /// Resolution matches by id and falls back to name, so a selection whose identifiers
    /// were reissued still returns the cameras the user chose.
    var enabledCameras: [CameraModel] {
        guard let pins = selectionPins() else { return cameras }
        let resolved = CameraSelection.resolve(pins: pins, available: cameraRefs)
        var byID: [String: CameraModel] = [:]
        for camera in cameras where byID[camera.id] == nil { byID[camera.id] = camera }
        return resolved.ids.compactMap { byID[$0] }
    }

    func isEnabled(_ camera: CameraModel) -> Bool {
        guard selectionPins() != nil else { return true } // default: all on
        return enabledCameras.contains { $0.id == camera.id }
    }

    /// Rewrite the stored selection when identifiers have moved under it.
    ///
    /// This is the half of the repair that can actually be persisted: the pref belongs to
    /// the integration, which owns the settings store. A tile's own camera list is handed
    /// to its view by value and cannot be written back from there, so that one is matched
    /// by name on every read instead of being healed once.
    private func healSelectionIfNeeded() {
        guard !cameras.isEmpty, let pins = selectionPins() else { return }
        let resolved = CameraSelection.resolve(pins: pins, available: cameraRefs)
        guard resolved.didHeal else { return }
        settings.setPref(id, "camera_ids", CameraSelection.format(resolved.pins))
    }

    /// Toggle a camera's inclusion and persist. When every camera ends up enabled we
    /// clear the pref so "all" stays the implicit default even as new cameras appear.
    func setEnabled(_ enabled: Bool, for camera: CameraModel) {
        var selected = Set(enabledCameras.map(\.id))
        if enabled { selected.insert(camera.id) } else { selected.remove(camera.id) }

        if selected.count == cameras.count && !cameras.isEmpty {
            settings.setPref(id, "camera_ids", nil)
        } else {
            // Written with names, so this selection survives the next time HomeKit
            // reissues identifiers. Stored in discovery order rather than sorted by id,
            // which keeps the file readable.
            let pins = cameras
                .filter { selected.contains($0.id) }
                .map { CameraPin(id: $0.id, name: $0.name) }
            settings.setPref(id, "camera_ids", CameraSelection.format(pins))
        }
        rebuildSnapshotControls()
        objectWillChange.send()
    }

    // MARK: Snapshot pipeline

    /// Called by the grid widget with its per-tile `refresh_seconds`. Rebuilds the
    /// snapshot controls for the current selection and (re)starts the timer.
    func configureSnapshots(refreshSeconds seconds: Double) {
        refreshSeconds = max(2, seconds) // guard against a pathological 0/negative
        rebuildSnapshotControls()
        restartTimer()
    }

    private func rebuildSnapshotControls() {
        var controls: [String: HMCameraSnapshotControl] = [:]
        var owners: [ObjectIdentifier: String] = [:]
        var awaiting: Set<String> = []
        for camera in enabledCameras {
            guard let control = camera.profile.snapshotControl else {
                // A camera profile can arrive before its snapshot control does. HomeKit
                // posts nothing when one shows up later, so a camera skipped here used
                // to stay dark until the app was relaunched. Remember it and look again.
                awaiting.insert(camera.id)
                continue
            }
            control.delegate = self
            controls[camera.id] = control
            owners[ObjectIdentifier(control)] = camera.id
        }
        snapshotControls = controls
        controlOwners = owners
        camerasAwaitingControl = awaiting
        // Drop state for cameras no longer enabled. A camera still waiting for its
        // control keeps any explanation already recorded for it.
        snapshots = snapshots.filter { controls[$0.key] != nil }
        inFlight = inFlight.filter { controls[$0] != nil }
        inFlightSince = inFlightSince.filter { controls[$0.key] != nil }
        snapshotFailures = snapshotFailures.filter {
            controls[$0.key] != nil || awaiting.contains($0.key)
        }
        scheduleControlRetryIfNeeded()
    }

    /// Poll for snapshot controls that were not ready at build time, and stop as soon as
    /// every enabled camera has one.
    ///
    /// Re-entrant by design: `retryMissingControls` calls back into
    /// `rebuildSnapshotControls`, which calls this again. The `controlRetry == nil` guard
    /// is what keeps that from stacking a second timer on every pass.
    private func scheduleControlRetryIfNeeded() {
        guard !camerasAwaitingControl.isEmpty else {
            controlRetry?.cancel()
            controlRetry = nil
            return
        }
        guard controlRetry == nil else { return }
        controlRetry = Timer.publish(every: 5, on: .main, in: .common)
            .autoconnect()
            .sink { [weak self] _ in self?.retryMissingControls() }
    }

    private func retryMissingControls() {
        let before = Set(snapshotControls.keys)
        rebuildSnapshotControls()
        // Only disturb the timer if a control actually appeared; restarting it otherwise
        // would re-fire every camera every five seconds.
        if Set(snapshotControls.keys) != before { restartTimer() }
    }

    private func restartTimer() {
        timer?.cancel()
        guard !snapshotControls.isEmpty else {
            timer = nil
            // Not a dead end: when cameras exist but HomeKit has not offered their snapshot
            // controls yet, keep asking rather than waiting for some unrelated event to
            // rebuild them.
            scheduleControlRetryIfNeeded()
            return
        }
        takeAllSnapshots() // fire immediately so the grid isn't blank for a full period
        timer = Timer.publish(every: refreshSeconds, on: .main, in: .common)
            .autoconnect()
            .sink { [weak self] _ in self?.takeAllSnapshots() }
    }

    /// How long an outstanding request may go unanswered before its camera is asked again.
    ///
    /// Scaled off the refresh period rather than fixed: a board set to refresh every two
    /// seconds should not wait half a minute to retry, and one set to a slow period should
    /// not give up while a sluggish camera is still working.
    private var inFlightDeadline: TimeInterval {
        CameraSnapshotScheduling.deadline(refreshSeconds: refreshSeconds)
    }

    /// Ask every enabled camera for a frame, skipping any that has not answered yet.
    ///
    /// Without the skip this fired every camera on every tick regardless of whether the
    /// previous round had finished. Nine cameras on a four-second timer, each taking
    /// longer than four seconds to answer — which is ordinary for hub-backed cameras, and
    /// routine just after a reboot — meant requests accumulating faster than HomeKit
    /// could retire them, with no cancellation and no ceiling.
    private func takeAllSnapshots() {
        let now = Date()
        let deadline = inFlightDeadline

        // Release anything that never called back. HomeKit guarantees no reply, so
        // without this one wedged camera would hold its slot forever.
        for cameraID in CameraSnapshotScheduling.expired(inFlightSince: inFlightSince,
                                                         now: now,
                                                         deadline: deadline) {
            inFlight.remove(cameraID)
            inFlightSince[cameraID] = nil
            noteFailure(cameraID, "No response after \(Int(deadline))s.")
        }

        for cameraID in CameraSnapshotScheduling.due(candidates: Array(snapshotControls.keys),
                                                     inFlight: inFlight) {
            guard let control = snapshotControls[cameraID] else { continue }
            inFlight.insert(cameraID)
            inFlightSince[cameraID] = now
            control.takeSnapshot()
        }
    }

    /// Record why a camera's picture is not current.
    ///
    /// The last good frame is deliberately kept. On a wall display a stale driveway is
    /// worth more than a blank rectangle, so the cell goes on showing it and marks it as
    /// not current instead of throwing it away.
    private func noteFailure(_ cameraID: String, _ reason: String) {
        snapshotFailures[cameraID] = reason
    }

    // MARK: Discovery + status

    private func rebuildCameras() {
        guard let homes = homeManager?.homes else { cameras = []; return }
        var found: [CameraModel] = []
        var seen = Set<String>()
        for home in homes {
            for accessory in home.accessories {
                guard let profiles = accessory.cameraProfiles,
                      let profile = profiles.first, !profiles.isEmpty else { continue }
                let cid = accessory.uniqueIdentifier.uuidString
                guard seen.insert(cid).inserted else { continue }
                found.append(CameraModel(id: cid, name: accessory.name, profile: profile))
            }
        }
        cameras = found.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    // MARK: Accessories

    /// Walk every home for services this board can show a state for, subscribe to their
    /// primary characteristic, and publish a flattened snapshot.
    ///
    /// One row per *service*, not per accessory: a single device can be a light and a
    /// switch, and collapsing those would make one of them unreachable in the picker.
    private func rebuildAccessories() {
        guard let homes = homeManager?.homes else {
            accessories = []
            watched = [:]
            return
        }

        var found: [AccessoryStatus] = []
        var characteristics: [String: HMCharacteristic] = [:]

        for home in homes {
            for accessory in home.accessories {
                // Cameras have their own tile; listing them here as "other" would be noise.
                if accessory.cameraProfiles?.isEmpty == false { continue }
                accessory.delegate = self

                for service in accessory.services {
                    let kind = HKAccessoryKind.from(serviceType: service.serviceType)
                    guard kind != .other,
                          let wanted = kind.primaryCharacteristic,
                          let characteristic = service.characteristics
                              .first(where: { $0.characteristicType == wanted })
                    else { continue }

                    let id = "\(accessory.uniqueIdentifier.uuidString):\(service.uniqueIdentifier.uuidString)"
                    characteristics[id] = characteristic
                    found.append(AccessoryStatus(
                        id: id,
                        // A service's own name is the useful one when an accessory has
                        // several; it falls back to the accessory's.
                        name: service.name.isEmpty ? accessory.name : service.name,
                        roomName: accessory.room?.name,
                        kind: kind,
                        isReachable: accessory.isReachable,
                        reading: Self.reading(kind: kind, value: characteristic.value)))

                    // Push updates where the accessory supports them; the read below covers
                    // the initial value and anything that doesn't notify.
                    if characteristic.properties.contains(HMCharacteristicPropertySupportsEventNotification) {
                        characteristic.enableNotification(true) { _ in }
                    }
                    characteristic.readValue { [weak self] error in
                        guard error == nil else { return }
                        Task { @MainActor in self?.refreshReading(for: id) }
                    }
                }
            }
        }

        watched = characteristics
        accessories = found.sorted {
            $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        }
    }

    /// Re-read one row from its cached characteristic.
    private func refreshReading(for id: String) {
        guard let characteristic = watched[id],
              let index = accessories.firstIndex(where: { $0.id == id }) else { return }
        let existing = accessories[index]
        accessories[index] = AccessoryStatus(
            id: existing.id,
            name: existing.name,
            roomName: existing.roomName,
            kind: existing.kind,
            isReachable: characteristic.service?.accessory?.isReachable ?? existing.isReachable,
            reading: Self.reading(kind: existing.kind, value: characteristic.value))
    }

    /// HomeKit hands back `Any?`. Narrow it per kind rather than guessing from the dynamic
    /// type: a lock's state and a dimmer's position are both integers but mean different
    /// things, and only the kind knows which.
    nonisolated static func reading(kind: HKAccessoryKind, value: Any?) -> AccessoryReading {
        guard let value else { return .unknown }
        switch kind {
        case .lightbulb, .outlet, .powerSwitch, .fan:
            if let flag = value as? Bool { return .on(flag) }
            if let number = value as? NSNumber { return .on(number.boolValue) }
        case .motionSensor, .occupancySensor, .leakSensor, .smokeSensor:
            if let flag = value as? Bool { return .on(flag) }
            if let number = value as? NSNumber { return .on(number.intValue != 0) }
        case .lock, .garageDoor, .contactSensor:
            if let number = value as? NSNumber { return .state(number.intValue) }
        case .door, .window, .windowCovering:
            if let number = value as? NSNumber { return .position(number.intValue) }
        case .temperature, .humidity:
            if let number = value as? NSNumber { return .measurement(number.doubleValue) }
        case .other:
            return .unknown
        }
        return .unknown
    }

    private func evaluateStatus() {
        guard let manager = homeManager else { status = .notConfigured; return }
        let auth = manager.authorizationStatus

        // Decision made, and it wasn't "allow" → hard error.
        if auth.contains(.determined) && !auth.contains(.authorized) {
            status = .error("HomeKit access was denied. Enable it in System Settings › Privacy & Security › HomeKit.")
            return
        }
        // Authorization prompt still pending (undetermined).
        if !auth.contains(.determined) {
            status = .notConfigured
            return
        }
        // Authorized but the manager hasn't finished loading homes yet.
        if !homesLoaded {
            status = .connecting
            return
        }
        // Ready.
        if manager.homes.isEmpty || cameras.isEmpty {
            status = .notConfigured
            return
        }
        status = .connected
    }

    // MARK: Widgets

    var descriptors: [WidgetDescriptor] {
        [
            WidgetDescriptor(kind: "homekit.cameraGrid",
                             displayName: "Camera Grid",
                             refreshPolicy: .push,
                             makeConfigView: { [weak self] config in
                guard let self else { return AnyView(EmptyView()) }
                return AnyView(CameraGridConfigView(integration: self, config: config))
            }) { [weak self] config in
                guard let self else { return AnyView(EmptyView()) }
                return AnyView(CameraGridView(integration: self, config: config))
            },
            WidgetDescriptor(kind: "homekit.accessories",
                             displayName: "Home Status",
                             refreshPolicy: .push,
                             makeConfigView: { [weak self] config in
                guard let self else { return AnyView(EmptyView()) }
                return AnyView(AccessoryStatusConfigView(integration: self, config: config))
            }) { [weak self] config in
                guard let self else { return AnyView(EmptyView()) }
                return AnyView(AccessoryStatusView(integration: self, config: config))
            },
        ]
    }

    func makeSettingsView() -> AnyView {
        AnyView(HomeKitCameraSettingsView(integration: self))
    }
}

// MARK: HMHomeManagerDelegate

// HomeKit declares its delegates `nonisolated` but documents delivery on the main queue.
// The callbacks are therefore marked `nonisolated` to satisfy the protocol and re-enter
// the main actor via `assumeIsolated`, which asserts that guarantee rather than hopping
// asynchronously — so the state updates below keep their existing synchronous ordering.
extension HomeKitIntegration: HMHomeManagerDelegate {
    nonisolated func homeManagerDidUpdateHomes(_ manager: HMHomeManager) {
        MainActor.assumeIsolated {
            homesLoaded = true
            observeHomes()
            rebuildEverything()
        }
    }

    nonisolated func homeManager(_ manager: HMHomeManager, didUpdate status: HMHomeManagerAuthorizationStatus) {
        MainActor.assumeIsolated {
            evaluateStatus()
        }
    }
}

// MARK: HMHomeDelegate

/// A home's accessories do not necessarily arrive with the home. On a Mac that has just
/// been signed in, HomeKit publishes the homes as soon as it has them and fills in the
/// accessories as iCloud catches up — so `homeManagerDidUpdateHomes` can fire against an
/// empty accessory list. Without a home-level delegate that first pass was the only rebuild
/// that ever ran, and the board showed no devices until it was relaunched.
///
/// Same `nonisolated` + `assumeIsolated` shape as the other HomeKit delegates.
extension HomeKitIntegration: HMHomeDelegate {
    nonisolated func home(_ home: HMHome, didAdd accessory: HMAccessory) {
        MainActor.assumeIsolated { rebuildEverything() }
    }

    nonisolated func home(_ home: HMHome, didRemove accessory: HMAccessory) {
        MainActor.assumeIsolated { rebuildEverything() }
    }

    /// Delegates are assigned per home, and the set of homes can itself change.
    fileprivate func observeHomes() {
        for home in homeManager?.homes ?? [] {
            home.delegate = self
        }
    }

    fileprivate func rebuildEverything() {
        rebuildCameras()
        // Before anything reads the selection: if identifiers moved, repair the stored
        // list now so the fix outlives this launch.
        healSelectionIfNeeded()
        rebuildAccessories()
        rebuildSnapshotControls()
        restartTimer()
        evaluateStatus()
    }
}

// MARK: HMAccessoryDelegate

/// Live accessory updates. Same `nonisolated` + `assumeIsolated` shape as the other
/// HomeKit delegates: the protocol is not isolated, but HomeKit delivers on the main queue.
extension HomeKitIntegration: HMAccessoryDelegate {
    nonisolated func accessory(_ accessory: HMAccessory,
                               service: HMService,
                               didUpdateValueFor characteristic: HMCharacteristic) {
        let id = "\(accessory.uniqueIdentifier.uuidString):\(service.uniqueIdentifier.uuidString)"
        MainActor.assumeIsolated {
            refreshReading(for: id)
        }
    }

    nonisolated func accessoryDidUpdateReachability(_ accessory: HMAccessory) {
        MainActor.assumeIsolated {
            // Reachability lives on the accessory, so every row it owns has to be refreshed.
            for status in accessories where status.id.hasPrefix(accessory.uniqueIdentifier.uuidString) {
                refreshReading(for: status.id)
            }
        }
    }

    nonisolated func accessoryDidUpdateServices(_ accessory: HMAccessory) {
        MainActor.assumeIsolated { rebuildAccessories() }
    }
}

// MARK: HMCameraSnapshotControlDelegate

extension HomeKitIntegration: HMCameraSnapshotControlDelegate {
    nonisolated func cameraSnapshotControl(_ cameraSnapshotControl: HMCameraSnapshotControl,
                                           didTake snapshot: HMCameraSnapshot?,
                                           error: Error?) {
        // HomeKit hands back an `HMCameraSnapshot` (an `HMCameraSource`), NOT raw bytes —
        // there is no public `UIImage`/`Data` accessor on it. The supported way to display
        // it is to bind the source into an `HMCameraView` (see HomeKitCameraSnapshotView).
        MainActor.assumeIsolated {
            guard let cameraID = controlOwners[ObjectIdentifier(cameraSnapshotControl)] else { return }

            // Release the slot first and unconditionally: an early return that skipped
            // this would leave the camera permanently "in flight" and never asked again.
            inFlight.remove(cameraID)
            inFlightSince[cameraID] = nil

            if let error {
                noteFailure(cameraID, HomeKitIntegration.describe(error))
                return
            }
            guard let snapshot else {
                noteFailure(cameraID, "HomeKit reported success but returned no image.")
                return
            }
            snapshotFailures[cameraID] = nil
            snapshots[cameraID] = snapshot
        }
    }

    /// A short reason fit for a camera cell on a wall display.
    ///
    /// `localizedDescription` for an `HMError` is often the bare "The operation couldn't be
    /// completed", which says nothing. The cases named here are the ones that actually
    /// show up for snapshots, and each implies a different fix.
    nonisolated static func describe(_ error: Error) -> String {
        let ns = error as NSError
        guard ns.domain == HMErrorDomain, let code = HMError.Code(rawValue: ns.code) else {
            return error.localizedDescription
        }
        switch code {
        case .accessoryNotReachable, .communicationFailure:
            return "Camera unreachable."
        case .accessoryPoweredOff:
            return "Camera powered off."
        case .operationTimedOut:
            return "Timed out."
        case .insufficientPrivileges, .accessDenied, .homeAccessNotAuthorized:
            return "Not permitted to read this camera."
        case .accessoryIsBusy, .operationInProgress:
            return "Camera busy."
        default:
            return error.localizedDescription
        }
    }

    nonisolated func cameraSnapshotControlDidUpdateMostRecentSnapshot(_ cameraSnapshotControl: HMCameraSnapshotControl) {
        MainActor.assumeIsolated {
            guard let cameraID = controlOwners[ObjectIdentifier(cameraSnapshotControl)],
                  let snapshot = cameraSnapshotControl.mostRecentSnapshot else { return }
            // A frame arriving by any route means the camera is answering again.
            inFlight.remove(cameraID)
            inFlightSince[cameraID] = nil
            snapshotFailures[cameraID] = nil
            snapshots[cameraID] = snapshot
        }
    }
}

#else

// MARK: - Fallback (HomeKit unavailable, e.g. native AppKit macOS slice)

@MainActor
final class HomeKitIntegration: NSObject, ObservableObject, Integration {
    let id = "homekit"
    let displayName = "HomeKit"
    var status: IntegrationStatus { .notConfigured }

    init(settings: SettingsStore) { super.init() }

    func start() {}

    var descriptors: [WidgetDescriptor] {
        [
            WidgetDescriptor(kind: "homekit.cameraGrid",
                             displayName: "Camera Grid",
                             refreshPolicy: .never) { _ in
                AnyView(HomeKitUnavailableView())
            },
            WidgetDescriptor(kind: "homekit.accessories",
                             displayName: "Home Status",
                             refreshPolicy: .never) { _ in
                AnyView(HomeKitUnavailableView())
            },
        ]
    }

    func makeSettingsView() -> AnyView { AnyView(HomeKitUnavailableView()) }
}

/// Shown whenever the HomeKit framework isn't present in the current build.
struct HomeKitUnavailableView: View {
    @Environment(\.tileAppearance) private var appearance

    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: "video.slash")
                .font(appearance.font(28))
                .foregroundStyle(.secondary)
            Text("HomeKit is only available in the Mac Catalyst build.")
                .font(appearance.font(16))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding()
        .boardTile("Cameras")
    }
}

#endif
