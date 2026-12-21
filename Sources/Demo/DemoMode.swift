import Foundation
import SwiftUI

/// Screenshot mode: the real app, the real widgets, invented data, and no account access.
///
/// Built because the App Store listing needs pictures of the board and the only board that
/// existed was a real family's — their photographs, their calendar, their cameras, their
/// address implied by the weather. Blurring that would have produced a worse picture of a
/// worse board. This renders the same layout at the same aspect ratio with data that is
/// nobody's.
///
/// The guarantee is structural, not careful: when this is active `AppComposition` hands
/// every integration a fixture set and each one returns from `start()` before it reaches
/// EventKit, PhotoKit, HomeKit or a Home Assistant socket. There is no code path from demo
/// mode to a personal account, so there is nothing to remember not to do.
///
/// Weather is the deliberate exception. It runs for real against WeatherKit, pinned to a
/// city centre, because WeatherKit authenticates as the *app* and not as a person: real
/// weather for a public coordinate reveals nothing and looks right, where a frozen
/// temperature in a screenshot eventually reads as a dead board.
///
/// Off unless asked for, by launch argument or environment:
///
///     DayBoard.app/Contents/MacOS/DayBoard -DayBoardDemo
///     DAYBOARD_DEMO=1 open -a DayBoard
public enum DemoMode {
    public static let isActive: Bool = {
        let info = ProcessInfo.processInfo
        return info.arguments.contains("-DayBoardDemo")
            || info.environment["DAYBOARD_DEMO"] == "1"
    }()

    /// Demo settings live beside the real ones under a different name, never in them.
    ///
    /// The board being photographed is the same build the kitchen runs, which means the
    /// same container and the same `settings.json`. Pointing demo mode at its own file is
    /// what stops a screenshot session from rewriting a real board's layout -- the store
    /// pictures are taken on the machine the app is developed on, where that file is a
    /// working board too.
    public static var settingsFileURL: URL {
        AppDirectories.support.appendingPathComponent("demo-settings.json")
    }

    /// The kitchen panel's own size, in points.
    ///
    /// Points, not pixels, and that distinction is the whole reason this is pinned rather
    /// than approximated. Widget type is set in absolute point sizes scaled by `font_scale`,
    /// so text does not grow with the window: a half-size window is not this board shrunk,
    /// it is this board with everything written twice as large relative to its tiles. Only a
    /// window of exactly these dimensions produces the proportions the wall shows.
    /// Overridable with `DAYBOARD_DEMO_SIZE=WxH`, which is how the right value was found.
    ///
    /// Mac Catalyst draws iPad-idiom interfaces at 77%, so the number handed to
    /// `requestGeometryUpdate` is not the number AppKit ends up using and the relationship
    /// had to be measured rather than reasoned about: asking for 1080 x 1920 produced an
    /// 832 x 1478 window, and 832 is 1080 x 0.77 exactly. The wall panel is 1080 x 1920
    /// *AppKit* points, so matching it means asking for those divided by 0.77.
    public static let boardSize: CGSize = {
        // 1402 x 2494 is what produces a 1080 x 1920 AppKit window, measured by asking for
        // candidate sizes and reading back what macOS granted. Not derived: 1080/0.77 is
        // 1402.6 and 1403 overshoots by a pixel, so the value is the one that was observed
        // to land exactly, not the one the arithmetic suggests.
        let fallback = CGSize(width: 1402, height: 2494)
        guard let raw = ProcessInfo.processInfo.environment["DAYBOARD_DEMO_SIZE"] else {
            return fallback
        }
        let parts = raw.lowercased().split(separator: "x")
        guard parts.count == 2,
              let w = Double(parts[0]), let h = Double(parts[1]),
              w > 0, h > 0
        else { return fallback }
        return CGSize(width: w, height: h)
    }()

    /// Stock imagery, read from inside the app's own container.
    ///
    /// Not bundled into the app: the shipping binary then carries no stock photographs,
    /// which keeps both its size and its licensing to do with the app itself. Not read
    /// from an arbitrary path either, because the app is sandboxed and would be refused.
    public static var assetsDirectory: URL {
        AppDirectories.support.appendingPathComponent("DemoAssets", isDirectory: true)
    }

    public static func images(in subfolder: String) -> [UIImage] {
        let dir = assetsDirectory.appendingPathComponent(subfolder, isDirectory: true)
        let urls = (try? FileManager.default.contentsOfDirectory(
            at: dir, includingPropertiesForKeys: nil)) ?? []
        return urls
            .filter { ["jpg", "jpeg", "png", "heic"].contains($0.pathExtension.lowercased()) }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
            .compactMap { UIImage(contentsOfFile: $0.path) }
    }
}
