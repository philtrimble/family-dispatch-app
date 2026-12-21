import SwiftUI

/// The shared Appearance controls, included by every integration's per-tile config view.
///
/// One implementation rather than seven: the controls stay identical everywhere, and a new
/// integration picks them up with a single line.
public struct TileAppearanceSection: View {
    @Binding var config: WidgetConfig

    public init(config: Binding<WidgetConfig>) {
        self._config = config
    }

    private var fontScale: Double { config.double("font_scale") ?? 1 }
    private var opacity: Double { config.double("tile_opacity") ?? 1 }
    private var showsBackground: Bool { (config.int("show_background") ?? 1) != 0 }

    public var body: some View {
        Section {
            Toggle("Show tile heading", isOn: Binding(
                get: { (config.int("show_title") ?? 1) != 0 },
                set: { config["show_title"] = $0 ? "1" : "0" }
            ))

            LabeledContent("Text size") {
                HStack(spacing: 10) {
                    Slider(value: Binding(
                        get: { fontScale },
                        set: { config["font_scale"] = String(format: "%.2f", $0) }
                    ), in: 0.5...2.5, step: 0.05)
                    Text("\(Int(fontScale * 100))%")
                        .font(.system(size: 12).monospacedDigit())
                        .foregroundStyle(.secondary)
                        .frame(width: 46, alignment: .trailing)
                }
            }

            Picker("Typeface", selection: Binding(
                get: { TileFontDesign(rawValue: config.string("font_design")) ?? .system },
                set: { config["font_design"] = $0.rawValue }
            )) {
                ForEach(TileFontDesign.allCases) { design in
                    Text(design.label).tag(design)
                }
            }

            ColorPicker("Text color", selection: Binding(
                get: { Color(hexString: config.string("text_color")) ?? .white },
                set: { if let hex = $0.hexString { config["text_color"] = hex } }
            ), supportsOpacity: false)

            Toggle("Show tile background", isOn: Binding(
                get: { showsBackground },
                set: { config["show_background"] = $0 ? "1" : "0" }
            ))

            // Hidden rather than disabled when the panel is off: a color that cannot
            // affect anything is just a control that looks broken.
            if showsBackground {
                ColorPicker("Tile background", selection: Binding(
                    get: { Color(hexString: config.string("tile_background")) ?? Color(white: 0.06) },
                    set: { if let hex = $0.hexString { config["tile_background"] = hex } }
                ), supportsOpacity: false)
            }

            LabeledContent("Tile opacity") {
                HStack(spacing: 10) {
                    Slider(value: Binding(
                        get: { opacity },
                        set: { config["tile_opacity"] = String(format: "%.2f", $0) }
                    ), in: 0.15...1, step: 0.05)
                    Text("\(Int(opacity * 100))%")
                        .font(.system(size: 12).monospacedDigit())
                        .foregroundStyle(.secondary)
                        .frame(width: 46, alignment: .trailing)
                }
            }

            if hasOverrides {
                Button("Reset Appearance", role: .destructive) {
                    for key in Self.keys { config[key] = "" }
                }
            }
        } header: {
            Text("Appearance")
        } footer: {
            Text("Applies to this tile only. Board-wide background is under Board in the layout editor.")
        }
    }

    private static let keys = [
        "font_scale", "font_design", "text_color", "tile_background", "tile_opacity",
        "show_title", "show_background",
    ]

    private var hasOverrides: Bool {
        Self.keys.contains { !config.string($0).isEmpty }
    }
}
