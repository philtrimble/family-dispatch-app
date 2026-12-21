import SwiftUI

/// Shared visual language for board tiles so every integration's widget looks like one
/// system. Integrations should wrap their content in `.boardTile()` (optionally with a
/// title) rather than styling backgrounds themselves.
public struct BoardTile<Content: View>: View {
    @Environment(\.tileAppearance) private var appearance

    private let title: String?
    private let content: Content

    public init(_ title: String? = nil, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let title, appearance.showsTitle {
                Text(title.uppercased())
                    .font(.system(size: appearance.scaled(11)).weight(.semibold))
                    .tracking(1.2)
                    .foregroundStyle(.secondary)
            }
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        // `.clear` rather than dropping the modifier: the tile keeps its 12pt padding
        // either way, so turning the panel off doesn't shift the content it contains.
        .background(appearance.showsBackground
                    ? (appearance.background ?? Color.white.opacity(0.06))
                    : Color.clear)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        // Applied at the tile boundary so the typeface reaches every widget, including
        // ones that build their fonts without consulting the appearance. Size cannot be
        // done this way — SwiftUI has no equivalent scale modifier for explicit point
        // sizes — so each widget still multiplies its own through `appearance.scaled`.
        .fontDesign(appearance.fontDesign)
        // Applied at the tile boundary so a widget's own `.foregroundStyle` on individual
        // elements still wins where it is deliberate (secondary captions stay secondary).
        .foregroundStyle(appearance.textColor ?? .white)
        .opacity(appearance.opacity)
    }
}

public extension View {
    /// Convenience so a widget can render bare content and get the standard tile chrome.
    func boardTile(_ title: String? = nil) -> some View {
        BoardTile(title) { self }
    }
}
