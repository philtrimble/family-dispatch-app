import Foundation
import SwiftUI

/// Which layer a tile lives on.
///
/// `fixed` tiles are the base layer of the board and are kept from overlapping each other:
/// dropping one into an occupied region displaces the tiles already there. `floating` tiles
/// sit above the whole base layer and may overlap anything, including each other.
public enum TileLayer: String, Codable, Sendable, CaseIterable, Identifiable {
    case fixed
    case floating

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .fixed: return "Fixed"
        case .floating: return "Floating"
        }
    }
}

/// A single placed widget on the board. Position/size are in grid cells, so the layout is
/// resolution-independent and the drag/resize editor just mutates these ints.
public struct LayoutTile: Identifiable, Codable, Equatable, Sendable {
    public var id: UUID
    public var kind: WidgetKind
    public var x: Int
    public var y: Int
    public var width: Int
    public var height: Int
    public var config: WidgetConfig
    /// Base layer by default, so a board written before layers existed loads as all-fixed.
    public var layer: TileLayer

    public init(id: UUID = UUID(),
                kind: WidgetKind,
                x: Int, y: Int, width: Int, height: Int,
                config: WidgetConfig = .init(),
                layer: TileLayer = .fixed) {
        self.id = id
        self.kind = kind
        self.x = x; self.y = y; self.width = width; self.height = height
        self.config = config
        self.layer = layer
    }

    private enum CodingKeys: String, CodingKey {
        case id, kind, x, y, width, height, config, layer
    }

    /// Decoded by hand so a `settings.json` written before `layer` existed still loads.
    /// The synthesized initializer throws on the missing key, and `SettingsStore` treats
    /// any decode failure as "no saved settings" — which would silently reset a board the
    /// user had already arranged.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        kind = try container.decode(WidgetKind.self, forKey: .kind)
        x = try container.decode(Int.self, forKey: .x)
        y = try container.decode(Int.self, forKey: .y)
        width = try container.decode(Int.self, forKey: .width)
        height = try container.decode(Int.self, forKey: .height)
        config = try container.decodeIfPresent(WidgetConfig.self, forKey: .config) ?? .init()
        layer = try container.decodeIfPresent(TileLayer.self, forKey: .layer) ?? .fixed
    }
}

/// The whole board: a grid of `columns` × `rows` cells with tiles placed inside it.
///
/// `Sendable` because it is a value type whose every member already is, and because
/// `BoardLayout.default` is a `static let` — without the conformance that global is not
/// concurrency-safe under the Swift 6 language mode.
public struct BoardLayout: Codable, Equatable, Sendable {
    public var columns: Int
    public var rows: Int
    public var spacing: Double
    public var tiles: [LayoutTile]
    /// Board-wide backdrop as `#RRGGBB`. Black by default — it is a wall display in a
    /// kitchen, and anything lighter is a lamp at night.
    public var background: String

    public static let defaultBackground = "#000000"

    public init(columns: Int,
                rows: Int,
                spacing: Double = 8,
                tiles: [LayoutTile],
                background: String = BoardLayout.defaultBackground) {
        self.columns = columns
        self.rows = rows
        self.spacing = spacing
        self.tiles = tiles
        self.background = background
    }

    private enum CodingKeys: String, CodingKey {
        case columns, rows, spacing, tiles, background
    }

    // MARK: Grid density

    /// Past this the editor's cells are smaller than a fingertip and the dot grid is
    /// noise rather than guidance.
    public static let maximumGridSide = 96

    /// Halve the cell size: twice as many columns and rows, with every tile rescaled so the
    /// board looks exactly as it did.
    ///
    /// The rescale is what makes this safe, and it is exact rather than approximate.
    /// Doubling the grid while doubling every span leaves each tile's frame on precisely
    /// the same pixels, because the extra gutter introduced between the two halves of a
    /// cell is the same gutter the tile now spans across. Without the rescale every tile
    /// would keep its cell count, collapse to a quarter of its area and pile into the
    /// top-left corner — which is what makes "just change the grid" a destructive edit.
    ///
    /// Returns `false` and changes nothing if the result would exceed `maximumGridSide`.
    @discardableResult
    public mutating func refineGrid(by factor: Int = 2) -> Bool {
        guard factor >= 2,
              columns * factor <= Self.maximumGridSide,
              rows * factor <= Self.maximumGridSide else { return false }

        columns *= factor
        rows *= factor
        tiles = tiles.map { tile in
            var scaled = tile
            scaled.x *= factor
            scaled.y *= factor
            scaled.width *= factor
            scaled.height *= factor
            return scaled
        }
        return true
    }

