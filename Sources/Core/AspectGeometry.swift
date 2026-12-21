import CoreGraphics
import SwiftUI

/// Fitting a picture of one shape into a box of another.
///
/// Shared because the camera grid and the photo slideshow are the same problem twice: both
/// cover a box with a picture that is the wrong shape and have to decide what falls outside
/// it. They differ only in how that decision is made — a camera is told where to look, a
/// photo is asked.
public enum AspectGeometry {
    /// The size a picture of `aspectRatio` must be drawn at to cover `box` completely,
    /// overflowing on one axis.
    public static func coverSize(for aspectRatio: CGFloat, in box: CGSize) -> CGSize {
        guard aspectRatio > 0, box.width > 0, box.height > 0 else { return box }
        return box.width / box.height < aspectRatio
            ? CGSize(width: box.height * aspectRatio, height: box.height)
            : CGSize(width: box.width, height: box.width / aspectRatio)
    }

    /// The size a picture of `aspectRatio` must be drawn at to sit wholly inside `box`.
    public static func fitSize(for aspectRatio: CGFloat, in box: CGSize) -> CGSize {
        guard aspectRatio > 0, box.width > 0, box.height > 0 else { return box }
        return box.width / box.height < aspectRatio
            ? CGSize(width: box.width, height: box.width / aspectRatio)
            : CGSize(width: box.height * aspectRatio, height: box.height)
    }

    /// How far the overflow may be slid before a box edge would show through.
    public static func slack(drawn: CGSize, in box: CGSize) -> CGSize {
        CGSize(width: max(0, (drawn.width - box.width) / 2),
               height: max(0, (drawn.height - box.height) / 2))
    }

    /// Offset for "show *this part* of what is being cropped away", where 0 is hard against
    /// the leading or top edge, 0.5 centered and 1 trailing or bottom.
    ///
    /// Measured against the overflow, so an anchor can never pull a picture edge inside the
    /// box and expose background.
    public static func offsetShowing(anchor: CGPoint, drawn: CGSize, in box: CGSize) -> CGSize {
        let room = slack(drawn: drawn, in: box)
        return CGSize(width: (0.5 - anchor.x) * room.width * 2,
                      height: (0.5 - anchor.y) * room.height * 2)
    }

    /// Offset that brings `focus` — a point in the picture, 0...1 from its top-left — as
    /// close to the center of the box as the overflow allows.
    ///
    /// Clamped rather than satisfied exactly: a face in the corner of a photo cannot be
    /// centered in a box that the photo only just covers, and sliding far enough to try
    /// would pull the photo's edge into view. Clamping keeps the box full and gets the
    /// focus as close to the middle as there is room for, which is the whole of what can
    /// honestly be promised.
    public static func offsetCentering(focus: UnitPoint, drawn: CGSize, in box: CGSize) -> CGSize {
        let room = slack(drawn: drawn, in: box)
        let wanted = CGSize(width: drawn.width * (0.5 - focus.x),
                            height: drawn.height * (0.5 - focus.y))
        return CGSize(width: min(max(wanted.width, -room.width), room.width),
                      height: min(max(wanted.height, -room.height), room.height))
    }

    /// Where `focus` actually lands inside the box once `offsetCentering` has done what it
    /// can, as a unit point of the box.
    ///
    /// A zoom anchored here leaves the focus stationary, so a slow Ken Burns push cannot
    /// walk a face back out of frame — which it will if it is anchored at the center and
    /// the face is not there.
    public static func focusAnchorInBox(focus: UnitPoint,
                                        drawn: CGSize,
                                        in box: CGSize) -> UnitPoint {
        guard box.width > 0, box.height > 0 else { return .center }
        let shift = offsetCentering(focus: focus, drawn: drawn, in: box)
        let originX = (box.width - drawn.width) / 2 + shift.width
        let originY = (box.height - drawn.height) / 2 + shift.height
        let x = (originX + focus.x * drawn.width) / box.width
        let y = (originY + focus.y * drawn.height) / box.height
        return UnitPoint(x: min(max(x, 0), 1), y: min(max(y, 0), 1))
    }
}
