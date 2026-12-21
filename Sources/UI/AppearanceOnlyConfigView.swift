import SwiftUI

/// Config view for widget kinds whose only per-tile options are the shared appearance
/// controls — the clock, the weather tiles, the calendar agenda.
///
/// They vend this rather than `nil` so *every* kind is configurable: a Configure button
/// that grays out on half the board reads as a missing feature, not as "this one has
/// nothing to set".
public struct AppearanceOnlyConfigView: View {
    private let title: String
    @Binding private var config: WidgetConfig

    public init(title: String, config: Binding<WidgetConfig>) {
        self.title = title
        self._config = config
    }

    public var body: some View {
        Form {
            TileAppearanceSection(config: $config)
        }
        .navigationTitle(title)
    }
}
