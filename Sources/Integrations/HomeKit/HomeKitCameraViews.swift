#if canImport(HomeKit)
import SwiftUI
import HomeKit
#if canImport(UIKit)
import UIKit
#endif

/// Renders an `HMCameraSource` (a snapshot or a live stream) through HomeKit's own
/// `HMCameraView`. HomeKit does not expose snapshot pixels as `UIImage`/`Data`, so binding
/// the source into an `HMCameraView` is the supported rendering path for both stills and
/// live video. This is the DEFAULT (still-snapshot) renderer for the grid.
struct HomeKitCameraSnapshotView: UIViewRepresentable {
    let source: HMCameraSource?

    func makeUIView(context: Context) -> HMCameraView {
        let view = HMCameraView()
        view.cameraSource = source
        return view
    }

    func updateUIView(_ uiView: HMCameraView, context: Context) {
        // Reassign only when the source actually changes to avoid needless relayout.
        if uiView.cameraSource !== source {
            uiView.cameraSource = source
        }
    }
}

/// Optional tap-to-live view. Starts an `HMCameraStream` on appear and tears it down on
/// disappear. Kept opt-in because live streams need a microphone and fail on many Macs —
/// snapshots remain the board default.
struct HomeKitCameraLiveView: UIViewRepresentable {
    let profile: HMCameraProfile

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> HMCameraView {
        let view = HMCameraView()
        context.coordinator.streamControl = profile.streamControl
        context.coordinator.start(into: view)
        return view
    }

    func updateUIView(_ uiView: HMCameraView, context: Context) {}

    static func dismantleUIView(_ uiView: HMCameraView, coordinator: Coordinator) {
        coordinator.stop()
        uiView.cameraSource = nil
    }

    @MainActor
    final class Coordinator: NSObject, HMCameraStreamControlDelegate {
        var streamControl: HMCameraStreamControl?
        private weak var view: HMCameraView?

        func start(into view: HMCameraView) {
            self.view = view
            streamControl?.delegate = self
            streamControl?.startStream()
        }

        func stop() {
            streamControl?.stopStream()
            streamControl?.delegate = nil
        }

        // Once the stream is live, bind it into the view. HomeKit delivers these on the
        // main queue, so `assumeIsolated` asserts that rather than deferring the update.
        nonisolated func cameraStreamControlDidStartStream(_ cameraStreamControl: HMCameraStreamControl) {
            MainActor.assumeIsolated {
                view?.cameraSource = cameraStreamControl.cameraStream
            }
        }

        nonisolated func cameraStreamControl(_ cameraStreamControl: HMCameraStreamControl,
                                             didStopStreamWithError error: Error?) {
            MainActor.assumeIsolated {
                view?.cameraSource = nil
            }
        }
    }
}
#endif
