import AVFoundation
import SwiftUI
import UIKit

/// Hosts the stream's display layer. The layer belongs to the controller, so this view is
/// only a window onto it — being rebuilt costs nothing and interrupts no picture.
private struct VideoLayerView: UIViewRepresentable {
    let layer: AVSampleBufferDisplayLayer

    func makeUIView(context: Context) -> LayerHostView {
        let view = LayerHostView()
        view.backgroundColor = .black
        view.attach(layer)
        return view
    }

    func updateUIView(_ view: LayerHostView, context: Context) {
        view.attach(layer)
    }

    final class LayerHostView: UIView {
        private weak var hosted: AVSampleBufferDisplayLayer?

        func attach(_ incoming: AVSampleBufferDisplayLayer) {
            guard hosted !== incoming else { return }
            hosted?.removeFromSuperlayer()
            layer.addSublayer(incoming)
            hosted = incoming
            setNeedsLayout()
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            // No implicit animation: the layer is resized whenever the tile is, and an
            // animated bounds change makes the picture visibly slide into place every time
            // the board re-lays out.
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            hosted?.frame = bounds
            CATransaction.commit()
        }
    }
}

/// `camera.stream` — one live RTSP camera.
struct CameraTileView: View {
    @Environment(\.tileAppearance) private var appearance
    @ObservedObject private var controller: CameraStreamController
    private let camera: CameraDefinition?
    private let showsName: Bool

    init(integration: CameraIntegration?, config: WidgetConfig) {
        let camera = integration?.camera(id: config.string("camera_id"))
        self.camera = camera
        self.showsName = (config.int("show_name") ?? 1) != 0
        if let integration, let camera {
            controller = integration.controller(for: camera)
        } else {
            controller = CameraStreamController(camera: CameraDefinition())
        }
    }

    var body: some View {
        content
            .boardTile(camera.map { showsName ? $0.name : "Camera" } ?? "Camera")
    }

    @ViewBuilder
    private var content: some View {
        if camera == nil {
            message("No camera chosen. Pick one in this tile's settings.",
                    icon: "video.slash")
        } else {
            ZStack {
                VideoLayerView(layer: controller.layer)
                // The overlay only shows before the first picture, or after a failure.
                // Leaving it up over live video would put text on the camera view forever.
                if !controller.hasPicture {
                    overlay
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            .onAppear { controller.retain() }
            .onDisappear { controller.release() }
        }
    }

    @ViewBuilder
    private var overlay: some View {
        switch controller.state {
        case .idle, .connecting:
            VStack(spacing: 8) {
                ProgressView()
                Text("Connecting…")
                    .font(appearance.font(13))
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.black.opacity(0.6))

        case .playing:
            // Connected, but no decodable frame yet: a camera with a long keyframe interval
            // can take several seconds. Saying so beats a black rectangle.
            VStack(spacing: 8) {
                ProgressView()
                Text("Waiting for a keyframe…")
                    .font(appearance.font(13))
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.black.opacity(0.6))

        case .failed(let reason):
            message(reason, icon: "exclamationmark.triangle.fill")
                .background(Color.black.opacity(0.7))
        }
    }

    private func message(_ text: String, icon: String) -> some View {
        VStack(spacing: 8) {
            Image(systemName: icon)
                .font(appearance.font(20))
                .foregroundStyle(.orange)
            Text(text)
                .font(appearance.font(13))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .minimumScaleFactor(0.7)
        }
        .padding(8)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Per-tile configuration: which camera this tile shows.
struct CameraTileConfigView: View {
    @Binding var config: WidgetConfig
    @ObservedObject var integration: CameraIntegration

    init(config: Binding<WidgetConfig>, integration: CameraIntegration?) {
        self._config = config
        self.integration = integration ?? CameraIntegration(settings: SettingsStore())
    }

    var body: some View {
        Form {
            Section {
                if integration.cameras.isEmpty {
                    Text("No cameras yet. Add one in Settings › IP Cameras.")
                        .foregroundStyle(.secondary)
                } else {
                    Picker("Camera", selection: Binding(
                        get: { config.string("camera_id") },
                        set: { config["camera_id"] = $0 }
                    )) {
                        Text("None").tag("")
                        ForEach(integration.cameras) { camera in
                            Text(camera.name).tag(camera.id)
                        }
                    }
                    Toggle("Use the camera's name as the heading", isOn: Binding(
                        get: { (config.int("show_name") ?? 1) != 0 },
                        set: { config["show_name"] = $0 ? "1" : "0" }
                    ))
                }
            } header: {
                Text("Source")
            } footer: {
                Text("The stream reconnects by itself if the camera restarts or drops off the network.")
            }

            TileAppearanceSection(config: $config)
        }
        .navigationTitle("Camera")
    }
}

/// Integration-wide settings: the list of cameras and their credentials.
struct CameraSettingsView: View {
    @ObservedObject var integration: CameraIntegration
    @State private var editing: CameraDefinition?

    var body: some View {
        Form {
            Section {
                ForEach(integration.cameras) { camera in
                    Button {
                        editing = camera
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(camera.name)
                            Text(camera.urlString.isEmpty ? "No address" : camera.urlString)
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                    }
                }
                .onDelete { offsets in
                    for index in offsets { integration.remove(integration.cameras[index]) }
                }

                Button("Add Camera") {
                    let camera = CameraDefinition()
                    integration.add(camera)
                    editing = camera
                }
            } header: {
                Text("Cameras")
            } footer: {
                Text("""
                     RTSP addresses look like rtsp://192.168.1.50:554/stream1. Most cameras \
                     print theirs in their own app under an "RTSP" or "ONVIF" heading. \
                     H.264 streams play; H.265 does not yet. Use the camera's sub-stream \
                     where it offers one — it is sized for exactly this.
                     """)
            }
        }
        .navigationTitle("IP Cameras")
        .sheet(item: $editing) { camera in
            CameraEditor(camera: camera) { updated, password in
                integration.update(updated, password: password)
                editing = nil
            } onCancel: {
                editing = nil
            }
        }
    }
}

private struct CameraEditor: View {
    @State private var camera: CameraDefinition
    @State private var password: String
    private let onSave: (CameraDefinition, String?) -> Void
    private let onCancel: () -> Void

    init(camera: CameraDefinition,
         onSave: @escaping (CameraDefinition, String?) -> Void,
         onCancel: @escaping () -> Void) {
        _camera = State(initialValue: camera)
        // Pre-filled from the Keychain so an edit to the name does not silently clear the
        // password, which would break the stream for a reason nothing on screen explains.
        _password = State(initialValue: KeychainStore.get(service: camera.keychainService) ?? "")
        self.onSave = onSave
        self.onCancel = onCancel
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Camera") {
                    TextField("Name", text: $camera.name)
                    TextField("rtsp://192.168.1.50:554/stream1", text: $camera.urlString)
                        .textContentType(.URL)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                }
                Section {
                    TextField("Username", text: $camera.username)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                    SecureField("Password", text: $password)
                } header: {
                    Text("Sign-in")
                } footer: {
                    Text("Stored in the Mac's Keychain, not in the board's settings file. Leave both blank for a camera that needs no sign-in.")
                }
            }
            .navigationTitle(camera.name.isEmpty ? "Camera" : camera.name)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", action: onCancel)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { onSave(camera, password) }
                }
            }
        }
    }
}
