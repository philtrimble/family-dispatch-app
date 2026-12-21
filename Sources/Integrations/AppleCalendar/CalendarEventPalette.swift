import SwiftUI

/// How hard the calendar works to keep event text readable against what is behind it.
public enum CalendarContrastMode: String, CaseIterable, Identifiable, Sendable {
    /// Calendar colors exactly as the Calendar app has them. What the board did before
    /// any of this existed, kept so a board that looked right can stay that way.
    case off
    /// Nudge colors until they clear WCAG AA (4.5:1). The default.
    case auto
    /// WCAG AAA (7:1), for reading across a room.
    case high

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .off: return "Calendar colors"
        case .auto: return "Readable"
        case .high: return "High contrast"
        }
    }

    public var minimumRatio: Double? {
        switch self {
        case .off: return nil
        case .auto: return ColorContrast.readable
        case .high: return ColorContrast.high
        }
    }

    public init(config: WidgetConfig) {
        self = CalendarContrastMode(rawValue: config.string("event_contrast")) ?? .auto
    }
}

/// Resolves what color an event is actually drawn in.
///
/// Three inputs decide it: the calendar's own tint, whatever the user has pinned in this
/// tile's config, and the contrast mode. Kept apart from the views because both calendar
/// widgets need the same answers, and because the interesting part — "is this readable
/// against that" — is arithmetic worth testing rather than something to eyeball on a wall.
public struct CalendarEventPalette: Equatable, Sendable {
    /// Replaces every calendar's tint as the all-day chip fill when set.
    public var backgroundOverride: Color?
    /// Pins event text to one color, whatever the calendar's tint is.
    public var textOverride: Color?
    public var mode: CalendarContrastMode
    /// What the event sits on, used to judge contrast against.
    public var backdrop: Color

    public init(backgroundOverride: Color? = nil,
                textOverride: Color? = nil,
                mode: CalendarContrastMode = .auto,
                backdrop: Color = .black) {
        self.backgroundOverride = backgroundOverride
        self.textOverride = textOverride
        self.mode = mode
        self.backdrop = backdrop
    }

    public init(config: WidgetConfig, backdrop: Color) {
        self.init(backgroundOverride: Color(hexString: config.string("event_background_color")),
                  textOverride: Color(hexString: config.string("event_text_color")),
                  mode: CalendarContrastMode(config: config),
                  backdrop: backdrop)
    }

    /// Fill behind an all-day event's title.
    public func chipBackground(tint: Color) -> Color {
        backgroundOverride ?? tint
    }

    /// How solid that fill is drawn.
    ///
    /// The chip used to be drawn at 85%, letting the dark tile show through and washing the
    /// color out. Any contrast promise made about the text would then be a promise about a
    /// color that is not on screen, so enforcing contrast and compositing the fill are
    /// mutually exclusive — full opacity wins, and `off` keeps the old translucent look.
    public var chipOpacity: Double {
        mode == .off ? 0.85 : 1
    }

    /// Title color for an all-day event, drawn on `chipBackground(tint:)`.
    ///
    /// White on a pale yellow calendar is the specific failure this exists for: it is the
    /// board's default text color meeting a color chosen against Calendar's white sheet.
    public func chipText(tint: Color) -> Color {
        if let textOverride { return textOverride }
        let fill = chipBackground(tint: tint)
        guard mode != .off, let background = fill.rgb else { return .white }
        return Color(ColorContrast.readableText(on: background))
    }

    /// Color for a timed entry, which is drawn as bare text straight onto the tile.
    ///
    /// Here the tint *is* the text, so it cannot be swapped for black or white without
    /// losing which calendar the event belongs to. It is lightened or darkened only as far
    /// as the contrast target requires.
    public func entryText(tint: Color) -> Color {
        if let textOverride { return textOverride }
        guard let target = mode.minimumRatio,
              let foreground = tint.rgb,
              let background = backdrop.rgb else { return tint }
        return Color(ColorContrast.adjusted(foreground, on: background, toAtLeast: target))
    }

    /// The keys this palette reads, so a config view can offer to clear them.
    public static let configKeys = ["event_contrast", "event_text_color", "event_background_color"]
}

// MARK: - Editor

/// The event-color controls, shared by the calendar widgets' config sheets.
///
/// Separate from `TileAppearanceSection`, which sets the colors of the tile itself. These
/// govern the events drawn inside it, and the distinction matters: setting the tile's text
/// color should not silently repaint every calendar's color-coding.
public struct CalendarEventColorSection: View {
    @Binding var config: WidgetConfig

    public init(config: Binding<WidgetConfig>) {
        self._config = config
    }

    private var mode: CalendarContrastMode { CalendarContrastMode(config: config) }
    private var hasBackgroundOverride: Bool { !config.string("event_background_color").isEmpty }
    private var hasTextOverride: Bool { !config.string("event_text_color").isEmpty }

    public var body: some View {
        Section {
            Picker("Contrast", selection: Binding(
                get: { mode },
                set: { config["event_contrast"] = $0.rawValue }
            )) {
                ForEach(CalendarContrastMode.allCases) { option in
                    Text(option.label).tag(option)
                }
            }

            Toggle("Pin event text color", isOn: Binding(
                get: { hasTextOverride },
                set: { config["event_text_color"] = $0 ? "#FFFFFF" : "" }
            ))

            if hasTextOverride {
                ColorPicker("Event text", selection: Binding(
                    get: { Color(hexString: config.string("event_text_color")) ?? .white },
                    set: { if let hex = $0.hexString { config["event_text_color"] = hex } }
                ), supportsOpacity: false)
            }

            Toggle("Pin all-day background color", isOn: Binding(
                get: { hasBackgroundOverride },
                set: { config["event_background_color"] = $0 ? "#1C6FD6" : "" }
            ))

            if hasBackgroundOverride {
                ColorPicker("All-day background", selection: Binding(
                    get: { Color(hexString: config.string("event_background_color")) ?? .blue },
                    set: { if let hex = $0.hexString { config["event_background_color"] = hex } }
                ), supportsOpacity: false)
            }

            if CalendarEventPalette.configKeys.contains(where: { !config.string($0).isEmpty }) {
                Button("Reset Event Colors", role: .destructive) {
                    for key in CalendarEventPalette.configKeys { config[key] = "" }
                }
            }
        } header: {
            Text("Event colors")
        } footer: {
            Text("Calendar colors are picked against the Calendar app's white sheet, which is why some of them read poorly on a black board. Readable lightens or darkens each one only as far as it must to stay legible, so the color-coding survives; High contrast pushes further. Pinning a color overrides every calendar's own, which trades the color-coding for a look you control.")
        }
    }
}
