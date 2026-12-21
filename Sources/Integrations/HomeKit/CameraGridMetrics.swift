import CoreGraphics

/// Row-snapping arithmetic for the camera grid, kept out of the view so it can be tested.
///
/// Deliberately free of HomeKit and SwiftUI: the sizing is the part that is easy to get
/// subtly wrong — an off-by-one in the row count leaves exactly the sliced row, or exactly
/// the camera-sized hole, that the feature exists to remove — and it is not something a
/// running board makes obvious.
public enum CameraGridMetrics {
    public static let spacing: CGFloat = 8
    public static let adaptiveMinimum: CGFloat = 160

    /// Below this a camera is too small to read at across-the-kitchen distance, so the grid
    /// stops cramming rows in and lets the surplus scroll instead.
    public static let minimumRowHeight: CGFloat = 48

    /// What the grid will actually lay out. `configured` of 0 means "fit as many as it can",
    /// which SwiftUI only resolves at layout time, so the same rule is reproduced here.
    public static func columnCount(forWidth width: CGFloat,
                                   configured: Int,
                                   spacing: CGFloat = spacing,
                                   minimum: CGFloat = adaptiveMinimum) -> Int {
        if configured > 0 { return configured }
        guard width > 0, minimum > 0 else { return 1 }
        return max(1, Int((width + spacing) / (minimum + spacing)))
    }

    /// Rows the grid will actually draw — one per started row of cameras.
    ///
    /// The distinction between this and "rows the tile has room for" is the whole point:
    /// sizing cells against the latter reserves height for a row that is never drawn, and
    /// the reservation shows up as a camera-sized gap along the bottom edge.
    public static func rowCount(cameraCount: Int, columns: Int) -> Int {
        guard cameraCount > 0, columns >= 1 else { return 0 }
        return (cameraCount + columns - 1) / columns
    }

    /// Cell height that divides `size` among the rows the cameras actually occupy, or `nil`
    /// when the tile has no usable area yet — during the first layout pass, for one.
    ///
    /// Every cell gets the same height, so a grid of mixed-ratio cameras still ends on a row
    /// boundary. The height is whatever makes the rows meet the tile's bottom edge exactly;
    /// how close that lands to the cameras' own proportions is a property of the tile's
    /// shape, which `cellAspectRatio` reports and the board layout chooses.
    public static func rowHeight(in size: CGSize,
                                 columns: Int,
                                 cameraCount: Int,
                                 spacing: CGFloat = spacing,
                                 minimumRowHeight: CGFloat = minimumRowHeight) -> CGFloat? {
        guard columns >= 1, cameraCount > 0, size.width > 0, size.height > 0 else { return nil }

        let needed = rowCount(cameraCount: cameraCount, columns: columns)
        guard needed >= 1 else { return nil }

        // More cameras than the tile can show legibly: fall back to as many whole rows as
        // stay readable and let the rest scroll, rather than shrinking every camera to a
        // stripe. At least one row always, so a very short tile shows a camera not nothing.
        let legible = max(1, Int(((size.height + spacing) / (minimumRowHeight + spacing)).rounded(.down)))
        let rows = CGFloat(max(1, min(needed, legible)))

        return (size.height - spacing * (rows - 1)) / rows
    }

    /// The size a picture of `aspectRatio` must be drawn at to cover `size` completely,
    /// overflowing on one axis so the cell can crop it.
    ///
    /// `HMCameraView` scales its picture to its own bounds without preserving the aspect
    /// ratio, so a 16:9 camera in a squarer cell comes out visibly stretched. Giving the
    /// view a frame that already has the picture's proportions and clipping it to the cell
    /// is what turns that stretch into a crop — and it is correct whichever way the view
    /// behaves, since a view whose bounds already match the picture has nothing to distort.
    ///
    /// The arithmetic is shared with the photo slideshow in `AspectGeometry`; these names
    /// stay because the camera code reads better for them.
    public static func coverSize(for aspectRatio: CGFloat, in size: CGSize) -> CGSize {
        AspectGeometry.coverSize(for: aspectRatio, in: size)
    }

    /// The size a picture of `aspectRatio` must be drawn at to sit wholly inside `size`,
    /// leaving bars on one axis. The alternative to cropping when the whole frame matters
    /// more than filling the cell.
    public static func fitSize(for aspectRatio: CGFloat, in size: CGSize) -> CGSize {
        AspectGeometry.fitSize(for: aspectRatio, in: size)
    }

    /// The shape each cell ends up with once the rows are sized to fill `size`.
    ///
    /// Filling the tile exactly and matching the cameras' own aspect ratio are the same
    /// thing only when the tile happens to be the right shape, so this reports how far one
    /// has had to give for the other.
    public static func cellAspectRatio(in size: CGSize,
                                       columns: Int,
                                       cameraCount: Int,
                                       spacing: CGFloat = spacing) -> CGFloat? {
        guard columns >= 1,
              let height = rowHeight(in: size,
                                     columns: columns,
                                     cameraCount: cameraCount,
                                     spacing: spacing),
              height > 0 else { return nil }

        let cols = CGFloat(columns)
        let cellWidth = (size.width - spacing * (cols - 1)) / cols
        guard cellWidth > 0 else { return nil }
        return cellWidth / height
    }
}
