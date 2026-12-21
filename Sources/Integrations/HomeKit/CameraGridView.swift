#if canImport(HomeKit)
import SwiftUI
import HomeKit

/// Defaults for a camera-grid tile's config, shared by the renderer and its editor so a
/// tuned value can't drift between what the slider shows and what the board does.
enum CameraGridDefault {
    static let refreshSeconds: Double = 10
    /// 0 means "fit as many columns as the tile is wide".
    static let columns: Int = 0
    /// Aliases, not copies: the grid lays out with these and `CameraGridMetrics` predicts
    /// that layout, so a second literal here would let the two drift apart silently.
    static let spacing = CameraGridMetrics.spacing
    static let adaptiveMinimum = CameraGridMetrics.adaptiveMinimum
    /// Off by default: snapping crops, and a board that was arranged around the cameras'
    /// own proportions should not have them change underneath it on upgrade.
    static let wholeRows = false
    static let scaling = CameraScaling.fill
}

/// How a camera's picture is made to meet the shape of its cell.
enum CameraScaling: String, CaseIterable, Identifiable {
    /// Zoom until the cell is covered and crop the overflow. Keeps the cell full at the
    /// cost of the edges of the frame.
    case fill
    /// Shrink until the whole frame is inside the cell, leaving bars. Keeps the camera's
    /// full field of view at the cost of unused cell.
    case fit

    var id: String { rawValue }

    var label: String {
        switch self {
        case .fill: return "Fill cell (crop)"
        case .fit: return "Fit whole frame"
        }
    }

    init(config: WidgetConfig) {
        self = CameraScaling(rawValue: config.string("camera_scaling")) ?? CameraGridDefault.scaling
    }
}

/// The `homekit.cameraGrid` widget: an auto-sizing grid of the enabled cameras, each
/// showing its latest snapshot with the camera name overlaid — mirroring the DAKboard
/// right-hand camera column that refreshes roughly every 10s.
struct CameraGridView: View {
    @Environment(\.tileAppearance) private var appearance
    @Environment(\.scenePhase) private var scenePhase
    @ObservedObject var integration: HomeKitIntegration
    let config: WidgetConfig

    /// Camera the user tapped to view live (opt-in; snapshots are the default).
    @State private var liveCamera: CameraTile?

    private var refreshSeconds: Double { config.double("refresh_seconds") ?? CameraGridDefault.refreshSeconds }

    /// 0 (the default) keeps the adaptive behavior — as many columns as fit. Anything
    /// else pins the grid to exactly that many, which is what "4 cameras wide" means.
    private var columnCount: Int { config.int("columns") ?? CameraGridDefault.columns }

    private var scaling: CameraScaling { CameraScaling(config: config) }

    private func cropAnchor(for cameraID: String) -> CameraCropAnchor {
        CameraCropAnchor(storageValue: config.string(CameraCropAnchor.configKey(cameraID: cameraID)))
            ?? .center
    }

    /// Size every camera so a whole number of rows fills the tile exactly.
    private var snapsToRows: Bool {
        (config.int("whole_rows") ?? (CameraGridDefault.wholeRows ? 1 : 0)) != 0
    }

    private var columns: [GridItem] {
        guard columnCount > 0 else {
            return [GridItem(.adaptive(minimum: CameraGridDefault.adaptiveMinimum),
                             spacing: CameraGridDefault.spacing)]
        }
        return Array(repeating: GridItem(.flexible(), spacing: CameraGridDefault.spacing),
                     count: columnCount)
    }

    /// The cell height that makes the rows the cameras actually occupy fill the tile exactly.
    ///
    /// Left alone, cells take their height from each snapshot's aspect ratio and the grid
    /// ends wherever that happens to land — a sliced row along the bottom edge when there
    /// are more cameras than fit, a band of dead space when there are fewer. Snapping
    /// divides the tile among the rows that exist, so the grid always meets the bottom
    /// edge. `cameraCount` is the part that has to be right: size against the rows the tile
    /// has *room* for rather than the rows it will *draw* and the surplus reservation
    /// reappears as exactly the gap this is meant to remove. The arithmetic lives in
    /// `CameraGridMetrics` so it can be tested.
    private func rowHeight(in size: CGSize, cameraCount: Int) -> CGFloat? {
        CameraGridMetrics.rowHeight(
            in: size,
            columns: CameraGridMetrics.columnCount(forWidth: size.width, configured: columnCount),
            cameraCount: cameraCount)
    }

