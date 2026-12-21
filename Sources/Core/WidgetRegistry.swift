import SwiftUI

/// Central registry the dashboard renders against. Integrations register at launch; the
/// board looks up a `WidgetDescriptor` by the `WidgetKind` stored in each layout tile.
@MainActor
public final class WidgetRegistry: ObservableObject {
    @Published public private(set) var integrations: [any Integration] = []
    private var descriptorsByKind: [WidgetKind: WidgetDescriptor] = [:]

    public init() {}

    public func register(_ integration: any Integration) {
        integrations.append(integration)
        for descriptor in integration.descriptors {
            descriptorsByKind[descriptor.kind] = descriptor
        }
    }

    public func descriptor(for kind: WidgetKind) -> WidgetDescriptor? {
        descriptorsByKind[kind]
    }

    /// All widget kinds currently available — used by the (future) layout editor picker.
    public var availableKinds: [WidgetDescriptor] {
        descriptorsByKind.values.sorted { $0.displayName < $1.displayName }
    }

    public func startAll() {
        for integration in integrations { integration.start() }
    }

    /// Renders the widget for a tile, falling back to a placeholder if the kind is unknown
    /// (e.g. a layout referencing an integration that isn't configured/compiled in).
    @ViewBuilder
    public func view(for tile: LayoutTile) -> some View {
        if let descriptor = descriptor(for: tile.kind) {
            // Injected here rather than inside each widget: one place means every
            // integration gets font/color/background handling without opting in, and
            // there is no way for a widget to quietly not support it.
            descriptor.makeView(tile.config)
                .environment(\.tileAppearance, TileAppearance(config: tile.config))
        } else {
            MissingWidgetView(kind: tile.kind)
        }
    }
}

/// Shown when a layout references a widget kind that no registered integration provides.
public struct MissingWidgetView: View {
    @Environment(\.tileAppearance) private var appearance

    let kind: WidgetKind
    public init(kind: WidgetKind) { self.kind = kind }
    public var body: some View {
        VStack(spacing: 6) {
            Image(systemName: "square.dashed")
                .font(appearance.font(22))
                .foregroundStyle(.secondary)
            Text(kind.rawValue)
                .font(appearance.font(12))
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
