#if canImport(HomeKit)
import HomeKit
import SwiftUI

/// Per-camera control over which part of the frame survives the crop.
///
/// Sliders rather than a nine-point grid: the useful adjustment is usually a nudge — a
/// doorway camera that wants a tenth of its height back — and a nine-point picker can only
/// offer the edges and the middle.
///
/// The preview is the point of the section. Cropping is the one setting here whose effect
/// cannot be predicted from the words, and the cell it crops to is decided by the tile's
/// geometry rather than anything in this sheet, so the editor asks the grid what shape it
/// last drew instead of assuming 16:9.
struct CameraCropEditor: View {
    @ObservedObject var integration: HomeKitIntegration
    @Binding var config: WidgetConfig
    let cameras: [CameraModel]

    /// Falls back to a 16:9 cell so the section still works before a grid tile has drawn
    /// — the preview is then indicative rather than exact, which is better than absent.
    private var cell: CGSize {
        integration.gridCellSize ?? CGSize(width: 240, height: 135)
    }

    var body: some View {
        Section {
            if cameras.isEmpty {
                Text("Choose cameras above to position their crops.")
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
            } else {
                ForEach(cameras) { camera in
                    row(for: camera)
                }

                if cameras.contains(where: { anchor(for: $0.id) != .center }) {
                    Button("Center every crop", role: .destructive) {
                        for camera in cameras {
                            config[CameraCropAnchor.configKey(cameraID: camera.id)] = ""
                        }
                    }
                }
            }
        } header: {
            Text("Crop position")
        } footer: {
            Text(footerText)
        }
    }

    private var footerText: String {
        let shape = integration.gridCellSize.map {
            String(format: "Cells are currently %.0f x %.0f.", $0.width, $0.height)
        } ?? "Shown against a 16:9 cell until a grid tile has drawn."
        return "\(shape) Only the axis a camera actually overflows can be moved — a camera whose shape already matches its cell has nothing cropped and no slider. Set Picture to Fill above for these to have any effect."
    }

    @ViewBuilder
    private func row(for camera: CameraModel) -> some View {
        let ratio = aspectRatio(for: camera)
        let axes = CameraGridMetrics.croppedAxes(aspectRatio: ratio, in: cell)
        let current = anchor(for: camera.id)

        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(camera.name).font(.system(size: 14, weight: .medium))
                Spacer()
                if current != .center {
                    Button("Center") {
                        config[CameraCropAnchor.configKey(cameraID: camera.id)] = ""
                    }
                    .font(.system(size: 12))
                    .buttonStyle(.borderless)
                }
            }

            preview(camera: camera, ratio: ratio, anchor: current)

            if axes.horizontal {
                slider(title: "Left", trailing: "Right", value: current.horizontal) { new in
                    set(CameraCropAnchor(horizontal: new, vertical: current.vertical),
                        for: camera.id)
                }
            }
            if axes.vertical {
                slider(title: "Top", trailing: "Bottom", value: current.vertical) { new in
                    set(CameraCropAnchor(horizontal: current.horizontal, vertical: new),
                        for: camera.id)
                }
            }
            if !axes.horizontal && !axes.vertical {
                Text("Nothing cropped — this camera already fits its cell.")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 4)
    }

    /// The cell as it will actually look, at a size that fits a settings sheet.
    private func preview(camera: CameraModel, ratio: CGFloat, anchor: CameraCropAnchor) -> some View {
        let width: CGFloat = 220
        let scaled = CGSize(width: width, height: width * cell.height / max(cell.width, 1))
        let drawn = CameraGridMetrics.coverSize(for: ratio, in: scaled)
        let shift = CameraGridMetrics.cropOffset(drawn: drawn, in: scaled, anchor: anchor)

        return Group {
            if let snapshot = integration.snapshots[camera.id] {
                HomeKitCameraSnapshotView(source: snapshot)
                    .frame(width: drawn.width, height: drawn.height)
                    .offset(x: shift.width, y: shift.height)
            } else {
                Color.black.opacity(0.35)
            }
        }
        .frame(width: scaled.width, height: scaled.height)
        .clipped()
        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .strokeBorder(Color.white.opacity(0.18), lineWidth: 1)
        }
    }

    private func slider(title: String,
                        trailing: String,
                        value: Double,
                        set: @escaping (Double) -> Void) -> some View {
        HStack(spacing: 8) {
            Text(title)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .frame(width: 34, alignment: .leading)
            Slider(value: Binding(get: { value }, set: set), in: 0...1, step: 0.01)
            Text(trailing)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .frame(width: 40, alignment: .trailing)
        }
    }

    // MARK: Values

    private func anchor(for cameraID: String) -> CameraCropAnchor {
        CameraCropAnchor(storageValue: config.string(CameraCropAnchor.configKey(cameraID: cameraID)))
            ?? .center
    }

    private func set(_ anchor: CameraCropAnchor, for cameraID: String) {
        let key = CameraCropAnchor.configKey(cameraID: cameraID)
        // Center is the default, so it is stored as absence rather than as a value. Keeps
        // an untouched board's JSON free of a line per camera saying "unchanged".
        config[key] = anchor == .center ? "" : anchor.storageValue
    }

    private func aspectRatio(for camera: CameraModel) -> CGFloat {
        if let r = integration.snapshots[camera.id]?.aspectRatio, r > 0 { return CGFloat(r) }
        return 16.0 / 9.0
    }
}
#endif
