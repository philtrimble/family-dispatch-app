import SwiftUI

/// Presentation options every tile understands, read from the same `WidgetConfig` the
/// widget already carries.
///
/// Injected into the environment by `WidgetRegistry`, so an integration gets font scaling,
/// text color and tile background handling without doing anything. The alternative was
/// each integration re-implementing the same four controls and drifting apart, which is
/// exactly the duplication `WidgetDescriptor` exists to avoid.
///
/// Keys are unprefixed (`font_scale`, `text_color`, …) because they are shared vocabulary
/// across every widget kind. Integration-specific keys stay namespaced to their own tile.
/// Typeface options, expressed as SwiftUI's built-in designs rather than font names.
///
/// A free-text font name would let a user pick something the Mac has but the board can't
/// render legibly at a distance, and would break if the font were ever uninstalled. These
/// four ship with the OS and always resolve.
public enum TileFontDesign: String, CaseIterable, Identifiable, Sendable {
    case system
    case rounded
    case serif
    case monospaced

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .system: return "System"
        case .rounded: return "Rounded"
        case .serif: return "Serif"
        case .monospaced: return "Mono"
        }
    }

    public var design: Font.Design {
        switch self {
        case .system: return .default
        case .rounded: return .rounded
        case .serif: return .serif
        case .monospaced: return .monospaced
        }
    }
}

public struct TileAppearance: Equatable, Sendable {
    /// Multiplier applied to the hard-coded point sizes inside a widget.
    public var fontScale: Double
    /// Typeface for a widget's prominent text.
    public var fontDesign: Font.Design
    /// `nil` keeps the widget's own choice, which is usually white on the dark board.
    public var textColor: Color?
    /// `nil` keeps the standard translucent tile fill.
    public var background: Color?
    /// Whether the tile draws any fill at all. Off, the content sits directly on the board
    /// background — which is what a photo or a weather block usually wants, where the
    /// panel outline is the only thing marking it as a separate box.
    public var showsBackground: Bool
    /// Whole-tile opacity, for de-emphasising a tile without restyling it.
    public var opacity: Double
    /// Whether the tile draws its heading ("CAMERAS", "WEATHER"). Part of the shared
    /// vocabulary rather than a per-widget flag, so every tile gains it at once and the
    /// setting sits in the same place in every config sheet.
    public var showsTitle: Bool

    public static let `default` = TileAppearance()

    public init(fontScale: Double = 1,
                fontDesign: Font.Design = .default,
                textColor: Color? = nil,
                background: Color? = nil,
                showsBackground: Bool = true,
                opacity: Double = 1,
                showsTitle: Bool = true) {
        self.fontScale = fontScale
        self.fontDesign = fontDesign
        self.textColor = textColor
        self.background = background
        self.showsBackground = showsBackground
        self.opacity = opacity
        self.showsTitle = showsTitle
    }

    /// Clamped on the way in: these values come from hand-editable JSON, and a font scale
    /// of 400 or an opacity of 0 would make a tile unreadable or invisible with no way
    /// back short of editing the file again.
    public init(config: WidgetConfig) {
        fontScale = min(max(config.double("font_scale") ?? 1, 0.5), 2.5)
        fontDesign = (TileFontDesign(rawValue: config.string("font_design")) ?? .system).design
        textColor = Color(hexString: config.string("text_color"))
        background = Color(hexString: config.string("tile_background"))
        showsBackground = (config.int("show_background") ?? 1) != 0
        opacity = min(max(config.double("tile_opacity") ?? 1, 0.15), 1)
        showsTitle = (config.int("show_title") ?? 1) != 0
    }

    /// Scale a point size a widget hard-codes.
    public func scaled(_ size: CGFloat) -> CGFloat { size * fontScale }

    /// A font honoring both the size multiplier and the typeface.
    ///
    /// Widgets use this instead of SwiftUI's semantic styles (`.headline`, `.callout`).
    /// A semantic style carries no point size, so there is nothing for the multiplier to
    /// act on — text set that way followed the typeface but ignored the size entirely,
    /// which read as the setting being broken. The point sizes here are the platform
    /// defaults for the styles they replace.
    public func font(_ size: CGFloat, weight: Font.Weight = .regular) -> Font {
        .system(size: scaled(size), weight: weight, design: fontDesign)
    }
}

private struct TileAppearanceKey: EnvironmentKey {
    static let defaultValue = TileAppearance.default
}

public extension EnvironmentValues {
    var tileAppearance: TileAppearance {
        get { self[TileAppearanceKey.self] }
        set { self[TileAppearanceKey.self] = newValue }
    }
}
