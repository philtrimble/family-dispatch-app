import Foundation

/// The contract the AppKit bundle implements.
///
/// Lives in the bundle target ONLY, and deliberately so. It was briefly compiled into the
/// Catalyst app as well, so the app could cast the loaded object to it — which produced two
/// distinct Swift types with the same name and a cast that could never succeed, failing
/// silently and leaving the board in native full-screen with no clue as to why. The app side
/// now checks `responds(to:)` and dispatches by selector; see `KioskGlueProxy`. Keeping this
/// file out of the app target is what stops that mistake being made again.
@MainActor
@objc public protocol KioskGlue: NSObjectProtocol {
    /// Makes the board fill the display without taking a Space of its own.
    ///
    /// Native macOS full-screen always moves a window into a brand-new Space, and nothing
    /// brings the display back to that Space when the app is relaunched over SSH — which is
    /// how a remote deploy leaves a wall panel showing the desktop with the board alive and
    /// invisible behind it. Filling the screen on the Space that is already on show avoids
    /// the problem rather than trying to recover from it.
    func enterKioskFullScreen()

    /// Restores ordinary window behaviour. Used when the board is no longer meant to own
    /// the screen, and by the tests.
    func exitKioskFullScreen()

    /// Hides the close/minimise/zoom buttons, leaving the window otherwise alone.
    ///
    /// For screenshot mode, which is windowed rather than full-screen so it can hold the
    /// wall panel's exact size. The title bar is already hidden, so the three buttons are
    /// left floating directly over the photograph in the top-left corner -- on a kiosk
    /// board that reads as a defect rather than as window furniture.
    func hideWindowButtons()
}
