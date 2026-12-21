import CoreGraphics
import Foundation

/// Which part of a camera's frame survives the crop.
///
/// Cropping to the center is the only defensible default, but it is routinely the wrong
/// answer: a camera angled down at a doorway keeps its useful third at the bottom, and one
/// mounted off to the side of a driveway keeps it on one edge. The anchor says, per camera,
/// where in the frame the visible window sits.
///
/// Each axis runs 0 (hard against the leading or top edge of the frame) through 0.5
/// (centered, the default) to 1 (trailing or bottom). Only the axis that actually overflows
/// has any effect, and which one that is depends on the cell's shape against the camera's,
/// so both are stored.
public struct CameraCropAnchor: Equatable, Sendable {
    public var horizontal: Double
    public var vertical: Double

    public static let center = CameraCropAnchor(horizontal: 0.5, vertical: 0.5)

    /// Clamped on the way in: these reach the app from hand-editable JSON, and an anchor
    /// outside 0...1 would slide the picture clean out of its cell with no way back except
    /// editing the file again.
    public init(horizontal: Double, vertical: Double) {
        self.horizontal = min(max(horizontal, 0), 1)
        self.vertical = min(max(vertical, 0), 1)
    }

    /// `WidgetConfig` is a flat string map so layouts stay readable JSON, so the pair
    /// travels as `"0.50,0.30"`.
    public var storageValue: String {
        String(format: "%.3f,%.3f", horizontal, vertical)
    }

    /// Returns `nil` rather than a default for anything unparseable, so a caller can tell
    /// "never set" apart from "deliberately centered".
    public init?(storageValue: String) {
        let parts = storageValue.split(separator: ",")
        guard parts.count == 2,
              let h = Double(parts[0].trimmingCharacters(in: .whitespaces)),
              let v = Double(parts[1].trimmingCharacters(in: .whitespaces)),
              h.isFinite, v.isFinite else { return nil }
        self.init(horizontal: h, vertical: v)
    }

    /// The config key holding this camera's anchor. Per camera *and* per tile: the crop
    /// that looks right depends on the shape of the cell, which belongs to the tile.
    public static func configKey(cameraID: String) -> String { "crop_\(cameraID)" }
}

public extension CameraGridMetrics {
    /// How far to slide a picture of `drawn` size inside a `cell` so that `anchor` is the
    /// part left showing.
    ///
    /// Zero is centered, which is what the nested frames do on their own. The shift is
    /// measured against the overflow — the part being cropped away — so an anchor of 0
    /// moves the picture right by exactly half the overflow, bringing its left edge flush
    /// with the cell, and never further than that.
    ///
    /// Overflow is floored at zero so a picture that already fits, as in fit mode, stays
    /// put: there is nothing being cropped, so there is nothing for an anchor to choose.
    static func cropOffset(drawn: CGSize,
                           in cell: CGSize,
                           anchor: CameraCropAnchor) -> CGSize {
        AspectGeometry.offsetShowing(
            anchor: CGPoint(x: anchor.horizontal, y: anchor.vertical),
            drawn: drawn,
            in: cell)
    }

    /// Whether this camera in this cell has anything to crop on each axis, so an editor can
    /// hide a slider that cannot do anything rather than showing one that looks broken.
    static func croppedAxes(aspectRatio: CGFloat,
                            in cell: CGSize) -> (horizontal: Bool, vertical: Bool) {
        let drawn = coverSize(for: aspectRatio, in: cell)
        return (drawn.width - cell.width > 0.5, drawn.height - cell.height > 0.5)
    }
}