    /// The cameras this tile pins, in the order they should be drawn. Empty means the tile
    /// follows whatever HomeKit reports.
    private var pins: [CameraPin] { CameraSelection.parse(config.string("cameras")) }

    private var availableRefs: [CameraRef] {
        integration.cameraTiles.map { CameraRef(id: $0.id, name: $0.name) }
    }

    /// Resolved by id, falling back to name.
    ///
    /// The healed list is deliberately not written back: a widget is handed its config by
    /// value and has nowhere to persist one. Re-matching on each read costs nothing at
    /// this size and is idempotent; the stored list is rewritten when the tile is next
    /// edited.
    private var orderedTiles: [CameraTile] {
        let available = integration.cameraTiles
        guard !pins.isEmpty else { return available }
        let ids = CameraSelection.resolve(pins: pins, available: availableRefs).ids
        var byID: [String: CameraTile] = [:]
        for camera in available where byID[camera.id] == nil { byID[camera.id] = camera }
        return ids.compactMap { byID[$0] }
    }

    /// The tile names cameras by id, HomeKit has cameras, and not one of the named ids
    /// matches any of them.
    ///
    /// Worth its own state because the symptom is otherwise indistinguishable from a
    /// hardware failure: the grid draws zero cells while the integration reports itself
    /// connected, so the board shows an empty rectangle and says nothing. Accessory
    /// identifiers are not as permanent as they look — a HomeKit hub migration can
    /// reissue them — and when that happens only the settings sheet can repair it.
    private var selectionIsStale: Bool {
        CameraSelection.isStale(pins: pins, available: availableRefs)
    }

    private var staleSelectionMessage: String {
        let chosen = pins.count
        let found = integration.cameraTiles.count
        // Matching by name has already been tried and failed, so an identifier change is
        // no longer a sufficient explanation — these cameras were renamed or unpaired.
        return """
        \(chosen) \(chosen == 1 ? "camera was" : "cameras were") chosen for this tile, but \
        none of them match the \(found) HomeKit reports now — they were renamed or removed. \
        Pick the cameras again in Settings › Cameras.
        """
    }

    var body: some View {
        content
            .boardTile("Cameras")
            .onAppear {
                integration.start()
                integration.configureSnapshots(refreshSeconds: refreshSeconds)
            }
            // Refreshing follows the scene, not this view's appearance. It used to stop in
            // `onDisappear`, which reads as correct and is not: presenting the live sheet or
            // opening the layout editor makes the grid "disappear" while the board still
            // needs pictures, and SwiftUI promises no matching `onAppear` when a reused view
            // is uncovered again. The board then sat on its last frames until it was
            // relaunched -- refreshing only for as long as a camera was held open live.
            .onChange(of: scenePhase) { _, phase in
                switch phase {
                case .active:
                    // Idempotent: rebuilds the controls and restarts the timer.
                    integration.configureSnapshots(refreshSeconds: refreshSeconds)
                case .background:
                    integration.pause()
                default:
                    // `.inactive` is only another window taking focus on a Mac. A wall
                    // display has to keep refreshing straight through that.
                    break
                }
            }
            .sheet(item: $liveCamera) { camera in
                LiveCameraSheet(camera: camera)
            }
    }

    @ViewBuilder
    private var content: some View {
        switch integration.status {
        case .connected:
            if selectionIsStale {
                placeholder(symbol: "video.badge.exclamationmark",
                            message: staleSelectionMessage)
            } else {
                grid
            }
        case .connecting:
            placeholder(symbol: "video", message: "Loading cameras…")
        case .notConfigured:
            placeholder(symbol: "video.slash",
                        message: "No HomeKit cameras found. Pair cameras in the Home app on your iPhone.")
        case .error(let message):
            placeholder(symbol: "exclamationmark.triangle", message: message)
        }
    }

