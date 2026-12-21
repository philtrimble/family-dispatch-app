import SwiftUI

@main
struct DayBoardApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var composition = AppComposition.shared
    /// Held here rather than inside the board view so the menu commands below can reach it.
    @StateObject private var ui = BoardUIState()

    var body: some Scene {
        WindowGroup {
            DashboardRootView()
                .environmentObject(composition)
                .environmentObject(composition.registry)
                .environmentObject(composition.settings)
                .environmentObject(ui)
                .task { composition.registry.startAll() }
                .statusBarHidden(true)
                .persistentSystemOverlays(.hidden)
        }
        .commands {
            // Replace rather than append: Catalyst synthesises a disabled "Preferences…"
            // item of its own, and leaving it in place would put two settings entries in
            // the app menu, one of which does nothing.
            CommandGroup(replacing: .appSettings) {
                Button("Settings…") { ui.openSettings() }
                    .keyboardShortcut(",", modifiers: .command)
            }
            // Deliberately in the standard Sidebar group, which is where macOS users look
            // for a mode switch, rather than a bespoke menu of our own.
            CommandGroup(after: .sidebar) {
                Button(ui.editingLayout ? "Done Editing Layout" : "Edit Layout…") {
                    ui.editingLayout.toggle()
                }
                .keyboardShortcut("e", modifiers: [.command, .shift])
            }
        }
    }
}
