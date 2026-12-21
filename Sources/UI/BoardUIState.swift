import SwiftUI

/// Which of the board's two modal surfaces is open.
///
/// This exists so the menu bar can reach them. The flags used to be `@State` inside
/// `DashboardRootView`, which made Settings reachable *only* by the hidden double-tap on
/// the board — undiscoverable, and unreachable altogether if a tile swallowed the tap.
/// A menu command cannot read another view's `@State`, so the state moved out here where
/// both the scene's `commands` and the view can hold the same object.
///
/// Scene-wide rather than per-view on purpose: there is exactly one board window, and
/// opening Settings twice (once from the menu, once from the gesture) must not produce two
/// sheets.
@MainActor
public final class BoardUIState: ObservableObject {
    /// The Settings sheet.
    @Published public var showingSettings = false

    /// The full-screen layout editor. Not a sheet — it replaces the board.
    @Published public var editingLayout = false

    public init() {}

    /// Open Settings unless the layout editor already has the screen. Without the guard,
    /// ⌘, while editing would drop a sheet on top of the editor, and dismissing it would
    /// leave the user somewhere they did not ask to be.
    public func openSettings() {
        guard !editingLayout else { return }
        showingSettings = true
    }
}
