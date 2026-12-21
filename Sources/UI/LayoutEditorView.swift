import SwiftUI

/// Phase 2 drag/resize layout editor.
///
/// Edits the live board rather than an abstract canvas: the real widgets keep rendering
/// underneath the editing chrome, so what you arrange is literally what you get. Every
/// committed edit is written straight to `SettingsStore` and persisted — a wall display
/// can lose power at any moment, so there is no unsaved-changes state to lose.
///
/// Overlap rules come from `TileLayer`: the `fixed` base layer is kept disjoint and
/// displaces on collision, while `floating` tiles ride on top and may overlap anything.
///
/// The board is drawn *inset* from the window rather than filling it. macOS reserves a
/// drag strip along the top edge of the window — hiding the Catalyst titlebar does not
/// remove it, and no public API disables it — so a tile in row 0 could never be grabbed
/// without the whole window coming with it. Insetting moves every tile, including the top
/// row, clear of that strip, and turns the strip into a deliberate "move the window" grip.
struct LayoutEditorView: View {
    @EnvironmentObject private var registry: WidgetRegistry
    @EnvironmentObject private var settings: SettingsStore

    let onDone: () -> Void

    @State private var selection: UUID?
    @State private var drag: ActiveDrag?
    @State private var showingResetConfirm = false
    /// Wrapped rather than a bare `UUID` because `sheet(item:)` needs `Identifiable`, and
    /// retroactively conforming a stdlib type warns under the Swift 6 language mode.
    @State private var configuring: ConfiguringTile?
    @FocusState private var boardFocused: Bool

    /// Named so drag translations are measured against the board, not against the tile
    /// being dragged — see `moveGesture`.
    private static let boardSpace = "board"

    /// Clear of the macOS window-drag strip at the top, and of the toolbar at the bottom.
    private static let boardInset = EdgeInsets(top: 44, leading: 16, bottom: 80, trailing: 16)

    /// How far the pointer may travel during a click before it counts as a drag.
    private static let dragSlop: CGFloat = 4