    private var grid: some View {
        // Resolved once rather than per cell: `orderedCameras` filters the selection against
        // what HomeKit currently reports, and the row height is only correct if it is
        // computed from the same list the grid goes on to draw.
        let cameras = orderedTiles
        return GeometryReader { geo in
            let measured = measuredCell(in: geo.size, cameraCount: cameras.count)
            ScrollView {
                LazyVGrid(columns: columns, spacing: CameraGridDefault.spacing) {
                    ForEach(cameras) { camera in
                        CameraCell(name: camera.name,
                                   frame: camera.frame,
                                   failure: camera.failure,
                                   awaitingControl: camera.awaitingControl,
                                   scaling: scaling,
                                   cropAnchor: cropAnchor(for: camera.id),
                                   fixedHeight: snapsToRows
                                       ? rowHeight(in: geo.size, cameraCount: cameras.count)
                                       : nil)
                            .onTapGesture { liveCamera = camera }
                    }
                }
            }
            // A wall board has nothing to scroll with and no one to scroll it; the bar only
            // ever appears as a stray mark across the bottom of the camera row.
            .scrollIndicators(.hidden)
            // Outside the layout pass, so publishing the measurement cannot re-enter it.
            .task(id: measured) {
                if let measured { integration.recordGridCell(size: measured) }
            }
        }
    }

    /// The cell the grid is currently drawing, reported to the integration so the crop
    /// editor can show the shape each camera is being cropped to rather than guessing.
    private func measuredCell(in size: CGSize, cameraCount: Int) -> CGSize? {
        guard cameraCount > 0, size.width > 0 else { return nil }
        let cols = CameraGridMetrics.columnCount(forWidth: size.width, configured: columnCount)
        let width = (size.width - CameraGridDefault.spacing * CGFloat(cols - 1)) / CGFloat(cols)
        guard width > 0 else { return nil }
        let height = snapsToRows
            ? rowHeight(in: size, cameraCount: cameraCount)
            : width * 9 / 16
        guard let height, height > 0 else { return nil }
        return CGSize(width: width, height: height)
    }