    /// Whether the grid can be coarsened without moving or resizing anything.
    ///
    /// Only when every tile sits on, and spans, a whole number of the larger cells. A tile
    /// at an odd column has no equivalent in the coarser grid, and rounding it would shift
    /// the board silently — better to refuse and say so than to approximate.
    public func canCoarsenGrid(by factor: Int = 2) -> Bool {
        guard factor >= 2, columns % factor == 0, rows % factor == 0,
              columns / factor >= 1, rows / factor >= 1 else { return false }
        return tiles.allSatisfy {
            $0.x % factor == 0 && $0.y % factor == 0
                && $0.width % factor == 0 && $0.height % factor == 0
        }
    }

    /// The inverse of `refineGrid`, when `canCoarsenGrid` allows it.
    @discardableResult
    public mutating func coarsenGrid(by factor: Int = 2) -> Bool {
        guard canCoarsenGrid(by: factor) else { return false }

        columns /= factor
        rows /= factor
        tiles = tiles.map { tile in
            var scaled = tile
            scaled.x /= factor
            scaled.y /= factor
            scaled.width /= factor
            scaled.height /= factor
            return scaled
        }
        return true
    }

    /// Hand-decoded for the same reason `LayoutTile` is: a board saved before `background`
    /// existed must still load, and `SettingsStore` treats a decode failure as "no saved
    /// settings" and silently resets to the default arrangement.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        columns = try container.decode(Int.self, forKey: .columns)
        rows = try container.decode(Int.self, forKey: .rows)
        spacing = try container.decodeIfPresent(Double.self, forKey: .spacing) ?? 8
        tiles = try container.decode([LayoutTile].self, forKey: .tiles)
        background = try container.decodeIfPresent(String.self, forKey: .background)
            ?? BoardLayout.defaultBackground
    }

    /// The resolved backdrop, falling back to black if the stored value is unparseable.
    public var backgroundColor: Color {
        Color(hexString: background) ?? .black
    }
}

// MARK: - Editing

public extension LayoutTile {
    /// Keep a tile inside the board.
    ///
    /// Size is clamped before position so an oversized tile shrinks in place rather than
    /// being shoved off the far edge — dragging a tile's corner past the boundary should
    /// stop growing it, not teleport it.
    func clamped(columns: Int, rows: Int) -> LayoutTile {
        var tile = self
        tile.width = min(max(1, tile.width), max(1, columns))
        tile.height = min(max(1, tile.height), max(1, rows))
        tile.x = min(max(0, tile.x), columns - tile.width)
        tile.y = min(max(0, tile.y), rows - tile.height)
        return tile
    }

    /// The cells this tile covers.
    func covers(column: Int, row: Int) -> Bool {
        (x..<(x + width)).contains(column) && (y..<(y + height)).contains(row)
    }

    /// Whether two tiles share any cell.
    func intersects(_ other: LayoutTile) -> Bool {
        x < other.x + other.width && other.x < x + width &&
        y < other.y + other.height && other.y < y + height
    }
}

public extension BoardLayout {
    func tile(_ id: UUID) -> LayoutTile? { tiles.first { $0.id == id } }

    /// Draw order: the whole fixed base layer first, then everything floating on top of
    /// it. Within a layer, array order is the z-order.
    var orderedTiles: [LayoutTile] {
        tiles.filter { $0.layer == .fixed } + tiles.filter { $0.layer == .floating }
    }

    var fixedTiles: [LayoutTile] { tiles.filter { $0.layer == .fixed } }

    /// Push `fixed` tiles apart until none of them overlap. Floating tiles are ignored
    /// entirely — they are allowed to sit on top of anything.
    ///
    /// `pinning` is normally the tile the user just dragged: it keeps exactly the position
    /// it was dropped at, and everything else yields around it. Displacement is vertical
    /// only, which is what keeps the result predictable — a tile nudged sideways doesn't
    /// set off a cascade across the whole board.
    ///
    /// There is deliberately no upward compaction. "Gravity" would tidy the board, but it
    /// would also collapse a deliberately sparse arrangement, and this board is a specific
    /// design rather than a packed grid. Tiles move only when something forces them to.
    mutating func resolveFixedOverlaps(pinning pinnedID: UUID? = nil) {
        var settled: [LayoutTile] = []
        var pending = fixedTiles

        // The pinned tile is placed first, so it wins any contested cells.
        if let pinnedID, let index = pending.firstIndex(where: { $0.id == pinnedID }) {
            settled.append(pending.remove(at: index).clamped(columns: columns, rows: rows))
        }
        // Top-to-bottom, left-to-right, so repeated runs displace tiles the same way.
        pending.sort { ($0.y, $0.x) < ($1.y, $1.x) }

        for tile in pending {
            settled.append(placement(for: tile, against: settled))
        }

        // Write back in place: the array order is the z-order and must not be disturbed.
        for tile in settled {
            guard let index = tiles.firstIndex(where: { $0.id == tile.id }) else { continue }
            tiles[index] = tile
        }
    }

