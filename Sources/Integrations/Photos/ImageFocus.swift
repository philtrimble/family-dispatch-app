import SwiftUI
import UIKit
import Vision

/// Finds the part of a photo worth keeping when the rest has to be cropped away.
///
/// Two Vision requests, tried in order, because they answer different questions:
///
///  * `VNDetectFaceRectanglesRequest` — where the people are. A face clipped at the jaw is
///    the failure anyone actually notices, so this wins whenever it finds anything.
///  * `VNGenerateAttentionBasedSaliencyImageRequest` — where a person would look. Apple's
///    attention model, for the landscapes and the dog with no face the detector will take.
///
/// Both run on-device with nothing uploaded and no account involved.
///
/// Cost is why this is worth doing at all: it runs once per photo, on the already-decoded
/// and already-downscaled image, during the preload that happens while the *previous*
/// slide is still on screen. At a ten-second interval that is a single detection every ten
/// seconds on a background priority, which is far below the cost of the Ken Burns pan the
/// photo is about to perform.
public enum ImageFocus {
    /// How hard to look, and what it costs.
    ///
    /// The two models are not remotely alike in price. Measured on the kitchen Mac, loading
    /// the face detector costs about 48MB resident and each detection 66ms; the saliency
    /// model costs about **265MB** and 156ms. Both are flat across repeated runs — it is
    /// the model's residency, not a leak — but 265MB is a great deal of a wall board's
    /// memory to spend on framing the photos that have no faces in them.
    public enum Mode: String, CaseIterable, Identifiable, Sendable {
        /// Crop from the center, as the slideshow did before any of this.
        case off
        /// Faces only. The default: a clipped face is the failure anyone notices, and this
        /// is the cheap model.
        case faces
        /// Faces, then Apple's attention model for photos with none — landscapes, pets,
        /// anything the face detector will not take. Costs the 265MB.
        case scenes

        public var id: String { rawValue }

        public var label: String {
            switch self {
            case .off: return "Crop from the center"
            case .faces: return "Keep faces in frame"
            case .scenes: return "Faces and scenes"
            }
        }

        public init(config: WidgetConfig) {
            // Honors the older boolean key so a board that turned this on keeps framing
            // on faces rather than silently reverting to center crops.
            if let raw = config["focus_mode"], let mode = Mode(rawValue: raw) {
                self = mode
            } else if let legacy = config.int("focus_on_faces") {
                self = legacy == 0 ? .off : .faces
            } else {
                self = .faces
            }
        }
    }

    /// Where to look, as a unit point from the image's top-left. Center when nothing is
    /// found, which is what the slideshow did before any of this.
    public static func focalPoint(for image: UIImage, mode: Mode = .faces) async -> UnitPoint {
        guard mode != .off else { return .center }
        guard let cgImage = image.cgImage else { return .center }
        let orientation = cgOrientation(image.imageOrientation)
        let boxed = UncheckedBox(value: cgImage)

        return await Task.detached(priority: .utility) {
            // Vision hands back autoreleased pixel buffers and intermediates, and a
            // detached task has no run loop to drain the pool for it. Without this the
            // board's resident size climbed past 600MB over a few minutes, a slow rise
            // rather than a fixed model cost, which is what an undrained pool looks like.
            autoreleasepool {
            // Detection runs on a reduced copy. The slideshow loads photos at the tile's
            // size times the screen scale, which is four times the pixels Vision needs,
            // and on an Intel Mac that is fourfold in both time and scratch memory for no
            // gain -- the results are normalized, so the focal point is identical either
            // way.
            let input = downscaled(boxed.value)
            let handler = VNImageRequestHandler(cgImage: input,
                                                orientation: orientation,
                                                options: [:])

            let faces = VNDetectFaceRectanglesRequest()
            if (try? handler.perform([faces])) != nil,
               let found = faces.results, !found.isEmpty {
                return point(centering: union(of: found.map(\.boundingBox)))
            }

            // Deliberately not reached unless asked for: merely constructing this request
            // loads a model that costs a quarter of a gigabyte for the rest of the run.
            guard mode == .scenes else { return .center }

            let saliency = VNGenerateAttentionBasedSaliencyImageRequest()
            if (try? handler.perform([saliency])) != nil,
               let observation = saliency.results?.first,
               let objects = observation.salientObjects, !objects.isEmpty {
                return point(centering: union(of: objects.map(\.boundingBox)))
            }

            return .center
            }
        }.value
    }

    /// Well above what the face detector needs for a face big enough to matter in a photo
    /// filling a wall tile, and far below what the slideshow loads for display.
    private static let detectionLongEdge = 800

    private static func downscaled(_ image: CGImage) -> CGImage {
        let longEdge = max(image.width, image.height)
        guard longEdge > detectionLongEdge else { return image }
        let scale = Double(detectionLongEdge) / Double(longEdge)
        let width = Int((Double(image.width) * scale).rounded())
        let height = Int((Double(image.height) * scale).rounded())
        guard width > 0, height > 0,
              let context = CGContext(data: nil,
                                      width: width,
                                      height: height,
                                      bitsPerComponent: 8,
                                      bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        else { return image }
        context.interpolationQuality = .medium
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage() ?? image
    }

    /// Everything interesting in one rectangle.
    ///
    /// The union rather than the largest: a photo of three people has three faces, and
    /// framing on the biggest would crop the other two out. The union's center is the point
    /// that keeps the most of the group.
    private static func union(of boxes: [CGRect]) -> CGRect {
        boxes.dropFirst().reduce(boxes[0]) { $0.union($1) }
    }

    /// Vision reports normalized rectangles from the *bottom* left; `UnitPoint` measures
    /// from the top. Getting this wrong puts the crop on a subject's feet.
    private static func point(centering box: CGRect) -> UnitPoint {
        UnitPoint(x: min(max(box.midX, 0), 1),
                  y: min(max(1 - box.midY, 0), 1))
    }

    /// `PHImageManager` usually hands back an upright image, but not always, and Vision
    /// takes the orientation separately rather than reading it off the `UIImage`.
    private static func cgOrientation(_ orientation: UIImage.Orientation) -> CGImagePropertyOrientation {
        switch orientation {
        case .up: return .up
        case .down: return .down
        case .left: return .left
        case .right: return .right
        case .upMirrored: return .upMirrored
        case .downMirrored: return .downMirrored
        case .leftMirrored: return .leftMirrored
        case .rightMirrored: return .rightMirrored
        @unknown default: return .up
        }
    }
}