    private func placeholder(symbol: String, message: String) -> some View {
        VStack(spacing: 8) {
            Image(systemName: symbol)
                .font(appearance.font(26))
                .foregroundStyle(.secondary)
            Text(message)
                .font(appearance.font(16))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// What a camera cell has to draw.
///
/// Exists because `HMCameraSnapshot` cannot be constructed -- it has no public initializer
/// and HomeKit does not vend raw image bytes -- so for years this grid could be rendered
/// only by a real paired camera. That made it the one widget with no test and no way to
/// photograph it for the App Store without photographing someone's actual house.
enum CameraFrame: Equatable {
    /// A live HomeKit snapshot source, handed to `HMCameraView` as before.
    case homeKit(HMCameraSnapshot)
    /// A still image: screenshot mode, and anything that needs this grid without HomeKit.
    case still(UIImage)

    /// Width over height. HomeKit reports its own; a still is measured.
    var aspectRatio: CGFloat? {
        switch self {
        case .homeKit(let snapshot):
            let r = CGFloat(snapshot.aspectRatio)
            return r > 0 ? r : nil
        case .still(let image):
            guard image.size.height > 0 else { return nil }
            return image.size.width / image.size.height
        }
    }
}

/// One camera as the grid needs it, independent of where the picture came from.
struct CameraTile: Identifiable, Equatable {
    let id: String
    let name: String
    let frame: CameraFrame?
    var failure: String?
    var awaitingControl: Bool = false
    /// Nil for a demo camera, which has no HomeKit profile to stream from.
    var profile: HMCameraProfile?

    static func == (lhs: CameraTile, rhs: CameraTile) -> Bool {
        lhs.id == rhs.id && lhs.name == rhs.name && lhs.frame == rhs.frame
            && lhs.failure == rhs.failure && lhs.awaitingControl == rhs.awaitingControl
    }
}

/// A single camera tile: latest snapshot (or a placeholder) with the name overlaid.
private struct CameraCell: View {
    @Environment(\.tileAppearance) private var appearance
    let name: String
    let frame: CameraFrame?
    /// Why this camera's picture is not current, if it isn't.
    var failure: String?
    /// The camera exists but HomeKit has not handed over a snapshot control yet.
    var awaitingControl: Bool = false
    let scaling: CameraScaling
    /// Which part of this camera's frame survives the crop.
    let cropAnchor: CameraCropAnchor
    /// Non-nil when the grid is snapping rows; the cell then takes this height instead of
    /// deriving one from the snapshot's own proportions.
    var fixedHeight: CGFloat?

    private var snapshotContent: some View {
        Group {
            if let frame {
                switch frame {
                case .homeKit(let snapshot):
                    HomeKitCameraSnapshotView(source: snapshot)
                case .still(let image):
                    Image(uiImage: image).resizable()
                }
            } else {
                ZStack {
                    Color.black.opacity(0.35)
                    if let reason = noImageReason {
                        VStack(spacing: 4) {
                            Image(systemName: "video.slash").font(appearance.font(15))
                            Text(reason)
                                .font(appearance.font(10))
                                .multilineTextAlignment(.center)
                                .lineLimit(3)
                                .minimumScaleFactor(0.7)
                        }
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 6)
                    } else {
                        ProgressView()
                    }
                }
            }
        }
    }

    /// What to show in place of a picture.
    ///
    /// A spinner is honest only while a frame is still plausibly coming. Once HomeKit has
    /// said why one is not, spinning forever misreports a known failure as progress.
    private var noImageReason: String? {
        if let failure { return failure }
        if awaitingControl { return "Waiting for HomeKit to offer this camera." }
        return nil
    }

    /// The snapshot drawn at its own proportions, scaled to cover (or fit) the cell.
    ///
    /// The nested frames are the whole trick: the inner one is sized from the camera's own
    /// aspect ratio so the picture is never distorted, the outer one is the cell, and the
    /// clip between them is the crop. Each camera is measured separately — a 4:3 camera
    /// sharing the grid with 16:9 ones gets its own cover size, not the grid's average.
    @ViewBuilder
    private var imageLayer: some View {
        if let fixedHeight {
            GeometryReader { geo in
                let cell = CGSize(width: geo.size.width, height: fixedHeight)
                let drawn = scaling == .fit
                    ? CameraGridMetrics.fitSize(for: aspectRatio, in: cell)
                    : CameraGridMetrics.coverSize(for: aspectRatio, in: cell)
                let shift = CameraGridMetrics.cropOffset(drawn: drawn,
                                                         in: cell,
                                                         anchor: cropAnchor)
                snapshotContent
                    .frame(width: drawn.width, height: drawn.height)
                    // The outer frame centers what it is given, so the offset is what
                    // moves the visible window off center; at the default anchor it is
                    // zero and the crop takes evenly from both sides.
                    .offset(x: shift.width, y: shift.height)
                    .frame(width: cell.width, height: cell.height)
                    .clipped()
            }
            .frame(maxWidth: .infinity)
            .frame(height: fixedHeight)
        } else {
            // No fixed height: the cell itself takes the camera's proportions, so there is
            // nothing to crop against.
            snapshotContent
                .aspectRatio(aspectRatio, contentMode: .fill)
                .clipped()
        }
    }

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            imageLayer

            // Name overlay with a legibility gradient.
            Text(name)
                .font(appearance.font(12, weight: .semibold))
                .foregroundStyle(.white)
                .lineLimit(1)
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    LinearGradient(colors: [.black.opacity(0.65), .clear],
                                   startPoint: .bottom, endPoint: .top)
                )

            // A frame is on screen but is no longer current. It stays — a stale driveway
            // is worth more than an empty box — but it must not read as live.
            if frame != nil, let failure {
                Label(failure, systemImage: "exclamationmark.triangle.fill")
                    .font(appearance.font(9, weight: .semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 3)
                    .background(Color.black.opacity(0.6), in: Capsule())
                    .padding(5)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private var aspectRatio: CGFloat {
        // Width over height, from whichever kind of frame this is. Fall back to 16:9.
        if let r = frame?.aspectRatio, r > 0 { return r }
        return 16.0 / 9.0
    }
}

/// Modal live view reached by tapping a camera cell. Live streaming is opt-in only.
private struct LiveCameraSheet: View {
    @Environment(\.tileAppearance) private var appearance
    let camera: CameraTile
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Group {
                if let profile = camera.profile {
                    HomeKitCameraLiveView(profile: profile)
                } else {
                    // A demo camera has no HomeKit profile, so there is nothing to stream.
                    Color.black
                }
            }
                .aspectRatio(16.0 / 9.0, contentMode: .fit)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color.black)
                .navigationTitle(camera.name)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") { dismiss() }
                    }
                }
        }
    }
}
#endif
