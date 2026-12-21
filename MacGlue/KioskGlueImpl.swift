import AppKit

/// AppKit half of the kiosk window handling, loaded by the Catalyst app at runtime from
/// `Contents/PlugIns`. A Catalyst app cannot link AppKit itself; a macOS bundle it loads can.
///
/// Nothing here is private API: `NSWindow`, `collectionBehavior`, `presentationOptions` and
/// `toggleFullScreen` are all public AppKit. That matters because the whole point of the
/// bundle approach, rather than poking at AppKit through the Objective-C runtime, is staying
/// inside what App Review accepts.
@MainActor
@objc(DayBoardKioskGlue)
public final class KioskGlueImpl: NSObject, KioskGlue {
    private var savedStyleMask: NSWindow.StyleMask?
    private var savedCollectionBehavior: NSWindow.CollectionBehavior?
    private var savedFrame: NSRect?

    @objc public func enterKioskFullScreen() {
        guard let window = Self.boardWindow() else { return }

        do {
            if self.savedStyleMask == nil {
                self.savedStyleMask = window.styleMask
                self.savedCollectionBehavior = window.collectionBehavior
                self.savedFrame = window.frame
            }

            // Step out of native full-screen first. Staying in it keeps the window in its own
            // Space, which is the whole problem; everything below only takes effect once the
            // window is an ordinary one again.
            if window.styleMask.contains(.fullScreen) {
                window.toggleFullScreen(nil)
            }

            // `.moveToActiveSpace`, NOT `.canJoinAllSpaces`.
            //
            // Both make the board reachable after a relaunch, but `.canJoinAllSpaces` draws
            // the window on every Desktop at once — which on a wall panel with a single Space
            // is invisible, and on a Mac someone actually works on means the board is sitting
            // on top of all their desktops. `.moveToActiveSpace` brings it along only when
            // DayBoard is activated, which is the behaviour a normal app has.
            //
            // The real fix for the panel is leaving native full-screen above: an ordinary
            // window is created on whichever Space is on show, so there is nothing to lose.
            var behavior = window.collectionBehavior
            behavior.remove(.fullScreenPrimary)
            behavior.remove(.canJoinAllSpaces)
            behavior.insert(.moveToActiveSpace)
            behavior.insert(.fullScreenAuxiliary)
            window.collectionBehavior = behavior

            window.titleVisibility = .hidden
            window.titlebarAppearsTransparent = true
            window.styleMask.insert(.fullSizeContentView)

            // Order matters. AppKit constrains a titled window's frame to the screen's
            // *visible* area, so setting the frame while the menu bar is still reserved
            // yields a window 30pt short and offset — which is exactly what happened, and
            // intermittently, because it is a race with the presentation change. Hiding the
            // menu bar and Dock first makes visibleFrame equal to frame.
            //
            // Deliberately NOT raising `window.level` above the menu bar. A board that floats
            // over everything cannot be clicked past, and on a Mac reachable only over SSH
            // that turns a cosmetic mistake into being locked out of the desktop.
            NSApp.presentationOptions = [.autoHideMenuBar, .autoHideDock]
            window.makeKeyAndOrderFront(nil)
            self.settleFullScreen(attemptsLeft: 40, consecutiveMatches: 0)
        }
    }

    @objc public func hideWindowButtons() {
        guard let window = Self.boardWindow() else { return }
        for button in [NSWindow.ButtonType.closeButton,
                       .miniaturizeButton,
                       .zoomButton] {
            window.standardWindowButton(button)?.isHidden = true
        }
    }

    @objc public func exitKioskFullScreen() {
        guard let window = Self.boardWindow() else { return }
        do {
            NSApp.presentationOptions = []
            if let mask = self.savedStyleMask { window.styleMask = mask }
            if let behavior = self.savedCollectionBehavior { window.collectionBehavior = behavior }
            if let frame = self.savedFrame { window.setFrame(frame, display: true) }
            self.savedStyleMask = nil
            self.savedCollectionBehavior = nil
            self.savedFrame = nil
        }
    }

    /// Drives the window to the full screen and keeps checking until it stays there.
    ///
    /// A single `setFrame` is not enough, for two separate reasons that both produced a
    /// wrong-sized board in testing:
    ///
    ///  * AppKit constrains a titled window to the screen's *visible* area, and hiding the
    ///    menu bar does not take effect synchronously, so an early call lands 30pt short.
    ///  * At the moment the scene activates, the window the board eventually uses may not be
    ///    the one that exists yet — an early call can resize a placeholder and then be
    ///    replaced by a default-sized window.
    ///
    /// So the window is re-resolved on every attempt rather than captured once, and the loop
    /// keeps going until the frame has matched twice in a row or the budget runs out.
    private func settleFullScreen(attemptsLeft: Int, consecutiveMatches: Int) {
        guard attemptsLeft > 0 else { return }
        guard let window = Self.boardWindow(), let screen = window.screen ?? NSScreen.main else {
            scheduleSettle(attemptsLeft: attemptsLeft - 1, consecutiveMatches: 0)
            return
        }

        if window.frame == screen.frame {
            // Two in a row, because the first match can be followed by AppKit restoring a
            // remembered frame a moment later.
            if consecutiveMatches >= 1 { return }
            scheduleSettle(attemptsLeft: attemptsLeft - 1, consecutiveMatches: consecutiveMatches + 1)
            return
        }

        window.setFrame(screen.frame, display: true)
        scheduleSettle(attemptsLeft: attemptsLeft - 1, consecutiveMatches: 0)
    }

    private func scheduleSettle(attemptsLeft: Int, consecutiveMatches: Int) {
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 150_000_000)
            self.settleFullScreen(attemptsLeft: attemptsLeft,
                                  consecutiveMatches: consecutiveMatches)
        }
    }

    /// The board's own window. Catalyst also creates off-screen helper windows, so pick the
    /// one with real content rather than simply the first.
    private static func boardWindow() -> NSWindow? {
        if let main = NSApp.mainWindow, main.contentView != nil { return main }
        if let key = NSApp.keyWindow, key.contentView != nil { return key }
        // Catalyst keeps several small helper windows around; the board is the big one.
        return NSApplication.shared.windows
            .filter { $0.contentView != nil && $0.isVisible }
            .max { $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height }
    }

}
