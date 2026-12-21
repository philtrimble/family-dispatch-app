import CoreGraphics

/// Maps between a `BoardLayout`'s grid cells and on-screen points.
///
/// Lifted out of `DashboardRootView` so the renderer and the layout editor agree by
/// construction. The editor needs the inverse mapping — a drag measured in points has to
/// resolve to a grid cell — and if the two ever disagreed, tiles would land somewhere
/// other than where they were dropped. Keeping both directions in one place makes that
/// class of bug impossible rather than merely unlikely.
///
/// A plain value type with no SwiftUI dependency, so the arithmetic is unit-testable.
public struct BoardGeometry: Equatable, Sendable {
    public let size: CGSize
    public let columns: Int
    public let rows: Int
    public let spacing: Double

    public init(size: CGSize, columns: Int, rows: Int, spacing: Double) {
        self.size = size
        self.columns = max(1, columns)
        self.rows = max(1, rows)
        self.spacing = max(0, spacing)
    }

    public init(size: CGSize, layout: BoardLayout) {
        self.init(size: size,
                  columns: layout.columns,
                  rows: layout.rows,
                  spacing: layout.spacing)
    }

    // MARK: Cell metrics

    /// Every column sits behind one `spacing` gutter and the last one is followed by a
    /// trailing gutter, hence `columns + 1` gutters in total.
    public var cellWidth: Double {
        max(0, (size.width - spacing * Double(columns + 1)) / Double(columns))
    }

    public var cellHeight: Double {
        max(0, (size.height - spacing * Double(rows + 1)) / Double(rows))
    }

    /// Distance between the leading edges of two adjacent cells.
    public var columnStride: Double { cellWidth + spacing }
    public var rowStride: Double { cellHeight + spacing }

    // MARK: Grid -> points

    public func originX(column: Int) -> Double { spacing + Double(column) * columnStride }
    public func originY(row: Int) -> Double { spacing + Double(row) * rowStride }

    /// A tile spanning `n` cells covers `n` cells plus the `n - 1` gutters between them.
    public func width(spanning cells: Int) -> Double {
        cellWidth * Double(cells) + spacing * Double(cells - 1)
    }

    public func height(spanning cells: Int) -> Double {
        cellHeight * Double(cells) + spacing * Double(cells - 1)
    }

    public func frame(for tile: LayoutTile) -> CGRect {
        CGRect(x: originX(column: tile.x),
               y: originY(row: tile.y),
               width: width(spanning: tile.width),
               height: height(spanning: tile.height))
    }

    // MARK: Points -> grid

    /// Convert a horizontal drag distance into a whole number of cells. Rounding (rather
    /// than truncating) means a tile snaps to the nearest cell once dragged past halfway,
    /// which is what makes dragging feel like it tracks the cursor.
    public func columnDelta(forDX dx: Double) -> Int {
        guard columnStride > 0 else { return 0 }
        return Int((dx / columnStride).rounded())
    }

    public func rowDelta(forDY dy: Double) -> Int {
        guard rowStride > 0 else { return 0 }
        return Int((dy / rowStride).rounded())
    }

    /// The cell containing a point, clamped to the board. Used to decide where a
    /// newly-added tile lands when the user taps an empty area.
    public func cell(at point: CGPoint) -> (column: Int, row: Int) {
        guard columnStride > 0, rowStride > 0 else { return (0, 0) }
        let c = Int((point.x - spacing) / columnStride)
        let r = Int((point.y - spacing) / rowStride)
        return (min(max(0, c), columns - 1), min(max(0, r), rows - 1))
    }
}
