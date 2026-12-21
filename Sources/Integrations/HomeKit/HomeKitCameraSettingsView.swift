#if canImport(HomeKit)
import SwiftUI
import HomeKit

/// Settings page for the HomeKit integration: current authorization state, a toggle list
/// of discovered cameras (persisted to the "camera_ids" pref), and a note about the
/// per-tile refresh interval.
struct HomeKitCameraSettingsView: View {
    @ObservedObject var integration: HomeKitIntegration

    var body: some View {
        List {
            Section("HomeKit") {
                LabeledContent("Status") {
                    StatusBadge(status: integration.status)
                }
            }

            Section {
                if integration.cameras.isEmpty {
                    Text("No cameras found. Pair cameras in the Home app on your iPhone, then return here — this app only displays existing cameras.")
                        .font(.system(size: 16))
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(integration.cameras) { camera in
                        Toggle(camera.name, isOn: binding(for: camera))
                    }
                }
            } header: {
                Text("Cameras on the board")
            } footer: {
                Text("Turn a camera off to hide it from the board. New cameras are shown by default.")
            }

            Section {
                Text("Cameras update as periodic snapshots (default every 10 seconds). Which cameras a grid shows, their order, its width and its refresh interval are all per-tile — select the tile in the layout editor and press Configure. Live streaming is opt-in — tap a camera on the board — because it needs a microphone and can fail on some Macs.")
                    .font(.system(size: 16))
                    .foregroundStyle(.secondary)
            } header: {
                Text("Refresh")
            }
        }
        .onAppear { integration.start() }
    }

    private func binding(for camera: CameraModel) -> Binding<Bool> {
        Binding(
            get: { integration.isEnabled(camera) },
            set: { integration.setEnabled($0, for: camera) }
        )
    }
}

/// Per-tile configuration for `homekit.cameraGrid`: which cameras this grid shows, in what
/// order, how wide the grid is, and how often the snapshots refresh.
///
/// Camera *availability* stays an integration-wide choice in Settings (it governs which
/// snapshot controls run at all). This picks from those, so two grids can show different
/// cameras in different orders without either duplicating the pairing state.
struct CameraGridConfigView: View {
    @ObservedObject var integration: HomeKitIntegration
    @Binding var config: WidgetConfig

    /// Matches the floor `HomeKitIntegration.configureSnapshots` applies, so the UI
    /// can't offer a value the integration would silently override.
    private static let range: ClosedRange<Double> = 2...120

    private var seconds: Double {
        min(max(Self.range.lowerBound, config.double("refresh_seconds") ?? CameraGridDefault.refreshSeconds),
            Self.range.upperBound)
    }

    private var columnCount: Int { config.int("columns") ?? CameraGridDefault.columns }

    /// Stored order, resolved against what still exists — by id, falling back to name.
    ///
    /// Empty means the tile pins nothing and follows every enabled camera, which several
    /// callers below depend on, so an empty stored list stays empty here rather than
    /// expanding to "all".
    private var selectedIDs: [String] {
        let pins = CameraSelection.parse(config.string("cameras"))
        guard !pins.isEmpty else { return [] }
        return CameraSelection.resolve(pins: pins, available: cameraRefs).ids
    }

    private var cameraRefs: [CameraRef] {
        integration.enabledCameras.map { CameraRef(id: $0.id, name: $0.name) }
    }

    /// The cameras the grid will actually draw, in the order it draws them — which is what
    /// the crop editor should list, not every camera that happens to be paired.
    private var camerasOnTheGrid: [CameraModel] {
        let all = integration.enabledCameras
        let chosen = selectedIDs
        guard !chosen.isEmpty else { return all }
        return chosen.compactMap { id in all.first { $0.id == id } }
    }

    /// The rows to draw: chosen cameras first in their order, then the rest.
    private var orderedForEditing: [(camera: CameraModel, isOn: Bool)] {
        let all = integration.enabledCameras
        let chosen = selectedIDs
        guard !chosen.isEmpty else { return all.map { ($0, true) } }
        let picked = chosen.compactMap { id in all.first { $0.id == id } }
        let rest = all.filter { !chosen.contains($0.id) }
        return picked.map { ($0, true) } + rest.map { ($0, false) }
    }

