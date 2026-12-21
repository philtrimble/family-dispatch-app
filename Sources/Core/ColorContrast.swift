import SwiftUI
import UIKit

/// A color as plain sRGB components, so the contrast arithmetic can be tested without a
/// view hierarchy or a `UIColor` round trip.
public struct RGB: Equatable, Sendable {
    public var red: Double
    public var green: Double
    public var blue: Double

    public init(red: Double, green: Double, blue: Double) {
        self.red = min(max(red, 0), 1)
        self.green = min(max(green, 0), 1)
        self.blue = min(max(blue, 0), 1)
    }

    public static let white = RGB(red: 1, green: 1, blue: 1)
    public static let black = RGB(red: 0, green: 0, blue: 0)

    /// Linear interpolation towards `other`. `amount` of 0 is self, 1 is `other`.
    public func blended(with other: RGB, amount: Double) -> RGB {
        let t = min(max(amount, 0), 1)
        return RGB(red: red + (other.red - red) * t,
                   green: green + (other.green - green) * t,
                   blue: blue + (other.blue - blue) * t)
    }
}

/// WCAG 2.1 contrast arithmetic.
///
/// Calendar colors are chosen in the Calendar app against a white sheet, and the board is
/// black. A pale yellow that reads perfectly well in Calendar becomes white-on-pale-yellow
/// here, or a dark blue becomes almost invisible against the tile — neither is a color
/// anyone picked, it is just what happens when one app's palette is rendered on another
/// app's background. Rather than overriding the user's calendar colors, this nudges them
/// the minimum distance needed to stay readable.
public enum ColorContrast {
    /// Lowest ratio that still reads as normal body text (WCAG AA).
    public static let readable: Double = 4.5
    /// WCAG AAA. For a board read from across a kitchen rather than arm's length.
    public static let high: Double = 7

    /// Relative luminance, per WCAG 2.1. The piecewise curve undoes sRGB's gamma, which is
    /// why this is not simply a weighted average of the raw components.
    public static func relativeLuminance(_ color: RGB) -> Double {
        func linear(_ channel: Double) -> Double {
            channel <= 0.03928
                ? channel / 12.92
                : pow((channel + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(color.red)
            + 0.7152 * linear(color.green)
            + 0.0722 * linear(color.blue)
    }

    /// Contrast ratio between two colors: 1 (identical) to 21 (black on white).
    public static func ratio(_ a: RGB, _ b: RGB) -> Double {
        let la = relativeLuminance(a)
        let lb = relativeLuminance(b)
        return (max(la, lb) + 0.05) / (min(la, lb) + 0.05)
    }

    /// Black or white, whichever is more readable on `background`.
    public static func readableText(on background: RGB) -> RGB {
        ratio(.white, background) >= ratio(.black, background) ? .white : .black
    }

    /// `foreground` moved the smallest distance towards white or black that reaches
    /// `target` contrast against `background`.
    ///
    /// Moving the minimum distance is the point: pushing every color to black or white
    /// would be maximally legible and would also throw away the calendar color-coding that
    /// makes the grid scannable. Blending towards the better of the two extremes changes
    /// luminance monotonically, so a binary search finds the nearest color that qualifies.
    public static func adjusted(_ foreground: RGB,
                                on background: RGB,
                                toAtLeast target: Double) -> RGB {
        guard target > 1 else { return foreground }
        if ratio(foreground, background) >= target { return foreground }

        // Whichever extreme has headroom against this background; if neither reaches the
        // target the background itself is mid-gray, and the closer extreme is the best
        // available answer.
        let extreme = readableText(on: background)
        guard ratio(extreme, background) >= target else { return extreme }

        var low = 0.0   // known not to qualify
        var high = 1.0  // known to qualify
        for _ in 0..<24 {
            let mid = (low + high) / 2
            if ratio(foreground.blended(with: extreme, amount: mid), background) >= target {
                high = mid
            } else {
                low = mid
            }
        }
        return foreground.blended(with: extreme, amount: high)
    }
}

public extension Color {
    /// sRGB components, or `nil` for a semantic color that has none of its own.
    var rgb: RGB? {
        var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0, alpha: CGFloat = 0
        guard UIColor(self).getRed(&red, green: &green, blue: &blue, alpha: &alpha) else {
            return nil
        }
        return RGB(red: Double(red), green: Double(green), blue: Double(blue))
    }

    init(_ rgb: RGB) {
        self.init(.sRGB, red: rgb.red, green: rgb.green, blue: rgb.blue)
    }
}