    /// Find a home for a displaced tile, trying hardest to keep it whole.
    ///
    /// 1. Move it, at full size — straight down first, then wrapping to the top, then
    ///    anywhere on the board. Keeping the tile's size is worth more than keeping its
    ///    position, so this is always preferred.
    /// 2. Failing that, shrink it to the largest rectangle that does fit, as near to where
    ///    it was as possible.
    ///
    /// Only a board with no free cell at all falls through, which is a genuine
    /// impossibility rather than a bug: the fixed layer cannot hold more than
    /// `columns * rows` cells.
    private func placement(for tile: LayoutTile, against settled: [LayoutTile]) -> LayoutTile {
        let candidate = tile.clamped(columns: columns, rows: rows)
        if let moved = relocated(candidate, against: settled) { return moved }
        if let shrunk = shrunk(candidate, against: settled) { return shrunk }
        return candidate
    }

    /// Somewhere this tile fits without changing size.
    ///
    /// Downward first, then wrapping, before considering the rest of the board: a tile
    /// that gets pushed straight down is easy to follow, whereas one that jumps across the
    /// board looks like it was lost.
    private func relocated(_ tile: LayoutTile, against settled: [LayoutTile]) -> LayoutTile? {
        let lastRow = rows - tile.height
        let lastColumn = columns - tile.width
        guard lastRow >= 0, lastColumn >= 0 else { return nil }

        for row in tile.y...lastRow where clears(tile, at: row, of: settled) {
            var moved = tile
            moved.y = row
            return moved
        }
        for row in 0..<tile.y where clears(tile, at: row, of: settled) {
            var moved = tile
            moved.y = row
            return moved
        }
        for row in 0...lastRow {
            for column in 0...lastColumn {
                var probe = tile
                probe.x = column
                probe.y = row
                if !settled.contains(where: { $0.intersects(probe) }) { return probe }
            }
        }
        return nil
    }

    /// The largest rectangle no bigger than the tile that fits somewhere, preferring more
    /// area and then less movement — so a tile squeezed from above keeps its width and
    /// loses height rather than collapsing to a square somewhere unrelated.
    private func shrunk(_ tile: LayoutTile, against settled: [LayoutTile]) -> LayoutTile? {
        var best: LayoutTile?
        var bestArea = 0
        var bestDistance = Int.max

        for height in stride(from: tile.height, through: 1, by: -1) {
            for width in stride(from: tile.width, through: 1, by: -1) {
                let area = width * height
                // Nothing this size or smaller can beat what we already have.
                if area < bestArea { continue }
                guard height <= rows, width <= columns else { continue }

                for row in 0...(rows - height) {
                    for column in 0...(columns - width) {
                        var probe = tile
                        probe.x = column
                        probe.y = row
                        probe.width = width
                        probe.height = height
                        guard !settled.contains(where: { $0.intersects(probe) }) else { continue }

                        let distance = abs(column - tile.x) + abs(row - tile.y)
                        if area > bestArea || (area == bestArea && distance < bestDistance) {
                            best = probe
                            bestArea = area
                            bestDistance = distance
                        }
                    }
                }
            }
        }
        return best
    }

    private func clears(_ tile: LayoutTile, at row: Int, of settled: [LayoutTile]) -> Bool {
        var probe = tile
        probe.y = row
        return !settled.contains { $0.intersects(probe) }
    }

    /// Apply an edit to one tile, re-clamping it to the board afterwards. No-op if the id
    /// is unknown, so a stale selection can't corrupt the layout.
    mutating func update(_ id: UUID, _ transform: (inout LayoutTile) -> Void) {
        guard let index = tiles.firstIndex(where: { $0.id == id }) else { return }
        var tile = tiles[index]
        transform(&tile)
        tiles[index] = tile.clamped(columns: columns, rows: rows)
    }

