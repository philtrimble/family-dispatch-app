import SwiftUI

/// Root of the board. Renders the active `BoardLayout` as an absolutely-positioned grid
/// and hosts the (hidden) gesture to open Settings. Designed for a fixed wall display, so
/// it fills all available space with a dark background like the DAKboard setup.
struct DashboardRootView: View {
    @EnvironmentObject private var registry: WidgetRegistry
    @EnvironmentObject private var settings: SettingsStore
    /// Shared with the menu bar — see `BoardUIState`.
    @EnvironmentObject private var ui: BoardUIState

    var body: some View {
        Group {
            if ui.editingLayout {
                LayoutEditorView { ui.editingLayout = false }
                    .environmentObject(registry)
                    .environmentObject(settings)
            } else {
                board
            }
        }
        .sheet(isPresented: $ui.showingSettings) {
            // `SettingsView` dismisses itself before calling this, which closes the sheet —
            // necessary because the editor replaces the board rather than presenting over
            // it, so a sheet left up would cover the thing being edited.
            SettingsView(onEditLayout: { ui.editingLayout = true })
                .environmentObject(registry)
                .environmentObject(settings)
        }
    }

    private var board: some View {
        GeometryReader { geo in
            // Same `BoardGeometry` the editor uses, so a tile renders exactly where it was
            // dropped.
            let geometry = BoardGeometry(size: geo.size, layout: settings.layout)

            ZStack(alignment: .topLeading) {
                settings.layout.backgroundColor.ignoresSafeArea()

                // `orderedTiles`, not `tiles`: the fixed base layer draws first so the
                // floating layer sits on top of all of it.
                ForEach(settings.layout.orderedTiles) { tile in
                    let frame = geometry.frame(for: tile)
                    registry.view(for: tile)
                        .frame(width: frame.width, height: frame.height)
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .position(x: frame.midX, y: frame.midY)
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .contentShape(Rectangle())
            // Kept alongside the ⌘, menu command: on a wall-mounted touch panel there is no
            // keyboard and the menu bar is off screen in full-screen, so the gesture is the
            // only way in. It is no longer the *only* way in, which is the point.
            .onTapGesture(count: 2) { ui.openSettings() }
        }
        .ignoresSafeArea()
        .preferredColorScheme(.dark)
        .overlay(alignment: .bottomLeading) { StatusStrip().padding(8) }
    }
}

/// Tiny per-integration status dots in the corner (mirrors the DAKboard traffic-light dots),
/// so connection problems are visible at a glance without opening Settings.
private struct StatusStrip: View {
    @EnvironmentObject private var registry: WidgetRegistry
    var body: some View {
        HStack(spacing: 6) {
            ForEach(registry.integrations, id: \.id) { integration in
                Circle()
                    .fill(color(for: integration.status))
                    .frame(width: 8, height: 8)
                    .help("\(integration.displayName): \(label(for: integration.status))")
            }
        }
        .opacity(0.7)
    }
    private func color(for status: IntegrationStatus) -> Color {
        switch status {
        case .connected: return .green
        case .connecting: return .yellow
        case .notConfigured: return .gray
        case .error: return .red
        }
    }
    private func label(for status: IntegrationStatus) -> String {
        switch status {
        case .connected: return "connected"
        case .connecting: return "connecting"
        case .notConfigured: return "not configured"
        case .error(let msg): return msg
        }
    }
}
