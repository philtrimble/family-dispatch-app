import SwiftUI

/// The per-tile "Event text size" control, shared by the agenda and the month grid.
///
/// Separate from the tile-wide text size because the two answer different questions. The
/// shared control scales everything on the tile together, so pushing event names up also
/// pushes day headers and times up and the tile runs out of room first. This one moves the
/// names alone, which is what "make the event names bigger" nearly always means on a board
/// read from across a kitchen.
///
/// One clamp and one range, in one place: the view, the stored value and the slider all
/// read from here, so a ceiling raised here cannot be left behind in one of the three.
public enum CalendarEventTextScale {
    public static let range: ClosedRange<Double> = 0.6...3

    public static func clamped(_ value: Double?) -> Double {
        min(max(value ?? 1, range.lowerBound), range.upperBound)
    }
}

/// The slider itself, so both calendar tiles present it identically.
struct EventTextScaleRow: View {
    @Binding var config: WidgetConfig

    private var scale: Double { CalendarEventTextScale.clamped(config.double("event_text_scale")) }

    var body: some View {
        LabeledContent("Event text size") {
            HStack(spacing: 10) {
                Slider(value: Binding(
                    get: { scale },
                    set: { config["event_text_scale"] = String(format: "%.2f", $0) }
                ), in: CalendarEventTextScale.range, step: 0.05)
                Text("\(Int(scale * 100))%")
                    .font(.system(size: 12).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .frame(width: 46, alignment: .trailing)
            }
        }
    }
}