    var body: some View {
        GeometryReader { outer in
            let inset = Self.boardInset
            let boardSize = CGSize(
                width: max(1, outer.size.width - inset.leading - inset.trailing),
                height: max(1, outer.size.height - inset.top - inset.bottom))
            let geometry = BoardGeometry(size: boardSize, layout: settings.layout)

            ZStack(alignment: .topLeading) {
                Color.black.ignoresSafeArea()

                board(geometry)
                    .frame(width: boardSize.width, height: boardSize.height)
                    .coordinateSpace(name: Self.boardSpace)
                    .offset(x: inset.leading, y: inset.top)
            }
            .frame(width: outer.size.width, height: outer.size.height)
        }
        .ignoresSafeArea()
        .preferredColorScheme(.dark)
        .overlay(alignment: .top) { windowDragHint }
        .overlay(alignment: .bottom) { toolbar }
        .focusable()
        .focused($boardFocused)
        .onAppear { boardFocused = true }
        .onKeyPress(action: handleKey)
        .confirmationDialog("Reset the board to its default layout?",
                            isPresented: $showingResetConfirm,
                            titleVisibility: .visible) {
            Button("Reset Layout", role: .destructive) {
                settings.layout = .default
                selection = nil
                settings.save()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This discards your arrangement and restores the original board.")
        }
        .sheet(item: $configuring) { target in
            configSheet(for: target.id)
        }
    }

    /// The selected tile's own configuration UI, supplied by whichever integration vends
    /// that widget kind. The editor knows nothing about entity ids or album pickers.
    @ViewBuilder
    private func configSheet(for id: UUID) -> some View {
        NavigationStack {
            if let tile = settings.layout.tile(id),
               let make = registry.descriptor(for: tile.kind)?.makeConfigView {
                make(configBinding(for: id))
                    // Pinned to the tile so the editor keeps one identity for the whole
                    // presentation. Without it, the `AnyView` returned here is opaque to
                    // SwiftUI's identity matching and every republish from the owning
                    // integration — every websocket push, for Home Assistant — rebuilds
                    // the view and resets its `@State`.
                    .id(id)
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Done") { configuring = nil }
                        }
                    }
            } else {
                // Reachable only if a layout references a kind no registered integration
                // provides — the same case `MissingWidgetView` covers on the board.
                ContentUnavailableView("Nothing to configure",
                                       systemImage: "slider.horizontal.3",
                                       description: Text("This tile has no settings."))
            }
        }
        .environmentObject(registry)
        .environmentObject(settings)
        // The sheet follows the tile's typeface but deliberately not its text size. A
        // tile set to 50% would otherwise shrink the very controls needed to undo it.
        .fontDesign(settings.layout.tile(id)
            .map { TileAppearance(config: $0.config).fontDesign } ?? .default)
        .frame(minWidth: 420, minHeight: 480)
    }

    /// Writes straight through to the stored layout so edits persist as they are made,
    /// matching how drags commit.
    private func configBinding(for id: UUID) -> Binding<WidgetConfig> {
        Binding(
            get: { settings.layout.tile(id)?.config ?? .init() },
            set: { newConfig in
                settings.layout.update(id) { $0.config = newConfig }
                settings.save()
            }
        )
    }

    /// What to call a tile in the picker: the integration's own name for the kind, falling
    /// back to the raw kind so a tile is never nameless.
    private func name(for tile: LayoutTile) -> String {
        registry.descriptor(for: tile.kind)?.displayName ?? tile.kind.rawValue
    }

    /// Whether the selected tile's kind offers any per-tile configuration.
    private var selectedIsConfigurable: Bool {
        guard let selection,
              let tile = settings.layout.tile(selection) else { return false }
        return registry.descriptor(for: tile.kind)?.makeConfigView != nil
    }

    // MARK: Grid density

    /// Halve or double the cell size.
    ///
    /// Both actions rescale every tile, so the board looks identical afterwards and only
    /// the granularity available for the *next* edit changes. Coarsening is refused rather
    /// than approximated when a tile does not sit on the larger grid — rounding it would
    /// move the board without saying so.
    private var gridDensityControl: some View {
        HStack(spacing: 6) {
            Button {
                var layout = settings.layout
                guard layout.coarsenGrid() else { return }
                settings.layout = layout
                settings.save()
            } label: {
                Label("Coarser grid", systemImage: "minus.magnifyingglass")
            }
            .labelStyle(.iconOnly)
            .disabled(!settings.layout.canCoarsenGrid())
            .help(settings.layout.canCoarsenGrid()
                  ? "Double the cell size"
                  : "Can't double the cell size: a tile doesn't line up with the larger grid")

            Text("\(settings.layout.columns)x\(settings.layout.rows)")
                .font(.system(size: 11).monospacedDigit())
                .foregroundStyle(.secondary)
                .help("Board grid. Smaller cells allow finer placement.")

            Button {
                var layout = settings.layout
                guard layout.refineGrid() else { return }
                settings.layout = layout
                settings.save()
            } label: {
                Label("Finer grid", systemImage: "plus.magnifyingglass")
            }
            .labelStyle(.iconOnly)
            .disabled(settings.layout.columns * 2 > BoardLayout.maximumGridSide
                      || settings.layout.rows * 2 > BoardLayout.maximumGridSide)
            .help("Halve the cell size for finer placement. Tiles keep their size and position.")
        }
    }

    // MARK: Board

    private func board(_ geometry: BoardGeometry) -> some View {
        ZStack(alignment: .topLeading) {
            // "Tap empty space to deselect" belongs to the background layer, *not* to the
            // enclosing ZStack. Attached to the ZStack it also covers every tile, so
            // selecting one came down to whether SwiftUI let the child's tap win over the
            // parent's — which is not a contract worth depending on. On macOS 15 the
            // parent fired too and cleared `selection` the instant a tile set it, so no
            // tile could ever be selected; the arrow keys went dead along with it, since
            // `handleKey` ignores every press while nothing is selected.
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(settings.layout.backgroundColor)
                .overlay {
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.18), lineWidth: 1)
                }
                .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                .onTapGesture { selection = nil }

            GridGuide(geometry: geometry)

            // Fixed base layer first, floating on top — same ordering the board uses.
            ForEach(settings.layout.orderedTiles) { tile in
                tileView(tile, geometry: geometry)
            }

            dropTarget(geometry)
        }
    }

    /// Where the in-flight drag will actually land. Drawn as a separate outline instead of
    /// moving the tile itself to its snapped cell — see `tileView` for why that matters.
    @ViewBuilder
    private func dropTarget(_ geometry: BoardGeometry) -> some View {
        if let drag, let tile = settings.layout.tile(drag.id) {
            let frame = geometry.frame(for: apply(drag, to: tile, geometry: geometry))
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.accentColor,
                              style: StrokeStyle(lineWidth: 2, dash: [7, 5]))
                .background(Color.accentColor.opacity(0.10),
                            in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .frame(width: frame.width, height: frame.height)
                .position(x: frame.midX, y: frame.midY)
                .allowsHitTesting(false)
        }
    }

    // MARK: Tiles

    private func tileView(_ tile: LayoutTile, geometry: BoardGeometry) -> some View {
        // Always the *committed* frame. Re-positioning a tile to its snapped cell mid-drag
        // moves the view out from under the cursor, which shifts the gesture's own
        // reference frame and makes the drag oscillate — the tile chases the pointer and
        // stutters. The tile instead follows the pointer continuously via `.offset`, and
        // the snapped destination is shown by `dropTarget`.
        let frame = geometry.frame(for: tile)
        let isSelected = selection == tile.id
        let isMoving = drag?.id == tile.id && drag?.mode == .move
        let follow = isMoving ? (drag?.translation ?? .zero) : .zero

        return ZStack {
            // The widget renders live but must not receive events, or dragging across a
            // scrollable widget (the calendar agenda) would scroll it instead of moving
            // the tile. The clear rectangle on top is the drag surface.
            registry.view(for: tile)
                .allowsHitTesting(false)
            Rectangle()
                .fill(.clear)
                .contentShape(Rectangle())
        }
        .frame(width: frame.width, height: frame.height)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay {
            // Floating tiles read as dashed so the two layers are tellable apart at a
            // glance, without having to select each tile to find out.
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(isSelected ? Color.accentColor : Color.white.opacity(0.25),
                              style: StrokeStyle(lineWidth: isSelected ? 2 : 1,
                                                 dash: tile.layer == .floating ? [6, 4] : []))
        }
        .overlay(alignment: .top) {
            if isSelected { moveHandle(tile, geometry: geometry) }
        }
        .overlay(alignment: .bottomTrailing) {
            if isSelected { resizeHandle(tile, geometry: geometry) }
        }
        .overlay(alignment: .topLeading) {
            if isSelected { sizeBadge(tile, geometry: geometry) }
        }
        .contentShape(Rectangle())
        // One gesture both picks and moves. `onTapGesture` was not dependable here: a click
        // that travels even a pixel between press and release stops being a tap, and with
        // the move gesture masked off until the tile was selected, such a click landed
        // nowhere at all — no selection, no movement, no feedback. Pointer travel like that
        // is routine when the Mac is driven over Screen Sharing. A zero-distance drag always
        // reports its end, so the release itself is what selects.
        .gesture(selectOrMove(tile, geometry: geometry))
        .opacity(drag?.id == tile.id ? 0.75 : 1)
        .offset(x: follow.width, y: follow.height)
        .zIndex(drag?.id == tile.id ? 1 : 0)
        // MUST be last. `.position` returns a view that fills its whole parent, so any
        // gesture attached after it would cover the entire board rather than this tile,
        // and every tile's region would sit on top of every other's.
        .position(x: frame.midX, y: frame.midY)
    }

    private func sizeBadge(_ tile: LayoutTile, geometry: BoardGeometry) -> some View {
        let shown = drag.map { apply($0, to: tile, geometry: geometry) } ?? tile
        return Text("\(shown.width)×\(shown.height)")
            .font(.system(size: 11).monospacedDigit())
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
            .background(.black.opacity(0.6), in: Capsule())
            .padding(6)
            .allowsHitTesting(false)
    }

    /// Explicit "grab here to move" affordance at the top of a selected tile, like a
    /// window title bar. Dragging the body works as well, but this makes moving
    /// discoverable rather than something you have to guess at.
    private func moveHandle(_ tile: LayoutTile, geometry: BoardGeometry) -> some View {
        Capsule()
            .fill(Color.accentColor)
            .frame(width: 52, height: 20)
            .overlay {
                Image(systemName: "arrow.up.and.down.and.arrow.left.and.right")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(.white)
            }
            .padding(.top, 6)
            .contentShape(Capsule())
            .gesture(moveGesture(tile, geometry: geometry, minimumDistance: 0))
    }

    private func resizeHandle(_ tile: LayoutTile, geometry: BoardGeometry) -> some View {
        Circle()
            .fill(Color.accentColor)
            .frame(width: 26, height: 26)
            .overlay {
                Image(systemName: "arrow.down.right")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(.white)
            }
            .padding(4)
            .contentShape(Circle())
            .gesture(resizeGesture(tile, geometry: geometry))
    }

    // MARK: Gestures

    /// Translations are measured in the board's coordinate space rather than the tile's.
    /// A tile-relative measurement changes meaning the moment the tile moves, which is
    /// exactly what happens during a drag.
    ///
    /// Selection and z-ordering are deliberately not touched here: reordering `tiles`
    /// mid-drag re-shuffles the `ForEach` under a live gesture, which reads as stuttering
    /// or a dropped drag. Both handles only appear once a tile is selected, so the reorder
    /// has already happened on tap.
    /// Click to select; drag an already-selected tile to move it.
    ///
    /// Movement only starts once the tile is selected *and* the pointer has traveled past
    /// `dragSlop`, so picking a tile can never shove it, and an unsteady click still reads
    /// as a click rather than a one-pixel move.
    private func selectOrMove(_ tile: LayoutTile, geometry: BoardGeometry) -> some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .named(Self.boardSpace))
            .onChanged { value in
                guard selection == tile.id else { return }
                let traveled = hypot(value.translation.width, value.translation.height)
                guard drag?.id == tile.id || traveled > Self.dragSlop else { return }
                drag = ActiveDrag(id: tile.id, mode: .move, translation: value.translation)
            }
            .onEnded { value in
                if let active = drag, active.id == tile.id, active.mode == .move {
                    commit(active, geometry: geometry)
                    return
                }
                selection = tile.id
                settings.layout.bringToFront(tile.id)
            }
    }

    private func moveGesture(_ tile: LayoutTile,
                             geometry: BoardGeometry,
                             minimumDistance: CGFloat = 3) -> some Gesture {
        DragGesture(minimumDistance: minimumDistance,
                    coordinateSpace: .named(Self.boardSpace))
            .onChanged { value in
                drag = ActiveDrag(id: tile.id, mode: .move, translation: value.translation)
            }
            .onEnded { value in
                commit(ActiveDrag(id: tile.id, mode: .move, translation: value.translation),
                       geometry: geometry)
            }
    }

    private func resizeGesture(_ tile: LayoutTile, geometry: BoardGeometry) -> some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .named(Self.boardSpace))
            .onChanged { value in
                drag = ActiveDrag(id: tile.id, mode: .resize, translation: value.translation)
            }
            .onEnded { value in
                commit(ActiveDrag(id: tile.id, mode: .resize, translation: value.translation),
                       geometry: geometry)
            }
    }

    // MARK: Keyboard

    /// Arrow keys nudge the selected tile a cell at a time; hold Shift to resize instead.
    /// Far easier than a mouse for the last cell of alignment.
    private func handleKey(_ press: KeyPress) -> KeyPress.Result {
        guard let id = selection else { return .ignored }

        let step: (dx: Int, dy: Int)
        switch press.key {
        case .upArrow:    step = (0, -1)
        case .downArrow:  step = (0, 1)
        case .leftArrow:  step = (-1, 0)
        case .rightArrow: step = (1, 0)
        case .delete, .deleteForward:
            settings.layout.remove(id)
            selection = nil
            settings.save()
            return .handled
        case .escape:
            selection = nil
            return .handled
        default:
            return .ignored
        }

        nudge(id, dx: step.dx, dy: step.dy, resizing: press.modifiers.contains(.shift))
        return .handled
    }

    private func nudge(_ id: UUID, dx: Int, dy: Int, resizing: Bool) {
        settings.layout.update(id) { tile in
            if resizing {
                tile.width += dx
                tile.height += dy
            } else {
                tile.x += dx
                tile.y += dy
            }
        }
        resolveIfFixed(id)
        settings.save()
    }

    // MARK: Mutation

    /// Apply the in-flight drag to the stored layout and persist.
    private func commit(_ active: ActiveDrag, geometry: BoardGeometry) {
        guard let tile = settings.layout.tile(active.id) else { drag = nil; return }
        let resolved = apply(active, to: tile, geometry: geometry)
        settings.layout.update(active.id) { $0 = resolved }
        resolveIfFixed(active.id)
        drag = nil
        settings.save()
    }

    /// A fixed tile pins itself and pushes the rest of the base layer out of the way;
    /// a floating one just lands where it was put.
    private func resolveIfFixed(_ id: UUID) {
        guard settings.layout.tile(id)?.layer == .fixed else { return }
        settings.layout.resolveFixedOverlaps(pinning: id)
    }

    private func setLayer(_ layer: TileLayer, for id: UUID) {
        settings.layout.update(id) { $0.layer = layer }
        // Becoming fixed means joining the base layer, which may mean displacing whoever
        // is already sitting where this tile landed.
        resolveIfFixed(id)
        settings.layout.bringToFront(id)
        settings.save()
    }

    private func apply(_ active: ActiveDrag,
                       to tile: LayoutTile,
                       geometry: BoardGeometry) -> LayoutTile {
        var updated = tile
        let dx = geometry.columnDelta(forDX: active.translation.width)
        let dy = geometry.rowDelta(forDY: active.translation.height)
        switch active.mode {
        case .move:
            updated.x += dx
            updated.y += dy
        case .resize:
            updated.width += dx
            updated.height += dy
        }
        return updated.clamped(columns: settings.layout.columns, rows: settings.layout.rows)
    }

    // MARK: Chrome

    /// The top strip belongs to macOS, which drags the window from it. Labeling it turns
    /// an unavoidable platform behavior into an intentional affordance.
    private var windowDragHint: some View {
        Text("Drag this strip to move the window")
            .font(.system(size: 11))
            .foregroundStyle(.tertiary)
            .frame(maxWidth: .infinity)
            .padding(.top, 10)
            .allowsHitTesting(false)
    }

    /// On-screen equivalent of the arrow keys, occupying the slot the keyboard hint used to.
    ///
    /// Not a convenience: dragging and `onKeyPress` are the two paths most sensitive to how
    /// the Mac is being driven. Drags arrive coalesced over Screen Sharing — a
    /// `DragGesture` can miss the intermediate movement entirely — and keyboard focus on
    /// Catalyst is not something this code can verify on every macOS version it runs on.
    /// Buttons depend on neither, so a headless wall-mounted Mac is always arrangeable.
    private var nudgePad: some View {
        HStack(spacing: 6) {
            nudgeButton("arrow.left", dx: -1, dy: 0)
            nudgeButton("arrow.up", dx: 0, dy: -1)
            nudgeButton("arrow.down", dx: 0, dy: 1)
            nudgeButton("arrow.right", dx: 1, dy: 0)

            Divider().frame(height: 16)

            sizeButton("W-", dx: -1, dy: 0)
            sizeButton("W+", dx: 1, dy: 0)
            sizeButton("H-", dx: 0, dy: -1)
            sizeButton("H+", dx: 0, dy: 1)
        }
    }

    private func nudgeButton(_ symbol: String, dx: Int, dy: Int) -> some View {
        Button {
            guard let selection else { return }
            nudge(selection, dx: dx, dy: dy, resizing: false)
        } label: {
            Image(systemName: symbol)
                .font(.system(size: 11, weight: .semibold))
                .frame(width: 18, height: 16)
        }
        .buttonStyle(.bordered)
        .help("Move one cell")
    }

    /// Size has its own buttons rather than sharing the arrows behind a Move/Size toggle.
    /// A mode is invisible state: when the arrows appear to do nothing there is no way to
    /// tell a broken resize from a toggle that never switched, and the two need different
    /// fixes. Separate controls cannot be in the wrong mode.
    private func sizeButton(_ label: String, dx: Int, dy: Int) -> some View {
        Button {
            guard let selection else { return }
            nudge(selection, dx: dx, dy: dy, resizing: true)
        } label: {
            Text(label)
                .font(.system(size: 10, weight: .semibold).monospaced())
                .frame(width: 22, height: 16)
        }
        .buttonStyle(.bordered)
        .help(label.hasPrefix("W") ? "Change width" : "Change height")
    }

    private var toolbar: some View {
        HStack(spacing: 12) {
            Menu {
                ForEach(registry.availableKinds) { descriptor in
                    Button(descriptor.displayName) {
                        let id = settings.layout.addTile(kind: descriptor.kind)
                        selection = id
                        settings.save()
                    }
                }
            } label: {
                Label("Add Tile", systemImage: "plus.square")
            }
            .menuStyle(.borderlessButton)
            .fixedSize()

            // Selecting from a list, not just by clicking the board. Pointer input is the
            // one part of this editor that behaves differently depending on how the Mac is
            // being used — directly, or over Screen Sharing — and being unable to select a
            // tile locks you out of Configure, Delete, the layer picker and the arrows all
            // at once. A menu cannot be defeated by a click that travels.
            Menu {
                ForEach(settings.layout.orderedTiles) { tile in
                    Button {
                        selection = tile.id
                        settings.layout.bringToFront(tile.id)
                    } label: {
                        Text(name(for: tile) + (tile.id == selection ? " ✓" : ""))
                    }
                }
            } label: {
                Label("Select Tile", systemImage: "square.on.square")
            }
            .menuStyle(.borderlessButton)
            .fixedSize()

            Button {
                configuring = selection.map(ConfiguringTile.init)
            } label: {
                Label("Configure", systemImage: "slider.horizontal.3")
            }
            .disabled(!selectedIsConfigurable)

            Button(role: .destructive) {
                if let selection { settings.layout.remove(selection) }
                selection = nil
                settings.save()
            } label: {
                Label("Delete", systemImage: "trash")
            }
            .disabled(selection == nil)

            Button {
                showingResetConfirm = true
            } label: {
                Label("Reset", systemImage: "arrow.uturn.backward")
            }

            Divider().frame(height: 18)

            // Board-wide, so it lives on the board's own toolbar rather than in any one
            // tile's config sheet.
            ColorPicker("Board background", selection: Binding(
                get: { settings.layout.backgroundColor },
                set: {
                    guard let hex = $0.hexString else { return }
                    settings.layout.background = hex
                    settings.save()
                }
            ), supportsOpacity: false)
            .labelsHidden()
            .help("Board background color")

            Divider().frame(height: 18)

            gridDensityControl

            Divider().frame(height: 18)

            if let selection, let selected = settings.layout.tile(selection) {
                Picker("Layer", selection: Binding(
                    get: { selected.layer },
                    set: { setLayer($0, for: selection) }
                )) {
                    ForEach(TileLayer.allCases) { layer in
                        Text(layer.label).tag(layer)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
            }

            if selection == nil {
                Text("Tap a tile to select")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            } else {
                nudgePad
            }

            Spacer(minLength: 12)

            Button("Done") {
                settings.save()
                onDone()
            }
            .keyboardShortcut(.defaultAction)
            .buttonStyle(.borderedProminent)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(.ultraThinMaterial, in: Capsule())
        .padding(.bottom, 16)
        .shadow(radius: 12, y: 4)
    }
}

/// Identity wrapper for the tile whose config sheet is open.
private struct ConfiguringTile: Identifiable {
    let id: UUID
}

/// A tile drag in progress. Kept as one value so the drop indicator and the commit path
/// can't drift apart — both run the same translation through `apply(_:to:geometry:)`.
private struct ActiveDrag {
    enum Mode { case move, resize }
    let id: UUID
    let mode: Mode
    var translation: CGSize
}

/// Faint per-cell outlines so the snap targets are visible while arranging.
private struct GridGuide: View {
    let geometry: BoardGeometry

    var body: some View {
        Canvas { context, _ in
            for column in 0..<geometry.columns {
                for row in 0..<geometry.rows {
                    let rect = CGRect(x: geometry.originX(column: column),
                                      y: geometry.originY(row: row),
                                      width: geometry.cellWidth,
                                      height: geometry.cellHeight)
                    context.stroke(Path(roundedRect: rect, cornerRadius: 4),
                                   with: .color(.white.opacity(0.07)),
                                   lineWidth: 1)
                }
            }
        }
        .allowsHitTesting(false)
    }
}