    var body: some View {
        Form {
            Section {
                Picker("Grid width", selection: Binding(
                    get: { columnCount },
                    set: { config["columns"] = String($0) }
                )) {
                    Text("Fit automatically").tag(0)
                    ForEach(1...6, id: \.self) { count in
                        Text("\(count) wide").tag(count)
                    }
                }
                Toggle("Fit whole rows", isOn: Binding(
                    get: { (config.int("whole_rows") ?? (CameraGridDefault.wholeRows ? 1 : 0)) != 0 },
                    set: { config["whole_rows"] = $0 ? "1" : "0" }
                ))

                Picker("Picture", selection: Binding(
                    get: { CameraScaling(config: config) },
                    set: { config["camera_scaling"] = $0.rawValue }
                )) {
                    ForEach(CameraScaling.allCases) { option in
                        Text(option.label).tag(option)
                    }
                }
            } header: {
                Text("Layout")
            } footer: {
                Text("Automatic fits as many cameras per row as the tile is wide. Fit whole rows sizes each camera so the tile ends between rows instead of slicing one along the bottom edge. Picture decides what happens when a cell is not the shape the camera sends: Fill zooms until the cell is covered and crops the overflow evenly from both edges, Fit shows the whole frame with bars beside it. Each camera is measured against its own aspect ratio, so a 4:3 camera in a grid of 16:9 ones is handled on its own terms.")
            }

            Section {
                if integration.enabledCameras.isEmpty {
                    Text("No cameras available. Pair them in the Home app on your iPhone, then enable them under Settings › HomeKit Cameras.")
                        .font(.system(size: 16))
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(Array(orderedForEditing.enumerated()), id: \.element.camera.id) { index, row in
                        cameraRow(row.camera, isOn: row.isOn, at: index)
                    }
                }
            } header: {
                Text("Cameras")
            } footer: {
                Text("Shown in this order. With none selected, every enabled camera appears.")
            }

            if CameraScaling(config: config) == .fill {
                CameraCropEditor(integration: integration,
                                 config: $config,
                                 cameras: camerasOnTheGrid)
            }

            Section("Refresh") {
                Stepper(value: Binding(
                    get: { seconds },
                    set: { config["refresh_seconds"] = String(Int($0)) }
                ), in: Self.range, step: 1) {
                    LabeledContent("Snapshot every", value: "\(Int(seconds))s")
                }
                Text("HomeKit live streams need a microphone and fail on many Macs, so the grid uses periodic snapshots.")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }

            TileAppearanceSection(config: $config)
        }
        .navigationTitle("Camera Grid")
    }

    private func cameraRow(_ camera: CameraModel, isOn: Bool, at index: Int) -> some View {
        HStack(spacing: 10) {
            Button {
                toggle(camera)
            } label: {
                Image(systemName: isOn ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(isOn ? Color.accentColor : .secondary)
            }
            .buttonStyle(.plain)

            Text(camera.name).lineLimit(1)
            Spacer()

            // Explicit arrows rather than drag-to-reorder: `.onMove` needs an edit mode
            // that Catalyst does not surface inside a sheet, and this is unambiguous.
            Button { move(camera, by: -1) } label: { Image(systemName: "chevron.up") }
                .buttonStyle(.plain)
                .disabled(!isOn || index == 0)
            Button { move(camera, by: 1) } label: { Image(systemName: "chevron.down") }
                .buttonStyle(.plain)
                .disabled(!isOn || index >= selectedCount - 1)
        }
    }

    private var selectedCount: Int {
        selectedIDs.isEmpty ? integration.enabledCameras.count : selectedIDs.count
    }

    /// Toggling out of the implicit "all" state materialises the full list first, so the
    /// first camera removed doesn't read as "every other camera vanished".
    private func toggle(_ camera: CameraModel) {
        var ids = selectedIDs.isEmpty ? integration.enabledCameras.map(\.id) : selectedIDs
        if let existing = ids.firstIndex(of: camera.id) {
            ids.remove(at: existing)
        } else {
            ids.append(camera.id)
        }
        write(ids)
    }

    private func move(_ camera: CameraModel, by offset: Int) {
        var ids = selectedIDs.isEmpty ? integration.enabledCameras.map(\.id) : selectedIDs
        guard let from = ids.firstIndex(of: camera.id) else { return }
        let to = from + offset
        guard ids.indices.contains(to) else { return }
        ids.swapAt(from, to)
        write(ids)
    }

    /// Store names alongside ids, so this tile's list survives HomeKit reissuing them.
    private func write(_ ids: [String]) {
        var names: [String: String] = [:]
        for camera in integration.enabledCameras where names[camera.id] == nil {
            names[camera.id] = camera.name
        }
        config["cameras"] = CameraSelection.format(
            ids.map { CameraPin(id: $0, name: names[$0]) })
    }
}
#endif