    mutating func remove(_ id: UUID) {
        tiles.removeAll { $0.id == id }
    }

    /// Move a tile to the end of the array, which is the top of the z-order. Tiles are
    /// allowed to overlap (the default layout stacks step counters over the photo tile),
    /// so "which one do I grab" is decided by draw order.
    mutating func bringToFront(_ id: UUID) {
        guard let index = tiles.firstIndex(where: { $0.id == id }) else { return }
        let tile = tiles.remove(at: index)
        tiles.append(tile)
    }

    /// Append a tile, preferring the first fully-unoccupied slot of the requested size.
    /// Overlap is legal, so this is a convenience to avoid burying the new tile — it falls
    /// back to the origin when the board is full.
    @discardableResult
    mutating func addTile(kind: WidgetKind,
                          width: Int = 3,
                          height: Int = 3,
                          layer: TileLayer = .fixed) -> UUID {
        let w = min(max(1, width), columns)
        let h = min(max(1, height), rows)
        let slot = firstFreeSlot(width: w, height: h) ?? (0, 0)
        let tile = LayoutTile(kind: kind, x: slot.column, y: slot.row,
                              width: w, height: h, layer: layer)
        tiles.append(tile)
        if layer == .fixed { resolveFixedOverlaps(pinning: tile.id) }
        return tile.id
    }

    /// Scan row-major for a rect of the given size that no existing tile touches.
    func firstFreeSlot(width: Int, height: Int) -> (column: Int, row: Int)? {
        guard width <= columns, height <= rows else { return nil }
        for row in 0...(rows - height) {
            for column in 0...(columns - width) {
                let occupied = tiles.contains { tile in
                    (column..<(column + width)).contains { c in
                        (row..<(row + height)).contains { r in tile.covers(column: c, row: r) }
                    }
                }
                if !occupied { return (column, row) }
            }
        }
        return nil
    }
}

public extension BoardLayout {
    /// The board a fresh install opens on.
    ///
    /// This used to mirror one particular DAKboard setup, down to two Home Assistant pet-step
    /// sensors and a "Married for" counter dated to a specific wedding. That is fine for one
    /// kitchen and wrong for a shipped app: on any other Mac those tiles cannot resolve, so
    /// the first thing a new user — or App Review — saw was two permanently broken tiles and
    /// a stranger's anniversary.
    ///
    /// Every tile here must render something sensible on a Mac that has just installed the
    /// app and configured nothing. That rules out more kinds than it admits:
    ///
    ///   • `homeassistant.entity` needs a server address and a token, and names an entity
    ///     that exists only on one person's installation. On anyone else's machine it is a
    ///     permanently broken tile.
    ///   • `homekit.cameraGrid` and `homekit.accessories` need a configured Home.
    ///   • `camera.stream` needs an RTSP address typed in by hand.
    ///   • `fetch.value` and `notes.*` need content before they say anything.
    ///   • `datetime.counter` needs a date that means something to the person reading it;
    ///     shipped with one, it is either blank or someone else's anniversary.
    ///
    /// What is left are the four that degrade honestly: the clock works with no permission
    /// at all, and calendar, weather and photos each prompt once and then fill in. A first
    /// launch therefore shows a working board and three permission prompts, not a grid of
    /// errors — which is also what App Review sees.
    ///
    /// Grid: 24 columns × 24 rows — half-size cells, so a tile can be placed and sized in
    /// steps of roughly 45 x 80 points on a 1080x1920 panel instead of 90 x 160. The tile
    /// spans below are in those finer cells, so they read as twice the numbers a 12x12
    /// board would use for the same arrangement.
    static let `default` = BoardLayout(
        columns: 24,
        rows: 24,
        spacing: 6,
        tiles: [
            // --- Banner: the one tile that needs nothing whatsoever ---
            LayoutTile(kind: "datetime.clock",       x: 0, y: 0, width: 24, height: 4),

            // --- Weather strip ---
            LayoutTile(kind: "weather.current",      x: 0, y: 4, width: 10, height: 5),
            LayoutTile(kind: "weather.forecast",     x: 10, y: 4, width: 14, height: 5),

            // --- Body: agenda beside the slideshow ---
            LayoutTile(kind: "applecalendar.agenda", x: 0, y: 9, width: 13, height: 15),
            LayoutTile(kind: "photos.slideshow",     x: 13, y: 9, width: 11, height: 15),
        ]
    )
}
