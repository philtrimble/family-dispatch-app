import SwiftUI
import UIKit

/// `WidgetConfig` is a flat `[String: String]` so layouts stay readable JSON, which means a
/// per-tile color has to survive as text. `#RRGGBB` is the obvious choice: hand-editable
/// in `settings.json`, and recognizable to anyone reading it.
public extension Color {
    /// Parses `#RRGGBB` or `RRGGBB`. Returns `nil` rather than a default for anything
    /// unparseable, so callers decide what the fallback color should be.
    init?(hexString: String) {
        var text = hexString.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("#") { text.removeFirst() }
        guard text.count == 6, let value = UInt32(text, radix: 16) else { return nil }
        self.init(.sRGB,
                  red: Double((value >> 16) & 0xFF) / 255,
                  green: Double((value >> 8) & 0xFF) / 255,
                  blue: Double(value & 0xFF) / 255)
    }

    /// `#RRGGBB`, or `nil` for a color with no fixed RGB value — a semantic color like
    /// `.accentColor` resolves differently per appearance and can't be pinned to one hex.
    var hexString: String? {
        var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0, alpha: CGFloat = 0
        guard UIColor(self).getRed(&red, green: &green, blue: &blue, alpha: &alpha) else {
            return nil
        }
        func channel(_ value: CGFloat) -> Int {
            Int((min(max(value, 0), 1) * 255).rounded())
        }
        return String(format: "#%02X%02X%02X", channel(red), channel(green), channel(blue))
    }
}
